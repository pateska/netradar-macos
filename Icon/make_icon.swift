// NetRadar ikon: sötét, neonos hálózati térkép – router középen, körülötte eszközök.
// Futtatás: swift Icon/make_icon.swift Icon/icon_1024.png
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
let green = 0x3BE38A as UInt32, orange = 0xFFA43A as UInt32, blue = 0x4C8DFF as UInt32, cyan = 0x37D6F0 as UInt32

// macOS ikonrács: 824×824 lekerekített négyzet, 100 px margóval
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let radius: CGFloat = 185
let tilePath = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

// árnyék a csempe alatt
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.45))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x0B1220)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()

// háttér: mély éjkék átmenet
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x15233D), rgb(0x0A1120), rgb(0x060A14)] as CFArray,
                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: S / 2, y: tile.maxY), end: CGPoint(x: S / 2, y: tile.minY), options: [])

let c = CGPoint(x: S / 2, y: S / 2 + 6)

// halvány radarkörök
for (i, r) in [150.0, 250.0, 350.0].enumerated() {
    ctx.setStrokeColor(rgb(cyan, 0.10 - CGFloat(i) * 0.02))
    ctx.setLineWidth(3)
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    ctx.strokePath()
}
// középső fénykör
let glow = CGGradient(colorsSpace: cs, colors: [rgb(green, 0.35), rgb(green, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: 260, options: [])

// eszközök: (szög fokban, távolság, szín)
let nodes: [(CGFloat, CGFloat, UInt32)] = [
    (150, 300, orange), (195, 310, orange), (235, 290, green),
    (30, 300, orange), (-15, 310, green), (-55, 290, orange),
    (95, 330, cyan), (270, 330, blue),
]
func point(_ deg: CGFloat, _ d: CGFloat) -> CGPoint {
    let a = deg * .pi / 180
    return CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
}

// ívelt kapcsolatok fénnyel
for (deg, d, col) in nodes {
    let p = point(deg, d)
    let mid = CGPoint(x: (c.x + p.x) / 2, y: (c.y + p.y) / 2)
    let bend: CGFloat = 0.18
    let ctrl = CGPoint(x: mid.x - (p.y - c.y) * bend, y: mid.y + (p.x - c.x) * bend)
    let path = CGMutablePath(); path.move(to: c); path.addQuadCurve(to: p, control: ctrl)
    for (w, a) in [(22.0, 0.10), (11.0, 0.22), (5.0, 0.95)] {
        ctx.addPath(path); ctx.setStrokeColor(rgb(col, a)); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.strokePath()
    }
    // „adatcsomag” pötty az íven
    let t: CGFloat = 0.62
    let q = CGPoint(x: (1 - t) * (1 - t) * c.x + 2 * (1 - t) * t * ctrl.x + t * t * p.x,
                    y: (1 - t) * (1 - t) * c.y + 2 * (1 - t) * t * ctrl.y + t * t * p.y)
    ctx.setFillColor(rgb(0xFFFFFF, 0.9)); ctx.fillEllipse(in: CGRect(x: q.x - 7, y: q.y - 7, width: 14, height: 14))
}

// eszköz-csomópontok
for (deg, d, col) in nodes {
    let p = point(deg, d)
    let r: CGFloat = 34
    let halo = CGGradient(colorsSpace: cs, colors: [rgb(col, 0.45), rgb(col, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(halo, startCenter: p, startRadius: 0, endCenter: p, endRadius: r * 2.1, options: [])
    ctx.setFillColor(rgb(0x0D1526)); ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    ctx.setStrokeColor(rgb(col)); ctx.setLineWidth(7)
    ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    ctx.setFillColor(rgb(col)); ctx.fillEllipse(in: CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
}

// router a közepén
let R: CGFloat = 112
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 50, color: rgb(green, 0.9))
ctx.setFillColor(rgb(0x0C1A1A)); ctx.fillEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
ctx.restoreGState()
let inner = CGGradient(colorsSpace: cs, colors: [rgb(0x123A2C), rgb(0x0B1A1A)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R)); ctx.clip()
ctx.drawRadialGradient(inner, startCenter: CGPoint(x: c.x, y: c.y + 40), startRadius: 0, endCenter: c, endRadius: R, options: [])
ctx.restoreGState()
ctx.setStrokeColor(rgb(green)); ctx.setLineWidth(12)
ctx.strokeEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))

// WiFi jel
let base = CGPoint(x: c.x, y: c.y - 46)
ctx.setStrokeColor(rgb(0xEFFFF6)); ctx.setLineCap(.round); ctx.setLineWidth(17)
for r in [44.0, 82.0, 120.0] as [CGFloat] {
    ctx.addArc(center: base, radius: r, startAngle: .pi * 0.25, endAngle: .pi * 0.75, clockwise: false)
    ctx.strokePath()
}
ctx.setFillColor(rgb(0xEFFFF6)); ctx.fillEllipse(in: CGRect(x: base.x - 14, y: base.y - 14, width: 28, height: 28))

// felső fényes perem
let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: S / 2, y: tile.maxY), end: CGPoint(x: S / 2, y: tile.maxY - 260), options: [])
ctx.restoreGState()

// vékony perem a csempén
ctx.addPath(tilePath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(3); ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("ok: \(out)")
