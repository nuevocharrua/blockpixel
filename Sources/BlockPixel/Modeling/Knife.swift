import Foundation
import simd

/// Cuchillo: divide las caras por donde pasan los tramos y deja igual el resto de la malla.
extension Mesh {
    /// Punto donde el cuchillo toca la malla.
    enum KnifePoint: Equatable {
        case vertex(Int)
        case edge(Edge, Double)
        /// Dentro de una cara, en coordenadas de la malla.
        case face(Int, V3)
    }

    /// Tramo recto dentro de una sola cara.
    struct KnifeCut: Equatable {
        var from: KnifePoint
        var to: KnifePoint
    }

    func position(_ point: KnifePoint) -> V3 {
        switch point {
        case .vertex(let i): return points[i]
        case .edge(let edge, let t): return points[edge.a] + (points[edge.b] - points[edge.a]) * t
        case .face(_, let position): return position
        }
    }

    func touches(_ face: Int, _ point: KnifePoint) -> Bool {
        switch point {
        case .vertex(let i): return faces[face].corner(of: i) != nil
        case .edge(let edge, _): return faces[face].edges.contains(edge)
        case .face(let i, _): return i == face
        }
    }

    /// Cara donde entra un tramo recto entre los dos puntos.
    func sharedFace(_ a: KnifePoint, _ b: KnifePoint) -> Int? {
        faces.indices.first { faces[$0].count >= 3 && touches($0, a) && touches($0, b) }
    }

    // MARK: Por dónde pasa

    /// Dónde cruza un plano el contorno de una cara. `heights` es la altura de cada vértice sobre el plano.
    private func crossings(_ face: MeshFace, _ height: (Int) -> Double) -> [KnifePoint] {
        var result: [KnifePoint] = []
        for k in 0..<face.count {
            let a = face.vertex(k), b = face.vertex((k + 1) % face.count), ha = height(a), hb = height(b)
            if abs(ha) < 1e-7 { result.append(.vertex(a)); continue }
            guard abs(hb) >= 1e-7, ha * hb < 0 else { continue }
            let edge = Edge(a, b), t = ha / (ha - hb)
            result.append(.edge(edge, edge.a == a ? t : 1 - t))
        }
        return result
    }

    /// Tramos que corta una recta trazada en pantalla, en orden: las caras de frente y a la vista por donde pasa.
    /// La malla debe estar en coordenadas del mundo. `along` da la posición de un punto sobre la recta, de 0 a 1.
    func slice(from start: (point: KnifePoint, world: V3)?, to end: (point: KnifePoint, world: V3)?, normal: V3, through origin: V3,
               isFront: (MeshFace) -> Bool, along: (V3) -> Double?, isVisible: (V3) -> Bool) -> [KnifeCut] {
        let heights = points.map { simd_dot(normal, $0 - origin) }
        var found: [(at: Double, cut: KnifeCut)] = []
        for (i, face) in faces.enumerated() where face.count >= 3 {
            let sides = (0..<face.count).map { heights[face.vertex($0)] }
            guard sides.contains(where: { $0 > -1e-7 }), sides.contains(where: { $0 < 1e-7 }), isFront(face) else { continue }
            let places = crossings(face) { heights[$0] }.compactMap { point -> (at: Double, point: KnifePoint, world: V3)? in
                let world = position(point)
                return along(world).map { ($0, point, world) }
            }.sorted { $0.at < $1.at }
            guard var low = places.first, var high = places.last, high.at - low.at > 1e-9, high.at > 1e-6, low.at < 1 - 1e-6, !lieOnSameEdge(face, low.point, high.point) else { continue }
            // Donde empieza o termina el trazo solo se corta la cara tocada.
            if low.at < 1e-6 { if let start, touches(i, start.point) { low = (0, start.point, start.world) } else if low.at < -1e-6 { continue } }
            if high.at > 1 - 1e-6 { if let end, touches(i, end.point) { high = (1, end.point, end.world) } else if high.at > 1 + 1e-6 { continue } }
            guard isVisible((low.world + high.world) / 2) else { continue }
            found.append(((low.at + high.at) / 2, KnifeCut(from: low.point, to: high.point)))
        }
        return found.sorted { $0.at < $1.at }.map(\.cut)
    }

    /// Camino más corto por la superficie entre dos puntos que no comparten cara, aunque estén en lados opuestos.
    func path(from start: KnifePoint, to end: KnifePoint) -> [KnifeCut]? {
        let a = position(start), b = position(end), neighbours = edgeFaces
        func touching(_ point: KnifePoint) -> [Int] {
            switch point {
            case .edge(let edge, _): return neighbours[edge] ?? []
            case .face(let i, _): return [i]
            case .vertex: return faces.indices.filter { touches($0, point) }
            }
        }
        // El corte sigue un plano que pasa por los dos puntos y sale de la superficie; entre caras opuestas se elige uno cualquiera.
        let around = (touching(start) + touching(end)).reduce(V3.zero) { $0 + normal(faces[$1]) }
        guard let plane = ([around, normal(faces[touching(start).first ?? 0]), .unitX, .unitZ] as [V3]).map({ simd_cross((b - a).normalizedOrZero, $0) }).first(where: { $0.length > 0.05 })?.normalizedOrZero else { return nil }
        var queue: [(length: Double, points: [KnifePoint])] = [(0, [start])], visited = Set<Int>()
        while let next = queue.indices.min(by: { queue[$0].length < queue[$1].length }) {
            let item = queue.remove(at: next), last = item.points.last!, here = position(last)
            if last == end { return zip(item.points, item.points.dropFirst()).map { KnifeCut(from: $0, to: $1) } }
            for i in touching(last) where faces[i].count >= 3 && visited.insert(i).inserted {
                if touches(i, end) { queue.append((item.length + (b - here).length, item.points + [end])); continue }
                for point in crossings(faces[i], { simd_dot(plane, points[$0] - a) }) where (position(point) - here).length > 1e-6 {
                    queue.append((item.length + (position(point) - here).length, item.points + [point]))
                }
            }
        }
        return nil
    }

    private func lieOnSameEdge(_ face: MeshFace, _ a: KnifePoint, _ b: KnifePoint) -> Bool {
        func edges(_ point: KnifePoint) -> [Edge] {
            switch point {
            case .vertex(let i): return face.edges.filter { $0.a == i || $0.b == i }
            case .edge(let edge, _): return [edge]
            case .face: return []
            }
        }
        let first = edges(a)
        return edges(b).contains { first.contains($0) }
    }

    // MARK: Corte

    /// UV de un punto dentro de una cara.
    private func uv(_ face: MeshFace, at point: V3) -> V2 {
        var best = (inside: -Double.infinity, uv: V2.zero)
        for corners in face.count == 4 ? [(0, 1, 2), (0, 2, 3)] : [(0, 1, 2)] {
            let a = points[face.vertex(corners.0)], u = points[face.vertex(corners.1)] - a, v = points[face.vertex(corners.2)] - a, w = point - a
            let uu = simd_dot(u, u), uv = simd_dot(u, v), vv = simd_dot(v, v), wu = simd_dot(w, u), wv = simd_dot(w, v), scale = uu * vv - uv * uv
            guard scale > 1e-18 else { continue }
            let s = (vv * wu - uv * wv) / scale, t = (uu * wv - uv * wu) / scale, inside = min(s, t, 1 - s - t)
            guard inside > best.inside + 1e-9 else { continue }
            let base = face.uv(corners.0)
            best = (inside, base + (face.uv(corners.1) - base) * s + (face.uv(corners.2) - base) * t)
        }
        return best.uv
    }

    /// Divide las caras por los tramos. Devuelve las aristas nuevas; si no divide nada, la malla no cambia.
    mutating func knife(_ cuts: [KnifeCut]) -> MeshSelection {
        let original = self, neighbours = edgeFaces
        var result = MeshSelection(), onEdge: [Edge: [(t: Double, vertex: Int)]] = [:], inside: [Int: [Int]] = [:]
        /// Junto a una punta de la arista, el corte pasa por el vértice.
        func clean(_ point: KnifePoint) -> KnifePoint {
            guard case .edge(let edge, let t) = point else { return point }
            let length = (points[edge.b] - points[edge.a]).length
            return t * length < 1e-4 ? .vertex(edge.a) : (1 - t) * length < 1e-4 ? .vertex(edge.b) : point
        }
        func resolve(_ point: KnifePoint) -> Int {
            switch point {
            case .vertex(let i): return i
            case .edge(let edge, let t):
                let length = (points[edge.b] - points[edge.a]).length
                if let old = onEdge[edge]?.first(where: { abs($0.t - t) * length < 1e-4 }) { return old.vertex }
                let new = addVertex(roundTo(position(point), 6))
                onEdge[edge, default: []].append((t, new))
                return new
            case .face(let i, let place):
                if let old = inside[i]?.first(where: { (points[$0] - place).length < 1e-4 }) { return old }
                let new = addVertex(roundTo(place, 6))
                inside[i, default: []].append(new)
                return new
            }
        }
        var segments: [Int: [(Int, Int)]] = [:]
        for cut in cuts {
            let from = clean(cut.from), to = clean(cut.to)
            // A lo largo de una arista que ya existe no hay nada que dividir.
            guard from != to, let face = sharedFace(from, to), !lieOnSameEdge(faces[face], from, to) else { continue }
            let a = resolve(from), b = resolve(to)
            guard a != b else { continue }
            segments[face, default: []].append((a, b))
        }
        guard !segments.isEmpty else { self = original; return MeshSelection() }
        let affected = Set(segments.keys).union(onEdge.keys.flatMap { neighbours[$0] ?? [] })
        for i in affected.sorted() where faces[i].count >= 3 {
            let face = faces[i]
            var ring: [Int] = [], uvs: [Int: V2] = [:]
            for c in 0..<face.count {
                let a = face.vertex(c), next = (c + 1) % face.count, edge = Edge(a, face.vertex(next))
                ring.append(a)
                uvs[a] = face.uv(c)
                for item in (onEdge[edge] ?? []).sorted(by: { edge.a == a ? $0.t < $1.t : $0.t > $1.t }) {
                    ring.append(item.vertex)
                    uvs[item.vertex] = face.uv(c) + (face.uv(next) - face.uv(c)) * (edge.a == a ? item.t : 1 - item.t)
                }
            }
            for vertex in inside[i] ?? [] { uvs[vertex] = uv(face, at: points[vertex]) }
            result.edges.formUnion(divide(face, ring, inside[i] ?? [], uvs, segments[i] ?? []))
        }
        result.vertices = Set(result.edges.flatMap { [$0.a, $0.b] })
        for (edge, list) in onEdge {
            guard let seam = seams.removeValue(forKey: edge) else { continue }
            let chain = [edge.a] + list.sorted { $0.t < $1.t }.map(\.vertex) + [edge.b]
            for i in chain.indices.dropFirst() { seams[Edge(chain[i - 1], chain[i])] = seam }
        }
        removeFaces(affected)
        return result
    }

    /// Reemplaza una cara por las piezas que dejan los tramos: primero triángulos que los respetan y después
    /// cuadriláteros donde se puede. Admite tramos que se cruzan, que terminan adentro o que encierran un hueco.
    private mutating func divide(_ face: MeshFace, _ ring: [Int], _ inner: [Int], _ uvs: [Int: V2], _ segments: [(Int, Int)]) -> Set<Edge> {
        let n = normal(face), x = simd_cross(abs(n.y) > 0.9 ? V3.unitZ : V3.unitY, n).normalizedOrZero, y = simd_cross(n, x)
        var nodes = ring + inner, uvs = uvs, flat: [Int: V2] = [:]
        for i in nodes { flat[i] = V2(simd_dot(points[i], x), simd_dot(points[i], y)) }
        let size = ring.map { simd_length(flat[$0]! - flat[ring[0]]!) }.max() ?? 1, near = max(size, 1e-3) * 1e-6
        /// Cuánto de `a`–`b` hay hasta el punto, si está sobre el tramo y no en las puntas.
        func along(_ p: V2, _ a: V2, _ b: V2) -> Double? {
            let d = b - a, length = simd_length(d)
            guard length > near, abs(cross2(a, b, p)) / length < near else { return nil }
            let t = simd_dot(p - a, d) / (length * length)
            return t * length > near && (1 - t) * length > near ? t : nil
        }
        func cross(_ a: V2, _ b: V2, _ c: V2, _ d: V2) -> Double? {
            let c1 = cross2(a, b, c), c2 = cross2(a, b, d), d1 = cross2(c, d, a), d2 = cross2(c, d, b), small = near * near
            guard min(abs(c1), abs(c2), abs(d1), abs(d2)) > small, (c1 > 0) != (c2 > 0), (d1 > 0) != (d2 > 0) else { return nil }
            return d1 / (d1 - d2)
        }
        for (k, first) in segments.enumerated() {
            for second in segments[(k + 1)...] {
                guard let t = cross(flat[first.0]!, flat[first.1]!, flat[second.0]!, flat[second.1]!) else { continue }
                let p = flat[first.0]! + (flat[first.1]! - flat[first.0]!) * t
                guard !nodes.contains(where: { simd_length(flat[$0]! - p) < near }) else { continue }
                let new = addVertex(roundTo(points[first.0] + (points[first.1] - points[first.0]) * t, 6))
                (flat[new], uvs[new]) = (p, uv(face, at: points[new]))
                nodes.append(new)
            }
        }
        let border = Set(ring.indices.map { Edge(ring[$0], ring[($0 + 1) % ring.count]) })
        var cuts = Set<Edge>()
        for (a, b) in segments {
            let between = nodes.compactMap { i in along(flat[i]!, flat[a]!, flat[b]!).map { (t: $0, i: i) } }.sorted { $0.t < $1.t }.map(\.i)
            let chain = [a] + between + [b]
            for k in chain.indices.dropFirst() where !border.contains(Edge(chain[k - 1], chain[k])) { cuts.insert(Edge(chain[k - 1], chain[k])) }
        }
        // Completa con las aristas más cortas que no crucen nada: queda todo en triángulos.
        var edges = border.union(cuts), neighbours: [Int: Set<Int>] = [:]
        func isInside(_ p: V2) -> Bool {
            var inside = false
            for k in ring.indices {
                let a = flat[ring[k]]!, b = flat[ring[(k + 1) % ring.count]]!
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            }
            return inside
        }
        var candidates: [(Double, Edge)] = []
        for (k, a) in nodes.enumerated() { for b in nodes[(k + 1)...] where !edges.contains(Edge(a, b)) { candidates.append((simd_length(flat[a]! - flat[b]!), Edge(a, b))) } }
        for (_, edge) in candidates.sorted(by: { ($0.0, $0.1.a, $0.1.b) < ($1.0, $1.1.a, $1.1.b) }) {
            let a = flat[edge.a]!, b = flat[edge.b]!
            guard isInside((a + b) / 2), !nodes.contains(where: { along(flat[$0]!, a, b) != nil }),
                  !edges.contains(where: { $0.a != edge.a && $0.a != edge.b && $0.b != edge.a && $0.b != edge.b && cross(a, b, flat[$0.a]!, flat[$0.b]!) != nil }) else { continue }
            edges.insert(edge)
        }
        for edge in edges { neighbours[edge.a, default: []].insert(edge.b); neighbours[edge.b, default: []].insert(edge.a) }
        var triangles: [[Int]] = [], seen = Set<Set<Int>>(), sides: [Edge: [Int]] = [:]
        for edge in edges.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) {
            for c in neighbours[edge.a]!.intersection(neighbours[edge.b]!).sorted() where seen.insert([edge.a, edge.b, c]).inserted {
                let area = cross2(flat[edge.a]!, flat[edge.b]!, flat[c]!), corners = area > 0 ? [edge.a, edge.b, c] : [edge.b, edge.a, c]
                let p = corners.map { flat[$0]! }
                guard abs(area) > near * near, !nodes.contains(where: { i in
                    !corners.contains(i) && (0..<3).allSatisfy { cross2(p[$0], p[($0 + 1) % 3], flat[i]!) > 0 }
                }) else { continue }
                for k in 0..<3 { sides[Edge(corners[k], corners[(k + 1) % 3]), default: []].append(triangles.count) }
                triangles.append(corners)
            }
        }
        // Une de a dos los triángulos que forman un cuadrilátero convexo, empezando por la diagonal más larga.
        var used = Set<Int>()
        let joins = sides.filter { $0.value.count == 2 && !cuts.contains($0.key) && !border.contains($0.key) }
            .map { (length: simd_length(flat[$0.key.a]! - flat[$0.key.b]!), edge: $0.key, pair: $0.value) }
            .sorted { ($0.length, $0.edge.a, $0.edge.b) > ($1.length, $1.edge.a, $1.edge.b) }
        for (_, edge, pair) in joins {
            guard !used.contains(pair[0]), !used.contains(pair[1]) else { continue }
            let first = triangles[pair[0]], k = first.firstIndex { $0 != edge.a && $0 != edge.b }!, d = triangles[pair[1]].first { $0 != edge.a && $0 != edge.b }!
            let quad = [first[k], first[(k + 1) % 3], d, first[(k + 2) % 3]], p = quad.map { flat[$0]! }
            let isConvex = (0..<4).allSatisfy { k in
                let a = p[k], b = p[(k + 1) % 4], c = p[(k + 2) % 4]
                return cross2(a, b, c) > 1e-3 * simd_length(b - a) * simd_length(c - b)
            }
            guard isConvex else { continue }
            used.formUnion(pair)
            addFace(quad, uv: quad.map { uvs[$0]! }, texture: face.texture)
        }
        for (i, corners) in triangles.enumerated() where !used.contains(i) { addFace(corners, uv: corners.map { uvs[$0]! }, texture: face.texture) }
        return cuts
    }
}
