import AppKit

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "icon_1024.png"
let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let rect = NSRect(x: 64, y: 64, width: size - 128, height: size - 128)
let bgPath = NSBezierPath(roundedRect: rect, xRadius: 210, yRadius: 210)
let grad = NSGradient(starting: NSColor(red: 0.12, green: 0.14, blue: 0.20, alpha: 1),
                      ending: NSColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1))!
grad.draw(in: bgPath, angle: -90)
NSColor(red: 0.22, green: 0.26, blue: 0.35, alpha: 1).setStroke()
bgPath.lineWidth = 10
bgPath.stroke()

let cx = CGFloat(size) / 2
let cy = CGFloat(size) / 2 - 10
let r: CGFloat = 270

let track = NSBezierPath()
track.appendArc(withCenter: NSPoint(x: cx, y: cy), radius: r, startAngle: 225, endAngle: -45, clockwise: true)
track.lineWidth = 46
track.lineCapStyle = .round
NSColor(red: 0.15, green: 0.18, blue: 0.25, alpha: 1).setStroke()
track.stroke()

let arc = NSBezierPath()
arc.appendArc(withCenter: NSPoint(x: cx, y: cy), radius: r, startAngle: 225, endAngle: 15, clockwise: true)
arc.lineWidth = 46
arc.lineCapStyle = .round
NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1).setStroke()
arc.stroke()

// Thermometer
NSColor(red: 0.97, green: 0.44, blue: 0.44, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: cx - 56, y: cy - 120, width: 112, height: 112)).fill()
NSBezierPath(roundedRect: NSRect(x: cx - 24, y: cy - 50, width: 48, height: 225), xRadius: 24, yRadius: 24).fill()
NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: cx - 28, y: cy - 92, width: 56, height: 56)).fill()

// Label
let str = NSAttributedString(string: "°C", attributes: [
    .font: NSFont.systemFont(ofSize: 88, weight: .bold),
    .foregroundColor: NSColor(red: 0.89, green: 0.91, blue: 0.94, alpha: 1)
])
let sz = str.size()
str.draw(at: NSPoint(x: cx - sz.width / 2, y: cy - 290))

NSGraphicsContext.restoreGraphicsState()
let png = rep.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: outPath))
