import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/make-icons.swift [resources_dir]
// Generates:
//   - <resources_dir>/AppIcon.icns        (full macOS iconset via iconutil)
//   - <resources_dir>/AppIcon.png         (256x256 PNG for README / web)
//   - <resources_dir>/MenuBarIcon.png     (20x16 @1x monochrome template)
//   - <resources_dir>/MenuBarIcon@2x.png  (40x32 @2x monochrome template)

let resourcesDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "resources"
let fm = FileManager.default
try fm.createDirectory(atPath: resourcesDir, withIntermediateDirectories: true)

// MARK: - CoreGraphics Drawing Primitives

func makeBitmap(pixelsWide: Int, pixelsHigh: Int, pointsSize: NSSize? = nil, draw: (CGContext, CGFloat, CGFloat) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelsWide,
        pixelsHigh: pixelsHigh,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    // Flip to top-left coordinate system in pixel units
    ctx.translateBy(x: 0, y: CGFloat(pixelsHigh))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx, CGFloat(pixelsWide), CGFloat(pixelsHigh))
    if let pts = pointsSize {
        rep.size = pts
    }
    return rep
}

func savePNG(_ rep: NSBitmapImageRep, to path: String) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make-icons", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: URL(fileURLWithPath: path))
}

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func drawLinearGradient(_ ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint) {
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGradient(_ ctx: CGContext, colors: [CGColor], locations: [CGFloat], center: CGPoint, startR: CGFloat, endR: CGFloat) {
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations)!
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: startR, endCenter: center, endRadius: endR, options: [.drawsAfterEndLocation])
}

func squirclePath(in rect: CGRect) -> CGPath {
    let r = rect.width * 0.2237
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

enum BracketCorner { case topLeft, bottomRight }

func makeArchitecturalBracket(
    corner: BracketCorner,
    frame: CGRect,
    armX: CGFloat,
    armY: CGFloat,
    thickness: CGFloat,
    outerR: CGFloat,
    innerR: CGFloat,
    capR: CGFloat
) -> CGPath {
    let t = thickness
    let p = CGMutablePath()

    if corner == .topLeft {
        let x0 = frame.minX, y0 = frame.minY
        let xEnd = x0 + armX, yEnd = y0 + armY

        p.move(to: CGPoint(x: x0 + outerR, y: y0))
        p.addLine(to: CGPoint(x: xEnd - capR, y: y0))
        p.addArc(tangent1End: CGPoint(x: xEnd, y: y0), tangent2End: CGPoint(x: xEnd, y: y0 + capR), radius: capR)
        p.addLine(to: CGPoint(x: xEnd, y: y0 + t - capR))
        p.addArc(tangent1End: CGPoint(x: xEnd, y: y0 + t), tangent2End: CGPoint(x: xEnd - capR, y: y0 + t), radius: capR)
        p.addLine(to: CGPoint(x: x0 + t + innerR, y: y0 + t))
        p.addArc(tangent1End: CGPoint(x: x0 + t, y: y0 + t), tangent2End: CGPoint(x: x0 + t, y: y0 + t + innerR), radius: innerR)
        p.addLine(to: CGPoint(x: x0 + t, y: yEnd - capR))
        p.addArc(tangent1End: CGPoint(x: x0 + t, y: yEnd), tangent2End: CGPoint(x: x0 + t - capR, y: yEnd), radius: capR)
        p.addLine(to: CGPoint(x: x0 + capR, y: yEnd))
        p.addArc(tangent1End: CGPoint(x: x0, y: yEnd), tangent2End: CGPoint(x: x0, y: yEnd - capR), radius: capR)
        p.addLine(to: CGPoint(x: x0, y: y0 + outerR))
        p.addArc(tangent1End: CGPoint(x: x0, y: y0), tangent2End: CGPoint(x: x0 + outerR, y: y0), radius: outerR)
        p.closeSubpath()
    } else {
        let x1 = frame.maxX, y1 = frame.maxY
        let xStart = x1 - armX, yStart = y1 - armY

        p.move(to: CGPoint(x: x1 - outerR, y: y1))
        p.addLine(to: CGPoint(x: xStart + capR, y: y1))
        p.addArc(tangent1End: CGPoint(x: xStart, y: y1), tangent2End: CGPoint(x: xStart, y: y1 - capR), radius: capR)
        p.addLine(to: CGPoint(x: xStart, y: y1 - t + capR))
        p.addArc(tangent1End: CGPoint(x: xStart, y: y1 - t), tangent2End: CGPoint(x: xStart + capR, y: y1 - t), radius: capR)
        p.addLine(to: CGPoint(x: x1 - t - innerR, y: y1 - t))
        p.addArc(tangent1End: CGPoint(x: x1 - t, y: y1 - t), tangent2End: CGPoint(x: x1 - t, y: y1 - t - innerR), radius: innerR)
        p.addLine(to: CGPoint(x: x1 - t, y: yStart + capR))
        p.addArc(tangent1End: CGPoint(x: x1 - t, y: yStart), tangent2End: CGPoint(x: x1 - t + capR, y: yStart), radius: capR)
        p.addLine(to: CGPoint(x: x1 - capR, y: yStart))
        p.addArc(tangent1End: CGPoint(x: x1, y: yStart), tangent2End: CGPoint(x: x1, y: yStart + capR), radius: capR)
        p.addLine(to: CGPoint(x: x1, y: y1 - outerR))
        p.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x1 - outerR, y: y1), radius: outerR)
        p.closeSubpath()
    }
    return p
}

// MARK: - App Icon (S3: Midnight Slate + Frosted Glass Brackets + 68% Satin Porcelain Window)

func drawAppIcon(in ctx: CGContext, size: CGFloat) {
    // Draw in normalized 1024x1024 coordinate space
    let scale = size / 1024.0
    ctx.saveGState()
    ctx.scaleBy(x: scale, y: scale)

    let iconInset: CGFloat = 92
    let iconRect = CGRect(x: iconInset, y: iconInset, width: 1024 - iconInset * 2, height: 1024 - iconInset * 2)
    let mask = squirclePath(in: iconRect)

    // Outer ambient shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -24 * scale), blur: 48 * scale, color: rgba(6, 10, 20, 0.34))
    ctx.addPath(mask)
    ctx.setFillColor(rgba(15, 23, 42, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Base clipped squircle
    ctx.saveGState()
    ctx.addPath(mask)
    ctx.clip()

    drawLinearGradient(
        ctx,
        colors: [rgba(33, 45, 68), rgba(20, 29, 48), rgba(11, 17, 30)],
        locations: [0.0, 0.52, 1.0],
        start: CGPoint(x: iconRect.midX, y: iconRect.minY),
        end: CGPoint(x: iconRect.midX, y: iconRect.maxY)
    )

    drawRadialGradient(
        ctx,
        colors: [rgba(105, 138, 188, 0.20), rgba(56, 82, 125, 0.05), rgba(15, 23, 42, 0.0)],
        locations: [0.0, 0.5, 1.0],
        center: CGPoint(x: iconRect.minX + iconRect.width * 0.38, y: iconRect.minY + iconRect.height * 0.14),
        startR: 0,
        endR: iconRect.width * 0.78
    )

    ctx.addPath(mask)
    ctx.setStrokeColor(rgba(180, 206, 244, 0.16))
    ctx.setLineWidth(4.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Framing brackets geometry
    let frameW: CGFloat = 556
    let frameH: CGFloat = 452
    let frameRect = CGRect(x: iconRect.midX - frameW / 2, y: iconRect.midY - frameH / 2, width: frameW, height: frameH)
    let bThick: CGFloat = 46
    let bArmX: CGFloat = 236
    let bArmY: CGFloat = 196
    let bOuterR: CGFloat = 52
    let bInnerR: CGFloat = 22
    let bCapR: CGFloat = 12

    func drawFrostedBracket(_ path: CGPath, isTopLeft: Bool) {
        let bounds = path.boundingBoxOfPath
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -15 * scale), blur: 30 * scale, color: rgba(3, 7, 18, 0.45))
        ctx.addPath(path)
        ctx.setFillColor(rgba(76, 108, 154, 0.52))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        drawLinearGradient(
            ctx,
            colors: [rgba(134, 170, 220, 0.56), rgba(84, 118, 166, 0.42), rgba(56, 82, 126, 0.50)],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: bounds.minX, y: bounds.minY),
            end: CGPoint(x: bounds.maxX, y: bounds.maxY)
        )

        drawLinearGradient(
            ctx,
            colors: [rgba(210, 236, 255, 0.28), rgba(150, 192, 245, 0.06), rgba(70, 105, 155, 0.0)],
            locations: [0.0, 0.42, 1.0],
            start: CGPoint(x: bounds.minX, y: bounds.minY),
            end: CGPoint(x: bounds.maxX, y: bounds.maxY)
        )

        ctx.addPath(path)
        ctx.setStrokeColor(rgba(186, 218, 255, 0.48))
        ctx.setLineWidth(3.2)
        ctx.strokePath()

        if isTopLeft {
            ctx.saveGState()
            ctx.translateBy(x: bounds.minX + bounds.width * 0.36, y: bounds.minY + 3)
            ctx.scaleBy(x: 1.0, y: 0.24)
            drawRadialGradient(
                ctx,
                colors: [rgba(232, 246, 255, 0.72), rgba(147, 197, 253, 0.20), rgba(147, 197, 253, 0.0)],
                locations: [0.0, 0.42, 1.0],
                center: .zero,
                startR: 0,
                endR: bounds.width * 0.42
            )
            ctx.restoreGState()
        } else {
            ctx.saveGState()
            ctx.translateBy(x: bounds.maxX - bounds.width * 0.28, y: bounds.maxY - 4)
            ctx.scaleBy(x: 1.0, y: 0.26)
            drawRadialGradient(
                ctx,
                colors: [rgba(200, 226, 255, 0.36), rgba(147, 197, 253, 0.08), rgba(147, 197, 253, 0.0)],
                locations: [0.0, 0.45, 1.0],
                center: .zero,
                startR: 0,
                endR: bounds.width * 0.38
            )
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    let tl = makeArchitecturalBracket(corner: .topLeft, frame: frameRect, armX: bArmX, armY: bArmY, thickness: bThick, outerR: bOuterR, innerR: bInnerR, capR: bCapR)
    let br = makeArchitecturalBracket(corner: .bottomRight, frame: frameRect, armX: bArmX, armY: bArmY, thickness: bThick, outerR: bOuterR, innerR: bInnerR, capR: bCapR)
    drawFrostedBracket(tl, isTopLeft: true)
    drawFrostedBracket(br, isTopLeft: false)

    // S3 satin porcelain-white foreground window (68% of inner workspace)
    let innerWorkspace = frameRect.insetBy(dx: bThick + 26, dy: bThick + 26)
    let paneRect = CGRect(
        x: innerWorkspace.minX,
        y: innerWorkspace.minY,
        width: innerWorkspace.width * 0.68,
        height: innerWorkspace.height * 0.68
    )
    let panePath = roundedRectPath(paneRect, radius: 30)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 36 * scale, color: rgba(3, 6, 16, 0.58))
    ctx.addPath(panePath)
    ctx.setFillColor(rgba(255, 255, 255, 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(panePath)
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(255, 255, 255), rgba(246, 248, 252), rgba(226, 232, 242)],
        locations: [0.0, 0.55, 1.0],
        start: CGPoint(x: paneRect.midX, y: paneRect.minY),
        end: CGPoint(x: paneRect.midX, y: paneRect.maxY)
    )
    ctx.addPath(panePath)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.92))
    ctx.setLineWidth(3.0)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
}

// MARK: - Menu Bar Template Icon (S3 Optical Proportion, 20x16pt)

func drawMenuBarIcon(in ctx: CGContext, w: CGFloat, h: CGFloat) {
    // Tight ~4-5% padding so the icon optically fills macOS's 18pt menu bar slot natively
    let padX = w * 0.04
    let padY = h * 0.05
    let fr = CGRect(x: padX, y: padY, width: w - padX * 2, height: h - padY * 2)

    let thick = fr.height * 0.118
    let armX = fr.width * 0.45
    let armY = fr.height * 0.46
    let outerR = thick * 1.18
    let innerR = thick * 0.42
    let capR = thick * 0.34

    ctx.setFillColor(rgba(0, 0, 0, 1))
    let tl = makeArchitecturalBracket(corner: .topLeft, frame: fr, armX: armX, armY: armY, thickness: thick, outerR: outerR, innerR: innerR, capR: capR)
    let br = makeArchitecturalBracket(corner: .bottomRight, frame: fr, armX: armX, armY: armY, thickness: thick, outerR: outerR, innerR: innerR, capR: capR)
    ctx.addPath(tl)
    ctx.addPath(br)
    ctx.fillPath()

    let gap = fr.height * 0.076
    let ws = fr.insetBy(dx: thick + gap, dy: thick + gap)
    let paneRect = CGRect(
        x: ws.minX,
        y: ws.minY,
        width: ws.width * 0.69,
        height: ws.height * 0.69
    )
    ctx.addPath(roundedRectPath(paneRect, radius: thick * 0.72))
    ctx.fillPath()
}

// MARK: - Generate AppIcon.icns via iconutil

let tempIconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("WindowResizer-\(UUID().uuidString).iconset")
try fm.createDirectory(at: tempIconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tempIconset) }

let iconsetEntries: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for entry in iconsetEntries {
    let rep = makeBitmap(pixelsWide: entry.pixels, pixelsHigh: entry.pixels) { ctx, w, _ in
        drawAppIcon(in: ctx, size: w)
    }
    try savePNG(rep, to: tempIconset.appendingPathComponent(entry.name).path)
}

let icnsPath = "\(resourcesDir)/AppIcon.icns"
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", tempIconset.path, "-o", icnsPath]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(iconutil.terminationStatus)")
}

// MARK: - Generate README / Web AppIcon.png (256x256 Retina)

let readmeIcon = makeBitmap(pixelsWide: 256, pixelsHigh: 256) { ctx, w, _ in
    drawAppIcon(in: ctx, size: w)
}
try savePNG(readmeIcon, to: "\(resourcesDir)/AppIcon.png")

// MARK: - Generate Menu Bar Template PNGs (1x and 2x)

let mbPoints = NSSize(width: 20, height: 16)
let mb1x = makeBitmap(pixelsWide: 20, pixelsHigh: 16, pointsSize: mbPoints) { ctx, w, h in
    drawMenuBarIcon(in: ctx, w: w, h: h)
}
try savePNG(mb1x, to: "\(resourcesDir)/MenuBarIcon.png")

let mb2x = makeBitmap(pixelsWide: 40, pixelsHigh: 32, pointsSize: mbPoints) { ctx, w, h in
    drawMenuBarIcon(in: ctx, w: w, h: h)
}
try savePNG(mb2x, to: "\(resourcesDir)/MenuBarIcon@2x.png")

print("Generated \(icnsPath), \(resourcesDir)/MenuBarIcon.png, and \(resourcesDir)/MenuBarIcon@2x.png")
