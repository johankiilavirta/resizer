import AppKit

let size = NSSize(width: 660, height: 400)
let scale: CGFloat = 2
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size.width * scale),
    pixelsHigh: Int(size.height * scale),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = size

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSGradient(
    starting: NSColor(calibratedWhite: 0.97, alpha: 1),
    ending: NSColor(calibratedWhite: 0.88, alpha: 1)
)!.draw(in: NSRect(origin: .zero, size: size), angle: -90)

let title = NSAttributedString(string: "Drag WindowResizer to Applications", attributes: [
    .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
    .foregroundColor: NSColor(calibratedWhite: 0.2, alpha: 1),
])
let titleSize = title.size()
title.draw(at: NSPoint(x: (size.width - titleSize.width) / 2, y: size.height - 70))

let arrow = NSBezierPath()
arrow.lineWidth = 6
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
let y: CGFloat = 175
arrow.move(to: NSPoint(x: 270, y: y))
arrow.line(to: NSPoint(x: 390, y: y))
arrow.move(to: NSPoint(x: 366, y: y + 22))
arrow.line(to: NSPoint(x: 392, y: y))
arrow.line(to: NSPoint(x: 366, y: y - 22))
NSColor(calibratedWhite: 0.45, alpha: 1).setStroke()
arrow.stroke()

NSGraphicsContext.restoreGraphicsState()

let data = rep.representation(using: .png, properties: [:])!
try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
