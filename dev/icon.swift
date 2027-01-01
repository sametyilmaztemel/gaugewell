// Draws the icons: swift dev/icon.swift app/icons
import AppKit
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
/// A dot in the corner for news, with a clear ring around it so that it stands apart.
func news(_ s: CGFloat, _ color: NSColor) {
    let side = s * 0.32, box = NSRect(x: s - side, y: s - side, width: side, height: side), ring = s * 0.07
    NSGraphicsContext.current!.compositingOperation = .clear
    NSBezierPath(ovalIn: box.insetBy(dx: -ring, dy: -ring)).fill()
    NSGraphicsContext.current!.compositingOperation = .sourceOver
    color.setFill()
    NSBezierPath(ovalIn: box).fill()
}
func draw(_ size: Int, tray: Bool, hasNews: Bool = false) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let s = CGFloat(size), inset = tray ? 0 : s * 0.08
    let box = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    NSColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1).setFill()
    NSBezierPath(roundedRect: box, xRadius: box.width * 0.23, yRadius: box.width * 0.23).fill()
    let center = NSPoint(x: s / 2, y: box.minY + box.height * 0.40), radius = box.width * 0.31
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true)
        path.lineWidth = box.width * 0.115
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }
    arc(200, -20, NSColor(white: 1, alpha: 0.22))
    arc(200, 62, NSColor(red: 0.20, green: 0.83, blue: 0.67, alpha: 1))
    let angle = CGFloat(62) * .pi / 180, needle = NSBezierPath()
    needle.move(to: center)
    needle.line(to: NSPoint(x: center.x + cos(angle) * radius * 0.72, y: center.y + sin(angle) * radius * 0.72))
    needle.lineWidth = box.width * 0.07
    needle.lineCapStyle = .round
    NSColor.white.setStroke()
    needle.stroke()
    let dot = box.width * 0.075
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - dot, y: center.y - dot, width: 2 * dot, height: 2 * dot)).fill()
    if hasNews { news(s, NSColor(red: 1, green: 0.58, blue: 0.10, alpha: 1)) }
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}
try draw(64, tray: true).write(to: folder.appendingPathComponent("tray.png"))
try draw(512, tray: false).write(to: folder.appendingPathComponent("icon.png"))
// The menu bar colours this one itself, so only its shape counts.
func shape(_ size: Int, hasNews: Bool = false) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let s = CGFloat(size), center = NSPoint(x: s / 2, y: s * 0.34), radius = s * 0.40
    func stroke(_ path: NSBezierPath, _ width: CGFloat, _ alpha: CGFloat) { path.lineWidth = s * width; path.lineCapStyle = .round; NSColor(white: 0, alpha: alpha).setStroke(); path.stroke() }
    func arc(_ from: CGFloat, _ to: CGFloat) -> NSBezierPath { let path = NSBezierPath(); path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true); return path }
    stroke(arc(44, -20), 0.13, 0.4)
    stroke(arc(200, 66), 0.13, 1)
    let needle = NSBezierPath(), angle = CGFloat(55) * .pi / 180
    needle.move(to: center)
    needle.line(to: NSPoint(x: center.x + cos(angle) * radius * 0.62, y: center.y + sin(angle) * radius * 0.62))
    stroke(needle, 0.10, 1)
    NSBezierPath(ovalIn: NSRect(x: center.x - s * 0.09, y: center.y - s * 0.09, width: s * 0.18, height: s * 0.18)).fill()
    if hasNews { news(s, .black) }
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}
try shape(44).write(to: folder.appendingPathComponent("menu-bar.png"))
try shape(44, hasNews: true).write(to: folder.appendingPathComponent("menu-bar-news.png"))
try draw(64, tray: true, hasNews: true).write(to: folder.appendingPathComponent("tray-news.png"))
// An .ico file is a list of pictures, which may be PNG.
let sizes = [16, 24, 32, 48, 64, 256], pictures = sizes.map { draw($0, tray: true) }
func number(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8((value >> (8 * $0)) & 255) }) }
var ico = number(0, 2) + number(1, 2) + number(sizes.count, 2), offset = 6 + 16 * sizes.count
for (size, picture) in zip(sizes, pictures) {
    ico += number(size % 256, 1) + number(size % 256, 1) + number(0, 2) + number(1, 2) + number(32, 2) + number(picture.count, 4) + number(offset, 4)
    offset += picture.count
}
try pictures.reduce(ico, +).write(to: folder.appendingPathComponent("icon.ico"))
let set = folder.appendingPathComponent("icon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size, tray: false).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2, tray: false).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
