#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders upgraded Light, Dark, and Tinted 1024x1024 opaque PNG app icons for CheeTA
// (Tournament forest-green & ivory chessboard + luminous amber/coral tactical threat corridors + heroic Chess Knight).

struct Palette {
    let darkSquareTop: NSColor
    let darkSquareBot: NSColor
    let lightSquare: NSColor
    let threatPrimary: NSColor
    let threatSecondary: NSColor
    let threatGlow: NSColor
    let knightFillTop: NSColor
    let knightFillBot: NSColor
    let knightStroke: NSColor
    let knightEye: NSColor
    let shadow: NSColor
}

func hex(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
    NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

let lightPalette = Palette(
    darkSquareTop: hex(24, 52, 39),     // tournament forest emerald
    darkSquareBot: hex(14, 32, 24),
    lightSquare: hex(226, 214, 186),    // warm chess ivory
    threatPrimary: hex(255, 196, 24),   // CheeTA warning gold
    threatSecondary: hex(255, 86, 48),  // CheeTA tactical coral-orange
    threatGlow: hex(255, 184, 24, 0.36),
    knightFillTop: hex(255, 253, 248),
    knightFillBot: hex(232, 224, 206),
    knightStroke: hex(16, 36, 27),
    knightEye: hex(255, 92, 46),
    shadow: hex(6, 16, 11, 0.45)
)

let darkPalette = Palette(
    darkSquareTop: hex(16, 34, 26),
    darkSquareBot: hex(9, 20, 16),
    lightSquare: hex(42, 68, 56),
    threatPrimary: hex(255, 204, 36),
    threatSecondary: hex(255, 96, 56),
    threatGlow: hex(255, 196, 36, 0.42),
    knightFillTop: hex(248, 244, 232),
    knightFillBot: hex(208, 198, 176),
    knightStroke: hex(10, 22, 17),
    knightEye: hex(255, 96, 56),
    shadow: hex(0, 0, 0, 0.62)
)

let tintedPalette = Palette(
    darkSquareTop: hex(22, 22, 24),
    darkSquareBot: hex(12, 12, 14),
    lightSquare: hex(255, 255, 255, 0.16),
    threatPrimary: hex(255, 255, 255, 0.85),
    threatSecondary: hex(255, 255, 255, 0.55),
    threatGlow: hex(255, 255, 255, 0.25),
    knightFillTop: hex(255, 255, 255),
    knightFillBot: hex(220, 220, 220),
    knightStroke: hex(16, 16, 18),
    knightEye: hex(20, 20, 22),
    shadow: hex(0, 0, 0, 0.45)
)

func knightPath() -> CGPath {
    // Sleek, iconic Staunton-inspired tactical Chess Knight silhouette centered in 1024x1024
    let p = CGMutablePath()
    // Base pedestal (bottom-up CoreGraphics coordinates)
    p.move(to: CGPoint(x: 274, y: 174))
    p.addLine(to: CGPoint(x: 750, y: 174))
    p.addQuadCurve(to: CGPoint(x: 750, y: 244), control: CGPoint(x: 766, y: 209))
    p.addLine(to: CGPoint(x: 706, y: 274))
    // Powerful sweeping neck & arched mane along right side
    p.addCurve(
        to: CGPoint(x: 716, y: 636),
        control1: CGPoint(x: 760, y: 392),
        control2: CGPoint(x: 774, y: 534)
    )
    // Crown & sharp alert ear at top
    p.addCurve(
        to: CGPoint(x: 562, y: 816),
        control1: CGPoint(x: 682, y: 724),
        control2: CGPoint(x: 626, y: 780)
    )
    p.addLine(to: CGPoint(x: 526, y: 868))
    p.addLine(to: CGPoint(x: 472, y: 800))
    // Forehead & sculpted snout facing left
    p.addCurve(
        to: CGPoint(x: 280, y: 584),
        control1: CGPoint(x: 386, y: 744),
        control2: CGPoint(x: 318, y: 672)
    )
    // Muzzle tip & jaw
    p.addQuadCurve(to: CGPoint(x: 304, y: 518), control: CGPoint(x: 264, y: 544))
    p.addLine(to: CGPoint(x: 398, y: 540))
    // Recessed throat curve
    p.addCurve(
        to: CGPoint(x: 478, y: 486),
        control1: CGPoint(x: 448, y: 544),
        control2: CGPoint(x: 488, y: 520)
    )
    // Chest sweep down to left pedestal
    p.addCurve(
        to: CGPoint(x: 318, y: 274),
        control1: CGPoint(x: 416, y: 422),
        control2: CGPoint(x: 344, y: 348)
    )
    p.addLine(to: CGPoint(x: 274, y: 244))
    p.addQuadCurve(to: CGPoint(x: 274, y: 174), control: CGPoint(x: 258, y: 209))
    p.closeSubpath()
    return p
}

func renderIcon(palette: Palette, outputURL: URL) throws {
    let size = 1024
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. Rich dark forest backdrop
    if let grad = CGGradient(colorsSpace: cs, colors: [palette.darkSquareTop.cgColor, palette.darkSquareBot.cgColor] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 1024), end: CGPoint(x: 512, y: 0), options: [])
    }

    // 2. Full-bleed 4x4 architectural chessboard tiles
    let sq: CGFloat = 256
    for row in 0..<4 {
        for col in 0..<4 where (row + col) % 2 == 1 {
            let r = CGRect(x: CGFloat(col) * sq, y: CGFloat(row) * sq, width: sq, height: sq)
            ctx.setFillColor(palette.lightSquare.cgColor)
            ctx.fill(r)
        }
    }

    // Subtle dark vignette around edges so centerpiece pops cleanly
    if let vig = CGGradient(colorsSpace: cs, colors: [hex(0, 0, 0, 0).cgColor, hex(0, 0, 0, 0.34).cgColor] as CFArray, locations: [0.45, 1.0]) {
        ctx.drawRadialGradient(vig, startCenter: CGPoint(x: 512, y: 512), startRadius: 120, endCenter: CGPoint(x: 512, y: 512), endRadius: 720, options: [.drawsAfterEndLocation])
    }

    // 3. Signature CheeTA Tactical Threat Corridors (radiating attack rails + target corner markers!)
    let center = CGPoint(x: 512, y: 512)
    let targets: [(CGPoint, NSColor)] = [
        (CGPoint(x: 128, y: 896), palette.threatPrimary),   // top-left diagonal ray
        (CGPoint(x: 896, y: 896), palette.threatSecondary), // top-right threat ray
        (CGPoint(x: 128, y: 128), palette.threatSecondary), // bottom-left
        (CGPoint(x: 896, y: 128), palette.threatPrimary),   // bottom-right
    ]

    for (tgt, color) in targets {
        ctx.saveGState()
        // Outer glow corridor
        ctx.setStrokeColor(color.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(52)
        ctx.setLineCap(.round)
        ctx.move(to: center)
        ctx.addLine(to: tgt)
        ctx.strokePath()

        // Crisp tactical laser rail
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(18)
        ctx.move(to: center)
        ctx.addLine(to: tgt)
        ctx.strokePath()

        // Threatened square reticle ring
        let sqRect = CGRect(x: tgt.x - 102, y: tgt.y - 102, width: 204, height: 204)
        let sqPath = CGPath(roundedRect: sqRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.addPath(sqPath)
        ctx.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(16)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 4. Heroic Sculpted Chess Knight silhouette
    let knight = knightPath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 36, color: palette.shadow.cgColor)
    ctx.addPath(knight)
    ctx.setFillColor(palette.knightFillBot.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(knight)
    ctx.clip()
    if let kGrad = CGGradient(colorsSpace: cs, colors: [palette.knightFillTop.cgColor, palette.knightFillBot.cgColor] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(kGrad, start: CGPoint(x: 420, y: 860), end: CGPoint(x: 620, y: 170), options: [])
    }
    ctx.restoreGState()

    // Crisp outer outline & sculpted mane ridge
    ctx.saveGState()
    ctx.addPath(knight)
    ctx.setStrokeColor(palette.knightStroke.cgColor)
    ctx.setLineWidth(20)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // Pedestal detail band
    ctx.setStrokeColor(palette.knightStroke.withAlphaComponent(0.75).cgColor)
    ctx.setLineWidth(12)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 320, y: 242))
    ctx.addLine(to: CGPoint(x: 704, y: 242))
    ctx.strokePath()

    // Sharp glowing tactical eye
    ctx.setFillColor(palette.knightEye.cgColor)
    ctx.fillEllipse(in: CGRect(x: 432, y: 656, width: 34, height: 34))
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
        fatalError("PNG encoding failed")
    }
    try png.write(to: outputURL)
    print("CheeTA: wrote \(outputURL.lastPathComponent) (\(cgImage.width)x\(cgImage.height))")
}

let iconDir = URL(fileURLWithPath: "/Users/michaelschwab/1 Projects/CheeTA/CheeTA/Assets.xcassets/AppIcon.appiconset")
try renderIcon(palette: lightPalette, outputURL: iconDir.appendingPathComponent("AppIcon-Light.png"))
try renderIcon(palette: darkPalette, outputURL: iconDir.appendingPathComponent("AppIcon-Dark.png"))
try renderIcon(palette: tintedPalette, outputURL: iconDir.appendingPathComponent("AppIcon-Tinted.png"))
