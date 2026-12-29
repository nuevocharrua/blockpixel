import Foundation
import simd

typealias NodeID = String

enum NodeKind: String, CaseIterable {
    case group, cube, mesh, spline, billboard, locator, armature
    case boundingBox = "bounding_box"
    case nullObject = "null_object"
    case armatureBone = "armature_bone"

    var title: String {
        switch self {
        case .group: return tr("Grupo", "Group")
        case .cube: return tr("Cubo", "Cube")
        case .mesh: return tr("Malla", "Mesh")
        case .spline: return "Spline"
        case .billboard: return "Billboard"
        case .locator: return tr("Localizador", "Locator")
        case .armature: return tr("Armature", "Armature")
        case .boundingBox: return tr("Caja de colisión", "Bounding box")
        case .nullObject: return tr("Objeto nulo", "Null object")
        case .armatureBone: return tr("Hueso", "Bone")
        }
    }

    var symbol: String {
        switch self {
        case .group: return "folder"
        case .cube: return "cube"
        case .mesh: return "diamond"
        case .spline: return "point.topleft.down.to.point.bottomright.curvepath"
        case .billboard: return "person.crop.rectangle"
        case .locator: return "scope"
        case .armature: return "figure.stand"
        case .boundingBox: return "cube.transparent"
        case .nullObject: return "circle.dashed"
        case .armatureBone: return "line.diagonal"
        }
    }

    var canHaveChildren: Bool { self == .group || self == .armature || self == .armatureBone }
    var canAnimate: Bool { self == .group || self == .armatureBone || self == .nullObject }
    /// Tiene caras con textura y UV.
    var isPaintable: Bool { self == .cube || self == .mesh || self == .spline || self == .billboard }
}

/// Textura de una cara: sin definir se ve con el color del elemento; `none` no dibuja la cara.
enum TextureRef: Hashable {
    case unset, none
    case id(String)

    var id: String? { if case .id(let value) = self { return value } else { return nil } }
}

enum RenderOrder: String, CaseIterable {
    case normal = "default"
    case behind
    case inFront = "in_front"
}

// MARK: - Cubo

enum Side: Int, CaseIterable {
    case north, east, south, west, up, down

    var key: String { ["north", "east", "south", "west", "up", "down"][rawValue] }
    var title: String { [tr("Norte", "North"), tr("Este", "East"), tr("Sur", "South"), tr("Oeste", "West"), tr("Arriba", "Up"), tr("Abajo", "Down")][rawValue] }

    init?(key: String) {
        guard let match = Side.allCases.first(where: { $0.key == key }) else { return nil }
        self = match
    }

    /// Eje al que es perpendicular.
    var axis: Int { [2, 0, 2, 0, 1, 1][rawValue] }
    var opposite: Side { [.south, .west, .north, .east, .down, .up][rawValue] }

    var normal: V3 {
        switch self {
        case .north: return V3(0, 0, -1)
        case .south: return V3(0, 0, 1)
        case .east: return V3(1, 0, 0)
        case .west: return V3(-1, 0, 0)
        case .up: return V3(0, 1, 0)
        case .down: return V3(0, -1, 0)
        }
    }

    /// Ejes del cubo que miden el ancho y el alto de la UV.
    var uvAxes: (Int, Int) {
        switch self {
        case .north, .south: return (0, 1)
        case .east, .west: return (2, 1)
        case .up, .down: return (0, 2)
        }
    }
}

struct CubeFace {
    /// x0, y0, x1, y1 en unidades UV. x1 < x0 significa espejado.
    var uv = V4(0, 0, 16, 16)
    /// 0, 90, 180 o 270.
    var rotation = 0
    var texture = TextureRef.unset
    var tint = -1
    var cullface = ""
    var enabled = true
    var materialName = ""

    var uvSize: V2 {
        get { V2(uv.z - uv.x, uv.w - uv.y) }
        set { uv.z = uv.x + newValue.x; uv.w = uv.y + newValue.y }
    }

    /// UV de las esquinas (0,0), (1,0), (0,1) y (1,1) de la cara, con la rotación aplicada.
    var corners: [V2] {
        var list = [V2(uv.x, uv.y), V2(uv.z, uv.y), V2(uv.x, uv.w), V2(uv.z, uv.w)]
        for _ in 0..<((rotation / 90) & 3) { list = [list[2], list[0], list[3], list[1]] }
        return list
    }
}

struct Cube {
    var from = V3.zero
    var to = V3(2, 2, 2)
    var inflate = 0.0
    var stretch = V3(1, 1, 1)
    var uvOffset = V2.zero
    /// 0 apagado, 1 según tamaño, 2 relativo a la posición.
    var autoUV = 1
    var boxUV = false
    var mirrorUV = false
    var shade = true
    var lightEmission = 0.0
    var renderOrder = RenderOrder.normal
    var faces = [CubeFace](repeating: CubeFace(), count: 6)

    subscript(side: Side) -> CubeFace {
        get { faces[side.rawValue] }
        set { faces[side.rawValue] = newValue }
    }

    var size: V3 { to - from }

    /// Tamaño que usa la Box UV: redondeado hacia abajo, como en Blockbench.
    var flooredSize: V3 { (size + 1e-7).rounded(.down) }

    /// Extremos visibles, con inflado y estiramiento.
    var inflated: (from: V3, to: V3) {
        let half = size / 2, center = from + half
        let extent = (half + inflate) * stretch
        return (center - extent, center + extent)
    }

    /// Punto de la cara para `u` y `v` de 0 a 1, en coordenadas del modelo.
    static func point(_ side: Side, _ u: Double, _ v: Double, from: V3, to: V3) -> V3 {
        switch side {
        case .east: return V3(to.x, lerp(to.y, from.y, v), lerp(to.z, from.z, u))
        case .west: return V3(from.x, lerp(to.y, from.y, v), lerp(from.z, to.z, u))
        case .up: return V3(lerp(from.x, to.x, u), to.y, lerp(from.z, to.z, v))
        case .down: return V3(lerp(from.x, to.x, u), from.y, lerp(to.z, from.z, v))
        case .south: return V3(lerp(from.x, to.x, u), lerp(to.y, from.y, v), to.z)
        case .north: return V3(lerp(to.x, from.x, u), lerp(to.y, from.y, v), from.z)
        }
    }

    /// Esquinas en el mismo orden que `CubeFace.corners`.
    func corners(_ side: Side) -> [V3] {
        let (a, b) = inflated
        return [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)].map { Cube.point(side, $0.0, $0.1, from: a, to: b) }
    }

    /// Recalcula las seis UV a partir de `uvOffset` y el tamaño.
    mutating func applyBoxUV() {
        guard boxUV else { return }
        let s = flooredSize
        var layout: [(side: Side, from: V2, size: V2)] = [
            (.east, V2(0, s.z), V2(s.z, s.y)),
            (.west, V2(s.z + s.x, s.z), V2(s.z, s.y)),
            (.up, V2(s.z + s.x, s.z), V2(-s.x, -s.z)),
            (.down, V2(s.z + s.x * 2, 0), V2(-s.x, s.z)),
            (.south, V2(s.z * 2 + s.x, s.z), V2(s.x, s.y)),
            (.north, V2(s.z, s.z), V2(s.x, s.y)),
        ]
        if mirrorUV {
            for i in layout.indices {
                layout[i].from.x += layout[i].size.x
                layout[i].size.x *= -1
            }
            let east = layout[0]
            (layout[0].from, layout[0].size) = (layout[1].from, layout[1].size)
            (layout[1].from, layout[1].size) = (east.from, east.size)
        }
        for item in layout where self[item.side].texture != .none {
            let a = item.from + uvOffset, b = a + item.size
            self[item.side].uv = V4(a.x, a.y, b.x, b.y)
            self[item.side].rotation = 0
        }
    }

    /// Tamaño que ocupa la plantilla de Box UV.
    var boxUVSize: V2 {
        let s = flooredSize
        return V2((s.x + s.z) * 2, s.z + s.y)
    }

    /// Ajusta las UV al tamaño tras redimensionar. `axis` y `direction` indican qué lado se movió.
    mutating func applyAutoUV(uvSize: (TextureRef) -> V2, clampToTexture: Bool = true, axis: Int? = nil, direction: Int = 1) {
        if boxUV { applyBoxUV(); return }
        if autoUV == 2 {
            for side in Side.allCases { self[side].uv = relativeUV(side, area: uvSize(self[side].texture)) }
            return
        }
        guard autoUV == 1 else { return }
        let directions: [Side: (Int, Int)] = [.north: (1, 1), .east: (1, 1), .south: (-1, 1), .west: (-1, 1), .up: (-1, -1), .down: (-1, 1)]
        for side in Side.allCases {
            var face = self[side]
            let area = uvSize(face.texture)
            var axes = [side.uvAxes.0, side.uvAxes.1]
            var ways = [directions[side]!.0, directions[side]!.1]
            var length = V2(roundTo(abs(size[axes[0]]), 2), roundTo(abs(size[axes[1]]), 2))
            if face.rotation == 90 || face.rotation == 270 {
                length = V2(length.y, length.x)
                axes.reverse()
                ways.reverse()
            }
            if face.rotation == 180 || face.rotation == 270 { ways = ways.map { -$0 } }
            if face.rotation == 270 { ways[1] *= -1 }
            if clampToTexture { length = length.clamped(lowerBound: -area, upperBound: area) }
            let previous = face.uvSize
            if previous.x < 0 { length.x *= -1 }
            if previous.y < 0 { length.y *= -1 }
            var start = V2(face.uv.x, face.uv.y)
            if let axis {
                for i in 0..<2 where axis == axes[i] {
                    if direction == ways[i] { start[i] += previous[i] - length[i] }
                    if direction == 0 { start[i] += (previous[i] - length[i]) / 2 }
                }
            }
            if clampToTexture { start = simd_max(start, .zero) }
            var end = start + length
            if clampToTexture {
                for i in 0..<2 where end[i] > area[i] {
                    start[i] = area[i] - length[i]
                    end[i] = area[i]
                }
            }
            face.uv = V4(start.x, start.y, end.x, end.y)
            self[side] = face
        }
    }

    private func relativeUV(_ side: Side, area: V2) -> V4 {
        let a = from + V3(8, 0, 8), b = to + V3(8, 0, 8)
        var uv: V4
        switch side {
        case .north: uv = V4(area.x - b.x, area.y - b.y, area.x - a.x, area.y - a.y)
        case .south: uv = V4(a.x, area.y - b.y, b.x, area.y - a.y)
        case .west: uv = V4(a.z, area.y - b.y, b.z, area.y - a.y)
        case .east: uv = V4(area.x - b.z, area.y - b.y, area.x - a.z, area.y - a.y)
        case .up: uv = V4(a.x, a.z, b.x, b.z)
        case .down: uv = V4(a.x, area.y - b.z, b.x, area.y - a.z)
        }
        for (i, j) in [(0, 2), (1, 3)] {
            let limit = area[i]
            let over = max(uv[i], uv[j]) - limit
            if over > 0 { uv[i] -= over; uv[j] -= over }
            let under = min(uv[i], uv[j])
            if under < 0 { uv[i] = clamp(uv[i] - under, 0, limit); uv[j] = clamp(uv[j] - under, 0, limit) }
        }
        return uv
    }
}

// MARK: - Malla

/// Arista sin dirección, por índices de vértice.
struct Edge: Hashable {
    let a: Int, b: Int
    init(_ a: Int, _ b: Int) { (self.a, self.b) = a < b ? (a, b) : (b, a) }
    func other(_ vertex: Int) -> Int { vertex == a ? b : a }
}

enum Seam: String { case join, divide }

/// Cara de 1 a 4 vértices en orden de contorno. Guarda todo en línea para evitar
/// una asignación de memoria por cara en mallas grandes.
struct MeshFace {
    var key: String
    var texture = TextureRef.unset
    private(set) var count: Int
    private var index = SIMD4<Int32>.zero
    private var uvs = SIMD8<Double>.zero

    init(key: String, vertices: [Int], uv: [V2] = [], texture: TextureRef = .unset) {
        self.key = key
        self.texture = texture
        count = min(4, vertices.count)
        for i in 0..<count {
            index[i] = Int32(vertices[i])
            if i < uv.count { self.uv(i, set: uv[i]) }
        }
    }

    func vertex(_ i: Int) -> Int { Int(index[i]) }
    func uv(_ i: Int) -> V2 { V2(uvs[i * 2], uvs[i * 2 + 1]) }
    mutating func uv(_ i: Int, set value: V2) { uvs[i * 2] = value.x; uvs[i * 2 + 1] = value.y }

    var vertices: [Int] {
        get { (0..<count).map { Int(index[$0]) } }
        set { for i in 0..<count { index[i] = Int32(newValue[i]) } }
    }

    var uv: [V2] {
        get { (0..<count).map { uv($0) } }
        set { for i in 0..<count { uv(i, set: newValue[i]) } }
    }

    var edges: [Edge] {
        switch count {
        case 2: return [Edge(vertex(0), vertex(1))]
        case 3, 4: return (0..<count).map { Edge(vertex($0), vertex(($0 + 1) % count)) }
        default: return []
        }
    }

    func corner(of vertex: Int) -> Int? { (0..<count).first { Int(index[$0]) == vertex } }

    mutating func invert() {
        let list = vertices, coordinates = uv
        vertices = list.reversed()
        uv = coordinates.reversed()
    }
}

struct Mesh {
    /// Claves de los vértices en el archivo, paralelas a `points`.
    var keys: [String] = []
    /// Posiciones relativas al origen del nodo.
    var points: [V3] = []
    var faces: [MeshFace] = []
    var seams: [Edge: Seam] = [:]
    var smooth = false
    var renderOrder = RenderOrder.normal

    @discardableResult
    mutating func addVertex(_ point: V3) -> Int {
        keys.append(shortKey(4))
        points.append(point)
        return points.count - 1
    }

    mutating func addFace(_ vertices: [Int], uv: [V2] = [], texture: TextureRef = .unset) {
        faces.append(MeshFace(key: shortKey(8), vertices: vertices, uv: uv, texture: texture))
    }

    /// Normal sin normalizar; su largo es el doble del área.
    func areaNormal(_ face: MeshFace) -> V3 {
        guard face.count >= 3 else { return .zero }
        let a = points[face.vertex(0)], b = points[face.vertex(1)], c = points[face.vertex(2)]
        if face.count == 3 { return simd_cross(b - a, c - a) }
        return simd_cross(c - a, points[face.vertex(3)] - b)
    }

    func normal(_ face: MeshFace) -> V3 { areaNormal(face).normalizedOrZero }

    func center(_ face: MeshFace) -> V3 {
        guard face.count > 0 else { return .zero }
        return (0..<face.count).reduce(V3.zero) { $0 + points[face.vertex($1)] } / Double(face.count)
    }

    var vertexNormals: [V3] {
        var result = [V3](repeating: .zero, count: points.count)
        for face in faces where face.count >= 3 {
            let n = normal(face)
            for i in 0..<face.count { result[face.vertex(i)] += n }
        }
        return result.map(\.normalizedOrZero)
    }

    /// Aristas únicas y las caras que las usan.
    var edgeFaces: [Edge: [Int]] {
        var result: [Edge: [Int]] = [:]
        result.reserveCapacity(faces.count * 2)
        for (i, face) in faces.enumerated() {
            for edge in face.edges { result[edge, default: []].append(i) }
        }
        return result
    }

    var bounds: AABB {
        var box = AABB()
        for point in points { box.add(point) }
        return box
    }

    /// Quita vértices y devuelve la correspondencia de índices viejos a nuevos (-1 si ya no existe).
    @discardableResult
    mutating func removeVertices(_ removed: Set<Int>) -> [Int] {
        var map = [Int](repeating: -1, count: points.count)
        guard !removed.isEmpty else { return Array(points.indices) }
        var newKeys: [String] = [], newPoints: [V3] = []
        for i in points.indices where !removed.contains(i) {
            map[i] = newPoints.count
            newKeys.append(keys[i])
            newPoints.append(points[i])
        }
        faces = faces.compactMap { face in
            let kept = (0..<face.count).filter { map[face.vertex($0)] >= 0 }
            guard kept.count == face.count || kept.count >= 3 else { return nil }
            return MeshFace(key: face.key, vertices: kept.map { map[face.vertex($0)] }, uv: kept.map { face.uv($0) }, texture: face.texture)
        }
        var newSeams: [Edge: Seam] = [:]
        for (edge, seam) in seams where map[edge.a] >= 0 && map[edge.b] >= 0 { newSeams[Edge(map[edge.a], map[edge.b])] = seam }
        (keys, points, seams) = (newKeys, newPoints, newSeams)
        return map
    }

    /// Quita los vértices que ninguna cara usa.
    @discardableResult
    mutating func removeLooseVertices() -> [Int] {
        var used = Set<Int>()
        for face in faces { for i in 0..<face.count { used.insert(face.vertex(i)) } }
        return removeVertices(Set(points.indices).subtracting(used))
    }

    /// Ordena cuatro vértices para que el contorno no se cruce, igual que Blockbench.
    static func sortedCorners(_ p: [V3]) -> [Int] {
        guard p.count == 4 else { return Array(p.indices) }
        func crosses(_ base1: V3, _ base2: V3, _ top: V3, _ check: V3) -> Bool {
            let line = base2 - base1
            let size = simd_dot(line, line)
            let closest = size == 0 ? base1 : base1 + line * (simd_dot(top - base1, line) / size)
            return simd_dot(check - base2, closest - top) > 0
        }
        if crosses(p[1], p[2], p[0], p[3]) { return [2, 0, 1, 3] }
        if crosses(p[0], p[1], p[2], p[3]) { return [0, 2, 1, 3] }
        return [0, 1, 2, 3]
    }
}

// MARK: - Spline

struct SplinePoint {
    var key = shortKey(4)
    var position: V3
}

struct SplineHandle {
    var key = shortKey(8)
    var control1: SplinePoint
    var joint: SplinePoint
    var control2: SplinePoint
    var tilt = 0.0
    var size = 1.0

    /// 0 es el control de entrada, 1 la unión y 2 el control de salida.
    subscript(part: Int) -> V3 {
        get { part == 0 ? control1.position : part == 1 ? joint.position : control2.position }
        set {
            switch part {
            case 0: control1.position = newValue
            case 1: joint.position = newValue
            default: control2.position = newValue
            }
        }
    }
}

struct SplineCurve {
    var key = shortKey(4)
    var start: Int
    var end: Int
}

struct Spline {
    enum UVMode: String, CaseIterable {
        case lengthAccurate = "length_accurate"
        case uniform
        case perSegment = "per_segment"
    }

    var handles: [SplineHandle] = []
    var curves: [SplineCurve] = []
    var texture = TextureRef.unset
    var radialResolution = 6
    var tubularResolution = 12
    var radiusMultiplier = 1.0
    var drawsMesh = true
    var uvMode = UVMode.lengthAccurate
    var smooth = false
    var displaySpace = false
    var cyclic = false
    var renderOrder = RenderOrder.normal

    /// Spline inicial en zigzag, la misma que crea Blockbench.
    static var starter: Spline {
        let rows: [(V3, V3, V3)] = [
            (V3(8, 0, 4), V3(8, 0.5, 0), V3(8, 1, -4)), (V3(4, 2, -4), V3(4, 2.5, 0), V3(4, 3, 4)),
            (V3(0, 4, 4), V3(0, 4.5, 0), V3(0, 5, -4)), (V3(-4, 6, -4), V3(-4, 6.5, 0), V3(-4, 7, 4)),
            (V3(-8, 8, 4), V3(-8, 8.5, 0), V3(-8, 9, -4)),
        ]
        var spline = Spline()
        spline.handles = rows.map {
            SplineHandle(control1: SplinePoint(position: $0.0), joint: SplinePoint(position: $0.1), control2: SplinePoint(position: $0.2))
        }
        spline.curves = (0..<4).map { SplineCurve(start: $0, end: $0 + 1) }
        return spline
    }

    static func bezier(_ t: Double, _ a: V3, _ b: V3, _ c: V3, _ d: V3) -> (point: V3, tangent: V3) {
        let s = 1 - t
        let edge = a * (s * s * s) + d * (t * t * t)
        let inner = b * (3 * s * s * t) + c * (3 * s * t * t)
        let tangent = (b - a) * (3 * s * s) + (c - b) * (6 * s * t) + (d - c) * (3 * t * t)
        return (edge + inner, tangent.normalizedOrZero)
    }

    func evaluate(_ curve: SplineCurve, _ t: Double) -> (point: V3, tangent: V3) {
        let a = handles[curve.start], b = handles[curve.end]
        return Spline.bezier(t, a.joint.position, a.control2.position, b.control1.position, b.joint.position)
    }

    struct Path {
        var points: [V3] = [], tangents: [V3] = [], normals: [V3] = []
        var sizes: [Double] = [], connected: [Bool] = [], distances: [Double] = []
        var length = 0.0
    }

    private static func normal(tangent: V3, up: V3?) -> V3 {
        let reference = up ?? (abs(tangent.y) > 0.99999 ? V3.unitX : V3.unitY)
        let side = simd_cross(tangent, reference).normalizedOrZero
        return simd_cross(side, tangent).normalizedOrZero
    }

    /// Puntos del recorrido con su orientación, incluyendo el tramo de cierre si es cíclica.
    func path() -> Path {
        var path = Path()
        let segments = max(1, tubularResolution)
        let keepDoubles = uvMode == .perSegment
        var lastTangent = V3.zero, lastNormal: V3?
        var previousEnd: Int?

        func tilted(_ normal: V3, _ tangent: V3, _ tilt: Double) -> V3 {
            tilt == 0 ? normal : Quat(angle: radians(tilt), axis: tangent).act(normal)
        }

        func append(_ point: V3, _ tangent: V3, _ normal: V3, _ size: Double, _ connected: Bool) {
            path.points.append(point)
            path.tangents.append(tangent)
            path.normals.append(normal)
            path.sizes.append(size)
            path.connected.append(connected)
        }

        for curve in curves where handles.indices.contains(curve.start) && handles.indices.contains(curve.end) {
            let a = handles[curve.start], b = handles[curve.end]
            let joined = previousEnd.map { $0 == curve.start } ?? true
            for step in 0...segments {
                let t = Double(step) / Double(segments)
                let tilt = lerp(a.tilt, b.tilt, t)
                let sample = evaluate(curve, t)
                var tangent = sample.tangent
                var normal = Spline.normal(tangent: tangent, up: lastNormal)
                if step == 0, joined, previousEnd != nil, !path.points.isEmpty {
                    // Promedia la unión entre dos tramos para que el tubo no se quiebre.
                    tangent = (tangent + lastTangent).normalizedOrZero
                    normal = (normal + (lastNormal ?? normal)).normalizedOrZero
                    path.tangents[path.tangents.count - 1] = tangent
                    path.normals[path.normals.count - 1] = tilted(normal, tangent, tilt)
                    (lastTangent, lastNormal) = (tangent, normal)
                    if !keepDoubles { continue }
                }
                append(sample.point, tangent, tilted(normal, tangent, tilt), lerp(a.size, b.size, t), step == 0 ? joined : true)
                (lastTangent, lastNormal) = (tangent, normal)
            }
            previousEnd = curve.end
        }

        if cyclic, handles.count > 1, let first = handles.first, let last = handles.last, path.points.count > 1 {
            let startNormal = path.normals[0], endNormal = path.normals[path.normals.count - 1]
            for step in 1...segments {
                let t = Double(step) / Double(segments)
                let (point, tangent) = Spline.bezier(t, last.joint.position, last.control2.position, first.control1.position, first.joint.position)
                let up = (endNormal * (1 - t) + startNormal * t).normalizedOrZero
                var normal = Spline.normal(tangent: tangent, up: up), direction = tangent
                if step == segments {
                    direction = (path.tangents[0] + tangent).normalizedOrZero
                    normal = (startNormal + normal).normalizedOrZero
                    path.tangents[0] = direction
                    path.normals[0] = normal
                }
                append(point, direction, normal, lerp(last.size, first.size, t), true)
            }
        }

        for i in path.points.indices {
            if i > 0 { path.length += (path.points[i] - path.points[i - 1]).length }
            path.distances.append(path.length)
        }
        return path
    }

    /// Tubo como malla de cuadriláteros. Las UV van de 0 a 1.
    struct Tube {
        var points: [V3] = [], normals: [V3] = [], uvs: [V2] = []
        var quads: [SIMD4<Int32>] = []
    }

    func tube() -> Tube {
        let path = path()
        var tube = Tube()
        guard path.points.count > 1 else { return tube }
        let radial = max(3, radialResolution), rings = path.points.count
        let segments = max(1, tubularResolution)
        for ring in 0..<rings {
            let normal = path.normals[ring], side = simd_cross(path.tangents[ring], normal).normalizedOrZero
            let u: Double
            switch uvMode {
            case .lengthAccurate: u = path.length > 0 ? path.distances[ring] / path.length : 0
            case .uniform: u = Double(ring) / Double(rings - 1)
            case .perSegment: u = Double(ring % (segments + 1)) / Double(segments)
            }
            for step in 0...radial {
                let angle = Double(step) / Double(radial) * 2 * .pi
                let direction = normal * -cos(angle) + side * sin(angle)
                tube.points.append(path.points[ring] + direction * (radiusMultiplier * path.sizes[ring]))
                tube.normals.append(direction)
                tube.uvs.append(V2(u, Double(step) / Double(radial)))
            }
        }
        let stride = radial + 1
        for ring in 1..<rings where path.connected[ring] {
            for step in 1...radial {
                tube.quads.append(SIMD4(Int32(stride * (ring - 1) + step - 1), Int32(stride * ring + step - 1),
                                        Int32(stride * ring + step), Int32(stride * (ring - 1) + step)))
            }
        }
        return tube
    }
}

// MARK: - Otros elementos

struct Billboard {
    enum Facing: String, CaseIterable {
        case lookAt = "lookat"
        case lookAtY = "lookat_y"
        case rotate
        case rotateY = "rotate_y"
    }

    var size = V2(2, 2)
    var offset = V2.zero
    var facing = Facing.lookAt
    var face = CubeFace()

    var corners: [V3] {
        let h = size / 2
        return [V3(offset.x - h.x, offset.y + h.y, 0), V3(offset.x + h.x, offset.y + h.y, 0),
                V3(offset.x - h.x, offset.y - h.y, 0), V3(offset.x + h.x, offset.y - h.y, 0)]
    }
}

struct CollisionBox {
    var from = V3.zero
    var to = V3(2, 2, 2)
    var functions: [String] = []
}

struct IKTarget {
    var target = ""
    var source = ""
    var pole = ""
    var lockTargetRotation = false
}

struct Bone {
    var length = 8.0
    var width = 2.0
    var connected = false
    /// Clave: 6 primeros caracteres del uuid de la malla, dos puntos y clave del vértice.
    var weights: [String: Double] = [:]

    static func weightKey(mesh: NodeID, vertex: String) -> String { "\(mesh.prefix(6)):\(vertex)" }
}

// MARK: - Nodo

/// Elemento del outliner. Es un valor: copiar el proyecto entero para el historial es barato.
struct Node {
    let id: NodeID
    var kind: NodeKind
    var name: String
    var parent: NodeID?
    var children: [NodeID] = []
    var isOpen = false
    var visible = true
    var locked = false
    var exports = true
    var allowsMirror = true
    var color = 0
    /// Punto de pivote, o posición en localizadores, objetos nulos y billboards.
    var origin = V3.zero
    var rotation = V3.zero

    var cube: Cube?
    var mesh: Mesh?
    var spline: Spline?
    var billboard: Billboard?
    var box: CollisionBox?
    var ik: IKTarget?
    var bone: Bone?

    /// Claves del archivo que BlockPixel no interpreta; se vuelven a escribir tal cual.
    var extra = JSONObject()
    /// Cambia con cada edición; el visor lo usa para saber qué regenerar.
    var stamp: UInt64 = 0

    init(_ kind: NodeKind, name: String? = nil, id: NodeID = newUUID()) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.rawValue
        color = Int.random(in: 0..<MarkerColor.all.count)
        switch kind {
        case .cube: cube = Cube()
        case .mesh: mesh = Mesh()
        case .spline: spline = .starter
        case .billboard: billboard = Billboard()
        case .boundingBox: box = CollisionBox()
        case .nullObject: ik = IKTarget()
        case .armatureBone: bone = Bone()
        case .group, .locator, .armature: break
        }
    }

    /// En los archivos de Blockbench las mallas y splines giran en orden XYZ, y el resto en ZYX.
    private var usesXYZ: Bool { mesh != nil || spline != nil }

    /// Rotación del nodo, sumándole `offset` grados a sus ángulos.
    func orientation(adding offset: V3 = .zero) -> Quat { usesXYZ ? Quat(eulerXYZ: rotation + offset) : Quat(eulerZYX: rotation + offset) }

    /// Ángulos que dan una rotación en el orden de este nodo, sin saltos respecto de los actuales.
    func angles(of orientation: Quat) -> V3 { usesXYZ ? orientation.eulerXYZ(near: rotation) : orientation.eulerZYX(near: rotation) }

    /// Puntos que delimitan el elemento, relativos a su origen.
    var localPoints: [V3] {
        if let cube {
            let (a, b) = cube.inflated
            return (0..<8).map { V3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) - origin }
        }
        if let mesh { return mesh.points.isEmpty ? [.zero] : mesh.points }
        if let spline { return spline.handles.map(\.joint.position) }
        if let billboard { return billboard.corners }
        if let box { return [box.from, box.to] }
        if let bone { return [.zero, V3(0, bone.length, 0)] }
        return [.zero]
    }
}

struct MarkerColor {
    let id: String
    let pastel: Pixel
    let standard: Pixel

    static let all: [MarkerColor] = [
        ("light_blue", "A2EBFF", "58C0FF"), ("yellow", "FFF899", "F4D714"), ("orange", "F1BB75", "EC9218"),
        ("red", "FF9B97", "FA565D"), ("purple", "C5A6E8", "B55AF8"), ("blue", "A6C8FF", "4D89FF"),
        ("green", "7BFFA3", "00CE71"), ("lime", "BDFFA6", "AFFF62"), ("pink", "FFA5D5", "F96BC5"),
        ("silver", "E0E9FB", "C7D5F6"),
    ].map { MarkerColor(id: $0.0, pastel: Pixel(hex: $0.1)!, standard: Pixel(hex: $0.2)!) }

    static subscript(index: Int) -> MarkerColor { all[((index % all.count) + all.count) % all.count] }
}
