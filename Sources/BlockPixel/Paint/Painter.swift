import Foundation

typealias PixelPoint = SIMD2<Int>

/// Selección de píxeles, del tamaño de la textura.
struct PixelMask: Equatable {
    enum Operation: String, CaseIterable { case replace = "create", add, subtract, intersect }

    let width: Int
    let height: Int
    private(set) var bits: [Bool]
    private(set) var count = 0

    init(width: Int, height: Int, filled: Bool = false) {
        (self.width, self.height) = (width, height)
        bits = Array(repeating: filled, count: width * height)
        count = filled ? width * height : 0
    }

    var isEmpty: Bool { count == 0 }

    subscript(x: Int, y: Int) -> Bool {
        get { x >= 0 && y >= 0 && x < width && y < height && bits[y * width + x] }
        set {
            guard x >= 0, y >= 0, x < width, y < height, bits[y * width + x] != newValue else { return }
            bits[y * width + x] = newValue
            count += newValue ? 1 : -1
        }
    }

    var bounds: PixelRect? {
        guard count > 0 else { return nil }
        var x0 = width, x1 = 0, y0 = height, y1 = 0
        for y in 0..<height {
            for x in 0..<width where bits[y * width + x] { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
        }
        return PixelRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    mutating func apply(_ other: PixelMask, _ operation: Operation) {
        for i in bits.indices {
            switch operation {
            case .replace: bits[i] = other.bits[i]
            case .add: bits[i] = bits[i] || other.bits[i]
            case .subtract: bits[i] = bits[i] && !other.bits[i]
            case .intersect: bits[i] = bits[i] && other.bits[i]
            }
        }
        count = bits.lazy.filter { $0 }.count
    }

    mutating func invert() {
        for i in bits.indices { bits[i].toggle() }
        count = bits.count - count
    }

    /// Crece `amount` píxeles, o se achica si es negativo. Al achicar, `edges` cuenta el límite de la textura como afuera.
    mutating func expand(_ amount: Int, edges: Bool = false) {
        for _ in 0..<abs(amount) {
            let old = self
            for y in 0..<height {
                for x in 0..<width {
                    func other(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height ? old[x, y] : amount < 0 && !edges }
                    let near = [other(x - 1, y), other(x + 1, y), other(x, y - 1), other(x, y + 1)]
                    if amount > 0 { if near.contains(true) { self[x, y] = true } } else if near.contains(false) { self[x, y] = false }
                }
            }
        }
    }

    func shifted(dx: Int, dy: Int) -> PixelMask {
        var result = PixelMask(width: width, height: height)
        for y in 0..<height { for x in 0..<width where bits[y * width + x] { result[x + dx, y + dy] = true } }
        return result
    }

    /// Bordes de la selección como segmentos entre píxeles, para las hormigas en marcha.
    var outline: [(PixelPoint, PixelPoint)] {
        var result: [(PixelPoint, PixelPoint)] = []
        guard let area = bounds else { return result }
        for y in area.y...area.maxY {
            var start: Int?
            for x in area.x...area.maxX {
                let edge = x < area.maxX && self[x, y] != self[x, y - 1]
                if edge, start == nil { start = x }
                if !edge, let from = start { result.append((PixelPoint(from, y), PixelPoint(x, y))); start = nil }
            }
        }
        for x in area.x...area.maxX {
            var start: Int?
            for y in area.y...area.maxY {
                let edge = y < area.maxY && self[x, y] != self[x - 1, y]
                if edge, start == nil { start = y }
                if !edge, let from = start { result.append((PixelPoint(x, from), PixelPoint(x, y))); start = nil }
            }
        }
        return result
    }

    static func rectangle(_ rect: PixelRect, width: Int, height: Int) -> PixelMask {
        var mask = PixelMask(width: width, height: height)
        for y in max(0, rect.y)..<max(0, rect.y, min(height, rect.maxY)) { for x in max(0, rect.x)..<max(0, rect.x, min(width, rect.maxX)) { mask[x, y] = true } }
        return mask
    }

    static func ellipse(_ rect: PixelRect, width: Int, height: Int) -> PixelMask {
        var mask = PixelMask(width: width, height: height)
        for point in Raster.ellipse(rect, filled: true) { mask[point.x, point.y] = true }
        return mask
    }

    static func polygon(_ points: [PixelPoint], width: Int, height: Int) -> PixelMask {
        var mask = PixelMask(width: width, height: height)
        for point in Raster.polygon(points) { mask[point.x, point.y] = true }
        return mask
    }
}

/// Figuras en píxeles.
enum Raster {
    static func line(_ a: PixelPoint, _ b: PixelPoint) -> [PixelPoint] {
        var result: [PixelPoint] = [], p = a
        let dx = abs(b.x - a.x), dy = -abs(b.y - a.y), sx = a.x < b.x ? 1 : -1, sy = a.y < b.y ? 1 : -1
        var error = dx + dy
        while true {
            result.append(p)
            if p == b { return result }
            let double = 2 * error
            if double >= dy { error += dy; p.x += sx }
            if double <= dx { error += dx; p.y += sy }
        }
    }

    /// Lleva `b` a la recta más limpia desde `a`: horizontal, vertical, diagonal o 2:1.
    static func snapped(_ a: PixelPoint, _ b: PixelPoint) -> PixelPoint {
        let d = V2(Double(b.x - a.x), Double(b.y - a.y))
        let options = [V2(1, 0), V2(2, 1), V2(1, 1), V2(1, 2), V2(0, 1)]
        let sign = PixelPoint(d.x < 0 ? -1 : 1, d.y < 0 ? -1 : 1), size = V2(abs(d.x), abs(d.y))
        let best = options.max { (size.x * $0.x + size.y * $0.y) / $0.length < (size.x * $1.x + size.y * $1.y) / $1.length }!
        let steps = ((size.x * best.x + size.y * best.y) / (best.length * best.length)).rounded()
        return PixelPoint(a.x + sign.x * Int(best.x * steps), a.y + sign.y * Int(best.y * steps))
    }

    static func rectangle(_ rect: PixelRect, filled: Bool, thickness: Int = 1) -> [PixelPoint] {
        var result: [PixelPoint] = []
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX {
                let edge = min(x - rect.x, rect.maxX - 1 - x, y - rect.y, rect.maxY - 1 - y)
                if filled || edge < thickness { result.append(PixelPoint(x, y)) }
            }
        }
        return result
    }

    static func ellipse(_ rect: PixelRect, filled: Bool, thickness: Int = 1) -> [PixelPoint] {
        guard rect.width > 0, rect.height > 0 else { return [] }
        let cx = Double(rect.x) + Double(rect.width) / 2, cy = Double(rect.y) + Double(rect.height) / 2
        func inside(_ x: Int, _ y: Int, _ shrink: Double) -> Bool {
            let rx = Double(rect.width) / 2 - shrink, ry = Double(rect.height) / 2 - shrink
            guard rx > 0, ry > 0 else { return false }
            let dx = (Double(x) + 0.5 - cx) / rx, dy = (Double(y) + 0.5 - cy) / ry
            return dx * dx + dy * dy <= 1.0 + 0.12 / max(rx, ry)
        }
        var result: [PixelPoint] = []
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX where inside(x, y, 0) {
                // El borde incluye los píxeles con algún vecino fuera, para que no queden huecos.
                let t = thickness
                let border = !(inside(x - t, y, 0) && inside(x + t, y, 0) && inside(x, y - t, 0) && inside(x, y + t, 0))
                if filled || border { result.append(PixelPoint(x, y)) }
            }
        }
        return result
    }

    static func polygon(_ points: [PixelPoint]) -> [PixelPoint] {
        guard points.count > 2 else { return points.count == 2 ? line(points[0], points[1]) : points }
        var result = Set<PixelPoint>()
        for i in points.indices { result.formUnion(line(points[i], points[(i + 1) % points.count])) }
        let low = points.map(\.y).min()!, high = points.map(\.y).max()!
        for y in low...high {
            let row = Double(y) + 0.5
            var crossings: [Double] = []
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count], ay = Double(a.y) + 0.5001, by = Double(b.y) + 0.5001
                if (ay <= row) != (by <= row) { crossings.append(Double(a.x) + 0.5 + (row - ay) / (by - ay) * Double(b.x - a.x)) }
            }
            crossings.sort()
            for i in stride(from: 0, to: crossings.count - 1, by: 2) {
                let x0 = Int((crossings[i] - 0.5).rounded(.up)), x1 = Int((crossings[i + 1] - 0.5).rounded(.down))
                if x0 <= x1 { for x in x0...x1 { result.insert(PixelPoint(x, y)) } }
            }
        }
        return Array(result)
    }

    /// Región conectada del mismo color.
    static func flood(_ image: Bitmap, from start: PixelPoint, tolerance: Int = 0, diagonal: Bool = false, contiguous: Bool = true) -> PixelMask {
        var mask = PixelMask(width: image.width, height: image.height)
        guard image.bounds.contains(start.x, start.y) else { return mask }
        let pixels = image.pixels, target = image[start.x, start.y], w = image.width, h = image.height
        func matches(_ x: Int, _ y: Int) -> Bool { pixels[y * w + x].distance(to: target) <= tolerance }
        if !contiguous {
            for y in 0..<h { for x in 0..<w where matches(x, y) { mask[x, y] = true } }
            return mask
        }
        var stack = [start]
        while let p = stack.popLast() {
            guard !mask[p.x, p.y], matches(p.x, p.y) else { continue }
            var x0 = p.x, x1 = p.x
            while x0 > 0, !mask[x0 - 1, p.y], matches(x0 - 1, p.y) { x0 -= 1 }
            while x1 < w - 1, !mask[x1 + 1, p.y], matches(x1 + 1, p.y) { x1 += 1 }
            for x in x0...x1 { mask[x, p.y] = true }
            let reach = diagonal ? max(0, x0 - 1)...min(w - 1, x1 + 1) : x0...x1
            for y in [p.y - 1, p.y + 1] where y >= 0 && y < h {
                for x in reach where !mask[x, y] && matches(x, y) { stack.append(PixelPoint(x, y)) }
            }
        }
        return mask
    }
}

/// Cómo se combina el trazo con lo que hay debajo, como las tintas de Aseprite.
enum Ink: String, CaseIterable {
    case simple, lockAlpha, replace, behind, shading, erase

    var title: String {
        switch self {
        case .simple: return tr("Tinta simple", "Simple ink")
        case .lockAlpha: return tr("Bloquear alfa", "Lock alpha")
        case .replace: return tr("Copiar alfa y color", "Copy alpha + color")
        case .behind: return tr("Detrás", "Behind")
        case .shading: return tr("Sombreado por paleta", "Palette shading")
        case .erase: return tr("Borrar", "Erase")
        }
    }
}

struct Brush {
    enum Shape: String, CaseIterable { case square, circle, custom }

    var size = 1
    var shape = Shape.square
    var softness = 0.0
    var opacity = 1.0
    var color = Pixel.black
    var blend = BlendMode.normal
    var ink = Ink.simple
    var pixelPerfect = true
    /// Pincel hecho con un trozo de la imagen; se tiñe si `tintsCustom`.
    var custom: Bitmap?
    var tintsCustom = false
    /// Rampa para la tinta de sombreado, de oscuro a claro.
    var ramp: [Pixel] = []
    /// 1 aclara y -1 oscurece al sombrear.
    var rampStep = 1

    /// Píxeles que cubre, relativos al centro, con su intensidad.
    var stamp: [(offset: PixelPoint, strength: Float, color: Pixel?)] {
        if shape == .custom, let custom {
            return custom.bounds.width * custom.bounds.height == 0 ? [] : (0..<custom.height).flatMap { y in
                (0..<custom.width).compactMap { x in
                    let pixel = custom[x, y]
                    guard pixel.w > 0 else { return nil }
                    return (PixelPoint(x - custom.width / 2, y - custom.height / 2), tintsCustom ? Float(pixel.w) / 255 : 1, tintsCustom ? nil : pixel)
                }
            }
        }
        let n = max(1, size), center = Double(n) / 2, start = -(n / 2)
        var result: [(offset: PixelPoint, strength: Float, color: Pixel?)] = []
        for y in 0..<n {
            for x in 0..<n {
                let dx = Double(x) + 0.5 - center, dy = Double(y) + 0.5 - center
                let distance = shape == .square ? max(abs(dx), abs(dy)) : (dx * dx + dy * dy).squareRoot()
                // El pequeño margen redondea bien los tamaños chicos.
                guard shape == .square || distance <= center - (n > 2 ? 0.08 : 0) || n <= 2 else { continue }
                var strength = 1.0
                if softness > 0, n > 1 { strength = clamp((1 - distance / center) / softness, 0.02, 1) }
                result.append((PixelPoint(start + x, start + y), Float(strength), nil))
            }
        }
        return result
    }
}

/// Repite lo pintado al otro lado de la textura.
struct Symmetry: Equatable {
    var horizontal = false
    var vertical = false
    /// Eje en medios píxeles; nil usa el centro.
    var axisX: Int?
    var axisY: Int?

    func points(_ p: PixelPoint, width: Int, height: Int) -> [PixelPoint] {
        var result = [p]
        if horizontal { result.append(PixelPoint((axisX ?? width) - 1 - p.x, p.y)) }
        if vertical { result += result.map { PixelPoint($0.x, (axisY ?? height) - 1 - $0.y) } }
        return result
    }
}

/// Un trazo en curso. Cada píxel se calcula desde el original, así que repasar
/// una zona no acumula opacidad y el pixel perfect puede deshacer esquinas.
final class Stroke {
    let brush: Brush
    let symmetry: Symmetry
    let wraps: Bool
    /// Zona permitida además de la selección, por ejemplo una cara del modelo.
    let clip: ((Int, Int) -> Bool)?
    let mask: PixelMask?
    let accumulates: Bool

    private var original: Bitmap
    private let offset: PixelPoint
    private let size: PixelPoint
    private var coverage: [PixelPoint: Float] = [:]
    private var last: PixelPoint?
    private var trail: [PixelPoint] = []
    private let stamp: [(offset: PixelPoint, strength: Float, color: Pixel?)]
    private let shades: [Pixel: Pixel]

    init(texture: Texture, brush: Brush, symmetry: Symmetry = Symmetry(), wraps: Bool = false, mask: PixelMask? = nil,
         accumulates: Bool = false, clip: ((Int, Int) -> Bool)? = nil) {
        self.brush = brush
        self.symmetry = symmetry
        self.wraps = wraps
        self.mask = mask?.isEmpty == true ? nil : mask
        self.clip = clip
        self.accumulates = accumulates
        size = PixelPoint(texture.width, texture.height)
        if let layer = texture.activeLayer {
            original = texture.layers[layer].bitmap
            offset = PixelPoint(texture.layers[layer].x, texture.layers[layer].y)
        } else {
            original = texture.bitmap
            offset = .zero
        }
        stamp = brush.stamp
        var shades: [Pixel: Pixel] = [:]
        for i in brush.ramp.indices {
            let j = i + brush.rampStep
            shades[brush.ramp[i]] = brush.ramp.indices.contains(j) ? brush.ramp[j] : brush.ramp[i]
        }
        self.shades = shades
    }

    var lastPoint: PixelPoint? { last }

    /// Continúa el trazo hasta `point` y devuelve la zona modificada.
    func move(to point: PixelPoint, in texture: inout Texture, pressure: Double = 1, sizeScale: Double = 1) -> PixelRect {
        var dirty = PixelRect(x: 0, y: 0, width: 0, height: 0)
        let path = last.map { Array(Raster.line($0, point).dropFirst()) } ?? [point]
        if path.isEmpty, last != nil { return dirty }
        last = point
        let perfect = brush.pixelPerfect && brush.size == 1 && brush.shape != .custom
        for p in path {
            if perfect {
                trail.append(p)
                if trail.count >= 3 {
                    let a = trail[trail.count - 3], b = trail[trail.count - 2]
                    // Quita la esquina de una "L": sus vecinos ya se tocan en diagonal.
                    if (a.x == b.x) != (b.x == p.x), abs(a.x - p.x) == 1, abs(a.y - p.y) == 1, abs(a.x - b.x) + abs(a.y - b.y) == 1,
                       abs(b.x - p.x) + abs(b.y - p.y) == 1 {
                        trail.remove(at: trail.count - 2)
                        for q in symmetry.points(b, width: size.x, height: size.y) where !trail.contains(b) { dirty = dirty.union(restore(q, in: &texture)) }
                    }
                }
            }
            for center in symmetry.points(p, width: size.x, height: size.y) {
                for item in stamp {
                    if sizeScale < 1, brush.size > 1 {
                        let reach = max(abs(item.offset.x), abs(item.offset.y))
                        if Double(reach) > Double(brush.size) / 2 * sizeScale { continue }
                    }
                    let target = PixelPoint(center.x &+ item.offset.x, center.y &+ item.offset.y)
                    dirty = dirty.union(plot(target, item.strength * Float(pressure), item.color, in: &texture))
                }
            }
        }
        if !dirty.isEmpty { texture.composite(area: dirty) }
        return dirty
    }

    /// Pinta un conjunto de píxeles de una vez, para las figuras. `reset` borra la vista previa anterior.
    func fill(_ points: [PixelPoint], in texture: inout Texture, reset: Bool = true) -> PixelRect {
        var dirty = PixelRect(x: 0, y: 0, width: 0, height: 0)
        if reset { for p in Array(coverage.keys) { dirty = dirty.union(restore(p, in: &texture)) } }
        for p in points { for q in symmetry.points(p, width: size.x, height: size.y) { dirty = dirty.union(plot(q, 1, nil, in: &texture)) } }
        if !dirty.isEmpty { texture.composite(area: dirty) }
        return dirty
    }

    private func wrapped(_ p: PixelPoint) -> PixelPoint? {
        if p.x >= 0, p.y >= 0, p.x < size.x, p.y < size.y { return p }
        guard wraps else { return nil }
        return PixelPoint(((p.x % size.x) + size.x) % size.x, ((p.y % size.y) + size.y) % size.y)
    }

    private func plot(_ point: PixelPoint, _ strength: Float, _ color: Pixel?, in texture: inout Texture) -> PixelRect {
        let none = PixelRect(x: 0, y: 0, width: 0, height: 0)
        guard let p = wrapped(point), mask?[p.x, p.y] ?? true, clip?(p.x, p.y) ?? true else { return none }
        let old = coverage[p] ?? 0
        let next = accumulates ? old + strength * (1 - old) : max(old, strength)
        guard next > old || color != nil else { return none }
        coverage[p] = next
        let base = original[p.x - offset.x, p.y - offset.y]
        write(mix(base, color ?? brush.color, next * Float(brush.opacity)), at: p, in: &texture)
        return PixelRect(x: p.x, y: p.y, width: 1, height: 1)
    }

    private func restore(_ point: PixelPoint, in texture: inout Texture) -> PixelRect {
        guard let p = wrapped(point), coverage.removeValue(forKey: p) != nil else { return PixelRect(x: 0, y: 0, width: 0, height: 0) }
        write(original[p.x - offset.x, p.y - offset.y], at: p, in: &texture)
        return PixelRect(x: p.x, y: p.y, width: 1, height: 1)
    }

    private func write(_ pixel: Pixel, at p: PixelPoint, in texture: inout Texture) {
        if let layer = texture.activeLayer { texture.layers[layer].bitmap[p.x - offset.x, p.y - offset.y] = pixel } else { texture.bitmap[p.x, p.y] = pixel }
    }

    private func mix(_ base: Pixel, _ color: Pixel, _ amount: Float) -> Pixel {
        switch brush.ink {
        case .simple: return brush.blend.blend(base, color, opacity: amount)
        case .lockAlpha:
            var result = brush.blend.blend(base, color, opacity: amount)
            result.w = base.w
            return base.w == 0 ? base : result
        case .replace:
            if amount >= 0.999 { return color }
            return Pixel(floats: base.floats + (color.floats - base.floats) * amount)
        case .behind: return BlendMode.normal.blend(BlendMode.setOpacity.blend(.clear, color, opacity: amount), base)
        case .shading: return shades[base] ?? base
        case .erase:
            var result = base
            result.w = UInt8(clamp((Float(base.w) * (1 - amount * Float(color.w) / 255)).rounded(), 0, 255))
            return result.w == 0 ? .clear : result
        }
    }
}

struct Gradient {
    enum Kind: String, CaseIterable { case linear, radial }

    /// Matriz de Bayer 4×4 para el tramado.
    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }

    var kind = Kind.linear
    var from: Pixel
    var to: Pixel
    var dithered = false

    func color(at p: PixelPoint, _ a: PixelPoint, _ b: PixelPoint) -> Pixel {
        let d = V2(Double(b.x - a.x), Double(b.y - a.y)), q = V2(Double(p.x - a.x), Double(p.y - a.y))
        let length = d.x * d.x + d.y * d.y
        guard length > 0 else { return from }
        let t = clamp(kind == .linear ? (q.x * d.x + q.y * d.y) / length : ((q.x * q.x + q.y * q.y) / length).squareRoot(), 0, 1)
        if dithered { return t > Gradient.bayer[(p.y & 3) * 4 + (p.x & 3)] ? to : from }
        return Pixel(floats: from.floats + (to.floats - from.floats) * Float(t))
    }
}

extension Texture {
    /// Bitmap donde se pinta y su desplazamiento dentro de la textura.
    var paintTarget: (bitmap: Bitmap, offset: PixelPoint) {
        guard let layer = activeLayer else { return (bitmap, .zero) }
        return (layers[layer].bitmap, PixelPoint(layers[layer].x, layers[layer].y))
    }

    /// Edita la capa activa, o la textura si no tiene capas, y recompone.
    mutating func editTarget(area: PixelRect? = nil, _ body: (inout Bitmap, PixelPoint) -> Void) {
        if let layer = activeLayer {
            body(&layers[layer].bitmap, PixelPoint(layers[layer].x, layers[layer].y))
            composite(area: area)
        } else {
            body(&bitmap, .zero)
        }
        isSaved = false
    }

    /// Transforma los píxeles seleccionados (o todos) de la capa activa. Las coordenadas son de la textura.
    mutating func adjust(mask: PixelMask? = nil, _ body: (Int, Int, Pixel) -> Pixel) {
        let mask = mask?.isEmpty == true ? nil : mask
        editTarget { bitmap, offset in
            bitmap.transform { x, y, pixel in mask?[x + offset.x, y + offset.y] ?? true ? body(x + offset.x, y + offset.y, pixel) : pixel }
        }
    }

    /// Corta o copia los píxeles seleccionados a una imagen del tamaño de la selección.
    mutating func extract(_ mask: PixelMask, erase: Bool) -> (image: Bitmap, origin: PixelPoint)? {
        guard let area = mask.bounds else { return nil }
        let source = paintTarget
        var image = Bitmap(width: area.width, height: area.height)
        for y in area.y..<area.maxY { for x in area.x..<area.maxX where mask[x, y] { image[x - area.x, y - area.y] = source.bitmap[x - source.offset.x, y - source.offset.y] } }
        if erase { adjust(mask: mask) { _, _, _ in .clear } }
        return (image, PixelPoint(area.x, area.y))
    }
}
