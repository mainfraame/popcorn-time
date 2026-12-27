// Draws the Apple TV icon and Top Shelf images, and writes them as an asset catalog.
// Run from the project folder: swift Design/render_icon.swift PopcornTime/Assets.xcassets
import AppKit

let catalog = URL(fileURLWithPath: CommandLine.arguments[1])
let root = catalog.appending(path: "AppIcon.brandassets")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let cream = (0.96, 0.88, 0.74)

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}
func gradient(_ stops: [(Double, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) })!
}

/// Fixed numbers, so every run draws the same popcorn.
struct Dice {
    var state: UInt64
    mutating func roll(_ range: ClosedRange<Double>) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return range.lowerBound + Double(state >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
    }
}

/// One popped kernel: a few overlapping puffs with a toasted centre.
func kernel(_ c: CGContext, x: Double, y: Double, r: Double, seed: UInt64) {
    var dice = Dice(state: seed &* 7919 &+ 17)
    let turn = dice.roll(0...6.28)
    let puffs = (0..<5).map { i -> (Double, Double, Double) in
        let angle = turn + Double(i) * 1.257 + dice.roll(-0.2...0.2)
        return (x + cos(angle) * r * 0.52, y + sin(angle) * r * 0.52, r * dice.roll(0.46...0.6))
    } + [(x, y, r * 0.6)]
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -r * 0.12), blur: r * 0.35, color: color(0.25, 0.1, 0.02, 0.55))
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    for (px, py, pr) in puffs {
        c.saveGState()
        c.addEllipse(in: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2))
        c.clip()
        c.drawRadialGradient(gradient([(0, color(1, 0.99, 0.93)), (0.6, color(1, 0.94, 0.76)), (1, color(0.93, 0.76, 0.45))]),
                             startCenter: CGPoint(x: px - pr * 0.3, y: py + pr * 0.4), startRadius: 0,
                             endCenter: CGPoint(x: px, y: py), endRadius: pr * 1.05, options: .drawsAfterEndLocation)
        c.restoreGState()
    }
    c.drawRadialGradient(gradient([(0, color(0.85, 0.55, 0.18, 0.55)), (1, color(0.85, 0.55, 0.18, 0))]),
                         startCenter: CGPoint(x: x, y: y - r * 0.1), startRadius: 0,
                         endCenter: CGPoint(x: x, y: y - r * 0.1), endRadius: r * 0.4, options: [])
    c.endTransparencyLayer()
    c.restoreGState()
}

/// The theatre: dark purple with a warm projector glow behind the bucket.
func backdrop(_ c: CGContext, _ w: Double, _ h: Double, glowX: Double) {
    c.drawLinearGradient(gradient([(0, color(0.05, 0.04, 0.10)), (1, color(0.16, 0.10, 0.27))]),
                         start: .zero, end: CGPoint(x: 0, y: h), options: [])
    c.drawRadialGradient(gradient([(0, color(1, 0.62, 0.25, 0.62)), (0.45, color(0.85, 0.28, 0.25, 0.28)), (1, color(0.4, 0.1, 0.3, 0))]),
                         startCenter: CGPoint(x: glowX, y: h * 0.58), startRadius: 0,
                         endCenter: CGPoint(x: glowX, y: h * 0.58), endRadius: h * 0.85, options: [])
}

/// The bucket, drawn in a space 240 units high and centred on x = 0.
func bucket(_ c: CGContext) {
    // Heap behind the rim, back row first.
    var seed: UInt64 = 1
    for (y, xs) in [(171.0, [-22.0, 4, 27]), (155.0, [-43.0, -16, 13, 41]), (139.0, [-56.0, -30, -3, 25, 53])] {
        for x in xs { kernel(c, x: x, y: y, r: 18, seed: seed); seed += 1 }
    }
    let top = 132.0, bottom = 26.0, wide = 66.0, narrow = 46.0
    let body = CGMutablePath()
    body.move(to: CGPoint(x: -wide, y: top))
    body.addLine(to: CGPoint(x: wide, y: top))
    body.addLine(to: CGPoint(x: narrow, y: bottom))
    body.addQuadCurve(to: CGPoint(x: -narrow, y: bottom), control: CGPoint(x: 0, y: bottom - 9))
    body.closeSubpath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(0, 0, 0, 0.6))
    c.addPath(body); c.setFillColor(color(0.98, 0.94, 0.86)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(body); c.clip()
    c.setFillColor(color(0.84, 0.13, 0.17))
    for i in stride(from: 0, to: 7, by: 2) {
        let a = Double(i) / 7 * 2 - 1, b = Double(i + 1) / 7 * 2 - 1
        c.move(to: CGPoint(x: a * wide, y: top)); c.addLine(to: CGPoint(x: b * wide, y: top))
        c.addLine(to: CGPoint(x: b * narrow, y: bottom - 9)); c.addLine(to: CGPoint(x: a * narrow, y: bottom - 9))
        c.closePath(); c.fillPath()
    }
    // Rounds the bucket off: lit from the left, darker at both edges.
    c.drawLinearGradient(gradient([(0, color(0.1, 0, 0.05, 0.38)), (0.25, color(1, 1, 1, 0.14)), (0.55, color(0, 0, 0, 0)), (1, color(0.1, 0, 0.05, 0.5))]),
                         start: CGPoint(x: -wide, y: 0), end: CGPoint(x: wide, y: 0), options: [])
    c.restoreGState()
    // A play button, since this is where films start.
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -2), blur: 7, color: color(0, 0, 0, 0.45))
    c.setFillColor(color(0.10, 0.07, 0.18))
    c.fillEllipse(in: CGRect(x: -25, y: 53, width: 50, height: 50))
    c.restoreGState()
    c.setFillColor(color(cream.0, cream.1, cream.2))
    c.setStrokeColor(color(cream.0, cream.1, cream.2)); c.setLineWidth(4); c.setLineJoin(.round)
    c.move(to: CGPoint(x: -6, y: 67)); c.addLine(to: CGPoint(x: -6, y: 89)); c.addLine(to: CGPoint(x: 12, y: 78))
    c.closePath(); c.drawPath(using: .fillStroke)
}

/// Kernels that float in front, so they move most when the icon tilts.
func flying(_ c: CGContext) {
    for (i, k) in [(-88.0, 158.0, 13.0), (-66, 196, 11), (2, 204, 12), (70, 193, 13), (94, 150, 11), (-34, 128, 17), (8, 126, 18), (45, 129, 16)].enumerated() {
        kernel(c, x: k.0, y: k.1, r: k.2, seed: UInt64(40 + i))
    }
}

func png(_ w: Int, _ h: Int, opaque: Bool, to url: URL, _ draw: (CGContext) -> Void) throws {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info.rawValue)!
    draw(c)
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
}
func json(_ object: [String: Any], in folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var object = object
    object["info"] = ["author": "xcode", "version": 1]
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appending(path: "Contents.json"))
}
func imageSet(_ folder: URL, _ w: Int, _ h: Int, scales: [Int], opaque: Bool, _ draw: (CGContext, Double, Double) -> Void) throws {
    try json(["images": scales.map { ["idiom": "tv", "scale": "\($0)x", "filename": "\($0)x.png"] }], in: folder)
    for s in scales {
        try png(w * s, h * s, opaque: opaque, to: folder.appending(path: "\(s)x.png")) { draw($0, Double(w * s), Double(h * s)) }
    }
}

func icon(_ name: String, _ w: Int, _ h: Int, scales: [Int]) throws {
    let stack = root.appending(path: "\(name).imagestack")
    // Front first, as the catalog expects.
    let layers: [(String, Bool, (CGContext, Double, Double) -> Void)] = [
        ("Front", false, { c, w, h in c.translateBy(x: w / 2, y: 0); c.scaleBy(x: h / 240, y: h / 240); flying(c) }),
        ("Middle", false, { c, w, h in c.translateBy(x: w / 2, y: 0); c.scaleBy(x: h / 240, y: h / 240); bucket(c) }),
        ("Back", true, { c, w, h in backdrop(c, w, h, glowX: w / 2) }),
    ]
    try json(["layers": layers.map { ["filename": "\($0.0).imagestacklayer"] }], in: stack)
    for (layer, opaque, draw) in layers {
        let folder = stack.appending(path: "\(layer).imagestacklayer")
        try json([:], in: folder)
        try imageSet(folder.appending(path: "Content.imageset"), w, h, scales: scales, opaque: opaque, draw)
    }
}

func shelf(_ c: CGContext, _ w: Double, _ h: Double) {
    backdrop(c, w, h, glowX: w * 0.3)
    c.saveGState()
    c.translateBy(x: w * 0.3, y: h * 0.08); c.scaleBy(x: h * 0.84 / 240, y: h * 0.84 / 240)
    bucket(c); flying(c)
    c.restoreGState()
    let text = NSAttributedString(string: "POPCORN TIME", attributes: [
        .font: NSFont.systemFont(ofSize: h * 0.115, weight: .light), .kern: h * 0.035,
        .foregroundColor: NSColor(srgbRed: cream.0, green: cream.1, blue: cream.2, alpha: 1),
    ])
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    text.draw(at: CGPoint(x: w * 0.46, y: h * 0.5 - text.size().height / 2))
}

try? FileManager.default.removeItem(at: root)
try json(["assets": [
    ["filename": "Large.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "Small.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "Shelf.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
    ["filename": "ShelfWide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
]], in: root)
try icon("Large", 1280, 768, scales: [1])
try icon("Small", 400, 240, scales: [1, 2])
try imageSet(root.appending(path: "Shelf.imageset"), 1920, 720, scales: [1, 2], opaque: true, shelf)
try imageSet(root.appending(path: "ShelfWide.imageset"), 2320, 720, scales: [1, 2], opaque: true, shelf)

// A flat preview, only when a second path is given.
if CommandLine.arguments.count > 2 {
    try png(1280, 768, opaque: true, to: URL(fileURLWithPath: CommandLine.arguments[2])) { c in
        backdrop(c, 1280, 768, glowX: 640)
        c.translateBy(x: 640, y: 0); c.scaleBy(x: 3.2, y: 3.2)
        bucket(c); flying(c)
    }
}
