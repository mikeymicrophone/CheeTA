import Foundation

enum AIDifficulty: String, CaseIterable, Hashable, Sendable, Identifiable {
    case casual
    case club
    case tactical

    var id: Self { self }

    var displayName: String {
        switch self {
        case .casual: "Casual"
        case .club: "Club"
        case .tactical: "Tactical"
        }
    }

    var searchDepth: Int {
        switch self {
        case .casual: 1
        case .club: 2
        case .tactical: 3
        }
    }

    fileprivate var quiescenceDepth: Int {
        switch self {
        case .casual: 0
        case .club: 1
        case .tactical: 2
        }
    }
}

enum OpponentMode: Hashable, Sendable {
    case twoPlayer
    case ai(AIDifficulty)

    var displayName: String {
        switch self {
        case .twoPlayer: "2-Player"
        case .ai(let difficulty): "vs AI (\(difficulty.displayName))"
        }
    }

    var shortName: String {
        switch self {
        case .twoPlayer: "2P"
        case .ai(let difficulty): "AI · \(difficulty.displayName)"
        }
    }

    var aiDifficulty: AIDifficulty? {
        switch self {
        case .twoPlayer: nil
        case .ai(let difficulty): difficulty
        }
    }

    var isAI: Bool {
        aiDifficulty != nil
    }
}

/// Immutable, `Sendable` snapshot of a chess position for off-main-thread search.
struct ChessPosition: Hashable, Sendable {
    let board: [Square: Piece]
    let currentPlayer: Player
    let castlingRights: CastlingRights
    let enPassantTarget: Square?

    init(
        board: [Square: Piece],
        currentPlayer: Player,
        castlingRights: CastlingRights = .none,
        enPassantTarget: Square? = nil
    ) {
        self.board = board
        self.currentPlayer = currentPlayer
        self.castlingRights = castlingRights
        self.enPassantTarget = enPassantTarget
    }

    @MainActor
    init(game: ChessGame) {
        self.board = game.board
        self.currentPlayer = game.currentPlayer
        self.castlingRights = game.castlingRights
        self.enPassantTarget = game.enPassantTarget
    }
}

/// Pure-Swift tactical chess engine using alpha-beta negamax, MVV-LVA/check
/// move ordering, material balance, and piece-square tables.
enum ChessAI {
    static func bestMove(
        in position: ChessPosition,
        difficulty: AIDifficulty
    ) -> ChessMove? {
        var engine = SearchEngine(position: position)
        return engine.findBestMove(
            depth: difficulty.searchDepth,
            quiescenceDepth: difficulty.quiescenceDepth
        )
    }

    static func bestMoveAsync(
        in position: ChessPosition,
        difficulty: AIDifficulty
    ) async -> ChessMove? {
        await Task.detached(priority: .userInitiated) {
            bestMove(in: position, difficulty: difficulty)
        }.value
    }
}

// MARK: - Internal Fast Board & Alpha-Beta Search

private enum RawPiece {
    static let empty: UInt8 = 0
    static let blackBit: UInt8 = 8
    static let kindMask: UInt8 = 7

    static let pawn: UInt8 = 1
    static let knight: UInt8 = 2
    static let bishop: UInt8 = 3
    static let rook: UInt8 = 4
    static let queen: UInt8 = 5
    static let king: UInt8 = 6

    static let whitePawn: UInt8 = pawn
    static let whiteKnight: UInt8 = knight
    static let whiteBishop: UInt8 = bishop
    static let whiteRook: UInt8 = rook
    static let whiteQueen: UInt8 = queen
    static let whiteKing: UInt8 = king

    static let blackPawn: UInt8 = blackBit | pawn
    static let blackKnight: UInt8 = blackBit | knight
    static let blackBishop: UInt8 = blackBit | bishop
    static let blackRook: UInt8 = blackBit | rook
    static let blackQueen: UInt8 = blackBit | queen
    static let blackKing: UInt8 = blackBit | king

    @inline(__always)
    static func encode(_ piece: Piece) -> UInt8 {
        let base: UInt8 = switch piece.kind {
        case .pawn: pawn
        case .knight: knight
        case .bishop: bishop
        case .rook: rook
        case .queen: queen
        case .king: king
        }
        return piece.player == .black ? (blackBit | base) : base
    }

    @inline(__always)
    static func decodeKind(_ code: UInt8) -> PieceKind? {
        switch code & kindMask {
        case pawn: .pawn
        case knight: .knight
        case bishop: .bishop
        case rook: .rook
        case queen: .queen
        case king: .king
        default: nil
        }
    }

    @inline(__always)
    static func isBlack(_ code: UInt8) -> Bool {
        (code & blackBit) != 0
    }

    @inline(__always)
    static func isWhite(_ code: UInt8) -> Bool {
        code != empty && (code & blackBit) == 0
    }
}

private enum CastlingMask {
    static let whiteKingSide: UInt8 = 1
    static let whiteQueenSide: UInt8 = 2
    static let blackKingSide: UInt8 = 4
    static let blackQueenSide: UInt8 = 8
}

private struct FastMove {
    let from: UInt8
    let to: UInt8
    /// `0` for non-promotion; otherwise `RawPiece.knight ... RawPiece.queen`.
    let promotion: UInt8
    let isEnPassant: Bool
    let isCastle: Bool
    var sortScore: Int32

    func toChessMove() -> ChessMove {
        let fromSq = Square(file: Int(from & 7), rank: Int(from >> 3))!
        let toSq = Square(file: Int(to & 7), rank: Int(to >> 3))!
        return ChessMove(
            from: fromSq,
            to: toSq,
            promotion: promotion == 0 ? nil : RawPiece.decodeKind(promotion),
            isEnPassant: isEnPassant
        )
    }
}

private struct UndoRecord {
    let movedPiece: UInt8
    let capturedPiece: UInt8
    let capturedSquare: Int
    let oldCastling: UInt8
    let oldEnPassant: Int8
    let oldWhiteKingSq: Int
    let oldBlackKingSq: Int
}

private struct SearchEngine {
    private static let mateScore: Int32 = 100_000
    private static let infinity: Int32 = 1_000_000

    private var squares: ContiguousArray<UInt8>
    private var whiteToMove: Bool
    private var castling: UInt8
    private var enPassant: Int8
    private var whiteKingSq: Int
    private var blackKingSq: Int
    private var nodeCount: Int = 0
    private var aborted: Bool = false

    init(position: ChessPosition) {
        var board = ContiguousArray<UInt8>(repeating: RawPiece.empty, count: 64)
        var wKing = -1
        var bKing = -1

        for (sq, piece) in position.board {
            let idx = (sq.rank << 3) | sq.file
            let encoded = RawPiece.encode(piece)
            board[idx] = encoded
            if encoded == RawPiece.whiteKing { wKing = idx }
            if encoded == RawPiece.blackKing { bKing = idx }
        }

        var rights: UInt8 = 0
        if position.castlingRights.whiteKingSide { rights |= CastlingMask.whiteKingSide }
        if position.castlingRights.whiteQueenSide { rights |= CastlingMask.whiteQueenSide }
        if position.castlingRights.blackKingSide { rights |= CastlingMask.blackKingSide }
        if position.castlingRights.blackQueenSide { rights |= CastlingMask.blackQueenSide }

        self.squares = board
        self.whiteToMove = position.currentPlayer == .white
        self.castling = rights
        self.enPassant = position.enPassantTarget.map { Int8(($0.rank << 3) | $0.file) } ?? -1
        self.whiteKingSq = wKing
        self.blackKingSq = bKing
    }

    mutating func findBestMove(depth: Int, quiescenceDepth: Int) -> ChessMove? {
        var moves = generateLegalMoves(capturesOnly: false, scoreChecks: true)
        guard !moves.isEmpty else { return nil }
        if moves.count == 1 {
            return moves[0].toChessMove()
        }

        moves.sort { $0.sortScore > $1.sortScore }

        var bestMove = moves[0]
        var bestScore = -Self.infinity
        var alpha = -Self.infinity
        let beta = Self.infinity

        for move in moves {
            if Task.isCancelled { return nil }
            let undo = makeMove(move)
            let score = -negamax(
                depth: depth - 1,
                quiescenceDepth: quiescenceDepth,
                alpha: -beta,
                beta: -alpha,
                ply: 1
            )
            unmakeMove(move, undo: undo)

            if aborted || Task.isCancelled { return nil }

            if score > bestScore {
                bestScore = score
                bestMove = move
            }
            if score > alpha {
                alpha = score
            }
        }

        return bestMove.toChessMove()
    }

    private mutating func negamax(
        depth: Int,
        quiescenceDepth: Int,
        alpha initialAlpha: Int32,
        beta: Int32,
        ply: Int32
    ) -> Int32 {
        nodeCount += 1
        if (nodeCount & 0xFF) == 0, Task.isCancelled {
            aborted = true
            return 0
        }

        if depth <= 0 {
            let inCheck = isSideInCheck(white: whiteToMove)
            if inCheck {
                if !hasAnyLegalMove() {
                    return -Self.mateScore + ply
                }
                return evaluate()
            }
            if quiescenceDepth > 0 {
                return quiescence(remaining: quiescenceDepth, alpha: initialAlpha, beta: beta)
            }
            return evaluate()
        }

        var moves = generateLegalMoves(capturesOnly: false, scoreChecks: depth >= 2)
        if moves.isEmpty {
            return isSideInCheck(white: whiteToMove) ? (-Self.mateScore + ply) : 0
        }

        moves.sort { $0.sortScore > $1.sortScore }

        var alpha = initialAlpha
        var best = -Self.infinity

        for move in moves {
            let undo = makeMove(move)
            let score = -negamax(
                depth: depth - 1,
                quiescenceDepth: quiescenceDepth,
                alpha: -beta,
                beta: -alpha,
                ply: ply + 1
            )
            unmakeMove(move, undo: undo)

            if aborted { return 0 }

            if score > best {
                best = score
            }
            if score > alpha {
                alpha = score
            }
            if alpha >= beta {
                break
            }
        }

        return best
    }

    private mutating func quiescence(
        remaining: Int,
        alpha initialAlpha: Int32,
        beta: Int32
    ) -> Int32 {
        nodeCount += 1
        if (nodeCount & 0xFF) == 0, Task.isCancelled {
            aborted = true
            return 0
        }

        let standPat = evaluate()
        if standPat >= beta {
            return beta
        }
        if remaining <= 0 {
            return standPat
        }

        var alpha = max(initialAlpha, standPat)
        var captures = generateLegalMoves(capturesOnly: true, scoreChecks: false)
        if captures.isEmpty {
            return standPat
        }

        captures.sort { $0.sortScore > $1.sortScore }

        for move in captures {
            let undo = makeMove(move)
            let score = -quiescence(remaining: remaining - 1, alpha: -beta, beta: -alpha)
            unmakeMove(move, undo: undo)

            if aborted { return 0 }

            if score >= beta {
                return beta
            }
            if score > alpha {
                alpha = score
            }
        }

        return alpha
    }

    // MARK: - Make / Unmake

    private mutating func makeMove(_ move: FastMove) -> UndoRecord {
        let from = Int(move.from)
        let to = Int(move.to)
        let moving = squares[from]

        var capturedSquare = to
        var captured = squares[to]

        if move.isEnPassant {
            capturedSquare = (from & 56) | (to & 7)
            captured = squares[capturedSquare]
            squares[capturedSquare] = RawPiece.empty
        }

        let record = UndoRecord(
            movedPiece: moving,
            capturedPiece: captured,
            capturedSquare: capturedSquare,
            oldCastling: castling,
            oldEnPassant: enPassant,
            oldWhiteKingSq: whiteKingSq,
            oldBlackKingSq: blackKingSq
        )

        squares[from] = RawPiece.empty
        if move.promotion != 0 {
            let colorBit: UInt8 = whiteToMove ? 0 : RawPiece.blackBit
            squares[to] = colorBit | move.promotion
        } else {
            squares[to] = moving
        }

        if move.isCastle {
            if to == 6 {
                squares[5] = squares[7]
                squares[7] = RawPiece.empty
            } else if to == 2 {
                squares[3] = squares[0]
                squares[0] = RawPiece.empty
            } else if to == 62 {
                squares[61] = squares[63]
                squares[63] = RawPiece.empty
            } else if to == 58 {
                squares[59] = squares[56]
                squares[56] = RawPiece.empty
            }
        }

        if moving == RawPiece.whiteKing {
            whiteKingSq = to
            castling &= ~(CastlingMask.whiteKingSide | CastlingMask.whiteQueenSide)
        } else if moving == RawPiece.blackKing {
            blackKingSq = to
            castling &= ~(CastlingMask.blackKingSide | CastlingMask.blackQueenSide)
        }

        if from == 0 || to == 0 { castling &= ~CastlingMask.whiteQueenSide }
        if from == 7 || to == 7 { castling &= ~CastlingMask.whiteKingSide }
        if from == 56 || to == 56 { castling &= ~CastlingMask.blackQueenSide }
        if from == 63 || to == 63 { castling &= ~CastlingMask.blackKingSide }

        if (moving & RawPiece.kindMask) == RawPiece.pawn, abs(to - from) == 16 {
            enPassant = Int8((from + to) >> 1)
        } else {
            enPassant = -1
        }

        whiteToMove.toggle()
        return record
    }

    private mutating func unmakeMove(_ move: FastMove, undo: UndoRecord) {
        whiteToMove.toggle()
        castling = undo.oldCastling
        enPassant = undo.oldEnPassant
        whiteKingSq = undo.oldWhiteKingSq
        blackKingSq = undo.oldBlackKingSq

        let from = Int(move.from)
        let to = Int(move.to)

        squares[from] = undo.movedPiece
        squares[to] = RawPiece.empty
        if undo.capturedPiece != RawPiece.empty {
            squares[undo.capturedSquare] = undo.capturedPiece
        }

        if move.isCastle {
            if to == 6 {
                squares[7] = squares[5]
                squares[5] = RawPiece.empty
            } else if to == 2 {
                squares[0] = squares[3]
                squares[3] = RawPiece.empty
            } else if to == 62 {
                squares[63] = squares[61]
                squares[61] = RawPiece.empty
            } else if to == 58 {
                squares[56] = squares[59]
                squares[59] = RawPiece.empty
            }
        }
    }

    // MARK: - Attack & Legal Move Generation

    @inline(__always)
    private func isSideInCheck(white: Bool) -> Bool {
        let kingSq = white ? whiteKingSq : blackKingSq
        guard kingSq >= 0 else { return true }
        return isSquareAttacked(kingSq, byBlack: white)
    }

    private func isSquareAttacked(_ sq: Int, byBlack: Bool) -> Bool {
        let file = sq & 7
        let rank = sq >> 3
        let enemyBit: UInt8 = byBlack ? RawPiece.blackBit : 0

        // Pawns
        let pawnSourceRank = byBlack ? (rank + 1) : (rank - 1)
        if pawnSourceRank >= 0 && pawnSourceRank < 8 {
            let enemyPawn = enemyBit | RawPiece.pawn
            if file > 0 && squares[(pawnSourceRank << 3) | (file - 1)] == enemyPawn { return true }
            if file < 7 && squares[(pawnSourceRank << 3) | (file + 1)] == enemyPawn { return true }
        }

        // Knights
        let enemyKnight = enemyBit | RawPiece.knight
        for offset in Self.knightOffsets {
            let nf = file + offset.0
            let nr = rank + offset.1
            if (nf | nr) >= 0 && nf < 8 && nr < 8 {
                if squares[(nr << 3) | nf] == enemyKnight { return true }
            }
        }

        // King
        let enemyKing = enemyBit | RawPiece.king
        for offset in Self.kingOffsets {
            let nf = file + offset.0
            let nr = rank + offset.1
            if (nf | nr) >= 0 && nf < 8 && nr < 8 {
                if squares[(nr << 3) | nf] == enemyKing { return true }
            }
        }

        // Orthogonal sliders (rook, queen)
        let enemyRook = enemyBit | RawPiece.rook
        let enemyQueen = enemyBit | RawPiece.queen
        for dir in Self.orthogonalDirs {
            var nf = file + dir.0
            var nr = rank + dir.1
            while nf >= 0 && nf < 8 && nr >= 0 && nr < 8 {
                let piece = squares[(nr << 3) | nf]
                if piece != RawPiece.empty {
                    if piece == enemyRook || piece == enemyQueen { return true }
                    break
                }
                nf += dir.0
                nr += dir.1
            }
        }

        // Diagonal sliders (bishop, queen)
        let enemyBishop = enemyBit | RawPiece.bishop
        for dir in Self.diagonalDirs {
            var nf = file + dir.0
            var nr = rank + dir.1
            while nf >= 0 && nf < 8 && nr >= 0 && nr < 8 {
                let piece = squares[(nr << 3) | nf]
                if piece != RawPiece.empty {
                    if piece == enemyBishop || piece == enemyQueen { return true }
                    break
                }
                nf += dir.0
                nr += dir.1
            }
        }

        return false
    }

    private mutating func hasAnyLegalMove() -> Bool {
        let pseudo = generatePseudoLegalMoves(capturesOnly: false)
        let moverIsWhite = whiteToMove
        for move in pseudo {
            let undo = makeMove(move)
            let legal = !isSideInCheck(white: moverIsWhite)
            unmakeMove(move, undo: undo)
            if legal { return true }
        }
        return false
    }

    private mutating func generateLegalMoves(
        capturesOnly: Bool,
        scoreChecks: Bool
    ) -> [FastMove] {
        let pseudo = generatePseudoLegalMoves(capturesOnly: capturesOnly)
        var legal: [FastMove] = []
        legal.reserveCapacity(pseudo.count)

        let moverIsWhite = whiteToMove
        for var move in pseudo {
            let undo = makeMove(move)
            let leavesOwnKingSafe = !isSideInCheck(white: moverIsWhite)
            if leavesOwnKingSafe {
                if scoreChecks && isSideInCheck(white: !moverIsWhite) {
                    move.sortScore += 800
                }
                legal.append(move)
            }
            unmakeMove(move, undo: undo)
        }
        return legal
    }

    private func generatePseudoLegalMoves(capturesOnly: Bool) -> [FastMove] {
        var moves: [FastMove] = []
        moves.reserveCapacity(capturesOnly ? 16 : 48)

        let isWhite = whiteToMove
        let enemyKing: UInt8 = isWhite ? RawPiece.blackKing : RawPiece.whiteKing

        for sq in 0..<64 {
            let piece = squares[sq]
            if piece == RawPiece.empty { continue }
            if isWhite ? RawPiece.isBlack(piece) : RawPiece.isWhite(piece) { continue }

            let kind = piece & RawPiece.kindMask
            let file = sq & 7
            let rank = sq >> 3

            switch kind {
            case RawPiece.pawn:
                generatePawnMoves(
                    from: sq,
                    file: file,
                    rank: rank,
                    isWhite: isWhite,
                    enemyKing: enemyKing,
                    capturesOnly: capturesOnly,
                    into: &moves
                )

            case RawPiece.knight:
                for offset in Self.knightOffsets {
                    let nf = file + offset.0
                    let nr = rank + offset.1
                    guard nf >= 0 && nf < 8 && nr >= 0 && nr < 8 else { continue }
                    let target = (nr << 3) | nf
                    let occupant = squares[target]
                    if occupant == RawPiece.empty {
                        if !capturesOnly {
                            moves.append(makeQuietMove(from: sq, to: target, piece: piece))
                        }
                    } else if occupant != enemyKing && (isWhite ? RawPiece.isBlack(occupant) : RawPiece.isWhite(occupant)) {
                        moves.append(makeCaptureMove(from: sq, to: target, attacker: piece, victim: occupant))
                    }
                }

            case RawPiece.bishop:
                generateSliderMoves(
                    from: sq, file: file, rank: rank, piece: piece,
                    directions: Self.diagonalDirs, isWhite: isWhite,
                    enemyKing: enemyKing, capturesOnly: capturesOnly, into: &moves
                )

            case RawPiece.rook:
                generateSliderMoves(
                    from: sq, file: file, rank: rank, piece: piece,
                    directions: Self.orthogonalDirs, isWhite: isWhite,
                    enemyKing: enemyKing, capturesOnly: capturesOnly, into: &moves
                )

            case RawPiece.queen:
                generateSliderMoves(
                    from: sq, file: file, rank: rank, piece: piece,
                    directions: Self.allDirs, isWhite: isWhite,
                    enemyKing: enemyKing, capturesOnly: capturesOnly, into: &moves
                )

            case RawPiece.king:
                for offset in Self.kingOffsets {
                    let nf = file + offset.0
                    let nr = rank + offset.1
                    guard nf >= 0 && nf < 8 && nr >= 0 && nr < 8 else { continue }
                    let target = (nr << 3) | nf
                    let occupant = squares[target]
                    if occupant == RawPiece.empty {
                        if !capturesOnly {
                            moves.append(makeQuietMove(from: sq, to: target, piece: piece))
                        }
                    } else if occupant != enemyKing && (isWhite ? RawPiece.isBlack(occupant) : RawPiece.isWhite(occupant)) {
                        moves.append(makeCaptureMove(from: sq, to: target, attacker: piece, victim: occupant))
                    }
                }
                if !capturesOnly {
                    generateCastlingMoves(from: sq, isWhite: isWhite, into: &moves)
                }

            default:
                break
            }
        }

        return moves
    }

    private func generatePawnMoves(
        from sq: Int,
        file: Int,
        rank: Int,
        isWhite: Bool,
        enemyKing: UInt8,
        capturesOnly: Bool,
        into moves: inout [FastMove]
    ) {
        let step = isWhite ? 1 : -1
        let startRank = isWhite ? 1 : 6
        let promoRank = isWhite ? 7 : 0
        let nextRank = rank + step
        guard nextRank >= 0 && nextRank < 8 else { return }

        // Forward pushes
        let oneForward = (nextRank << 3) | file
        if squares[oneForward] == RawPiece.empty {
            if nextRank == promoRank {
                appendPromotions(from: sq, to: oneForward, victim: RawPiece.empty, into: &moves)
            } else if !capturesOnly {
                let piece = squares[sq]
                moves.append(makeQuietMove(from: sq, to: oneForward, piece: piece))
                if rank == startRank {
                    let twoForward = ((rank + step * 2) << 3) | file
                    if squares[twoForward] == RawPiece.empty {
                        moves.append(makeQuietMove(from: sq, to: twoForward, piece: piece))
                    }
                }
            }
        }

        // Diagonal captures & en passant
        let attacker = squares[sq]
        let enemyPawn: UInt8 = isWhite ? RawPiece.blackPawn : RawPiece.whitePawn
        for df in Self.pawnCaptureFiles {
            let nf = file + df
            guard nf >= 0 && nf < 8 else { continue }
            let target = (nextRank << 3) | nf
            let occupant = squares[target]

            if occupant != RawPiece.empty,
               occupant != enemyKing,
               (isWhite ? RawPiece.isBlack(occupant) : RawPiece.isWhite(occupant)) {
                if nextRank == promoRank {
                    appendPromotions(from: sq, to: target, victim: occupant, into: &moves)
                } else {
                    moves.append(makeCaptureMove(from: sq, to: target, attacker: attacker, victim: occupant))
                }
            } else if target == Int(enPassant), occupant == RawPiece.empty {
                let capturedPawnSq = (rank << 3) | nf
                if squares[capturedPawnSq] == enemyPawn {
                    moves.append(FastMove(
                        from: UInt8(sq),
                        to: UInt8(target),
                        promotion: 0,
                        isEnPassant: true,
                        isCastle: false,
                        sortScore: 5_000 + 10 * 100 - 100
                    ))
                }
            }
        }
    }

    private func appendPromotions(
        from sq: Int,
        to target: Int,
        victim: UInt8,
        into moves: inout [FastMove]
    ) {
        let victimBonus: Int32 = victim == RawPiece.empty ? 0 : Self.materialValue(victim) * 10
        for promo in Self.promotionKinds {
            moves.append(FastMove(
                from: UInt8(sq),
                to: UInt8(target),
                promotion: promo,
                isEnPassant: false,
                isCastle: false,
                sortScore: 9_000 + Self.materialValue(promo) + victimBonus
            ))
        }
    }

    private func generateSliderMoves(
        from sq: Int,
        file: Int,
        rank: Int,
        piece: UInt8,
        directions: [(Int, Int)],
        isWhite: Bool,
        enemyKing: UInt8,
        capturesOnly: Bool,
        into moves: inout [FastMove]
    ) {
        for dir in directions {
            var nf = file + dir.0
            var nr = rank + dir.1
            while nf >= 0 && nf < 8 && nr >= 0 && nr < 8 {
                let target = (nr << 3) | nf
                let occupant = squares[target]
                if occupant == RawPiece.empty {
                    if !capturesOnly {
                        moves.append(makeQuietMove(from: sq, to: target, piece: piece))
                    }
                } else {
                    if occupant != enemyKing && (isWhite ? RawPiece.isBlack(occupant) : RawPiece.isWhite(occupant)) {
                        moves.append(makeCaptureMove(from: sq, to: target, attacker: piece, victim: occupant))
                    }
                    break
                }
                nf += dir.0
                nr += dir.1
            }
        }
    }

    private func generateCastlingMoves(from sq: Int, isWhite: Bool, into moves: inout [FastMove]) {
        if isWhite {
            guard sq == 4, !isSquareAttacked(4, byBlack: true) else { return }
            if (castling & CastlingMask.whiteKingSide) != 0,
               squares[7] == RawPiece.whiteRook,
               squares[5] == RawPiece.empty,
               squares[6] == RawPiece.empty,
               !isSquareAttacked(5, byBlack: true),
               !isSquareAttacked(6, byBlack: true) {
                moves.append(FastMove(from: 4, to: 6, promotion: 0, isEnPassant: false, isCastle: true, sortScore: 220))
            }
            if (castling & CastlingMask.whiteQueenSide) != 0,
               squares[0] == RawPiece.whiteRook,
               squares[1] == RawPiece.empty,
               squares[2] == RawPiece.empty,
               squares[3] == RawPiece.empty,
               !isSquareAttacked(3, byBlack: true),
               !isSquareAttacked(2, byBlack: true) {
                moves.append(FastMove(from: 4, to: 2, promotion: 0, isEnPassant: false, isCastle: true, sortScore: 200))
            }
        } else {
            guard sq == 60, !isSquareAttacked(60, byBlack: false) else { return }
            if (castling & CastlingMask.blackKingSide) != 0,
               squares[63] == RawPiece.blackRook,
               squares[61] == RawPiece.empty,
               squares[62] == RawPiece.empty,
               !isSquareAttacked(61, byBlack: false),
               !isSquareAttacked(62, byBlack: false) {
                moves.append(FastMove(from: 60, to: 62, promotion: 0, isEnPassant: false, isCastle: true, sortScore: 220))
            }
            if (castling & CastlingMask.blackQueenSide) != 0,
               squares[56] == RawPiece.blackRook,
               squares[57] == RawPiece.empty,
               squares[58] == RawPiece.empty,
               squares[59] == RawPiece.empty,
               !isSquareAttacked(59, byBlack: false),
               !isSquareAttacked(58, byBlack: false) {
                moves.append(FastMove(from: 60, to: 58, promotion: 0, isEnPassant: false, isCastle: true, sortScore: 200))
            }
        }
    }

    @inline(__always)
    private func makeQuietMove(from: Int, to: Int, piece: UInt8) -> FastMove {
        let delta = Self.pstBonus(piece: piece, sq: to, isEndgame: false)
            - Self.pstBonus(piece: piece, sq: from, isEndgame: false)
        return FastMove(
            from: UInt8(from),
            to: UInt8(to),
            promotion: 0,
            isEnPassant: false,
            isCastle: false,
            sortScore: delta
        )
    }

    @inline(__always)
    private func makeCaptureMove(from: Int, to: Int, attacker: UInt8, victim: UInt8) -> FastMove {
        let score: Int32 = 5_000 + Self.materialValue(victim) * 10 - Self.materialValue(attacker)
        return FastMove(
            from: UInt8(from),
            to: UInt8(to),
            promotion: 0,
            isEnPassant: false,
            isCastle: false,
            sortScore: score
        )
    }

    // MARK: - Static Evaluation

    private func evaluate() -> Int32 {
        var whiteScore: Int32 = 0
        var blackScore: Int32 = 0
        var nonPawnMaterial: Int32 = 0

        for sq in 0..<64 {
            let piece = squares[sq]
            if piece == RawPiece.empty { continue }
            let kind = piece & RawPiece.kindMask
            if kind == RawPiece.king { continue }
            if kind != RawPiece.pawn {
                nonPawnMaterial += Self.materialValue(kind)
            }
            let value = Self.materialValue(kind) + Self.pstBonus(piece: piece, sq: sq, isEndgame: false)
            if RawPiece.isWhite(piece) {
                whiteScore += value
            } else {
                blackScore += value
            }
        }

        let isEndgame = nonPawnMaterial <= 2_600
        if whiteKingSq >= 0 {
            whiteScore += Self.pstBonus(piece: RawPiece.whiteKing, sq: whiteKingSq, isEndgame: isEndgame)
        }
        if blackKingSq >= 0 {
            blackScore += Self.pstBonus(piece: RawPiece.blackKing, sq: blackKingSq, isEndgame: isEndgame)
        }

        let diff = whiteScore - blackScore
        return whiteToMove ? diff : -diff
    }

    @inline(__always)
    private static func materialValue(_ piece: UInt8) -> Int32 {
        switch piece & RawPiece.kindMask {
        case RawPiece.pawn: 100
        case RawPiece.knight: 320
        case RawPiece.bishop: 330
        case RawPiece.rook: 500
        case RawPiece.queen: 900
        case RawPiece.king: 20_000
        default: 0
        }
    }

    @inline(__always)
    private static func pstBonus(piece: UInt8, sq: Int, isEndgame: Bool) -> Int32 {
        // Tables are written from White's perspective with rank 7 (8th rank) at
        // index 0..7 and rank 0 (1st rank) at index 56..63.
        let file = sq & 7
        let rank = sq >> 3
        let tableIndex = RawPiece.isWhite(piece)
            ? ((7 - rank) << 3) | file
            : (rank << 3) | file

        switch piece & RawPiece.kindMask {
        case RawPiece.pawn: return pawnPST[tableIndex]
        case RawPiece.knight: return knightPST[tableIndex]
        case RawPiece.bishop: return bishopPST[tableIndex]
        case RawPiece.rook: return rookPST[tableIndex]
        case RawPiece.queen: return queenPST[tableIndex]
        case RawPiece.king: return isEndgame ? kingEndgamePST[tableIndex] : kingMidgamePST[tableIndex]
        default: return 0
        }
    }

    // MARK: - Static Lookup Tables

    private static let pawnCaptureFiles: [Int] = [-1, 1]
    private static let promotionKinds: [UInt8] = [
        RawPiece.queen, RawPiece.knight, RawPiece.rook, RawPiece.bishop
    ]

    private static let knightOffsets: [(Int, Int)] = [
        (1, 2), (2, 1), (2, -1), (1, -2),
        (-1, -2), (-2, -1), (-2, 1), (-1, 2)
    ]

    private static let orthogonalDirs: [(Int, Int)] = [
        (1, 0), (-1, 0), (0, 1), (0, -1)
    ]

    private static let diagonalDirs: [(Int, Int)] = [
        (1, 1), (1, -1), (-1, 1), (-1, -1)
    ]

    private static let allDirs: [(Int, Int)] = [
        (1, 0), (-1, 0), (0, 1), (0, -1),
        (1, 1), (1, -1), (-1, 1), (-1, -1)
    ]

    private static let kingOffsets: [(Int, Int)] = allDirs

    private static let pawnPST: [Int32] = [
         0,  0,  0,  0,  0,  0,  0,  0,
        50, 50, 50, 50, 50, 50, 50, 50,
        10, 10, 20, 30, 30, 20, 10, 10,
         5,  5, 10, 25, 25, 10,  5,  5,
         0,  0,  0, 20, 20,  0,  0,  0,
         5, -5,-10,  0,  0,-10, -5,  5,
         5, 10, 10,-20,-20, 10, 10,  5,
         0,  0,  0,  0,  0,  0,  0,  0
    ]

    private static let knightPST: [Int32] = [
        -50,-40,-30,-30,-30,-30,-40,-50,
        -40,-20,  0,  0,  0,  0,-20,-40,
        -30,  0, 10, 15, 15, 10,  0,-30,
        -30,  5, 15, 20, 20, 15,  5,-30,
        -30,  0, 15, 20, 20, 15,  0,-30,
        -30,  5, 10, 15, 15, 10,  5,-30,
        -40,-20,  0,  5,  5,  0,-20,-40,
        -50,-40,-30,-30,-30,-30,-40,-50
    ]

    private static let bishopPST: [Int32] = [
        -20,-10,-10,-10,-10,-10,-10,-20,
        -10,  0,  0,  0,  0,  0,  0,-10,
        -10,  0,  5, 10, 10,  5,  0,-10,
        -10,  5,  5, 10, 10,  5,  5,-10,
        -10,  0, 10, 10, 10, 10,  0,-10,
        -10, 10, 10, 10, 10, 10, 10,-10,
        -10,  5,  0,  0,  0,  0,  5,-10,
        -20,-10,-10,-10,-10,-10,-10,-20
    ]

    private static let rookPST: [Int32] = [
         0,  0,  0,  0,  0,  0,  0,  0,
         5, 10, 10, 10, 10, 10, 10,  5,
        -5,  0,  0,  0,  0,  0,  0, -5,
        -5,  0,  0,  0,  0,  0,  0, -5,
        -5,  0,  0,  0,  0,  0,  0, -5,
        -5,  0,  0,  0,  0,  0,  0, -5,
        -5,  0,  0,  0,  0,  0,  0, -5,
         0,  0,  0,  5,  5,  0,  0,  0
    ]

    private static let queenPST: [Int32] = [
        -20,-10,-10, -5, -5,-10,-10,-20,
        -10,  0,  0,  0,  0,  0,  0,-10,
        -10,  0,  5,  5,  5,  5,  0,-10,
         -5,  0,  5,  5,  5,  5,  0, -5,
          0,  0,  5,  5,  5,  5,  0, -5,
        -10,  5,  5,  5,  5,  5,  0,-10,
        -10,  0,  5,  0,  0,  0,  0,-10,
        -20,-10,-10, -5, -5,-10,-10,-20
    ]

    private static let kingMidgamePST: [Int32] = [
        -30,-40,-40,-50,-50,-40,-40,-30,
        -30,-40,-40,-50,-50,-40,-40,-30,
        -30,-40,-40,-50,-50,-40,-40,-30,
        -30,-40,-40,-50,-50,-40,-40,-30,
        -20,-30,-30,-40,-40,-30,-30,-20,
        -10,-20,-20,-20,-20,-20,-20,-10,
         20, 20,  0,  0,  0,  0, 20, 20,
         20, 30, 10,  0,  0, 10, 30, 20
    ]

    private static let kingEndgamePST: [Int32] = [
        -50,-40,-30,-20,-20,-30,-40,-50,
        -30,-20,-10,  0,  0,-10,-20,-30,
        -30,-10, 20, 30, 30, 20,-10,-30,
        -30,-10, 30, 40, 40, 30,-10,-30,
        -30,-10, 30, 40, 40, 30,-10,-30,
        -30,-10, 20, 30, 30, 20,-10,-30,
        -30,-30,  0,  0,  0,  0,-30,-30,
        -50,-30,-30,-30,-30,-30,-30,-50
    ]
}
