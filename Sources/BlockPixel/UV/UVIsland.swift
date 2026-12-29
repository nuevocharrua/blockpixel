import Foundation
import simd

/// Cara de cualquier elemento. En los cubos `face` es `Side.rawValue`, en las mallas el
/// índice en `mesh.faces` y en los billboards siempre 0.
struct UVFaceID: Hashable {
    var node: NodeID
    var face: Int
}

/// Esquina UV de una cara. En las mallas `corner` sigue a `MeshFace.vertex`; en cubos y
/// billboards, a `CubeFace.corners`.
struct UVCornerID: Hashable {
    var node: NodeID
    var face: Int
    var corner: Int

    var faceID: UVFaceID { UVFaceID(node: node, face: face) }
}

struct UVRect: Equatable {
    var low = V2(repeating: .infinity)
    var high = V2(repeating: -.infinity)

    init() {}
    init(low: V2, high: V2) { (self.low, self.high) = (low, high) }
    init(_ points: some Sequence<V2>) { for point in points { add(point) } }

    var isEmpty: Bool { low.x > high.x }
    var size: V2 { isEmpty ? .zero : high - low }
    var center: V2 { isEmpty ? .zero : (low + high) / 2 }

    mutating func add(_ point: V2) {
        low = simd_min(low, point)
        high = simd_max(high, point)
    }
}

struct UVIsland {
    var faces: [UVFaceID]
    /// Contorno de cada cara, paralelo a `faces`.
    var polygons: [[V2]]
    /// En un cubo con Box UV es la plantilla completa.
    var bounds: UVRect
    var isBoxUV: Bool
}

struct UnionFind {
    private var parent: [Int]

    init(_ count: Int) { parent = Array(0..<count) }

    mutating func root(_ i: Int) -> Int {
        var i = i
        while parent[i] != i {
            parent[i] = parent[parent[i]]
            i = parent[i]
        }
        return i
    }

    /// Conserva la raíz menor para que el orden de los grupos sea estable.
    @discardableResult
    mutating func join(_ a: Int, _ b: Int) -> Bool {
        let a = root(a), b = root(b)
        if a == b { return false }
        parent[max(a, b)] = min(a, b)
        return true
    }

    /// Número de grupo de cada elemento, en orden de aparición.
    mutating func labels() -> (labels: [Int], count: Int) {
        var number = [Int](repeating: -1, count: parent.count), count = 0
        let labels = parent.indices.map { i -> Int in
            let r = root(i)
            if number[r] < 0 { number[r] = count; count += 1 }
            return number[r]
        }
        return (labels, count)
    }

    mutating func groups() -> [[Int]] {
        let (labels, count) = labels()
        var result = [[Int]](repeating: [], count: count)
        for (i, label) in labels.enumerated() { result[label].append(i) }
        return result
    }
}

// MARK: - Hoja de trabajo

/// Copia plana de las caras elegidas, con las esquinas en orden de contorno. Las
/// herramientas cambian `uv` y `write` lo lleva al proyecto respetando lo que cada
/// elemento puede representar.
struct UVSheet {
    enum Shape { case polygon, rectangle, box }

    struct Face {
        let id: UVFaceID
        let texture: TextureRef
        let shape: Shape
        let first: Int
        let count: Int

        var corners: Range<Int> { first..<(first + count) }
    }

    /// Orden de contorno de las esquinas de `CubeFace.corners`.
    static let contour = [0, 2, 3, 1]

    private(set) var faces: [Face] = []
    var uv: [V2] = []
    private(set) var original: [V2] = []
    private(set) var points: [V3] = []
    /// Vértice 3D de cada esquina, único en toda la hoja.
    private(set) var vertices: [Int] = []
    /// Cara a la que pertenece cada esquina.
    private(set) var owner: [Int] = []
    /// Marcas de costura por arista, con los vértices de la hoja.
    private(set) var seams: [Edge: Seam] = [:]
    /// Rectángulo de la plantilla de cada cubo con Box UV.
    private(set) var templates: [NodeID: UVRect] = [:]
    private var vertexCount = 0

    /// Con `drawnOnly` deja afuera las caras que no se ven.
    init(_ project: Project, _ selection: Set<UVFaceID>, drawnOnly: Bool = false) {
        var chosen: [NodeID: [Int]] = [:]
        for id in selection { chosen[id.node, default: []].append(id.face) }
        guard !chosen.isEmpty else { return }
        for id in project.ordered {
            guard let list = chosen[id]?.sorted(), let node = project[id] else { continue }
            if let mesh = node.mesh { add(mesh, id, list, drawnOnly) }
            if let cube = node.cube { add(cube, id, list, drawnOnly) }
            if let billboard = node.billboard, list.contains(0), !(drawnOnly && billboard.face.texture == .none) {
                add(billboard.face, UVFaceID(node: id, face: 0), .rectangle, billboard.corners, [0, 1, 2, 3])
                vertexCount += 4
            }
        }
        original = uv
    }

    private mutating func add(_ mesh: Mesh, _ node: NodeID, _ list: [Int], _ drawnOnly: Bool) {
        for f in list where mesh.faces.indices.contains(f) {
            let face = mesh.faces[f]
            guard face.count >= 3, !(drawnOnly && face.texture == .none) else { continue }
            faces.append(Face(id: UVFaceID(node: node, face: f), texture: face.texture, shape: .polygon, first: uv.count, count: face.count))
            for c in 0..<face.count {
                let value = face.uv(c), point = mesh.points[face.vertex(c)]
                uv.append(value.x.isFinite && value.y.isFinite ? value : .zero)
                points.append(point.isFinite ? point : .zero)
                vertices.append(vertexCount + face.vertex(c))
                owner.append(faces.count - 1)
            }
        }
        for (edge, seam) in mesh.seams { seams[Edge(edge.a + vertexCount, edge.b + vertexCount)] = seam }
        vertexCount += mesh.points.count
    }

    private mutating func add(_ cube: Cube, _ node: NodeID, _ list: [Int], _ drawnOnly: Bool) {
        // La Box UV se mueve entera, aunque se haya elegido una sola cara.
        let sides = cube.boxUV ? Side.allCases : list.compactMap(Side.init(rawValue:))
        for side in sides {
            let face = cube[side]
            if face.texture == .none ? (drawnOnly || cube.boxUV) : (drawnOnly && !face.enabled && !cube.boxUV) { continue }
            let vertices = [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)].map { u, v -> Int in
                let p = Cube.point(side, u, v, from: .zero, to: V3(1, 1, 1))
                return Int(p.x) + Int(p.y) * 2 + Int(p.z) * 4
            }
            add(face, UVFaceID(node: node, face: side.rawValue), cube.boxUV ? .box : .rectangle, cube.corners(side), vertices)
        }
        if cube.boxUV { templates[node] = UVRect(low: cube.uvOffset, high: cube.uvOffset + cube.boxUVSize) }
        vertexCount += 8
    }

    private mutating func add(_ face: CubeFace, _ id: UVFaceID, _ shape: Shape, _ corners: [V3], _ list: [Int]) {
        faces.append(Face(id: id, texture: face.texture, shape: shape, first: uv.count, count: 4))
        let values = face.corners
        for c in UVSheet.contour {
            uv.append(values[c])
            points.append(corners[c])
            vertices.append(vertexCount + list[c])
            owner.append(faces.count - 1)
        }
    }

    // MARK: Consultas

    func next(_ corner: Int) -> Int {
        let face = faces[owner[corner]]
        return corner + 1 == face.first + face.count ? face.first : corner + 1
    }

    /// Índice de la esquina como la nombra `UVCornerID`.
    func cornerID(_ corner: Int) -> UVCornerID {
        let face = faces[owner[corner]], c = corner - face.first
        return UVCornerID(node: face.id.node, face: face.id.face, corner: face.shape == .polygon ? c : UVSheet.contour[c])
    }

    func corners(_ list: [Int]) -> [Int] { list.flatMap { faces[$0].corners } }

    func polygon(_ face: Int) -> [V2] { Array(uv[faces[face].corners]) }

    /// Zona que ocupan las caras, con la plantilla entera en la Box UV.
    func bounds(_ list: [Int]) -> UVRect {
        var rect = UVRect()
        for f in list {
            let face = faces[f]
            for c in face.corners { rect.add(uv[c]) }
            if face.shape == .box, let template = templates[face.id.node] {
                let moved = uv[face.first] - original[face.first]
                rect.add(template.low + moved)
                rect.add(template.high + moved)
            }
        }
        return rect
    }

    /// Doble del área con signo. Negativa si la cara no está espejada, porque V crece hacia abajo.
    func signedArea(_ face: Int) -> Double {
        let range = faces[face].corners
        return range.reduce(0) { sum, c in
            let a = uv[c] - uv[range.lowerBound], b = uv[next(c)] - uv[range.lowerBound]
            return sum + a.x * b.y - a.y * b.x
        }
    }

    func area(_ face: Int) -> Double {
        let range = faces[face].corners
        return range.reduce(V3.zero) { $0 + simd_cross(points[$1] - points[range.lowerBound], points[next($1)] - points[range.lowerBound]) }.length / 2
    }

    /// Recorre las aristas con las esquinas donde empieza cada cara que la usa.
    func forEachEdge(_ body: (ArraySlice<Int>) -> Void) {
        var halves: [(key: UInt64, corner: Int)] = []
        halves.reserveCapacity(uv.count)
        for corner in uv.indices {
            let a = vertices[corner], b = vertices[next(corner)]
            if a != b { halves.append((UInt64(min(a, b)) << 32 | UInt64(max(a, b)), corner)) }
        }
        halves.sort { $0.key == $1.key ? $0.corner < $1.corner : $0.key < $1.key }
        let corners = halves.map(\.corner)
        var i = 0
        while i < halves.count {
            var end = i + 1
            while end < halves.count, halves[end].key == halves[i].key { end += 1 }
            body(corners[i..<end])
            i = end
        }
    }

    func isSameDirection(_ a: Int, _ b: Int) -> Bool { vertices[a] == vertices[b] }

    /// La arista está en el mismo lugar de la textura para las dos caras.
    func isConnected(_ a: Int, _ b: Int, distance: Double = 0.01, atBothEnds: Bool = true) -> Bool {
        guard faces[owner[a]].texture == faces[owner[b]].texture else { return false }
        let (a0, a1) = (uv[a], uv[next(a)])
        let (b0, b1) = isSameDirection(a, b) ? (uv[b], uv[next(b)]) : (uv[next(b)], uv[b])
        let first = simd_distance(a0, b0) <= distance, second = simd_distance(a1, b1) <= distance
        return atBothEnds ? first && second : first || second
    }

    /// Caras agrupadas por islas.
    func islands() -> [[Int]] {
        var sets = UnionFind(faces.count)
        forEachEdge { group in
            for (i, a) in group.enumerated() { for b in group.dropFirst(i + 1) where isConnected(a, b) { sets.join(owner[a], owner[b]) } }
        }
        var i = 1
        while i < faces.count {
            if faces[i].shape == .box, faces[i].id.node == faces[i - 1].id.node { sets.join(i, i - 1) }
            i += 1
        }
        return sets.groups()
    }

    /// Llama a `body` con cada par de caras que se pisan en la misma textura. `skip` evita
    /// comparar pares que ya no interesan.
    func forEachOverlap(tolerance: Double, skip: (Int, Int) -> Bool, _ body: (Int, Int) -> Void) {
        UVTools.forEachOverlap(faces.indices.map(polygon), tolerance: tolerance, skip: { i, j in
            let a = faces[i], b = faces[j]
            return a.texture != b.texture || (a.shape == .box && a.id.node == b.id.node) || skip(i, j)
        }, body)
    }

    // MARK: Escritura

    /// Escribe las esquinas que cambiaron. Un cubo conserva su rectángulo: se queda con el más parecido.
    func write(to project: inout Project) {
        var i = 0
        while i < faces.count {
            let id = faces[i].id.node
            var end = i + 1
            while end < faces.count, faces[end].id.node == id { end += 1 }
            let changed = (i..<end).filter { faces[$0].corners.contains { uv[$0] != original[$0] } }
            if !changed.isEmpty { project.edit(id) { store(changed, in: &$0) } }
            i = end
        }
    }

    private func clean(_ corner: Int) -> V2 {
        let value = uv[corner]
        return value.x.isFinite && value.y.isFinite ? roundTo(value, 6) : original[corner]
    }

    private func store(_ list: [Int], in node: inout Node) {
        for i in list {
            let face = faces[i]
            switch face.shape {
            case .polygon:
                for c in 0..<face.count { node.mesh!.faces[face.id.face].uv(c, set: clean(face.first + c)) }
            case .rectangle where node.cube != nil:
                node.cube!.faces[face.id.face] = fitted(node.cube!.faces[face.id.face], i)
                node.cube!.autoUV = 0
            case .rectangle:
                node.billboard!.face = fitted(node.billboard!.face, i)
            case .box:
                guard i == list[0] else { continue }
                node.cube!.uvOffset += clean(face.first) - original[face.first]
                node.cube!.applyBoxUV()
            }
        }
    }

    private func fitted(_ face: CubeFace, _ index: Int) -> CubeFace {
        let range = faces[index].corners
        var target = [V2](repeating: .zero, count: 4), result = face
        for (k, c) in range.enumerated() { target[UVSheet.contour[k]] = clean(c) }
        let moved = range.enumerated().filter { uv[$0.element] != original[$0.element] }.map { UVSheet.contour[$0.offset] }

        if moved.count < 4 {
            // Cada esquina arrastra los dos lados del rectángulo que la forman.
            var sides = [SIMD2(0, 1), SIMD2(2, 1), SIMD2(0, 3), SIMD2(2, 3)]
            for _ in 0..<((face.rotation / 90) & 3) { sides = [sides[2], sides[0], sides[3], sides[1]] }
            for axis in 0..<2 {
                for side in [axis, axis + 2] {
                    let values = moved.filter { sides[$0][axis] == side }.map { target[$0][axis] }
                    if !values.isEmpty { result.uv[side] = values.reduce(0, +) / Double(values.count) }
                }
            }
            return result
        }
        // Primero el giro y el espejado que ya tenía; después, sin espejar.
        var options = [(turn: 0, flip: (face.uv.x > face.uv.z ? 1 : 0) + (face.uv.y > face.uv.w ? 2 : 0))]
        for flip in 0..<4 { for turn in 0..<4 { options.append((turn, flip)) } }
        let box = UVRect(target)
        var best = Double.infinity
        for (turn, flip) in options {
            var option = face
            option.rotation = (face.rotation + turn * 90) % 360
            option.uv = V4(flip & 1 == 0 ? box.low.x : box.high.x, flip & 2 == 0 ? box.low.y : box.high.y,
                           flip & 1 == 0 ? box.high.x : box.low.x, flip & 2 == 0 ? box.high.y : box.low.y)
            let error = zip(option.corners, target).reduce(0) { $0 + simd_distance_squared($1.0, $1.1) }
            if error < best - 1e-9 { (best, result) = (error, option) }
        }
        return result
    }
}

// MARK: - Consultas públicas

enum UVTools {
    /// Islas conectadas en la textura: caras que comparten una arista con las mismas UV.
    static func islands(_ project: Project, _ faces: Set<UVFaceID>) -> [UVIsland] {
        let sheet = UVSheet(project, faces)
        return sheet.islands().map { list in
            UVIsland(faces: list.map { sheet.faces[$0].id }, polygons: list.map { sheet.polygon($0) }, bounds: sheet.bounds(list),
                     isBoxUV: sheet.faces[list[0]].shape == .box)
        }
    }

    /// Todas las caras con UV editable de los elementos indicados.
    static func allFaces(_ project: Project, _ nodes: some Sequence<NodeID>) -> Set<UVFaceID> {
        var result = Set<UVFaceID>()
        for id in nodes {
            guard let node = project[id] else { continue }
            let count = node.mesh?.faces.count ?? (node.cube != nil ? 6 : node.billboard != nil ? 1 : 0)
            for face in 0..<count { result.insert(UVFaceID(node: id, face: face)) }
        }
        return result
    }

    /// Caras que pisan a otra de la selección en la misma textura.
    static func overlapping(_ project: Project, _ faces: Set<UVFaceID>, tolerance: Double = 0.01) -> Set<UVFaceID> {
        let sheet = UVSheet(project, faces)
        var marked = [Bool](repeating: false, count: sheet.faces.count)
        sheet.forEachOverlap(tolerance: tolerance, skip: { marked[$0] && marked[$1] }) { marked[$0] = true; marked[$1] = true }
        return Set(marked.indices.filter { marked[$0] }.map { sheet.faces[$0].id })
    }

    /// Caras espejadas en la textura.
    static func flipped(_ project: Project, _ faces: Set<UVFaceID>) -> Set<UVFaceID> {
        let sheet = UVSheet(project, faces)
        return Set(sheet.faces.indices.filter { sheet.signedArea($0) > 1e-9 }.map { sheet.faces[$0].id })
    }

    /// Caras con alguna esquina fuera de la textura.
    static func outOfBounds(_ project: Project, _ faces: Set<UVFaceID>, tolerance: Double = 1e-4) -> Set<UVFaceID> {
        let sheet = UVSheet(project, faces), sizes = areaSizes(project, sheet)
        return Set(sheet.faces.filter { face in
            let size = sizes[face.texture]!
            return face.corners.contains { sheet.uv[$0].min() < -tolerance || (sheet.uv[$0] - size).max() > tolerance }
        }.map(\.id))
    }

    /// Tamaño UV de cada textura usada en la hoja.
    static func areaSizes(_ project: Project, _ sheet: UVSheet) -> [TextureRef: V2] {
        var result: [TextureRef: V2] = [:]
        for face in sheet.faces where result[face.texture] == nil { result[face.texture] = project.uvSize(for: face.texture) }
        return result
    }

    enum StretchKind { case combined, angle, area }

    /// Deformación de cada cara, de 0 (ninguna) a 1. El área se compara con la densidad media de la selección.
    static func stretch(_ project: Project, _ faces: Set<UVFaceID>, kind: StretchKind = .combined) -> [UVFaceID: Double] {
        let sheet = UVSheet(project, faces)
        let total = sheet.faces.indices.reduce(V2.zero) { $0 + V2(sheet.area($1), abs(sheet.signedArea($1)) / 2) }
        let density = total.x > 1e-12 ? (total.y / total.x).squareRoot() : 0
        var result: [UVFaceID: Double] = [:]
        for (i, face) in sheet.faces.enumerated() {
            guard density > 1e-9, let d = distortion(sheet, i) else {
                // Sin área en el modelo no hay nada que deformar; sin área en la textura es el peor caso.
                result[face.id] = sheet.area(i) > 1e-12 ? 1 : 0
                continue
            }
            let angle = 1 - abs(d.low) / d.high
            let ratio = d.high * abs(d.low) / (density * density)
            let area = ratio > 0 ? 1 - min(ratio, 1 / ratio).squareRoot() : 1
            result[face.id] = kind == .angle ? angle : kind == .area ? area : max(angle, area)
        }
        return result
    }

    /// Mayor y menor estiramiento de la cara al pasar del modelo a la textura, en unidades UV
    /// por unidad del modelo. `low` es negativo si está espejada; nil si no tiene área.
    static func distortion(_ sheet: UVSheet, _ face: Int) -> (high: Double, low: Double)? {
        let range = sheet.faces[face].corners
        let points = Array(sheet.points[range]), uv = sheet.uv[range].map { V2($0.x, -$0.y) }
        var high = 0.0, low = Double.infinity
        for t in triangles(points) {
            guard let reference = FlatTriangle(points[t.a], points[t.b], points[t.c]) else { continue }
            let s = reference.singularValues(uv[t.a], uv[t.b], uv[t.c])
            high = max(high, s.high)
            low = min(low, s.low)
        }
        return high > 0 ? (high, low) : nil
    }

    // MARK: Geometría

    /// Triángulos de una cara. Un cuadrilátero convexo usa las dos diagonales a medio peso
    /// para que el resultado no dependa de cuál se elija.
    static func triangles(_ p: [V3]) -> [(a: Int, b: Int, c: Int, weight: Double)] {
        guard p.count == 4 else { return [(0, 1, 2, 1)] }
        let normal = simd_cross(p[2] - p[0], p[3] - p[1])
        func side(_ a: Int, _ b: Int, _ c: Int) -> Double { simd_dot(simd_cross(p[b] - p[a], p[c] - p[a]), normal) }
        let limit = simd_length_squared(normal) * 1e-6
        let first = side(0, 1, 2) > limit && side(0, 2, 3) > limit, second = side(1, 2, 3) > limit && side(1, 3, 0) > limit
        if first == second { return [(0, 1, 2, 0.5), (0, 2, 3, 0.5), (1, 2, 3, 0.5), (1, 3, 0, 0.5)] }
        return first ? [(0, 1, 2, 1), (0, 2, 3, 1)] : [(1, 2, 3, 1), (1, 3, 0, 1)]
    }

    /// El polígono si es convexo; si no, partido en triángulos.
    static func convexParts(_ p: [V2]) -> [[V2]] {
        guard p.count == 4 else { return [p] }
        let turns = (0..<4).map { cross2(p[$0], p[($0 + 1) % 4], p[($0 + 2) % 4]) }
        if turns.allSatisfy({ $0 >= -1e-9 }) || turns.allSatisfy({ $0 <= 1e-9 }) { return [p] }
        // La diagonal que sale del vértice entrante.
        let total = turns.reduce(0, +)
        let inner = (turns.firstIndex { $0 * total < 0 } ?? 0) + 1
        return [[p[inner % 4], p[(inner + 1) % 4], p[(inner + 2) % 4]], [p[inner % 4], p[(inner + 2) % 4], p[(inner + 3) % 4]]]
    }

    /// Busca los pares de polígonos que se pisan, con una grilla para no compararlos todos.
    static func forEachOverlap(_ polygons: [[V2]], tolerance: Double, skip: (Int, Int) -> Bool = { _, _ in false }, _ body: (Int, Int) -> Void) {
        let boxes = polygons.map { UVRect($0) }
        let used = boxes.indices.filter { boxes[$0].size.min() > tolerance }
        guard used.count > 1 else { return }
        var extent = UVRect()
        for i in used { extent.add(boxes[i].low); extent.add(boxes[i].high) }
        // El segundo límite evita que una cara enorme llene la grilla de copias.
        let side = max(used.reduce(0) { $0 + boxes[$1].size.max() } / Double(used.count), extent.size.max() / 256)
        var grid: [SIMD2<Int32>: [Int]] = [:]
        let pieces = polygons.map(convexParts)
        for i in used {
            let a = ((boxes[i].low - extent.low) / side).rounded(.down), b = ((boxes[i].high - extent.low) / side).rounded(.down)
            for y in Int32(a.y)...Int32(b.y) {
                for x in Int32(a.x)...Int32(b.x) {
                    let cell = SIMD2(x, y)
                    for j in grid[cell] ?? [] where !skip(j, i) {
                        if pieces[i].contains(where: { p in pieces[j].contains { overlap(p, $0, tolerance: tolerance) } }) { body(j, i) }
                    }
                    grid[cell, default: []].append(i)
                }
            }
        }
    }

    /// Dos polígonos convexos se pisan más que `tolerance` en todas las direcciones.
    static func overlap(_ a: [V2], _ b: [V2], tolerance: Double) -> Bool {
        for polygon in [a, b] {
            for i in polygon.indices {
                let edge = polygon[(i + 1) % polygon.count] - polygon[i], size = simd_length(edge)
                if size < 1e-12 { continue }
                let axis = edge.perpendicular / size
                var lowA = Double.infinity, highA = -Double.infinity, lowB = lowA, highB = highA
                for p in a { let d = simd_dot(p, axis); lowA = min(lowA, d); highA = max(highA, d) }
                for p in b { let d = simd_dot(p, axis); lowB = min(lowB, d); highB = max(highB, d) }
                if min(highA, highB) - max(lowA, lowB) <= tolerance { return false }
            }
        }
        return true
    }
}

/// Triángulo del modelo apoyado en el plano, con los gradientes de sus funciones de base.
struct FlatTriangle {
    let area: Double
    let gradients: (V2, V2, V2)

    /// Con `minimum` mayor que cero, un triángulo degenerado se trata como uno muy fino.
    init?(_ a: V3, _ b: V3, _ c: V3, minimum: Double = 0) {
        let length = simd_distance(a, b), base = max(length, minimum)
        guard base > 1e-9 else { return nil }
        let axis = length > 1e-12 ? (b - a) / length : .zero
        let along = simd_dot(c - a, axis)
        let height = max((c - a - axis * along).length, minimum)
        guard height > 1e-9 * base else { return nil }
        area = base * height / 2
        let p = [V2.zero, V2(base, 0), V2(along, height)], scale = 1 / (2 * area)
        gradients = ((p[2] - p[1]).perpendicular * scale, (p[0] - p[2]).perpendicular * scale, (p[1] - p[0]).perpendicular * scale)
    }

    func jacobian(_ a: V2, _ b: V2, _ c: V2) -> simd_double2x2 {
        let (g0, g1, g2) = gradients
        return simd_double2x2(columns: (a * g0.x + b * g1.x + c * g2.x, a * g0.y + b * g1.y + c * g2.y))
    }

    /// `low` es negativo si el triángulo queda dado vuelta.
    func singularValues(_ a: V2, _ b: V2, _ c: V2) -> (high: Double, low: Double) {
        let j = jacobian(a, b, c), (x, y) = j.columns
        let sum = simd_length(V2(x.x + y.y, x.y - y.x)) / 2, difference = simd_length(V2(x.x - y.y, x.y + y.x)) / 2
        return (sum + difference, sum - difference)
    }
}
