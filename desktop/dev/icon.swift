// Draws the icons: swift dev/icon.swift app/icons
import AppKit
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func draw(_ size: Int, tray: Bool) -> Data {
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
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}
try draw(64, tray: true).write(to: folder.appendingPathComponent("tray.png"))
try draw(512, tray: false).write(to: folder.appendingPathComponent("icon.png"))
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
