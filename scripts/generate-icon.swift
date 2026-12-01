#!/usr/bin/env swift
// Draws MacTorq's app icon and README banner, then builds Resources/AppIcon.icns.
//
//     swift scripts/generate-icon.swift
//
// The mark: a play button inside a torque ring. The ring sweeps clockwise into an
// arrowhead (motion, torque) and carries a red 12-o'clock marker like a racing wheel's
// centre stripe — games first, with MacTorq's force-feedback roots.
import AppKit
import CoreGraphics
import Foundation

let colorSpace = CGColorSpaceCreateDeviceRGB()

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations)!
}

/// Draws the icon into `ctx` on a 1024×1024 canvas (origin bottom-left).
func drawIcon(in ctx: CGContext) {
    // Apple's macOS grid: an 824 pt body centred on the 1024 canvas, leaving room for the shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x050A24, 0.45))
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(0x14206B))
    ctx.fillPath()
    ctx.restoreGState()

    // Background: deep indigo → electric blue → cyan, bottom-left to top-right.
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([rgb(0x0B1146), rgb(0x1D4FE8), rgb(0x2FC8FF)], [0, 0.58, 1]),
        start: CGPoint(x: 120, y: 110), end: CGPoint(x: 910, y: 930), options: [])
    // Soft light from the top-left, and a darker floor, for depth.
    ctx.drawRadialGradient(
        gradient([rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)], [0, 1]),
        startCenter: CGPoint(x: 330, y: 860), startRadius: 0,
        endCenter: CGPoint(x: 330, y: 860), endRadius: 560, options: [])
    ctx.drawLinearGradient(
        gradient([rgb(0x050A2E, 0.35), rgb(0x050A2E, 0)], [0, 1]),
        start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
    ctx.restoreGState()

    // Hairline rim so the icon holds its edge on dark docks.
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.18))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    let center = CGPoint(x: 512, y: 500)
    let radius: CGFloat = 262
    let ringWidth: CGFloat = 66
    let startAngle = CGFloat.pi * 215 / 180     // bottom-left
    let endAngle = -CGFloat.pi * 45 / 180       // bottom-right, reached clockwise over the top

    // Ring + arrowhead share one fill so they read as a single stroke.
    let ring = CGMutablePath()
    ring.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    let ringOutline = ring.copy(strokingWithWidth: ringWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)

    let tipDirection = CGPoint(x: sin(endAngle), y: -cos(endAngle))  // clockwise tangent
    let normal = CGPoint(x: cos(endAngle), y: sin(endAngle))
    let base = CGPoint(x: center.x + radius * normal.x, y: center.y + radius * normal.y)
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: base.x + tipDirection.x * 92, y: base.y + tipDirection.y * 92))
    arrow.addLine(to: CGPoint(x: base.x + normal.x * 84 - tipDirection.x * 6, y: base.y + normal.y * 84 - tipDirection.y * 6))
    arrow.addLine(to: CGPoint(x: base.x - normal.x * 84 - tipDirection.x * 6, y: base.y - normal.y * 84 - tipDirection.y * 6))
    arrow.closeSubpath()
    let arrowOutline = arrow.copy(strokingWithWidth: 22, lineCap: .round, lineJoin: .round, miterLimit: 10)

    /// Fills the union of `parts` with a vertical gradient. Each part is filled on its own
    /// into a layer (stroked outlines have their own winding, so combining them into one
    /// path leaves seams), then the gradient is painted over the layer with source-in.
    func fillGlyph(_ parts: [CGPath], top: CGColor, bottom: CGColor) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgb(0x040A30, 0.40))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(rgb(0xFFFFFF))
        for part in parts {
            ctx.addPath(part)
            ctx.fillPath()
        }
        ctx.setBlendMode(.sourceIn)
        ctx.drawLinearGradient(
            gradient([top, bottom], [0, 1]),
            start: CGPoint(x: 512, y: 830), end: CGPoint(x: 512, y: 190), options: [])
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    fillGlyph([ringOutline, arrow, arrowOutline], top: rgb(0xFFFFFF), bottom: rgb(0xC9F1FF))

    // Racing-wheel centre marker at 12 o'clock.
    ctx.saveGState()
    let marker = CGMutablePath()
    marker.addArc(center: center, radius: radius,
                  startAngle: CGFloat.pi * 97 / 180, endAngle: CGFloat.pi * 83 / 180, clockwise: true)
    ctx.addPath(marker.copy(strokingWithWidth: ringWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([rgb(0xFF7A45), rgb(0xFF3B4E)], [0, 1]),
        start: CGPoint(x: 512, y: 800), end: CGPoint(x: 512, y: 700), options: [])
    ctx.restoreGState()

    // Play triangle, optically centred (nudged right of the ring's centre).
    let play = CGMutablePath()
    play.move(to: CGPoint(x: 452, y: 612))
    play.addLine(to: CGPoint(x: 452, y: 388))
    play.addLine(to: CGPoint(x: 646, y: 500))
    play.closeSubpath()
    let playOutline = play.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 10)
    fillGlyph([play, playOutline], top: rgb(0xFFFFFF), bottom: rgb(0xD8F5FF))
}

func render(pixels: Int, draw: (CGContext) -> Void, canvas: CGSize) -> NSBitmapImageRep {
    let scaleX = CGFloat(pixels) / canvas.width
    let height = Int((canvas.height * scaleX).rounded())
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let ctx = context.cgContext
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: scaleX, y: scaleX)
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "MacTorqIcon", code: 2)
    }
    try data.write(to: url)
}

/// The 1200×630 social/README banner.
func drawBanner(in ctx: CGContext) {
    let width: CGFloat = 1200, height: CGFloat = 630
    ctx.drawLinearGradient(
        gradient([rgb(0x070B2E), rgb(0x0F1E63), rgb(0x0A3E8F)], [0, 0.55, 1]),
        start: CGPoint(x: 0, y: 0), end: CGPoint(x: width, y: height), options: [])
    ctx.drawRadialGradient(
        gradient([rgb(0x2FC8FF, 0.28), rgb(0x2FC8FF, 0)], [0, 1]),
        startCenter: CGPoint(x: 290, y: 330), startRadius: 0,
        endCenter: CGPoint(x: 290, y: 330), endRadius: 420, options: [])

    ctx.saveGState()
    ctx.translateBy(x: 70, y: 95)
    ctx.scaleBy(x: 440.0 / 1024, y: 440.0 / 1024)
    drawIcon(in: ctx)
    ctx.restoreGState()

    func text(_ string: String, _ point: CGPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ]
        NSString(string: string).draw(at: point, withAttributes: attributes)
    }
    text("MacTorq", CGPoint(x: 540, y: 420), size: 78, weight: .heavy, color: .white)
    text("Play your Windows games on your Mac.", CGPoint(x: 544, y: 372), size: 28, weight: .semibold,
         color: NSColor(calibratedRed: 0.42, green: 0.86, blue: 1, alpha: 1))
    let lines = [
        "Sign in, install and play your whole Steam library in one app",
        "Windows runtime installs itself — no bottles to manage",
        "No Steam window: downloads run quietly in the background",
        "Native 500 Hz force feedback for racing wheels",
    ]
    for (index, line) in lines.enumerated() {
        let y = 300 - CGFloat(index) * 44
        ctx.setFillColor(rgb(0x2FC8FF))
        ctx.fillEllipse(in: CGRect(x: 546, y: y + 9, width: 9, height: 9))
        text(line, CGPoint(x: 568, y: y), size: 21, weight: .medium, color: NSColor(calibratedWhite: 0.9, alpha: 1))
    }
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
let resources = root.appendingPathComponent("Resources", isDirectory: true)
let iconset = resources.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let canvas = CGSize(width: 1024, height: 1024)
for points in [16, 32, 128, 256, 512] {
    try writePNG(render(pixels: points, draw: drawIcon, canvas: canvas),
                 to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try writePNG(render(pixels: points * 2, draw: drawIcon, canvas: canvas),
                 to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try writePNG(render(pixels: 1024, draw: drawIcon, canvas: canvas),
             to: resources.appendingPathComponent("AppIcon-1024.png"))
try writePNG(render(pixels: 1200, draw: drawBanner, canvas: CGSize(width: 1200, height: 630)),
             to: resources.appendingPathComponent("MacTorq-Preview.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try? fm.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    fputs("iconutil failed (\(iconutil.terminationStatus))\n", stderr)
    exit(1)
}
print("Generated Resources/AppIcon.icns, Resources/AppIcon-1024.png and Resources/MacTorq-Preview.png")
