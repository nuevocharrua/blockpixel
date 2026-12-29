import Foundation
import simd

struct GPULine {
    var ax: Float, ay: Float, az: Float
    var width: Float
    var bx: Float, by: Float, bz: Float
    var color: UInt32
}

struct GPUPoint {
    var x: Float, y: Float, z: Float
    var size: Float
    var color: UInt32
    var border: UInt32
    var round: UInt32
    var pad: UInt32 = 0
}

struct GPUFlat {
    var x: Float, y: Float, z: Float
    var color: UInt32
}

enum Palette {
    static let accent = Pixel(hex: "#478cbf")!
    static let axisX = Pixel(hex: "#f5445c")!
    static let axisY = Pixel(hex: "#87d60a")!
    static let axisZ = Pixel(hex: "#3d8cf5")!
    static let highlight = Pixel(hex: "#ffd54a")!
    static let outline = Pixel(hex: "#ff9a3c")!
    static let gridMinor = Pixel(255, 255, 255, 26)
    static let gridMajor = Pixel(255, 255, 255, 62)
    static let vertex = Pixel(hex: "#e8ecf2")!
    static let seam = Pixel(hex: "#ff3df2")!
    static let join = Pixel(hex: "#3dffc8")!

    static func axis(_ index: Int) -> Pixel { [axisX, axisY, axisZ][index] }
}

extension SIMD4 where Scalar == UInt8 {
    func alpha(_ value: UInt8) -> Pixel { Pixel(x, y, z, value) }
}

/// Primitivas auxiliares: rejillas, contornos, manijas y gizmos.
struct Overlay {
    struct Layer {
        var lines: [GPULine] = []
        var points: [GPUPoint] = []
        var triangles: [GPUFlat] = []

        var isEmpty: Bool { lines.isEmpty && points.isEmpty && triangles.isEmpty }

        mutating func line(_ a: V3, _ b: V3, _ color: Pixel, width: Double = 1) {
            lines.append(GPULine(ax: Float(a.x), ay: Float(a.y), az: Float(a.z), width: Float(width),
                                 bx: Float(b.x), by: Float(b.y), bz: Float(b.z), color: color.packed))
        }

        mutating func polyline(_ points: [V3], _ color: Pixel, width: Double = 1, closed: Bool = false) {
            for i in points.indices.dropFirst() { line(points[i - 1], points[i], color, width: width) }
            if closed, points.count > 2 { line(points[points.count - 1], points[0], color, width: width) }
        }

        mutating func point(_ p: V3, _ color: Pixel, size: Double = 6, border: Pixel = Pixel(20, 24, 30, 255), round: Bool = true) {
            points.append(GPUPoint(x: Float(p.x), y: Float(p.y), z: Float(p.z), size: Float(size), color: color.packed,
                                   border: border.packed, round: round ? 1 : 0))
        }

        mutating func triangle(_ a: V3, _ b: V3, _ c: V3, _ color: Pixel) {
            for p in [a, b, c] { triangles.append(GPUFlat(x: Float(p.x), y: Float(p.y), z: Float(p.z), color: color.packed)) }
        }

        mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: Pixel) {
            triangle(a, b, c, color)
            triangle(a, c, d, color)
        }

        mutating func box(_ low: V3, _ high: V3, matrix: M4 = .identity, _ color: Pixel, width: Double = 1) {
            let c = (0..<8).map { matrix.point(V3($0 & 1 == 0 ? low.x : high.x, $0 & 2 == 0 ? low.y : high.y, $0 & 4 == 0 ? low.z : high.z)) }
            for (a, b) in [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)] {
                line(c[a], c[b], color, width: width)
            }
        }

        mutating func solidBox(_ center: V3, _ x: V3, _ y: V3, _ z: V3, _ color: Pixel) {
            func corner(_ i: Int) -> V3 { center + x * (i & 1 == 0 ? -1.0 : 1.0) + y * (i & 2 == 0 ? -1.0 : 1.0) + z * (i & 4 == 0 ? -1.0 : 1.0) }
            for (a, b, c, d) in [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)] {
                quad(corner(a), corner(b), corner(c), corner(d), color)
            }
        }

        mutating func cone(base: V3, tip: V3, radius: Double, _ color: Pixel, segments: Int = 20) {
            let axis = (tip - base).normalizedOrZero
            let u = simd_cross(axis, abs(axis.y) < 0.9 ? V3.unitY : V3.unitX).normalizedOrZero, v = simd_cross(axis, u)
            func rim(_ i: Int) -> V3 {
                let angle = Double(i) / Double(segments) * 2 * .pi
                return base + (u * cos(angle) + v * sin(angle)) * radius
            }
            // Un lado un poco más oscuro para que se lea el volumen sin luces.
            let dark = Pixel(UInt8(Double(color.x) * 0.72), UInt8(Double(color.y) * 0.72), UInt8(Double(color.z) * 0.72), color.w)
            for i in 0..<segments {
                triangle(tip, rim(i), rim(i + 1), i < segments / 2 ? color : dark)
                triangle(base, rim(i + 1), rim(i), dark)
            }
        }

        mutating func circle(_ center: V3, normal: V3, radius: Double, _ color: Pixel, width: Double = 1, segments: Int = 64) {
            polyline(Overlay.circle(center, normal: normal, radius: radius, segments: segments), color, width: width, closed: true)
        }
    }

    /// Se dibuja respetando la profundidad.
    var depth = Layer()
    /// Se dibuja siempre encima.
    var front = Layer()

    static func circle(_ center: V3, normal: V3, radius: Double, segments: Int = 64) -> [V3] {
        let axis = normal.normalizedOrZero
        let u = simd_cross(axis, abs(axis.y) < 0.9 ? V3.unitY : V3.unitX).normalizedOrZero, v = simd_cross(axis, u)
        return (0..<segments).map { i in
            let angle = Double(i) / Double(segments) * 2 * .pi
            return center + (u * cos(angle) + v * sin(angle)) * radius
        }
    }

    // MARK: Rejilla

    mutating func grid(_ settings: Settings, cell: Double, fromBelow: Bool = false) {
        guard settings.bool("grids") else { return }
        let extent = 8.0 + 16 * max(0, settings.double("large_grid_size"))
        if settings.bool("large_grid") {
            // Se desvanece hacia afuera. Con rejillas muy grandes las líneas van enteras.
            let fades = extent <= 400, step = fades ? 16.0 : extent * 2
            func shade(_ x: Double, _ z: Double) -> Pixel {
                fades ? Palette.gridMajor.alpha(UInt8(clamp(74 * (1 - (x * x + z * z).squareRoot() / (extent * 1.18)), 0, 74))) : Palette.gridMajor
            }
            var p = -extent
            while p <= extent + 1e-6 {
                if abs(p) > 1e-6 {
                    var q = -extent
                    while q < extent - 1e-6 {
                        let color = shade(p, q + step / 2)
                        if color.w > 2 {
                            depth.line(V3(p, 0, q), V3(p, 0, q + step), color)
                            depth.line(V3(q, 0, p), V3(q + step, 0, p), color)
                        }
                        q += step
                    }
                }
                p += 16
            }
        }
        let fine = settings.bool("full_grid") ? extent : 8.0
        if settings.bool("base_grid"), cell > 0, fine / cell < 2000 {
            let count = Int((fine / cell).rounded())
            for i in -count...count where i != 0 {
                let p = Double(i) * cell
                let color = i % max(1, Int((8 / cell).rounded())) == 0 ? Palette.gridMajor : Palette.gridMinor
                depth.line(V3(p, 0, -fine), V3(p, 0, fine), color)
                depth.line(V3(-fine, 0, p), V3(fine, 0, p), color)
            }
        }
        let reach = max(extent, fine)
        depth.line(V3(-reach, 0, 0), V3(reach, 0, 0), Palette.axisX.alpha(200), width: 1.5)
        depth.line(V3(0, 0, -reach), V3(0, 0, reach), Palette.axisZ.alpha(200), width: 1.5)
        // Flecha que marca el norte, el frente del modelo.
        let tip = V3(0, 0, -fine - 2.6)
        depth.triangle(tip, V3(-1.1, 0, -fine - 0.8), V3(1.1, 0, -fine - 0.8), Pixel(255, 255, 255, 120))
        if settings.bool("large_box") { depth.box(V3(-extent, 0, -extent), V3(extent, extent * 2, extent), Palette.gridMajor) }
        if settings.bool("ground_plane"), settings.bool("ground_plane_double_side") || !fromBelow {
            let color = Pixel(110, 122, 140, 90)
            depth.quad(V3(-extent, -0.01, -extent), V3(-extent, -0.01, extent), V3(extent, -0.01, extent), V3(extent, -0.01, -extent), color)
        }
    }

    // MARK: Elementos sin superficie

    /// `unit` es el tamaño en el mundo de un punto de pantalla a esa distancia.
    mutating func symbol(_ node: Node, matrix: M4, unit: Double, selected: Bool, project: Project) {
        let color = selected ? Palette.outline : MarkerColor[node.color].standard
        let position = matrix.translation
        switch node.kind {
        case .locator:
            let r = unit * 9
            for axis in 0..<3 { front.line(position - matrix.rotation.act(.unit(axis)) * r, position + matrix.rotation.act(.unit(axis)) * r, Palette.axis(axis), width: 1.5) }
            front.point(position, color, size: 7)
        case .nullObject:
            let r = unit * 9
            for axis in 0..<3 { front.circle(position, normal: .unit(axis), radius: r, color, width: selected ? 2 : 1.2, segments: 28) }
            front.point(position, color, size: 5)
        case .boundingBox:
            guard let box = node.box else { return }
            depth.box(box.from, box.to, matrix: matrix, color, width: selected ? 2.5 : 1.5)
        case .armatureBone:
            guard let bone = node.bone else { return }
            boneShape(node, bone, matrix: matrix, color: color, selected: selected, project: project)
        default: break
        }
    }

    /// Octaedro alargado, como en Blender. Si tiene un hijo conectado apunta hacia él.
    private mutating func boneShape(_ node: Node, _ bone: Bone, matrix: M4, color: Pixel, selected: Bool, project: Project) {
        let connected = node.children.compactMap { project[$0] }.filter { $0.bone?.connected == true }
        var tail = V3(0, bone.length, 0)
        if !connected.isEmpty { tail = connected.reduce(V3.zero) { $0 + $1.origin } / Double(connected.count) }
        guard tail.length > 1e-6 else { return }
        let turn = Quat(shortestFrom: .unitY, to: tail)
        let length = tail.length, half = bone.width / 2, neck = length * 0.15
        let ring = [V3(half, neck, half), V3(-half, neck, half), V3(-half, neck, -half), V3(half, neck, -half)].map { matrix.point(turn.act($0)) }
        let head = matrix.point(.zero), end = matrix.point(tail)
        let body = color.alpha(selected ? 120 : 70), shadow = Pixel(color.x / 2, color.y / 2, color.z / 2, selected ? 130 : 80)
        for i in 0..<4 {
            let a = ring[i], b = ring[(i + 1) % 4]
            front.triangle(head, b, a, i % 2 == 0 ? shadow : body)
            front.triangle(end, a, b, i % 2 == 0 ? body : shadow)
            front.line(a, b, color, width: 1.2)
            front.line(a, end, color, width: 1.2)
            front.line(a, head, color, width: 1.2)
        }
        front.point(head, color, size: 7)
        front.point(end, color, size: 5)
    }

    mutating func pivot(_ matrix: M4, radius: Double) {
        let position = matrix.translation
        for axis in 0..<3 {
            front.circle(position, normal: matrix.direction(.unit(axis)), radius: radius, Palette.axis(axis).alpha(190), width: 1.2, segments: 32)
        }
        front.point(position, .white, size: 4)
    }
}
