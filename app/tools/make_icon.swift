// Draws the app icon (two chat bubbles, Bubbles palette) at one size and writes a PNG.
//   swift app/tools/make_icon.swift <size> <out.png>
// app/tools/make_icon.sh turns those PNGs into Resources/AppIcon.icns.
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let px = Int(args[1]) else { fatalError("usage: make_icon.swift <size> <out.png>") }
let s = CGFloat(px) / 1024   // everything below is drawn on a 1024 grid

func hex(_ v: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
}

/// A message bubble: rounded rect plus a small tail at the bottom left or right.
func bubble(_ r: NSRect, tailRight: Bool) {
    let p = NSBezierPath(roundedRect: r, xRadius: r.height * 0.42, yRadius: r.height * 0.42)
    // Tail: from the bottom corner, a short hook out and back under the bubble.
    let t = NSBezierPath()
    let e = tailRight ? r.maxX : r.minX, d: CGFloat = tailRight ? 1 : -1
    t.move(to: NSPoint(x: e - 4 * d, y: r.minY + 80))
    t.curve(to: NSPoint(x: e + 26 * d, y: r.minY - 4),
            controlPoint1: NSPoint(x: e - 2 * d, y: r.minY + 30), controlPoint2: NSPoint(x: e + 8 * d, y: r.minY + 4))
    t.curve(to: NSPoint(x: e - 80 * d, y: r.minY + 2),
            controlPoint1: NSPoint(x: e - 14 * d, y: r.minY - 8), controlPoint2: NSPoint(x: e - 50 * d, y: r.minY - 4))
    t.line(to: NSPoint(x: e - 80 * d, y: r.minY + 80))
    t.close()
    p.fill(); t.fill()   // filled separately so the overlap can't cancel out
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.scaleBy(x: s, y: s)

// macOS icon body: 824 square, centred, continuous-ish corners, faint top light.
let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: hex(0x1C1C1E), ending: hex(0x000000))!.draw(in: body, angle: -90)

// Grey bubble (them), top left.
hex(0x3A3A3C).setFill()
bubble(NSRect(x: 196, y: 560, width: 430, height: 200), tailRight: false)

// Blue bubble (you), bottom right, with "26".
hex(0x0A84FF).setFill()
let blue = NSRect(x: 330, y: 262, width: 498, height: 236)
bubble(blue, tailRight: true)
let font = NSFont.systemFont(ofSize: 172, weight: .heavy)
let label = NSAttributedString(string: "26", attributes: [.font: font, .foregroundColor: NSColor.white])
let size = label.size()
label.draw(at: NSPoint(x: blue.midX - size.width / 2, y: blue.midY - size.height / 2 + 4))

// Three dots in the grey bubble, like someone typing.
NSColor(white: 1, alpha: 0.85).setFill()
for i in 0..<3 {
    NSBezierPath(ovalIn: NSRect(x: 318 + CGFloat(i) * 70, y: 634, width: 52, height: 52)).fill()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
