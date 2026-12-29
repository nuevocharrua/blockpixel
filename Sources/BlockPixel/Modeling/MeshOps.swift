import Foundation
import simd

/// Operaciones de modelado. Trabajan sobre valores y devuelven la nueva selección.
extension Mesh {
    // MARK: Utilidades

    private func uvBasis(_ face: MeshFace) -> (origin: V3, x: V3, y: V3) {
        let n = normal(face)
        var x = simd_cross(abs(n.y) > 0.99 ? V3.unitZ : V3.unitY, n).normalizedOrZero
        if x == .zero { x = .unitX }
        return (points[face.vertex(0)], x, simd_cross(x, n).normalizedOrZero)
    }

    /// UV por proyección sobre el propio plano, a escala 1:1 y con el rectángulo desde (0,0).
    func planarUV(_ face: MeshFace) -> [V2] {
        guard face.count >= 3 else { return Array(repeating: .zero, count: face.count) }
        let basis = uvBasis(face)
        let list = (0..<face.count).map { i -> V2 in
            let d = points[face.vertex(i)] - basis.origin
            return V2(simd_dot(d, basis.x), simd_dot(d, basis.y))
        }
        let low = list.reduce(V2(repeating: .infinity)) { simd_min($0, $1) }
        return list.map { roundTo($0 - low, 4) }
    }

    /// Agrega un polígono de cualquier cantidad de vértices, partido en caras de 3 o 4.
    @discardableResult
    mutating func addPolygon(_ vertices: [Int], uv: [V2], texture: TextureRef) -> [Int] {
        guard vertices.count > 4 else {
            guard Set(vertices).count == vertices.count, vertices.count >= 3 else { return [] }
            addFace(vertices, uv: uv, texture: texture)
            return [faces.count - 1]
        }
        // Recorte de orejas sobre el plano del polígono.
        var normal = V3.zero
        for i in vertices.indices { normal += simd_cross(points[vertices[i]], points[vertices[(i + 1) % vertices.count]]) }
        normal = normal.normalizedOrZero
        let x = simd_cross(abs(normal.y) > 0.9 ? V3.unitZ : V3.unitY, normal).normalizedOrZero, y = simd_cross(normal, x)
        let flat = vertices.map { V2(simd_dot(points[$0], x), simd_dot(points[$0], y)) }
        var ring = Array(vertices.indices), triangles: [[Int]] = []
        while ring.count > 3 {
            let ear = ring.indices.first { i in
                let a = flat[ring[(i + ring.count - 1) % ring.count]], b = flat[ring[i]], c = flat[ring[(i + 1) % ring.count]]
                guard cross2(a, b, c) > 1e-12 else { return false }
                return !ring.contains { j in
                    let p = flat[j]
                    return p != a && p != b && p != c && cross2(a, b, p) >= 0 && cross2(b, c, p) >= 0 && cross2(c, a, p) >= 0
                }
            } ?? 0
            triangles.append([ring[(ear + ring.count - 1) % ring.count], ring[ear], ring[(ear + 1) % ring.count]])
            ring.remove(at: ear)
        }
        triangles.append(ring)
        // Une pares de triángulos vecinos en cuadriláteros convexos.
        var result: [Int] = []
        while let first = triangles.popLast() {
            var merged: [Int]?
            for (k, other) in triangles.enumerated() {
                guard let i = (0..<3).first(where: { i in other.contains(first[i]) && other.contains(first[(i + 1) % 3]) }),
                      let apex = other.first(where: { !first.contains($0) }) else { continue }
                let quad = [first[i], apex, first[(i + 1) % 3], first[(i + 2) % 3]]
                guard (0..<4).allSatisfy({ cross2(flat[quad[$0]], flat[quad[($0 + 1) % 4]], flat[quad[($0 + 2) % 4]]) > 1e-9 }) else { continue }
                merged = quad
                triangles.remove(at: k)
                break
            }
            let corners = merged ?? first
            addFace(corners.map { vertices[$0] }, uv: corners.map { uv[$0] }, texture: texture)
            result.append(faces.count - 1)
        }
        return result
    }

    mutating func removeFaces(_ removed: Set<Int>) {
        guard !removed.isEmpty else { return }
        faces = faces.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
    }

    /// Vértices que tocan la selección, sea de vértices, aristas o caras.
    func affectedVertices(_ selection: MeshSelection) -> Set<Int> {
        var result = selection.vertices
        for edge in selection.edges { result.insert(edge.a); result.insert(edge.b) }
        for i in selection.faces where faces.indices.contains(i) { result.formUnion(faces[i].vertices) }
        return result
    }

    /// Aristas y caras cuyos vértices están todos en `vertices`.
    func completed(_ vertices: Set<Int>) -> MeshSelection {
        var result = MeshSelection(vertices: vertices)
        for (i, face) in faces.enumerated() {
            for edge in face.edges where vertices.contains(edge.a) && vertices.contains(edge.b) { result.edges.insert(edge) }
            if face.count >= 3, face.vertices.allSatisfy(vertices.contains) { result.faces.insert(i) }
        }
        return result
    }

    /// Caras que miran hacia los lados de un cubo.
    func selecting(sides: Set<Side>) -> MeshSelection {
        selecting(faces: Set(faces.indices.filter { face in sides.contains { simd_dot($0.normal, normal(faces[face])) > 0.99 } }))
    }

    func selecting(faces chosen: Set<Int>) -> MeshSelection {
        var result = MeshSelection(faces: chosen)
        for i in chosen {
            result.vertices.formUnion(faces[i].vertices)
            result.edges.formUnion(faces[i].edges)
        }
        return result
    }

    /// Aristas del borde de un grupo de caras, con la dirección en que las recorre su cara.
    private func boundary(of chosen: Set<Int>) -> [(a: Int, b: Int, face: Int)] {
        var uses: [Edge: Int] = [:]
        for i in chosen { for edge in faces[i].edges { uses[edge, default: 0] += 1 } }
        return chosen.sorted().flatMap { i -> [(a: Int, b: Int, face: Int)] in
            let face = faces[i]
            return (0..<face.count).compactMap { c in
                let a = face.vertex(c), b = face.vertex((c + 1) % face.count)
                return uses[Edge(a, b)] == 1 ? (a, b, i) : nil
            }
        }
    }

    // MARK: Extruir, insertar y dar grosor

    /// Extruye la selección. Con distancia 0 crea la geometría lista para arrastrar.
    /// `toward` fija una dirección para todo; `even` separa cada cara la distancia exacta, también en las esquinas.
    mutating func extrude(_ selection: MeshSelection, distance: Double, individual: Bool = false, toward: V3? = nil, even: Bool = true) -> MeshSelection {
        let chosen = selection.faces.filter { faces.indices.contains($0) && faces[$0].count >= 3 }
        if !chosen.isEmpty {
            if individual, chosen.count > 1 {
                for i in chosen.sorted() { extrudeRegion([i], distance: distance, toward: toward, even: even) }
            } else {
                extrudeRegion(chosen, distance: distance, toward: toward, even: even)
            }
            return selecting(faces: chosen)
        }
        let edges = selection.edges.isEmpty ? completed(selection.vertices).edges : selection.edges
        if !edges.isEmpty { return extrudeEdges(edges, distance: distance, toward: toward) }

        let normals = vertexNormals
        var created = Set<Int>()
        for vertex in selection.vertices.sorted() {
            let direction = toward ?? (normals[vertex] == .zero ? V3.unitY : normals[vertex])
            let new = addVertex(points[vertex] + direction * distance)
            addFace([vertex, new])
            created.insert(new)
        }
        return MeshSelection(vertices: created)
    }

    private mutating func extrudeRegion(_ chosen: Set<Int>, distance: Double, toward: V3?, even: Bool) {
        let border = boundary(of: chosen)
        let neighbours = edgeFaces
        // Una lámina suelta conserva su cara original, invertida, para quedar cerrada.
        let isLoose = border.allSatisfy { neighbours[Edge($0.a, $0.b)]!.count == 1 }
        var direction: [Int: V3] = [:]
        for i in chosen {
            let n = normal(faces[i])
            for vertex in faces[i].vertices { direction[vertex, default: .zero] += n }
        }
        var map: [Int: Int] = [:]
        for vertex in direction.keys.sorted() {
            if let toward { map[vertex] = addVertex(points[vertex] + toward * distance); continue }
            let n = direction[vertex]!.normalizedOrZero
            guard even else { map[vertex] = addVertex(points[vertex] + n * distance); continue }
            // Compensa el ángulo para que las paredes mantengan la distancia pedida.
            let slope = chosen.filter { faces[$0].corner(of: vertex) != nil }.map { simd_dot(normal(faces[$0]), n) }.min() ?? 1
            map[vertex] = addVertex(points[vertex] + n * (distance / max(slope, 0.35)))
        }
        // La textura sigue de la tapa a las paredes: el borde superior coincide con la cara y el resto se
        // despliega hacia afuera, a la misma escala.
        let old = points
        func unfold(_ face: MeshFace, _ vertex: Int, outward: V3) -> (base: V2, top: V2) {
            let n = normal(face), move = old[map[vertex]!] - old[vertex], height = simd_dot(move, n), start = old[vertex]
            let rise = move == .zero ? 1 : height
            return (interpolatedUV(face, at: start + outward * rise), interpolatedUV(face, at: start + move - n * height))
        }
        for side in border {
            let face = faces[side.face], outward = simd_cross((old[side.b] - old[side.a]).normalizedOrZero, normal(face))
            let a = unfold(face, side.a, outward: outward), b = unfold(face, side.b, outward: outward)
            addFace([side.a, side.b, map[side.b]!, map[side.a]!], uv: [a.base, b.base, b.top, a.top], texture: face.texture)
        }
        for i in chosen where !isLoose || toward != nil {
            let face = faces[i]
            for corner in 0..<face.count { faces[i].uv(corner, set: unfold(face, face.vertex(corner), outward: .zero).top) }
        }
        for i in chosen {
            if isLoose {
                var bottom = faces[i]
                bottom.key = shortKey(8)
                bottom.invert()
                faces.append(bottom)
            }
            faces[i].vertices = faces[i].vertices.map { map[$0]! }
        }
        if !isLoose { moveSeams(map) }
    }

    /// Zonas de la textura que usa cada cara de un proyecto, por textura.
    typealias UVAreas = [String: [(low: V2, high: V2)]]

    /// Una pared extruida se despliega hacia afuera de su cara. Si ahí la textura está vacía se vería un agujero, y si
    /// es de otra pieza, colores ajenos: en esos casos refleja los píxeles del borde de la cara de la que salió.
    mutating func fillEmptyWalls(_ textures: [Texture], _ areas: UVAreas = [:], _ isWall: (MeshFace) -> Bool) {
        let neighbours = edgeFaces
        for i in faces.indices where faces[i].count == 4 && isWall(faces[i]) {
            let face = faces[i]
            guard case .id(let id) = face.texture, let texture = textures.first(where: { $0.id == id }),
                  let cap = neighbours[Edge(face.vertex(2), face.vertex(3))]?.first(where: { $0 != i }) else { continue }
            func share(_ uv: [V2]) -> Double {
                var filled = 0
                for x in 0..<6 { for y in 0..<6 {
                    let s = (Double(x) + 0.5) / 6, t = (Double(y) + 0.5) / 6, p = ((uv[0] * (1 - s) + uv[1] * s) * (1 - t) + (uv[3] * (1 - s) + uv[2] * s) * t) / texture.uvSize
                    let column = Int(saturating: (p.x * Double(texture.width)).rounded(.down)), row = Int(saturating: (p.y * Double(texture.frameHeight)).rounded(.down))
                    if column >= 0, row >= 0, column < texture.width, row < texture.frameHeight, texture.bitmap[column, row].w > 0 { filled += 1 }
                } }
                return Double(filled) / 36
            }
            func overlap(_ a: (low: V2, high: V2), _ b: (low: V2, high: V2)) -> Bool { let size = simd_min(a.high, b.high) - simd_max(a.low, b.low); return min(size.x, size.y) > 0.01 }
            let uv = face.uv, own = Mesh.area(faces[cap].uv), wall = Mesh.area(uv)
            let isForeign = (areas[id] ?? []).contains { overlap($0, wall) && !overlap($0, own) }, now = share(uv)
            guard isForeign || now < 1 else { continue }
            // Hacia adentro, sin pasar del lado opuesto de la cara.
            let inward = [uv[3] - uv[0], uv[2] - uv[1]]
            var reach = 1.0
            for (from, step) in [(uv[3], inward[0]), (uv[2], inward[1])] {
                for axis in 0..<2 where abs(step[axis]) > 1e-9 { reach = min(reach, max(0, ((step[axis] > 0 ? own.high : own.low)[axis] - from[axis]) / step[axis])) }
            }
            guard reach > 1e-6 else { continue }
            let mirrored = [uv[3] + inward[0] * reach, uv[2] + inward[1] * reach, uv[2], uv[3]], then = share(mirrored)
            guard then > now || (isForeign && then == now) else { continue }
            for corner in 0..<4 { faces[i].uv(corner, set: mirrored[corner]) }
        }
    }

    static func area(_ uv: [V2]) -> (low: V2, high: V2) { (uv.reduce(V2(repeating: .infinity)) { simd_min($0, $1) }, uv.reduce(V2(repeating: -.infinity)) { simd_max($0, $1) }) }

    /// Las costuras de las caras extruidas las siguen a su lugar nuevo.
    private mutating func moveSeams(_ map: [Int: Int]) {
        for (edge, seam) in seams { if let a = map[edge.a], let b = map[edge.b] { seams[Edge(a, b)] = seam } }
    }

    private mutating func extrudeEdges(_ edges: Set<Edge>, distance: Double, toward: V3?) -> MeshSelection {
        let neighbours = edgeFaces, normals = vertexNormals
        var direction: [Int: V3] = [:]
        for edge in edges {
            // Sale hacia afuera de la cara vecina, en su mismo plano.
            var out = V3.zero
            if let i = neighbours[edge]?.first, faces[i].count >= 3 {
                let axis = (points[edge.b] - points[edge.a]).normalizedOrZero
                let inward = center(faces[i]) - points[edge.a]
                out = -(inward - axis * simd_dot(inward, axis)).normalizedOrZero
            }
            if out == .zero { out = normals[edge.a] == .zero ? .unitY : normals[edge.a] }
            direction[edge.a, default: .zero] += out
            direction[edge.b, default: .zero] += out
        }
        var map: [Int: Int] = [:]
        for vertex in direction.keys.sorted() { map[vertex] = addVertex(points[vertex] + (toward ?? direction[vertex]!.normalizedOrZero) * distance) }
        var result = MeshSelection(vertices: Set(map.values))
        for edge in edges.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) {
            var (a, b) = (edge.a, edge.b)
            var texture = TextureRef.unset, ua = V2.zero, ub = V2((points[a] - points[b]).length, 0)
            if let i = neighbours[edge]?.first, let ca = faces[i].corner(of: a), let cb = faces[i].corner(of: b) {
                // Recorre la arista al revés que la vecina para mantener la orientación.
                if faces[i].count >= 3, (ca + 1) % faces[i].count == cb { swap(&a, &b) }
                texture = faces[i].texture
                ua = faces[i].uv(faces[i].corner(of: a)!)
                ub = faces[i].uv(faces[i].corner(of: b)!)
            }
            // Sigue el plano de la cara vecina; si sale perpendicular a ella, se despliega al costado.
            var ends = [ub, ua]
            if let i = neighbours[edge]?.first, faces[i].count >= 3 { ends = [interpolatedUV(faces[i], at: points[map[b]!]), interpolatedUV(faces[i], at: points[map[a]!])] }
            if (ends[0] - ub).length < 1e-6 || abs(cross2(ua, ub, ends[0])) < 1e-9 {
                let length = (points[b] - points[a]).length, scale = length > 1e-9 ? (ub - ua).length / length : 1
                let out = (ub - ua).length > 1e-9 ? -(ub - ua).perpendicular / (ub - ua).length : V2(0, 1), depth = (distance == 0 ? 1 : abs(distance)) * scale
                ends = [ub + out * depth, ua + out * depth]
            }
            addFace([a, b, map[b]!, map[a]!], uv: [ua, ub, ends[0], ends[1]], texture: texture)
            result.edges.insert(Edge(map[a]!, map[b]!))
        }
        // Las aristas sueltas quedan reemplazadas por la cara nueva.
        removeFaces(Set(faces.indices.filter { faces[$0].count == 2 && edges.contains(faces[$0].edges[0]) }))
        return result
    }

    /// Encoge las caras hacia adentro dejando un marco. `amount` es la distancia al borde.
    mutating func inset(_ chosen: Set<Int>, amount: Double, individual: Bool = false) -> MeshSelection {
        let chosen = chosen.filter { faces.indices.contains($0) && faces[$0].count >= 3 }
        for region in individual ? chosen.sorted().map({ [$0] }) : [chosen.sorted()] {
            let region = Set(region), border = boundary(of: region)
            var inward: [Int: [V3]] = [:]
            var limit = amount
            for side in border {
                let axis = (points[side.b] - points[side.a]).normalizedOrZero
                let n = simd_cross(normal(faces[side.face]), axis)
                inward[side.a, default: []].append(n)
                inward[side.b, default: []].append(n)
                // No deja que el marco cruce el centro de la cara.
                let reach = simd_dot(center(faces[side.face]) - points[side.a], n)
                if region.count == 1 { limit = min(limit, reach * 0.98) }
            }
            var map: [Int: Int] = [:], shift: [Int: V3] = [:]
            for vertex in inward.keys.sorted() {
                let sides = inward[vertex]!
                let sum = sides.reduce(.zero, +)
                let scale = sides.count == 2 ? 1 / max(0.2, 1 + simd_dot(sides[0], sides[1])) : 1 / Double(sides.count)
                shift[vertex] = sum * scale * limit
                map[vertex] = addVertex(points[vertex] + shift[vertex]!)
            }
            for side in border {
                let face = faces[side.face]
                let inner = [side.a, side.b].map { interpolatedUV(face, at: points[map[$0]!]) }
                addFace([side.a, side.b, map[side.b]!, map[side.a]!],
                        uv: [face.uv(face.corner(of: side.a)!), face.uv(face.corner(of: side.b)!), inner[1], inner[0]], texture: face.texture)
            }
            for i in region {
                let old = faces[i]
                let coordinates = old.vertices.enumerated().map { c, v in map[v] == nil ? old.uv(c) : interpolatedUV(old, at: points[map[v]!]) }
                faces[i].vertices = old.vertices.map { map[$0] ?? $0 }
                faces[i].uv = coordinates
            }
        }
        return selecting(faces: chosen)
    }

    /// UV en un punto del plano de la cara; fuera de ella extrapola.
    func interpolatedUV(_ face: MeshFace, at point: V3) -> V2 {
        let a = points[face.vertex(0)]
        var corners = (0, 1, 2)
        if face.count == 4 {
            // Elige el triángulo del cuadrilátero que contiene el punto.
            let diagonal = points[face.vertex(2)] - a
            if simd_dot(simd_cross(diagonal, point - a), normal(face)) > 0 { corners = (0, 2, 3) }
        }
        let e1 = points[face.vertex(corners.1)] - a, e2 = points[face.vertex(corners.2)] - a, d = point - a
        let d11 = simd_dot(e1, e1), d12 = simd_dot(e1, e2), d22 = simd_dot(e2, e2)
        let det = d11 * d22 - d12 * d12
        guard abs(det) > 1e-14 else { return face.uv(0) }
        let s = (d22 * simd_dot(d, e1) - d12 * simd_dot(d, e2)) / det, t = (d11 * simd_dot(d, e2) - d12 * simd_dot(d, e1)) / det
        return face.uv(0) + (face.uv(corners.1) - face.uv(0)) * s + (face.uv(corners.2) - face.uv(0)) * t
    }

    mutating func solidify(_ chosen: Set<Int>, thickness: Double) -> MeshSelection {
        let chosen = chosen.filter { faces.indices.contains($0) && faces[$0].count >= 3 }
        let border = boundary(of: chosen)
        var direction: [Int: V3] = [:]
        for i in chosen { for vertex in faces[i].vertices { direction[vertex, default: .zero] += normal(faces[i]) } }
        var map: [Int: Int] = [:]
        for vertex in direction.keys.sorted() { map[vertex] = addVertex(points[vertex] - direction[vertex]!.normalizedOrZero * thickness) }
        var created = Set<Int>()
        for i in chosen.sorted() {
            var copy = faces[i]
            copy.key = shortKey(8)
            copy.vertices = copy.vertices.map { map[$0]! }
            copy.invert()
            faces.append(copy)
            created.insert(faces.count - 1)
        }
        for side in border {
            let face = faces[side.face]
            let ua = face.uv(face.corner(of: side.a)!), ub = face.uv(face.corner(of: side.b)!)
            let out = (ub - ua).length > 1e-9 ? -(ub - ua).perpendicular / (ub - ua).length * abs(thickness) : V2(0, 1)
            addFace([side.b, side.a, map[side.a]!, map[side.b]!], uv: [ub, ua, ua + out, ub + out], texture: face.texture)
        }
        return selecting(faces: created)
    }

    // MARK: Cortes

    /// Caras y aristas que atraviesa un corte en bucle desde `edge`.
    func loop(from edge: Edge) -> (faces: [Int], edges: [Edge]) {
        let neighbours = edgeFaces
        var visited = Set<Int>(), order = [edge]
        for start in neighbours[edge] ?? [] {
            var face = start, current = edge
            while visited.insert(face).inserted, faces[face].count == 4 {
                let c = faces[face].edges.firstIndex(of: current)!
                current = faces[face].edges[(c + 2) % 4]
                if current != edge { order.append(current) }
                guard let next = neighbours[current]?.first(where: { !visited.contains($0) }) else { break }
                face = next
            }
        }
        return (visited.sorted(), order)
    }

    /// Corte en bucle a través de cuadriláteros. `offset` 0…1 desplaza un corte único.
    enum CutSpacing: String { case proportional, evenStart = "even_start", evenEnd = "even_end" }

    /// `offset` es la parte del recorrido, de 0 a 1. Con espaciado parejo, `distance` se mide en unidades desde un
    /// extremo de cada arista y no en proporción a su largo.
    mutating func loopCut(_ edge: Edge, cuts: Int = 1, offset: Double = 0.5, spacing: CutSpacing = .proportional, distance: Double = 0) -> MeshSelection {
        let neighbours = edgeFaces
        guard let starts = neighbours[edge] else { return MeshSelection() }
        let points = points
        /// Dónde se corta una arista, contando desde `from`.
        func fractions(_ from: Int, _ to: Int) -> [Double] {
            if cuts > 1 { return (1...cuts).map { Double($0) / Double(cuts + 1) } }
            guard spacing != .proportional else { return [clamp(offset, 0.001, 0.999)] }
            let part = clamp(distance / max((points[to] - points[from]).length, 1e-9), 0.001, 0.999)
            return [spacing == .evenStart ? part : 1 - part]
        }
        /// Vértices nuevos de cada arista, ordenados desde el extremo guardado.
        var created: [Edge: (from: Int, vertices: [Int])] = [:]
        func cut(_ from: Int, _ to: Int) -> [Int] {
            let key = Edge(from, to)
            if let old = created[key] { return old.from == from ? old.vertices : old.vertices.reversed() }
            let new = fractions(from, to).map { addVertex(points[from] + (points[to] - points[from]) * $0) }
            created[key] = (from, new)
            return new
        }
        var visited = Set<Int>(), removed = Set<Int>(), result = MeshSelection()
        for start in starts {
            var face = start, a = edge.a, b = edge.b
            while visited.insert(face).inserted {
                let old = faces[face]
                guard old.count >= 3, let ca = old.corner(of: a), let cb = old.corner(of: b) else { break }
                let forward = (ca + 1) % old.count == cb
                removed.insert(face)
                // Recorre la cara en su orientación original.
                func add(_ corners: [Int], _ uv: [V2]) {
                    addFace(forward ? corners : corners.reversed(), uv: forward ? uv : uv.reversed(), texture: old.texture)
                }
                let near = [a] + cut(a, b) + [b], steps = [0.0] + fractions(a, b) + [1.0]
                let nearUV = steps.map { old.uv(ca) + (old.uv(cb) - old.uv(ca)) * $0 }
                result.vertices.formUnion(near.dropFirst().dropLast())
                if old.count == 3 {
                    let apex = (0..<3).first { $0 != ca && $0 != cb }!
                    for i in 0..<(near.count - 1) { add([near[i], near[i + 1], old.vertex(apex)], [nearUV[i], nearUV[i + 1], old.uv(apex)]) }
                    break
                }
                let da = forward ? (ca + 3) % 4 : (ca + 1) % 4, db = forward ? (cb + 1) % 4 : (cb + 3) % 4
                let (c, d) = (old.vertex(da), old.vertex(db))
                let far = [c] + cut(c, d) + [d], farUV = ([0.0] + fractions(c, d) + [1.0]).map { old.uv(da) + (old.uv(db) - old.uv(da)) * $0 }
                result.vertices.formUnion(far.dropFirst().dropLast())
                for i in 0..<(near.count - 1) { add([near[i], near[i + 1], far[i + 1], far[i]], [nearUV[i], nearUV[i + 1], farUV[i + 1], farUV[i]]) }
                for i in 1..<(near.count - 1) { result.edges.insert(Edge(near[i], far[i])) }
                guard let next = neighbours[Edge(c, d)]?.first(where: { !visited.contains($0) }) else { break }
                (face, a, b) = (next, c, d)
            }
        }
        for (key, item) in created {
            guard let seam = seams.removeValue(forKey: key) else { continue }
            let chain = [item.from] + item.vertices + [key.other(item.from)]
            for i in chain.indices.dropFirst() { seams[Edge(chain[i - 1], chain[i])] = seam }
        }
        removeFaces(removed)
        return result
    }

    // MARK: Limpieza

    /// Quita las aristas uniendo las caras que separan.
    mutating func dissolve(_ edges: Set<Edge>) {
        let neighbours = edgeFaces
        let removable = edges.filter { edge in
            guard let list = neighbours[edge] else { return false }
            return list.count == 2 && faces[list[0]].texture == faces[list[1]].texture
        }
        guard !removable.isEmpty else { return }
        var group = Array(faces.indices)
        func root(_ i: Int) -> Int { group[i] == i ? i : root(group[i]) }
        for edge in removable { group[root(neighbours[edge]![0])] = root(neighbours[edge]![1]) }
        var members: [Int: Set<Int>] = [:]
        for edge in removable { for face in neighbours[edge]! { members[root(face), default: []].insert(face) } }
        // Un vértice sobra si, sin las aristas quitadas, solo le quedan dos.
        var remaining: [Int: Int] = [:]
        for edge in neighbours.keys where !removable.contains(edge) { remaining[edge.a, default: 0] += 1; remaining[edge.b, default: 0] += 1 }
        let ends = Set(removable.flatMap { [$0.a, $0.b] })
        let spare = ends.filter { (remaining[$0] ?? 0) <= 2 }
        var removed = Set<Int>()
        for chosen in members.values {
            var next: [Int: (Int, V2)] = [:]
            for side in boundary(of: chosen) { next[side.a] = (side.b, faces[side.face].uv(faces[side.face].corner(of: side.a)!)) }
            guard let start = next.keys.min() else { continue }
            var ring: [Int] = [], uv: [V2] = [], current = start
            while let step = next[current], ring.count <= next.count {
                ring.append(current)
                uv.append(step.1)
                current = step.0
                if current == start { break }
            }
            // Un contorno con agujeros no se puede expresar como una cara.
            guard ring.count == next.count else { continue }
            let kept = ring.indices.filter { !spare.contains(ring[$0]) }
            let corners = kept.count >= 3 ? kept : Array(ring.indices)
            let texture = faces[chosen.first!].texture
            addPolygon(corners.map { ring[$0] }, uv: corners.map { uv[$0] }, texture: texture)
            removed.formUnion(chosen)
        }
        for edge in removable { seams[edge] = nil }
        removeFaces(removed)
        removeLooseVertices()
    }

    /// Une vértices. Sin `distance` los lleva a todos a `target` o al centro.
    mutating func merge(_ vertices: Set<Int>, distance: Double? = nil, target: Int? = nil) -> MeshSelection {
        let list = vertices.sorted()
        guard list.count > 1 else { return MeshSelection(vertices: vertices) }
        var map = Array(points.indices)
        if let distance {
            for (n, i) in list.enumerated() where map[i] == i {
                for j in list[(n + 1)...] where map[j] == j && (points[i] - points[j]).length <= distance { map[j] = i }
            }
        } else {
            let keep = target ?? list[0]
            if target == nil { points[keep] = list.reduce(V3.zero) { $0 + points[$1] } / Double(list.count) }
            for i in list { map[i] = keep }
        }
        weld(map)
        let kept = Set(list.map { map[$0] })
        let gone = Set(map.indices.filter { map[$0] != $0 })
        let final = removeVertices(gone)
        return completed(Set(kept.map { final[$0] }))
    }

    /// Reemplaza vértices según `map` y descarta las caras que quedan sin área.
    private mutating func weld(_ map: [Int]) {
        faces = faces.compactMap { face in
            var vertices: [Int] = [], uv: [V2] = []
            for c in 0..<face.count where !vertices.contains(map[face.vertex(c)]) {
                vertices.append(map[face.vertex(c)])
                uv.append(face.uv(c))
            }
            if vertices.count == face.count { var same = face; same.vertices = vertices; return same }
            return vertices.count >= 3 ? MeshFace(key: face.key, vertices: vertices, uv: uv, texture: face.texture) : nil
        }
        var moved: [Edge: Seam] = [:]
        for (edge, seam) in seams where map[edge.a] != map[edge.b] { moved[Edge(map[edge.a], map[edge.b])] = seam }
        seams = moved
    }

    /// Crea una cara con 2 a 4 vértices, orientada como sus vecinas o hacia `viewer`.
    mutating func createFace(_ vertices: Set<Int>, texture: TextureRef, viewer: V3) -> Int? {
        var list = vertices.sorted()
        guard (2...4).contains(list.count) else { return nil }
        list = Mesh.sortedCorners(list.map { points[$0] }).map { list[$0] }
        if faces.contains(where: { Set($0.vertices) == vertices }) { return nil }
        var face = MeshFace(key: shortKey(8), vertices: list, texture: texture)
        if face.count >= 3 {
            var votes = 0
            for other in faces where other.count >= 3 {
                for c in 0..<other.count {
                    guard let i = face.corner(of: other.vertex(c)), let j = face.corner(of: other.vertex((c + 1) % other.count)) else { continue }
                    if (i + 1) % face.count == j { votes -= 1 } else if (j + 1) % face.count == i { votes += 1 }
                }
            }
            if votes < 0 || (votes == 0 && simd_dot(normal(face), viewer - center(face)) < 0) { face.invert() }
            face.uv = planarUV(face)
        }
        faces.append(face)
        return faces.count - 1
    }

    /// Cambia la diagonal por la que se dobla un cuadrilátero.
    mutating func switchCrease(_ chosen: Set<Int>) {
        for i in chosen where faces[i].count == 4 {
            let (v, uv) = (faces[i].vertices, faces[i].uv)
            faces[i].vertices = [v[1], v[2], v[3], v[0]]
            faces[i].uv = [uv[1], uv[2], uv[3], uv[0]]
        }
    }

    /// Parte en triángulos los cuadriláteros que no son planos.
    mutating func splitNonPlanar(tolerance: Double = 0.01) {
        for i in faces.indices where faces[i].count == 4 {
            let face = faces[i], n = normal(face), p = points[face.vertex(0)]
            guard (1..<4).contains(where: { abs(simd_dot(points[face.vertex($0)] - p, n)) > tolerance }) else { continue }
            let (v, uv) = (face.vertices, face.uv)
            faces[i] = MeshFace(key: face.key, vertices: [v[0], v[1], v[2]], uv: [uv[0], uv[1], uv[2]], texture: face.texture)
            addFace([v[0], v[2], v[3]], uv: [uv[0], uv[2], uv[3]], texture: face.texture)
        }
    }

    /// Borra según el modo: vértices, aristas o caras.
    mutating func delete(_ selection: MeshSelection, keepVertices: Bool = false) {
        if !selection.faces.isEmpty {
            removeFaces(selection.faces)
            if !keepVertices { removeLooseVertices() }
        } else if !selection.edges.isEmpty {
            removeFaces(Set(faces.indices.filter { faces[$0].edges.contains(where: selection.edges.contains) }))
            if !keepVertices { removeLooseVertices() }
        } else {
            removeVertices(selection.vertices)
        }
    }

    /// Separa las caras elegidas en una malla nueva.
    mutating func split(_ chosen: Set<Int>) -> Mesh {
        var part = self
        part.removeFaces(Set(faces.indices).subtracting(chosen))
        part.removeLooseVertices()
        removeFaces(chosen)
        removeLooseVertices()
        return part
    }

    /// Agrega otra malla transformada por `matrix`.
    mutating func append(_ other: Mesh, matrix: M4) {
        let start = points.count, mirrored = matrix.determinant < 0
        var used = Set(keys)
        for i in other.points.indices {
            var key = other.keys[i]
            if used.contains(key) { key = shortKey(4) { used.contains($0) } }
            used.insert(key)
            keys.append(key)
            points.append(matrix.point(other.points[i]))
        }
        let faceKeys = Set(faces.map(\.key))
        for face in other.faces {
            var copy = face
            if faceKeys.contains(copy.key) { copy.key = shortKey(8) }
            copy.vertices = copy.vertices.map { $0 + start }
            if mirrored { copy.invert() }
            faces.append(copy)
        }
        for (edge, seam) in other.seams { seams[Edge(edge.a + start, edge.b + start)] = seam }
    }

    // MARK: Selección

    /// Agranda la selección a las caras vecinas, o la achica con `shrink`.
    func grow(_ selection: MeshSelection, shrink: Bool = false) -> MeshSelection {
        let current = affectedVertices(selection)
        if shrink {
            var border = Set<Int>()
            for face in faces where !face.vertices.allSatisfy(current.contains) { border.formUnion(face.vertices) }
            return completed(current.subtracting(border))
        }
        return completed(faces.reduce(into: current) { result, face in if face.vertices.contains(where: current.contains) { result.formUnion(face.vertices) } })
    }

    /// Todo lo conectado con los vértices dados.
    func linked(_ vertices: Set<Int>) -> MeshSelection {
        var adjacency: [Int: Set<Int>] = [:]
        for face in faces { for vertex in face.vertices { adjacency[vertex, default: []].formUnion(face.vertices) } }
        var result = vertices, stack = Array(vertices)
        while let next = stack.popLast() { for other in adjacency[next] ?? [] where result.insert(other).inserted { stack.append(other) } }
        return completed(result)
    }

    /// Aristas que continúan en línea desde `edge`, pasando por vértices de cuatro aristas.
    func edgeLoop(_ edge: Edge) -> Set<Edge> {
        let neighbours = edgeFaces
        var atVertex: [Int: [Edge]] = [:]
        for key in neighbours.keys { atVertex[key.a, default: []].append(key); atVertex[key.b, default: []].append(key) }
        var result: Set<Edge> = [edge]
        for start in [edge.a, edge.b] {
            var vertex = start, current = edge
            while let list = atVertex[vertex], list.count == 4 {
                let around = Set(neighbours[current] ?? [])
                guard let next = list.first(where: { $0 != current && Set(neighbours[$0] ?? []).isDisjoint(with: around) }),
                      result.insert(next).inserted else { break }
                vertex = next.other(vertex)
                current = next
            }
        }
        return result
    }

    /// Influencia de la edición proporcional sobre los vértices no elegidos.
    func proportionalWeights(_ chosen: Set<Int>, range: Double, falloff: Falloff, connectedOnly: Bool) -> [Int: Double] {
        guard range > 0, !chosen.isEmpty else { return [:] }
        let allowed = connectedOnly ? linked(chosen).vertices : Set(points.indices)
        var result: [Int: Double] = [:]
        for i in allowed where !chosen.contains(i) {
            let distance = chosen.lazy.map { (points[$0] - points[i]).length }.min()!
            if distance < range { result[i] = falloff.weight(1 - distance / range) }
        }
        return result
    }

    enum Falloff: String, CaseIterable {
        case linear, smooth, sphere, constant

        func weight(_ t: Double) -> Double {
            switch self {
            case .linear: return t
            case .smooth: return t * t * (3 - 2 * t)
            case .sphere: return sqrt(max(0, 1 - (1 - t) * (1 - t)))
            case .constant: return 1
            }
        }
    }
}

// MARK: - Figuras

struct ShapeOptions {
    enum Kind: String, CaseIterable {
        case cuboid = "cube", beveledCuboid = "beveled_cuboid", pyramid, plane, circle, cylinder, tube, cone, sphere, icosphere, octahedron,
             dodecahedron, torus

        var title: String { tl("dialog.add_primitive.shape.\(rawValue)") }
    }

    var kind = Kind.cuboid
    var diameter = 16.0
    var height = 8.0
    var sides = 12
    var minorDiameter = 4.0
    var minorSides = 8
    var bevel = 2.0
    /// Gira media cara para que los lados planos queden sobre los ejes.
    var alignEdges = true
}

extension Mesh {
    static func shape(_ options: ShapeOptions) -> Mesh {
        var mesh = Mesh()
        let r = options.diameter / 2, h = options.height, n = max(3, options.sides), m = max(3, options.minorSides)

        func ring(_ radius: Double, _ y: Double, _ count: Int) -> [Int] {
            let shift = options.alignEdges ? 0.5 : 0
            // Con los lados alineados el diámetro se mide entre caras planas.
            let size = options.alignEdges ? radius / cos(.pi / Double(count)) : radius
            return (0..<count).map { i in
                let angle = (Double(i) + shift) / Double(count) * 2 * .pi
                return mesh.addVertex(roundTo(V3(sin(angle) * size, y, cos(angle) * size), 6))
            }
        }
        func bridge(_ low: [Int], _ high: [Int]) {
            for i in low.indices { let j = (i + 1) % low.count; mesh.addFace([low[i], low[j], high[j], high[i]]) }
        }
        func fan(_ ring: [Int], _ center: Int, up: Bool) {
            for i in ring.indices { let j = (i + 1) % ring.count; mesh.addFace(up ? [ring[i], ring[j], center] : [ring[j], ring[i], center]) }
        }
        func box(_ a: V3, _ b: V3) {
            let v = (0..<8).map { mesh.addVertex(V3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z)) }
            for face in [[1, 0, 2, 3], [5, 1, 3, 7], [4, 5, 7, 6], [0, 4, 6, 2], [6, 7, 3, 2], [0, 1, 5, 4]] { mesh.addFace(face.map { v[$0] }) }
        }

        switch options.kind {
        case .cuboid: box(V3(-r, 0, -r), V3(r, h, r))
        case .beveledCuboid:
            let e = min(options.bevel, r * 0.999, h / 2 * 0.999)
            // Ocho esquinas, cada una con un vértice por cada eje que no se recorta.
            var corner: [[Int]] = []
            for i in 0..<8 {
                let s = V3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                let outer = V3(s.x * r, i & 2 == 0 ? 0 : h, s.z * r)
                corner.append((0..<3).map { axis in
                    var p = outer
                    for other in 0..<3 where other != axis { p[other] -= s[other] * e }
                    return mesh.addVertex(p)
                })
            }
            let center = V3(0, h / 2, 0)
            func outward(_ list: [Int]) {
                let order = Mesh.sortedCorners(list.map { mesh.points[$0] }).map { list[$0] }
                var face = MeshFace(key: shortKey(8), vertices: order)
                if simd_dot(mesh.normal(face), mesh.center(face) - center) < 0 { face.invert() }
                mesh.faces.append(face)
            }
            for axis in 0..<3 {
                let (u, v) = ((axis + 1) % 3, (axis + 2) % 3)
                for side in 0..<2 { outward([0, 1, 2, 3].map { corner[side << axis | ($0 & 1) << u | ($0 >> 1) << v][axis] }) }
                for k in 0..<4 {
                    let base = (k & 1) << u | (k >> 1) << v
                    outward([corner[base][u], corner[base][v], corner[base | 1 << axis][u], corner[base | 1 << axis][v]])
                }
            }
            for c in corner { outward(c) }
        case .pyramid:
            let v = [V3(-r, 0, r), V3(r, 0, r), V3(r, 0, -r), V3(-r, 0, -r)].map { mesh.addVertex($0) }
            fan(v, mesh.addVertex(V3(0, h, 0)), up: true)
            mesh.addFace([v[3], v[2], v[1], v[0]])
        case .plane:
            let v = [V3(-r, 0, r), V3(r, 0, r), V3(r, 0, -r), V3(-r, 0, -r)].map { mesh.addVertex($0) }
            mesh.addFace(v)
        case .circle:
            fan(ring(r, 0, n), mesh.addVertex(.zero), up: true)
        case .cylinder:
            let low = ring(r, 0, n), high = ring(r, h, n)
            bridge(low, high)
            fan(low, mesh.addVertex(.zero), up: false)
            fan(high, mesh.addVertex(V3(0, h, 0)), up: true)
        case .tube:
            let inner = clamp(r - options.minorDiameter / 2, 0.01, r * 0.999)
            let low = ring(r, 0, n), high = ring(r, h, n), lowIn = ring(inner, 0, n), highIn = ring(inner, h, n)
            bridge(low, high)
            bridge(high, highIn)
            bridge(highIn, lowIn)
            bridge(lowIn, low)
        case .cone:
            let low = ring(r, 0, n)
            fan(low, mesh.addVertex(V3(0, h, 0)), up: true)
            fan(low, mesh.addVertex(.zero), up: false)
        case .sphere:
            let rows = max(2, n / 2)
            var previous: [Int]?
            let bottom = mesh.addVertex(.zero)
            for row in 1..<rows {
                let angle = Double(row) / Double(rows) * .pi
                let current = ring(r * sin(angle), r - r * cos(angle), n)
                if let previous { bridge(previous, current) } else { fan(current, bottom, up: false) }
                previous = current
            }
            fan(previous!, mesh.addVertex(V3(0, r * 2, 0)), up: true)
        case .icosphere, .octahedron, .dodecahedron:
            let g = (1 + sqrt(5.0)) / 2
            var solid: [V3], triangles: [[Int]]
            if options.kind == .octahedron {
                solid = [.unitX, -.unitX, .unitY, -.unitY, .unitZ, -.unitZ]
                triangles = [[2, 4, 0], [2, 0, 5], [2, 5, 1], [2, 1, 4], [3, 0, 4], [3, 5, 0], [3, 1, 5], [3, 4, 1]]
            } else {
                solid = [V3(-1, g, 0), V3(1, g, 0), V3(-1, -g, 0), V3(1, -g, 0), V3(0, -1, g), V3(0, 1, g), V3(0, -1, -g), V3(0, 1, -g),
                         V3(g, 0, -1), V3(g, 0, 1), V3(-g, 0, -1), V3(-g, 0, 1)].map(simd_normalize)
                triangles = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
                             [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]]
            }
            if options.kind == .dodecahedron {
                // Dual del icosaedro: un vértice por triángulo y un pentágono por vértice.
                let centers = triangles.map { t in simd_normalize(solid[t[0]] + solid[t[1]] + solid[t[2]]) }
                let v = centers.map { mesh.addVertex(roundTo($0 * r + V3(0, r, 0), 6)) }
                for i in solid.indices {
                    let axis = solid[i], x = simd_cross(axis, abs(axis.y) < 0.9 ? V3.unitY : V3.unitX).normalizedOrZero, y = simd_cross(axis, x)
                    let around = triangles.indices.filter { triangles[$0].contains(i) }
                        .sorted { atan2(simd_dot(centers[$0], y), simd_dot(centers[$0], x)) < atan2(simd_dot(centers[$1], y), simd_dot(centers[$1], x)) }
                    mesh.addPolygon(around.map { v[$0] }, uv: Array(repeating: .zero, count: around.count), texture: .unset)
                }
                break
            }
            for _ in 0..<(options.kind == .icosphere ? clamp(n / 8, 0, 4) : 0) {
                var middles: [Edge: Int] = [:]
                func middle(_ a: Int, _ b: Int) -> Int {
                    if let old = middles[Edge(a, b)] { return old }
                    solid.append(simd_normalize(solid[a] + solid[b]))
                    middles[Edge(a, b)] = solid.count - 1
                    return solid.count - 1
                }
                triangles = triangles.flatMap { t -> [[Int]] in
                    let (a, b, c) = (middle(t[0], t[1]), middle(t[1], t[2]), middle(t[2], t[0]))
                    return [[t[0], a, c], [t[1], b, a], [t[2], c, b], [a, b, c]]
                }
            }
            let v = solid.map { mesh.addVertex(roundTo($0 * r + V3(0, r, 0), 6)) }
            for t in triangles { mesh.addFace(t.map { v[$0] }) }
        case .torus:
            let small = options.minorDiameter / 2
            let rings = (0..<m).map { i -> [Int] in
                let angle = Double(i) / Double(m) * 2 * .pi
                return ring(r - small + cos(angle) * small, small + sin(angle) * small, n)
            }
            for i in 0..<m { bridge(rings[i], rings[(i + 1) % m]) }
        }
        for i in mesh.faces.indices { mesh.faces[i].uv = mesh.planarUV(mesh.faces[i]) }
        return mesh
    }

    /// Malla equivalente a un cubo, con sus UV y texturas.
    static func from(_ cube: Cube, origin: V3) -> Mesh {
        var mesh = Mesh(), index: [V3: Int] = [:]
        mesh.renderOrder = cube.renderOrder
        for side in Side.allCases where cube[side].texture != .none && cube[side].enabled {
            let corners = cube.corners(side).map { $0 - origin }, uv = cube[side].corners
            var vertices: [Int] = [], coordinates: [V2] = []
            for i in [0, 2, 3, 1] {
                let vertex = index[corners[i]] ?? mesh.addVertex(corners[i])
                index[corners[i]] = vertex
                if vertices.contains(vertex) { continue }
                vertices.append(vertex)
                coordinates.append(uv[i])
            }
            if vertices.count >= 3 { mesh.addFace(vertices, uv: coordinates, texture: cube[side].texture) }
        }
        return mesh
    }

    static func from(_ spline: Spline, uvSize: V2) -> Mesh {
        var mesh = Mesh(), welded: [SIMD3<Int>: Int] = [:]
        mesh.smooth = spline.smooth
        mesh.renderOrder = spline.renderOrder
        let tube = spline.tube()
        func vertex(_ i: Int) -> Int {
            // El último punto de cada anillo repite el primero.
            let p = tube.points[i], key = SIMD3<Int>((p * 4096).rounded(.toNearestOrEven))
            if let old = welded[key] { return old }
            let new = mesh.addVertex(p)
            welded[key] = new
            return new
        }
        for quad in tube.quads {
            var vertices: [Int] = [], uv: [V2] = []
            for i in 0..<4 {
                let v = vertex(Int(quad[i]))
                if vertices.contains(v) { continue }
                vertices.append(v)
                uv.append(V2(tube.uvs[Int(quad[i])].x, 1 - tube.uvs[Int(quad[i])].y) * uvSize)
            }
            if vertices.count >= 3 { mesh.addFace(vertices, uv: uv, texture: spline.texture) }
        }
        return mesh
    }
}
