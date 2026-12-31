import XCTest
@testable import CheeTA

@MainActor
final class ChessAITests: XCTestCase {
    func testAlwaysReturnsLegalMoveAcrossPositionsAndDifficulties() throws {
        let fens = [
            OpeningSnapshot.standardFEN,
            // Opening after 1.e4
            "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
            // Castling available & active middlegame
            "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4",
            // En passant available for Black
            "rnbqkbnr/ppp1pppp/8/8/3pP3/5N2/PPPP1PPP/RNBQKB1R b KQkq e3 0 3",
            // Black in check, must escape
            "rnb1kbnr/pppp1ppp/8/4p2Q/4P3/8/PPPP1PPP/RNB1KBNR b KQkq - 1 2",
            // Promotion available for Black
            "4k3/8/8/8/8/8/p7/4K3 b - - 0 1",
            // Rook endgame
            "8/5p2/p3k1p1/2R4p/P4P1P/1P3KP1/2r5/8 b - - 0 1"
        ]

        for fen in fens {
            let game = ChessGame()
            try game.load(fen: fen)
            let position = ChessPosition(game: game)

            for difficulty in AIDifficulty.allCases {
                let move = ChessAI.bestMove(in: position, difficulty: difficulty)
                let unwrapped = try XCTUnwrap(
                    move,
                    "Expected legal move for \(difficulty) in FEN: \(fen)"
                )

                let legalTargets = game.legalMoves(from: unwrapped.from)
                XCTAssertTrue(
                    legalTargets.contains(unwrapped.to),
                    "\(difficulty) returned illegal move \(unwrapped.from.algebraic)-\(unwrapped.to.algebraic) for \(fen)"
                )

                // Verify the move applies cleanly to ChessGame.
                let probe = ChessGame()
                try probe.load(fen: fen)
                probe.tap(unwrapped.from)
                probe.tap(unwrapped.to)
                if let promo = unwrapped.promotion {
                    probe.promote(to: promo)
                }
                XCTAssertNil(probe.pendingPromotion, "AI promotion move must specify a promotion piece")
                XCTAssertEqual(probe.plies.count, 1)
            }
        }
    }

    func testFindsImmediateMateInOneForBlack() throws {
        // Classic Fool's Mate setup: Black queen on d8 mates on h4.
        let game = ChessGame()
        try game.load(fen: "rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq - 0 2")
        let position = ChessPosition(game: game)

        for difficulty in AIDifficulty.allCases {
            let move = try XCTUnwrap(ChessAI.bestMove(in: position, difficulty: difficulty))
            XCTAssertEqual(move.from, Square("d8")!, "Failed mate-in-1 on \(difficulty)")
            XCTAssertEqual(move.to, Square("h4")!, "Failed mate-in-1 on \(difficulty)")

            let probe = ChessGame()
            try probe.load(fen: game.fen)
            probe.tap(move.from)
            probe.tap(move.to)
            XCTAssertEqual(probe.status, .checkmate(winner: .black))
        }
    }

    func testFindsImmediateMateInOneForWhite() throws {
        // Back-rank mate in 1: White rook on d1 -> d8#.
        let game = ChessGame()
        try game.load(fen: "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1")
        let position = ChessPosition(game: game)

        for difficulty in AIDifficulty.allCases {
            let move = try XCTUnwrap(ChessAI.bestMove(in: position, difficulty: difficulty))
            XCTAssertEqual(move.from, Square("d1")!, "Failed back-rank mate on \(difficulty)")
            XCTAssertEqual(move.to, Square("d8")!, "Failed back-rank mate on \(difficulty)")
        }
    }

    func testCapturesUndefendedQueen() throws {
        // White queen on d5 is completely undefended and Black has luft on h6 (no back-rank mate).
        let game = ChessGame()
        try game.load(fen: "3r2k1/5pp1/7p/3Q4/8/8/5PPP/4R1K1 b - - 0 1")
        let position = ChessPosition(game: game)

        for difficulty in AIDifficulty.allCases {
            let move = try XCTUnwrap(ChessAI.bestMove(in: position, difficulty: difficulty))
            XCTAssertEqual(
                move.to,
                Square("d5")!,
                "\(difficulty) should capture the undefended queen on d5 (played \(move.from.algebraic)-\(move.to.algebraic))"
            )
        }
    }

    func testClubAndTacticalAvoidPoisonedQueenBackRankTrap() throws {
        // Taking Qd5 with Rd8 allows Re8# back-rank checkmate.
        let game = ChessGame()
        try game.load(fen: "3r2k1/5ppp/8/3Q4/8/8/5PPP/4R1K1 b - - 0 1")
        let position = ChessPosition(game: game)

        for difficulty in [AIDifficulty.club, AIDifficulty.tactical] {
            let move = try XCTUnwrap(ChessAI.bestMove(in: position, difficulty: difficulty))
            XCTAssertNotEqual(
                move.to,
                Square("d5")!,
                "\(difficulty) should refuse Rxd5 because it allows Re8#"
            )
        }
    }

    func testReturnsNilWhenGameIsOver() throws {
        // Checkmate
        let checkmateGame = ChessGame()
        try checkmateGame.load(fen: "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1")
        XCTAssertEqual(checkmateGame.status, .checkmate(winner: .white))
        XCTAssertNil(ChessAI.bestMove(in: ChessPosition(game: checkmateGame), difficulty: .tactical))

        // Stalemate
        let stalemateGame = ChessGame()
        try stalemateGame.load(fen: "7k/5K2/6Q1/8/8/8/8/8 b - - 0 1")
        XCTAssertEqual(stalemateGame.status, .stalemate)
        XCTAssertNil(ChessAI.bestMove(in: ChessPosition(game: stalemateGame), difficulty: .tactical))
    }

    func testTacticalDifficultyCompletesQuicklyOffMainThread() async throws {
        let game = ChessGame()
        game.load(.midgame)
        let position = ChessPosition(game: game)

        let clock = ContinuousClock()
        let start = clock.now
        let move = await ChessAI.bestMoveAsync(in: position, difficulty: .tactical)
        let elapsed = start.duration(to: clock.now)

        let unwrapped = try XCTUnwrap(move)
        XCTAssertTrue(game.legalMoves(from: unwrapped.from).contains(unwrapped.to))
        XCTAssertLessThan(elapsed, .milliseconds(200), "Tactical search took \(elapsed)")
    }
}
