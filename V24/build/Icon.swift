// SPDX-License-Identifier: GPL-3.0-or-later
// Original vector badge for V24 Metal. AppKit coordinates start at bottom left.
import AppKit

func ink(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
func gradient(_ path: NSBezierPath, _ top: Int, _ bottom: Int, _ angle: CGFloat = -90) {
    NSGradient(starting: ink(top), ending: ink(bottom))!.draw(in: path, angle: angle)
}
func ribbon(_ coords: [(Int, Int)], _ start: Int, _ end: Int, _ angle: CGFloat) {
    let shape = NSBezierPath()
    for (i, pos) in coords.enumerated() {
        let point = NSPoint(x: pos.0, y: pos.1)
        if i == 0 { shape.move(to: point) } else { shape.line(to: point) }
    }
    shape.close()
    gradient(shape, start, end, angle)
}
func draw(_ size: Int, _ to: URL) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let unit = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: unit, y: unit)
    let rect = NSRect(x: 98, y: 98, width: 828, height: 828)
    let tile = NSBezierPath(roundedRect: rect, xRadius: 190, yRadius: 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.33)
    shadow.shadowBlurRadius = 22 * unit
    shadow.shadowOffset = NSSize(width: 0, height: -15 * unit)
    shadow.set()
    ink(0x0b1120).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(tile, 0x202d48, 0x070c18, -60)
    tile.lineWidth = 5
    NSColor.white.withAlphaComponent(0.15).setStroke()
    tile.stroke()
    ribbon([(197, 737), (366, 737), (594, 279), (426, 279)], 0xb7fcff, 0x2484ff, -67)
    ribbon([(337, 462), (512, 447), (594, 279), (426, 279)], 0x1889fa, 0x1636a1, -20)
    ribbon([(426, 279), (594, 279), (827, 737), (657, 737)], 0xff5946, 0xffd582, 66)
    ribbon([(594, 279), (827, 737), (777, 737)], 0xff986b, 0xffebac, 90)
    if size >= 64 {
        let font = NSFont.systemFont(ofSize: 112, weight: .black)
        let text = NSAttributedString(string: "24", attributes: [.font:font, .foregroundColor:ink(0xf1f4ff), .kern:-5])
        text.draw(at: NSPoint(x: 510 - text.size().width / 2, y: 614))
    }
    NSGraphicsContext.restoreGraphicsState()
    try image.representation(using: .png, properties: [:])!.write(to: to)
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
for side in [16,32,128,256,512] {
    for scale in [1,2] {
        let suffix = scale == 1 ? "" : "@2x"
        try draw(side * scale, destination.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}
