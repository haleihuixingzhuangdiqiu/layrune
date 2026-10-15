import AppKit
import Foundation

// Deterministic vector artwork. Writes files only; never launches an app or changes the Dock.
guard CommandLine.arguments.count >= 2 else { fatalError("Usage: build-icon.swift <iconset> [brand-preview.png] [icon.png]") }
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
    NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
}
func drawMark(in rect: CGRect) {
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform(); transform.translateX(by: rect.minX, yBy: rect.minY)
    transform.scale(by: rect.width / 1024); transform.concat()
    let tile = NSBezierPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896), xRadius: 208, yRadius: 208)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
    shadow.shadowBlurRadius = 24 * rect.width / 1024
    shadow.shadowOffset = NSSize(width: 0, height: 10 * rect.width / 1024); shadow.set()
    color(66, 99, 217).setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(99, 133, 241), ending: color(53, 79, 193))!.draw(in: tile, angle: 65)
    NSColor.white.withAlphaComponent(0.17).setStroke(); tile.lineWidth = 2; tile.stroke()
    color(175, 196, 255).setFill()
    NSBezierPath(roundedRect: CGRect(x: 254, y: 244, width: 476, height: 132), xRadius: 30, yRadius: 30).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: CGRect(x: 286, y: 282, width: 476, height: 132), xRadius: 30, yRadius: 30).fill()
    let lower = NSBezierPath()
    lower.move(to: CGPoint(x: 316, y: 446)); lower.line(to: CGPoint(x: 620, y: 446))
    lower.curve(to: CGPoint(x: 650, y: 476), controlPoint1: CGPoint(x: 637, y: 446), controlPoint2: CGPoint(x: 650, y: 459))
    lower.line(to: CGPoint(x: 650, y: 544))
    lower.curve(to: CGPoint(x: 620, y: 574), controlPoint1: CGPoint(x: 650, y: 561), controlPoint2: CGPoint(x: 637, y: 574))
    lower.line(to: CGPoint(x: 422, y: 574)); lower.line(to: CGPoint(x: 422, y: 756))
    lower.curve(to: CGPoint(x: 392, y: 786), controlPoint1: CGPoint(x: 422, y: 773), controlPoint2: CGPoint(x: 409, y: 786))
    lower.line(to: CGPoint(x: 316, y: 786))
    lower.curve(to: CGPoint(x: 286, y: 756), controlPoint1: CGPoint(x: 299, y: 786), controlPoint2: CGPoint(x: 286, y: 773))
    lower.line(to: CGPoint(x: 286, y: 476))
    lower.curve(to: CGPoint(x: 316, y: 446), controlPoint1: CGPoint(x: 286, y: 459), controlPoint2: CGPoint(x: 299, y: 446))
    lower.close(); lower.fill()
    NSGraphicsContext.restoreGraphicsState()
}
func png(width: Int, height: Int, draw: () -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let flip = NSAffineTransform(); flip.translateX(by: 0, yBy: CGFloat(height)); flip.scaleX(by: 1, yBy: -1); flip.concat()
    draw(); NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, size) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                     ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
                     ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    let data = png(width: size, height: size) { drawMark(in: CGRect(x: 0, y: 0, width: size, height: size)) }
    try data.write(to: destination.appendingPathComponent(name + ".png"))
    if size == 1024, CommandLine.arguments.count > 3 { try data.write(to: URL(fileURLWithPath: CommandLine.arguments[3])) }
}
if CommandLine.arguments.count > 3 {
    // ICNS accepts PNG payloads for these standard 1x/2x elements. Direct packaging
    // keeps the reproducible vector build independent of iconutil's GUI services.
    func bigEndian(_ integer: Int) -> Data {
        var value = UInt32(integer).bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }
    var elements = Data()
    for (type, name) in [("icp4", "icon_16x16"), ("ic11", "icon_16x16@2x"), ("icp5", "icon_32x32"),
                         ("ic12", "icon_32x32@2x"), ("ic07", "icon_128x128"), ("ic13", "icon_128x128@2x"),
                         ("ic08", "icon_256x256"), ("ic14", "icon_256x256@2x"), ("ic09", "icon_512x512"), ("ic10", "icon_512x512@2x")] {
        let payload = try Data(contentsOf: destination.appendingPathComponent(name + ".png"))
        elements.append(Data(type.utf8)); elements.append(bigEndian(payload.count + 8)); elements.append(payload)
    }
    var container = Data("icns".utf8); container.append(bigEndian(elements.count + 8)); container.append(elements)
    try container.write(to: URL(fileURLWithPath: CommandLine.arguments[3]).deletingPathExtension().appendingPathExtension("icns"))
}
if CommandLine.arguments.count > 2 {
    func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, color textColor: NSColor = color(34, 41, 60)) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: textColor]
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform(); transform.translateX(by: x, yBy: y + size * 1.25); transform.scaleX(by: 1, yBy: -1); transform.concat()
        (text as NSString).draw(at: .zero, withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }
    let data = png(width: 1800, height: 1120) {
        color(248, 249, 252).setFill(); CGRect(x: 0, y: 0, width: 1800, height: 1120).fill()
        label("FIGMAN / BRAND IDENTITY", x: 110, y: 84, size: 19, weight: .medium, color: color(92, 103, 127))
        drawMark(in: CGRect(x: 100, y: 244, width: 480, height: 480))
        label("Figman", x: 636, y: 318, size: 136, weight: .semibold)
        label("Designs, ready to build.", x: 642, y: 503, size: 40, color: color(91, 103, 126))
        label("设计归位，开发就绪。", x: 645, y: 576, size: 27, color: color(91, 103, 126))
        color(220, 225, 237).setFill(); CGRect(x: 110, y: 806, width: 1580, height: 1).fill()
        label("macOS", x: 115, y: 878, size: 21, weight: .medium, color: color(91, 103, 126))
        for (index, size) in [CGFloat(96), CGFloat(64), CGFloat(40), CGFloat(24)].enumerated() {
            drawMark(in: CGRect(x: 298 + CGFloat(index) * 160, y: 858 + (96 - size) / 2, width: size, height: size))
        }
        for (index, entry) in [("4263D9", color(66, 99, 217)), ("AFC4FF", color(175, 196, 255)), ("22293C", color(34, 41, 60))].enumerated() {
            entry.1.setFill(); NSBezierPath(roundedRect: CGRect(x: 1102 + CGFloat(index) * 178, y: 864, width: 138, height: 56), xRadius: 12, yRadius: 12).fill()
            label("#" + entry.0, x: 1104 + CGFloat(index) * 178, y: 938, size: 17, color: color(91, 103, 126))
        }
    }
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
