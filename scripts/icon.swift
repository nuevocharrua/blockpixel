// Dibuja el icono de BlockPixel y el de los documentos. Uso: swiftc -O scripts/icon.swift -o icon && ./icon <carpeta>
import AppKit

func hex(_ v: Int, _ a: CGFloat = 1) -> CGColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a).cgColor }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func iso(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ u: CGFloat, _ c: CGPoint) -> CGPoint { CGPoint(x: c.x + (x - z) * u * 0.866, y: c.y + y * u - (x + z) * u * 0.5) }
/// Polígono con esquinas redondeadas y un margen hacia adentro.
func rounded(_ p: [CGPoint], inset: CGFloat, radius: CGFloat) -> CGPath {
    let c = CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
    var q: [CGPoint] = []
    for i in p.indices { // Intersección de los lados corridos hacia adentro
        let a = p[(i + p.count - 1) % p.count], b = p[i], d = p[(i + 1) % p.count]
        func shift(_ s: CGPoint, _ e: CGPoint) -> (CGPoint, CGPoint) { var n = CGPoint(x: -(e.y - s.y), y: e.x - s.x); let l = hypot(n.x, n.y); n = CGPoint(x: n.x / l, y: n.y / l); if (c.x - s.x) * n.x + (c.y - s.y) * n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }; return (CGPoint(x: s.x + n.x * inset, y: s.y + n.y * inset), CGPoint(x: e.x - s.x, y: e.y - s.y)) }
        let (s1, d1) = shift(a, b), (s2, d2) = shift(b, d), det = d1.x * d2.y - d1.y * d2.x, t = ((s2.x - s1.x) * d2.y - (s2.y - s1.y) * d2.x) / det
        q.append(CGPoint(x: s1.x + d1.x * t, y: s1.y + d1.y * t))
    }
    let path = CGMutablePath(); let m = CGPoint(x: (q[0].x + q[q.count - 1].x) / 2, y: (q[0].y + q[q.count - 1].y) / 2); path.move(to: m)
    for i in q.indices { path.addArc(tangent1End: q[i], tangent2End: q[(i + 1) % q.count], radius: radius) }
    path.closeSubpath(); return path
}
func fill(_ g: CGContext, _ path: CGPath, _ a: CGColor, _ b: CGColor) {
    g.saveGState(); g.addPath(path); g.clip(); let r = path.boundingBox
    g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: nil)!, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]); g.restoreGState()
}
func cube(_ g: CGContext, _ o: (CGFloat, CGFloat, CGFloat), _ s: CGFloat, _ u: CGFloat, _ c: CGPoint, _ gap: CGFloat, _ r: CGFloat, _ colors: [(CGColor, CGColor)]) {
    func p(_ a: CGFloat, _ b: CGFloat, _ d: CGFloat) -> CGPoint { iso(o.0 + a * s, o.1 + b * s, o.2 + d * s, u, c) }
    for (face, color) in zip([[p(0, 1, 0), p(1, 1, 0), p(1, 1, 1), p(0, 1, 1)], [p(0, 1, 1), p(1, 1, 1), p(1, 0, 1), p(0, 0, 1)], [p(1, 1, 1), p(1, 1, 0), p(1, 0, 0), p(1, 0, 1)]], colors) { fill(g, rounded(face, inset: gap, radius: r), color.0, color.1) }
}
/// La marca: un cubo de tres caras planas, con los colores de la aplicación.
func mark(_ g: CGContext, unit: CGFloat, center: CGPoint) {
    let k = unit / 306
    cube(g, (-0.5, -0.5, -0.5), 1, unit, center, 9 * k, 26 * k, [(hex(0xFFC48A), hex(0xFF9A6B)), (hex(0xFF7A59), hex(0xF0528A)), (hex(0x9A7BFF), hex(0x5F3DF0))])
}

func image(_ pixels: Int, _ body: (CGContext, CGFloat) -> Void) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    body(context, scale)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

func appIcon(_ context: CGContext, _ scale: CGFloat) {
    let frame = CGRect(x: 100, y: 100, width: 824, height: 824), shape = CGPath(roundedRect: frame, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: hex(0, 0.3))
    context.addPath(shape); context.setFillColor(hex(0x15121F)); context.fillPath()
    context.restoreGState()
    fill(context, shape, hex(0x322C54), hex(0x17131F))
    mark(context, unit: 306, center: CGPoint(x: 512, y: 512))
    // Filo claro: separa el icono de un Dock oscuro.
    context.addPath(CGPath(roundedRect: frame.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 183.5, cornerHeight: 183.5, transform: nil))
    context.setStrokeColor(hex(0xFFFFFF, 0.13)); context.setLineWidth(5); context.strokePath()
}

func documentIcon(_ context: CGContext, _ scale: CGFloat) {
    let page = CGMutablePath(), left: CGFloat = 200, right: CGFloat = 824, bottom: CGFloat = 80, top: CGFloat = 944, fold: CGFloat = 190
    page.move(to: CGPoint(x: left + 40, y: bottom)); page.addLine(to: CGPoint(x: right - 40, y: bottom)); page.addQuadCurve(to: CGPoint(x: right, y: bottom + 40), control: CGPoint(x: right, y: bottom))
    page.addLine(to: CGPoint(x: right, y: top - fold)); page.addLine(to: CGPoint(x: right - fold, y: top)); page.addLine(to: CGPoint(x: left + 40, y: top))
    page.addQuadCurve(to: CGPoint(x: left, y: top - 40), control: CGPoint(x: left, y: top)); page.addLine(to: CGPoint(x: left, y: bottom + 40)); page.addQuadCurve(to: CGPoint(x: left + 40, y: bottom), control: CGPoint(x: left, y: bottom))
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 22 * scale, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    context.addPath(page); context.setFillColor(NSColor.white.cgColor); context.fillPath()
    context.restoreGState()
    context.beginPath(); context.addLines(between: [CGPoint(x: right, y: top - fold), CGPoint(x: right - fold, y: top - fold), CGPoint(x: right - fold, y: top)]); context.closePath()
    context.setFillColor(hex(0xD5D8E4)); context.fillPath()
    mark(context, unit: 236, center: CGPoint(x: 512, y: 428))
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for (name, body) in [("BlockPixel", appIcon), ("bbmodel", documentIcon)] as [(String, (CGContext, CGFloat) -> Void)] {
    let set = output.appendingPathComponent("\(name).iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        try image(size, body).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
        try image(size * 2, body).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
    }
}
