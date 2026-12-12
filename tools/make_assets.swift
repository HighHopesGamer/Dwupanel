// Rysuje ikonę i zapisuje pastelową paletę do App/Assets.xcassets.
import AppKit
let assets = URL(fileURLWithPath: "App/Assets.xcassets")
func json(_ object: Any, _ path: String) throws {
    let url = assets.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
let info: [String: Any] = ["author": "xcode", "version": 1]
try json(["info": info], "Contents.json")
func rgb(_ hex: Int) -> [String: String] {
    ["red": String(format: "0x%02X", hex >> 16 & 255), "green": String(format: "0x%02X", hex >> 8 & 255), "blue": String(format: "0x%02X", hex & 255), "alpha": "1.000"]
}
for (name, light, dark) in [("AccentColor", 0x6B86C4, 0xA9BDEB), ("Selection", 0xDCE5F8, 0x3A4561), ("SelectionInactive", 0xECEDF2, 0x34363E),
                            ("Backdrop", 0xF3F2F7, 0x1E1F25), ("Panel", 0xFFFFFF, 0x282A32)] {
    func color(_ hex: Int) -> [String: Any] { ["color-space": "srgb", "components": rgb(hex)] }
    try json(["info": info, "colors": [["idiom": "universal", "color": color(light)],
        ["idiom": "universal", "color": color(dark), "appearances": [["appearance": "luminosity", "value": "dark"]]]]], "\(name).colorset/Contents.json")
}
func c(_ hex: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16 & 255)/255, green: CGFloat(hex >> 8 & 255)/255, blue: CGFloat(hex & 255)/255, alpha: a) }
func draw() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: c(0xC9D8F7), ending: c(0xE3D3F2))!.draw(in: tile, angle: 60)
    func panel(_ x: CGFloat, _ fill: Int, _ line: Int) {
        let shadow = NSShadow(); shadow.shadowColor = c(0x5A6490, 0.22); shadow.shadowBlurRadius = 26; shadow.shadowOffset = NSSize(width: 0, height: -10)
        NSGraphicsContext.saveGraphicsState(); shadow.set(); c(fill).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: 262, width: 282, height: 500), xRadius: 46, yRadius: 46).fill()
        NSGraphicsContext.restoreGraphicsState()
        c(line).setFill()
        for (i, w) in [170.0, 130, 186, 112].enumerated() {
            NSBezierPath(roundedRect: NSRect(x: x + 46, y: 662 - CGFloat(i) * 100, width: w, height: 34), xRadius: 17, yRadius: 17).fill()
        }
    }
    panel(212, 0xFFFFFF, 0xC3D0EE); panel(530, 0xFFFFFF, 0xDCCBEC)
    c(0x7F97D6).setFill(); NSBezierPath(ovalIn: NSRect(x: 422, y: 422, width: 180, height: 180)).fill()
    let arrow = NSBezierPath(); arrow.lineWidth = 26; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 466, y: 512)); arrow.line(to: NSPoint(x: 556, y: 512))
    arrow.move(to: NSPoint(x: 522, y: 550)); arrow.line(to: NSPoint(x: 560, y: 512)); arrow.line(to: NSPoint(x: 522, y: 474))
    NSColor.white.setStroke(); arrow.stroke()
}
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let px = size * scale, file = "icon_\(size)@\(scale)x.png"
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(px)/1024, y: CGFloat(px)/1024); draw(); NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("AppIcon.appiconset/\(file)"))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": file])
} }
try json(["info": info, "images": images], "AppIcon.appiconset/Contents.json")
