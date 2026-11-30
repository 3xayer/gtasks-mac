// Erzeugt das App-Icon (blauer Verlauf mit Häkchen) in allen macOS-Größen.
import AppKit

let out = CommandLine.arguments[1]
let sizes: [(Int, Int)] = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]
var images: [[String: String]] = []

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(starting: NSColor(srgbRed: 0.36, green: 0.62, blue: 0.98, alpha: 1),
               ending: NSColor(srgbRed: 0.10, green: 0.40, blue: 0.86, alpha: 1))!.draw(in: path, angle: -90)
    // Kreis
    let c = NSRect(x: s * 0.28, y: s * 0.28, width: s * 0.44, height: s * 0.44)
    let circle = NSBezierPath(ovalIn: c)
    circle.lineWidth = s * 0.045
    NSColor.white.setStroke()
    circle.stroke()
    // Häkchen
    let check = NSBezierPath()
    check.move(to: NSPoint(x: s * 0.385, y: s * 0.505))
    check.line(to: NSPoint(x: s * 0.47, y: s * 0.42))
    check.line(to: NSPoint(x: s * 0.625, y: s * 0.59))
    check.lineWidth = s * 0.055
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    check.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (size, scale) in sizes {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! render(size * scale).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: out).appendingPathComponent("Contents.json"))
print("ok")
