// Builds App Store slides 1 (styles), 3 (catch up) and 5 (watch) from the raw simulator shots.
// Run from the AppStore folder: swift tools/slides.swift raw new
import AppKit
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
let raw = a[1], out = a[2]
let W: CGFloat = 1206, H: CGFloat = 2622

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ al: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: al)
}

// Draws one slide with the top-left corner as (0, 0) and saves a PNG with no see-through layer.
func slide(_ name: String, _ draw: () -> Void) {
    let cg = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    cg.translateBy(x: 0, y: H); cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    let url = URL(fileURLWithPath: "\(out)/\(name)") as CFURL
    let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError(name) }
}

func background(_ colors: [NSColor]) {
    NSGradient(colors: colors)!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 90)
}

func text(_ s: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor, line: CGFloat, kern: CGFloat = 0) {
    let p = NSMutableParagraphStyle(); p.alignment = .center; p.minimumLineHeight = line; p.maximumLineHeight = line
    let str = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                         .foregroundColor: color, .paragraphStyle: p, .kern: kern])
    str.draw(with: NSRect(x: 70, y: top, width: W - 140, height: 1200), options: [.usesLineFragmentOrigin])
}

func picture(_ path: String) -> NSImage {
    guard let img = NSImage(contentsOfFile: "\(raw)/\(path)") else { fatalError(path) }
    return img
}

// A phone screen with round corners and a soft shadow.
func phone(_ path: String, x: CGFloat, top: CGFloat, w: CGFloat) {
    let img = picture(path)
    let h = w * 2622 / 1206, r = NSRect(x: x, y: top, width: w, height: h), rad = w * 0.135
    let shape = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.22); sh.shadowBlurRadius = 60
    sh.shadowOffset = NSSize(width: 0, height: -24); sh.set()
    NSColor.white.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
}

// A watch screen in a gray case with a colored glow.
func watch(_ path: String, x: CGFloat, top: CGFloat, w: CGFloat, glow: NSColor) {
    let img = picture(path)
    let h = w * 514 / 422, r = NSRect(x: x, y: top, width: w, height: h), rad = w * 0.2
    let outer = NSBezierPath(roundedRect: r.insetBy(dx: -14, dy: -14), xRadius: rad + 14, yRadius: rad + 14)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = glow.withAlphaComponent(0.55); sh.shadowBlurRadius = 70; sh.set()
    rgb(140, 134, 128).setFill(); outer.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad).addClip()
    NSColor.black.setFill(); r.fill()
    img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
}

let ink = rgb(42, 38, 48), gray = rgb(120, 116, 128)

slide("1-styles.png") {
    background([rgb(244, 236, 255), rgb(252, 230, 232)])
    text("Your step counter,\nyour style", top: 160, size: 104, weight: .heavy, color: ink, line: 118, kern: -0.5)
    text("3 styles, 8 color sets, and a mini-me that looks like you.", top: 440, size: 50, weight: .medium, color: gray, line: 60)
    phone("phone/minimal_6400_light.png", x: -20, top: 860, w: 560)
    phone("phone/retro16_6400_light.png", x: W - 540, top: 860, w: 560)
    phone("phone/cozy-lilac_6400_light.png", x: (W - 620) / 2, top: 680, w: 620)
}

slide("3-catch-up.png") {
    background([.white, rgb(240, 242, 246)])
    text("Minutes to catch up", top: 170, size: 104, weight: .heavy, color: ink, line: 118, kern: -0.5)
    text("“763 behind · walk 9 min”, plus the time you’ll reach your goal.", top: 340, size: 50, weight: .medium, color: gray, line: 60)
    phone("phone/minimal_1100_light.png", x: (W - 900) / 2, top: 580, w: 900)
}

slide("5-watch.png") {
    background([rgb(28, 27, 54), rgb(10, 10, 22)])
    text("On your wrist", top: 170, size: 104, weight: .heavy, color: .white, line: 118, kern: -0.5)
    text("Your ring, pace and mini-me on Apple Watch, plus watch face complications.", top: 340, size: 50, weight: .medium,
         color: rgb(200, 198, 215), line: 60)
    watch("watch/cozy-lilac_6400_off.png", x: (W - 584) / 2, top: 622, w: 584, glow: rgb(160, 120, 255))
    watch("watch/minimal_6400_off.png", x: 76, top: 1426, w: 500, glow: rgb(52, 199, 89))
    watch("watch/retro16_6400_off.png", x: W - 76 - 500, top: 1426, w: 500, glow: rgb(240, 190, 80))
}
