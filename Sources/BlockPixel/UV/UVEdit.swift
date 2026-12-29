import Foundation
import simd

/// Lo que mueve una herramienta: caras enteras o esquinas sueltas.
enum UVTarget {
    case faces(Set<UVFaceID>)
    case corners(Set<UVCornerID>)
}

/// Hoja con las esquinas elegidas, agrupadas por isla.
private struct Working {
    var sheet: UVSheet
    /// Caras de cada isla.
    var islands: [[Int]]
    /// Esquinas elegidas de cada isla.
    var corners: [[Int]]

    init(_ project: Project, _ target: UVTarget) {
        switch target {
        case .faces(let faces):
            sheet = UVSheet(project, faces)
            islands = sheet.islands()
            corners = islands.map(sheet.corners)
        case .corners(let chosen):
            let sheet = UVSheet(project, Set(chosen.map(\.faceID)))
            islands = sheet.islands()
            // Una plantilla de Box UV se mueve entera.
            corners = islands.map { list in
                sheet.corners(list).filter { sheet.faces[sheet.owner[$0]].shape == .box || chosen.contains(sheet.cornerID($0)) }
            }
            self.sheet = sheet
        }
    }

    func shape(_ island: Int) -> UVSheet.Shape { sheet.faces[islands[island][0]].shape }

    func bounds(_ island: Int) -> UVRect {
        shape(island) == .box ? sheet.bounds(islands[island]) : UVRect(corners[island].lazy.map { sheet.uv[$0] })
    }

    var bounds: UVRect {
        var rect = UVRect()
        for i in islands.indices where !corners[i].isEmpty {
            let part = bounds(i)
            rect.add(part.low)
            rect.add(part.high)
        }
        return rect
    }

    mutating func move(_ island: Int, by offset: V2) { for c in corners[island] { sheet.uv[c] += offset } }

    /// Caras de malla de la isla, que son las únicas que se pueden deformar.
    func isPolygonal(_ island: Int) -> Bool { shape(island) == .polygon }
}

extension UVTools {
    enum Pivot {
        /// El centro de cada isla.
        case island
        /// El centro de toda la selección.
        case selection
        case point(V2)
    }

    enum Axis { case horizontal, vertical }

    enum Alignment { case left, right, top, bottom, centerX, centerY, auto }

    enum QuadSpacing {
        /// Todos iguales al cuadrilátero activo.
        case even
        /// Según el largo de cada arista en el modelo.
        case length
        /// Según el largo medio de cada fila, para que el resultado sea una grilla recta.
        case lengthAverage
    }

    // MARK: Transformaciones

    static func translate(_ project: inout Project, _ target: UVTarget, by offset: V2) {
        var work = Working(project, target)
        for i in work.islands.indices { work.move(i, by: offset) }
        work.sheet.write(to: &project)
    }

    /// Gira en el sentido de las agujas del reloj. Las islas de cubos y billboards giran al cuarto de vuelta más cercano.
    static func rotate(_ project: inout Project, _ target: UVTarget, degrees angle: Double, pivot: Pivot = .island) {
        guard angle.isFinite else { return }
        transform(&project, target, pivot) { p, isRectangle in
            let quarters = (angle / 90).rounded()
            if isRectangle || abs(angle - quarters * 90) < 1e-9 {
                let (s, c) = [(0.0, 1.0), (1, 0), (0, -1), (-1, 0)][Int(saturating: trimDegrees(quarters * 90) / 90 + 4) & 3]
                return V2(p.x * c - p.y * s, p.x * s + p.y * c)
            }
            return p.rotated(radians(angle))
        }
    }

    static func scale(_ project: inout Project, _ target: UVTarget, by factor: V2, pivot: Pivot = .island) {
        guard factor.x.isFinite, factor.y.isFinite else { return }
        transform(&project, target, pivot) { p, _ in p * factor }
    }

    /// Espeja de izquierda a derecha (`horizontal`) o de arriba abajo.
    static func mirror(_ project: inout Project, _ target: UVTarget, _ axis: Axis, pivot: Pivot = .island) {
        transform(&project, target, pivot) { p, _ in axis == .horizontal ? V2(-p.x, p.y) : V2(p.x, -p.y) }
        guard axis == .horizontal, case .faces(let faces) = target else { return }
        // La Box UV sí tiene su propio espejo.
        for id in Set(faces.map(\.node)) where project[id]?.cube?.boxUV == true {
            project.edit(id) { $0.cube!.mirrorUV.toggle(); $0.cube!.applyBoxUV() }
        }
    }

    /// `body` recibe el punto relativo al pivote y si la isla solo admite rectángulos.
    private static func transform(_ project: inout Project, _ target: UVTarget, _ pivot: Pivot, _ body: (V2, Bool) -> V2) {
        var work = Working(project, target)
        let whole = work.bounds.center
        for i in work.islands.indices where !work.corners[i].isEmpty {
            let own = work.bounds(i).center, center: V2
            switch pivot {
            case .island: center = own
            case .selection: center = whole
            case .point(let point): center = point
            }
            if work.shape(i) == .box {
                work.move(i, by: (center + body(own - center, true) - own).rounded(.toNearestOrAwayFromZero))
                continue
            }
            for c in work.corners[i] { work.sheet.uv[c] = center + body(work.sheet.uv[c] - center, work.shape(i) == .rectangle) }
        }
        work.sheet.write(to: &project)
    }

    // MARK: Alinear y repartir

    /// Alinea las esquinas entre sí o, con caras, islas enteras.
    static func align(_ project: inout Project, _ target: UVTarget, _ alignment: Alignment) {
        var work = Working(project, target), bounds = work.bounds, alignment = alignment
        guard !bounds.isEmpty else { return }
        var isWhole = true
        if case .corners = target { isWhole = false }
        if alignment == .auto {
            // El eje en el que ya están casi alineadas.
            let spread = isWhole ? UVRect(work.islands.indices.map { work.bounds($0).center }).size : bounds.size
            alignment = spread.x <= spread.y ? .centerX : .centerY
        }
        if isWhole, alignment == .centerX || alignment == .centerY { bounds = UVRect(work.islands.indices.map { work.bounds($0).center }) }
        func offset(_ box: UVRect) -> V2 {
            switch alignment {
            case .left: return V2(bounds.low.x - box.low.x, 0)
            case .right: return V2(bounds.high.x - box.high.x, 0)
            case .top: return V2(0, bounds.low.y - box.low.y)
            case .bottom: return V2(0, bounds.high.y - box.high.y)
            case .centerX: return V2(bounds.center.x - box.center.x, 0)
            case .centerY, .auto: return V2(0, bounds.center.y - box.center.y)
            }
        }
        for i in work.islands.indices where !work.corners[i].isEmpty {
            if isWhole || work.shape(i) == .box { work.move(i, by: offset(work.bounds(i))); continue }
            for c in work.corners[i] { work.sheet.uv[c] += offset(UVRect([work.sheet.uv[c]])) }
        }
        work.sheet.write(to: &project)
    }

    /// Deja el mismo espacio entre islas. Sin `gap`, la primera y la última no se mueven.
    static func distribute(_ project: inout Project, _ faces: Set<UVFaceID>, _ axis: Axis, gap: Double? = nil) {
        var work = Working(project, .faces(faces))
        let k = axis == .horizontal ? 0 : 1
        let boxes = work.islands.indices.map { work.bounds($0) }
        let order = boxes.indices.sorted { boxes[$0].center[k] == boxes[$1].center[k] ? $0 < $1 : boxes[$0].center[k] < boxes[$1].center[k] }
        guard order.count > (gap == nil ? 2 : 1) else { return }
        let first = boxes[order[0]], last = boxes[order[order.count - 1]]
        let used = boxes.reduce(0) { $0 + $1.size[k] }
        let space = gap ?? (last.high[k] - first.low[k] - used) / Double(order.count - 1)
        var place = first.low[k]
        for i in order {
            var offset = V2.zero
            offset[k] = place - boxes[i].low[k]
            work.move(i, by: offset)
            place += boxes[i].size[k] + space
        }
        work.sheet.write(to: &project)
    }

    /// Gira cada isla lo mínimo para que su dirección principal siga un eje.
    static func alignRotation(_ project: inout Project, _ faces: Set<UVFaceID>) {
        var work = Working(project, .faces(faces))
        for i in work.islands.indices where work.isPolygonal(i) {
            let corners = work.corners[i], center = work.bounds(i).center
            var angle = dominantAngle(corners.map { work.sheet.uv[$0] }, edges: corners.map { work.sheet.uv[work.sheet.next($0)] - work.sheet.uv[$0] })
            if angle > .pi / 4 { angle -= .pi / 2 }
            guard abs(angle) > 1e-9 else { continue }
            for c in corners { work.sheet.uv[c] = center + (work.sheet.uv[c] - center).rotated(-angle) }
        }
        work.sheet.write(to: &project)
    }

    /// Iguala la densidad de todas las islas. Sin `density` usa la media de la selección.
    static func averageScale(_ project: inout Project, _ faces: Set<UVFaceID>, density: Double? = nil) {
        var work = Working(project, .faces(faces))
        let areas = work.islands.map { list in list.reduce(V2.zero) { $0 + V2(work.sheet.area($1), abs(work.sheet.signedArea($1)) / 2) } }
        let usable = areas.indices.filter { work.shape($0) != .box && areas[$0].min() > 1e-9 }
        let total = usable.reduce(V2.zero) { $0 + areas[$1] }
        guard total.x > 0 else { return }
        let goal = density ?? (total.y / total.x).squareRoot()
        guard goal > 0, goal.isFinite else { return }
        for i in usable {
            let factor = goal * (areas[i].x / areas[i].y).squareRoot(), center = work.bounds(i).center
            for c in work.corners[i] { work.sheet.uv[c] = center + (work.sheet.uv[c] - center) * factor }
        }
        work.sheet.write(to: &project)
    }

    /// Estira la selección hasta llenar la zona, o la textura entera. Con `each`, cada isla por separado.
    static func fitToTexture(_ project: inout Project, _ faces: Set<UVFaceID>, area: UVRect? = nil, keepAspect: Bool = false, each: Bool = false) {
        var work = Working(project, .faces(faces))
        let sizes = areaSizes(project, work.sheet)
        let islands = work.islands.indices.filter { work.shape($0) != .box }
        // Cada textura tiene su propio espacio.
        let groups = each ? islands.map { [$0] } : Array(Dictionary(grouping: islands) { work.sheet.faces[work.islands[$0][0]].texture }.values)
        for group in groups {
            let zone = area ?? UVRect(low: .zero, high: sizes[work.sheet.faces[work.islands[group[0]][0]].texture]!)
            let corners = group.flatMap { work.corners[$0] }, box = UVRect(corners.map { work.sheet.uv[$0] })
            var factor = V2(box.size.x > 1e-9 ? zone.size.x / box.size.x : 1, box.size.y > 1e-9 ? zone.size.y / box.size.y : 1)
            if keepAspect { factor = V2(repeating: factor.min()) }
            for c in corners { work.sheet.uv[c] = zone.center + (work.sheet.uv[c] - box.center) * factor }
        }
        work.sheet.write(to: &project)
    }

    // MARK: Píxeles, unir y separar

    /// Lleva las esquinas a píxeles enteros. Con `wholeIslands` mueve cada isla sin deformarla.
    static func snapToPixels(_ project: inout Project, _ target: UVTarget, wholeIslands: Bool = false) {
        var work = Working(project, target)
        for i in work.islands.indices where !work.corners[i].isEmpty {
            let pixel = pixelSize(project, work.sheet.faces[work.islands[i][0]].texture)
            func snapped(_ p: V2) -> V2 { (p / pixel).rounded(.toNearestOrAwayFromZero) * pixel }
            if wholeIslands || work.shape(i) == .box {
                let low = work.bounds(i).low
                work.move(i, by: snapped(low) - low)
                continue
            }
            for c in work.corners[i] { work.sheet.uv[c] = snapped(work.sheet.uv[c]) }
            guard work.shape(i) == .rectangle else { continue }
            for f in work.islands[i] {
                // Un rectángulo angosto no debe quedar sin píxeles.
                let range = work.sheet.faces[f].corners, old = UVRect(work.sheet.original[range]), new = UVRect(work.sheet.uv[range])
                for k in 0..<2 where old.size[k] > 1e-6 && new.size[k] < 1e-9 {
                    for c in range where work.sheet.original[c][k] > old.center[k] { work.sheet.uv[c][k] += pixel[k] }
                }
            }
        }
        work.sheet.write(to: &project)
    }

    /// Junta en su punto medio las esquinas que están a menos de `distance`.
    static func weld(_ project: inout Project, _ target: UVTarget, distance: Double) {
        guard distance > 0, distance.isFinite else { return }
        var work = Working(project, target)
        let corners = work.corners.indices.filter { work.shape($0) != .box }.flatMap { work.corners[$0] }
        var sets = UnionFind(corners.count), grid: [SIMD2<Int>: [Int]] = [:]
        for (i, c) in corners.enumerated() {
            let p = work.sheet.uv[c], cell = SIMD2(Int(saturating: (p.x / distance).rounded(.down)), Int(saturating: (p.y / distance).rounded(.down)))
            for y in -1...1 {
                for x in -1...1 {
                    for j in grid[cell &+ SIMD2(x, y)] ?? [] where simd_distance(work.sheet.uv[corners[j]], p) <= distance && sets.root(j) != sets.root(i) {
                        if work.sheet.faces[work.sheet.owner[corners[j]]].texture == work.sheet.faces[work.sheet.owner[c]].texture { sets.join(i, j) }
                    }
                }
            }
            grid[cell, default: []].append(i)
        }
        for group in sets.groups() where group.count > 1 {
            // Cada posición distinta pesa una sola vez, aunque la compartan muchas caras.
            var places: [V2] = []
            for i in group where !places.contains(work.sheet.uv[corners[i]]) { places.append(work.sheet.uv[corners[i]]) }
            let middle = places.reduce(.zero, +) / Double(places.count)
            for i in group { work.sheet.uv[corners[i]] = middle }
        }
        work.sheet.write(to: &project)
    }

    /// Junta las esquinas de un mismo vértice del modelo donde las tiene la cara activa, o en su punto medio.
    static func mergeCorners(_ project: inout Project, _ corners: Set<UVCornerID>, active: UVFaceID? = nil) {
        var work = Working(project, .corners(corners))
        let list = work.corners.indices.filter { work.shape($0) != .box }.flatMap { work.corners[$0] }
        for group in Dictionary(grouping: list, by: { work.sheet.vertices[$0] }).values where group.count > 1 {
            let main = group.first { work.sheet.faces[work.sheet.owner[$0]].id == active }
            let place = main.map { work.sheet.uv[$0] } ?? group.reduce(.zero) { $0 + work.sheet.uv[$1] } / Double(group.count)
            for c in group { work.sheet.uv[c] = place }
        }
        work.sheet.write(to: &project)
    }

    /// Separa las caras de la isla a la que pertenecen, corriéndolas `offset`.
    static func split(_ project: inout Project, _ faces: Set<UVFaceID>, offset: V2 = V2(1, 1)) {
        let all = UVSheet(project, allFaces(project, Set(faces.map(\.node))))
        // Una isla elegida entera ya está separada.
        var moved = Set<UVFaceID>()
        for island in all.islands() {
            let ids = island.map { all.faces[$0].id }, chosen = ids.filter(faces.contains)
            if chosen.count < ids.count, all.faces[island[0]].shape != .box { moved.formUnion(chosen) }
        }
        translate(&project, .faces(moved), by: offset)
    }

    // MARK: Coser

    /// Arista del modelo que dos islas comparten sin coincidir en la textura.
    private struct SharedEdge {
        /// Esquinas de cada lado, ordenadas para que coincidan los vértices.
        let a: (Int, Int), b: (Int, Int)
        let length: Double
    }

    /// Une las islas por las aristas que comparten en el modelo: gira y mueve cada una junto a la que
    /// contiene a `fixed`, o junto a la más grande, y pega los vértices que quedan a menos de `limit`.
    /// Sin `fixed`, lo que sobresale de la textura vuelve adentro si entra.
    static func stitch(_ project: inout Project, _ faces: Set<UVFaceID>, fixed: UVFaceID? = nil, limit: Double = 0.5) {
        var work = Working(project, .faces(faces))
        attach(&work, fixed: fixed, limit: limit, joinsLoose: false)
        if fixed == nil {
            let sizes = areaSizes(project, work.sheet)
            for island in work.sheet.islands() where work.sheet.faces[island[0]].shape != .box {
                let box = work.sheet.bounds(island), texture = work.sheet.faces[island[0]].texture, pixel = pixelSize(project, texture)
                let room = sizes[texture]! - box.size
                var offset = V2.zero
                for k in 0..<2 where room[k] >= 0 {
                    if box.low[k] < 0 { offset[k] = min((-box.low[k] / pixel[k]).rounded(.up) * pixel[k], room[k] - box.low[k]) }
                    if box.low[k] > room[k] { offset[k] = max((room[k] - box.low[k]) / pixel[k], -box.low[k] / pixel[k]).rounded(.down) * pixel[k] }
                }
                for c in work.sheet.corners(island) { work.sheet.uv[c] += offset }
            }
        }
        work.sheet.write(to: &project)
    }

    /// Como `stitch`, pero sin deformar nada. Las caras que no comparten una arista con la activa se
    /// unen por la más cercana en la textura.
    static func connectFaces(_ project: inout Project, _ faces: Set<UVFaceID>, active: UVFaceID) {
        var work = Working(project, .faces(faces.union([active])))
        attach(&work, fixed: active, limit: 0, joinsLoose: true)
        work.sheet.write(to: &project)
    }

    private static func attach(_ work: inout Working, fixed: UVFaceID?, limit: Double, joinsLoose: Bool) {
        let sheet = work.sheet
        var island = [Int](repeating: -1, count: sheet.faces.count)
        for (i, list) in work.islands.enumerated() { for f in list { island[f] = i } }
        var shared = [[SharedEdge]](repeating: [], count: work.islands.count)
        sheet.forEachEdge { group in
            for (i, a) in group.enumerated() {
                for b in group.dropFirst(i + 1) where island[sheet.owner[a]] != island[sheet.owner[b]]
                    && sheet.faces[sheet.owner[a]].texture == sheet.faces[sheet.owner[b]].texture {
                    let same = sheet.isSameDirection(a, b), length = simd_distance(sheet.points[a], sheet.points[sheet.next(a)])
                    let first = (a, sheet.next(a)), second = same ? (b, sheet.next(b)) : (sheet.next(b), b)
                    shared[island[sheet.owner[a]]].append(SharedEdge(a: first, b: second, length: length))
                    shared[island[sheet.owner[b]]].append(SharedEdge(a: second, b: first, length: length))
                }
            }
        }
        let sizes = work.islands.map { $0.reduce(0) { $0 + abs(sheet.signedArea($1)) } }
        let start = sheet.faces.firstIndex { $0.id == fixed }.map { island[$0] }
        var isPlaced = [Bool](repeating: false, count: work.islands.count), pending = Set(work.islands.indices.filter { work.shape($0) != .box })
        /// Largo de aristas que cada isla pendiente comparte con las ya colocadas.
        var pull: [Int: Double] = [:]

        func place(_ i: Int) {
            isPlaced[i] = true
            pending.remove(i)
            pull[i] = nil
            for edge in shared[i] { let other = island[sheet.owner[edge.b.0]]; if pending.contains(other) { pull[other, default: 0] += edge.length } }
        }

        if let start { place(start) }
        while !pending.isEmpty {
            if let next = pull.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key {
                join(&work, next, shared[next].filter { isPlaced[island[sheet.owner[$0.b.0]]] }, isPlaced, limit)
                place(next)
                continue
            }
            // Otro grupo sin aristas en común: empieza por su isla más grande.
            let next = pending.max { sizes[$0] == sizes[$1] ? $0 > $1 : sizes[$0] < sizes[$1] }!
            if joinsLoose, let edge = nearestEdge(work, next, isPlaced) { join(&work, next, [edge], isPlaced, limit) }
            place(next)
        }
    }

    /// Mueve la isla para que coincida con la mayor cantidad posible de aristas sin pisar a las demás.
    private static func join(_ work: inout Working, _ island: Int, _ edges: [SharedEdge], _ isPlaced: [Bool], _ limit: Double) {
        let uv = work.sheet.uv, isPolygon = work.isPolygonal(island)
        typealias Motion = (turn: V2, from: V2, to: V2)
        func apply(_ m: Motion, _ p: V2) -> V2 {
            let d = p - m.from
            return m.to + V2(d.x * m.turn.x - d.y * m.turn.y, d.x * m.turn.y + d.y * m.turn.x)
        }
        /// Movimiento rígido que mejor lleva unas aristas sobre otras.
        func motion(_ list: [SharedEdge]) -> Motion {
            let pairs = list.flatMap { [(uv[$0.a.0], uv[$0.b.0]), (uv[$0.a.1], uv[$0.b.1])] }
            let from = pairs.reduce(V2.zero) { $0 + $1.0 } / Double(pairs.count), to = pairs.reduce(V2.zero) { $0 + $1.1 } / Double(pairs.count)
            var turn = pairs.reduce(V2.zero) { sum, pair in
                let p = pair.0 - from, q = pair.1 - to
                return sum + V2(simd_dot(p, q), p.x * q.y - p.y * q.x)
            }
            turn = turn.length > 1e-12 ? turn / turn.length : V2(1, 0)
            if !isPolygon { turn = abs(turn.x) >= abs(turn.y) ? V2(turn.x < 0 ? -1 : 1, 0) : V2(0, turn.y < 0 ? -1 : 1) }
            return (turn, from, to)
        }
        func isClose(_ m: Motion, _ edge: SharedEdge) -> Bool {
            let slack = max(simd_distance(uv[edge.b.0], uv[edge.b.1]) * 0.05, 1e-3)
            return simd_distance(apply(m, uv[edge.a.0]), uv[edge.b.0]) <= slack && simd_distance(apply(m, uv[edge.a.1]), uv[edge.b.1]) <= slack
        }

        var options = edges.sorted { $0.length > $1.length }.prefix(48).map { edge -> (edges: [SharedEdge], length: Double) in
            let m = motion([edge]), matching = edges.filter { isClose(m, $0) }
            return matching.isEmpty ? ([edge], 0) : (matching, matching.reduce(0) { $0 + $1.length })
        }
        options.sort { $0.length > $1.length }
        let placed = work.islands.indices.filter { isPlaced[$0] }.flatMap { work.islands[$0] }.map { (box: UVRect(work.sheet.polygon($0)), face: $0) }
        func collides(_ m: Motion) -> Bool {
            work.islands[island].contains { face in
                let polygon = work.sheet.polygon(face).map { apply(m, $0) }, box = UVRect(polygon)
                return placed.contains { other in
                    guard box.low.x < other.box.high.x, box.low.y < other.box.high.y, other.box.low.x < box.high.x, other.box.low.y < box.high.y else { return false }
                    let parts = convexParts(work.sheet.polygon(other.face))
                    return convexParts(polygon).contains { a in parts.contains { overlap(a, $0, tolerance: 0.05) } }
                }
            }
        }
        guard let best = options.prefix(8).first(where: { !collides(motion($0.edges)) }) ?? options.first else { return }
        let m = motion(best.edges)
        for c in work.corners[island] { work.sheet.uv[c] = apply(m, uv[c]) }
        guard isPolygon, limit > 0 else { return }
        var target: [V2: V2] = [:]
        for edge in best.edges where isClose(m, edge) {
            for (a, b) in [(edge.a.0, edge.b.0), (edge.a.1, edge.b.1)] where simd_distance(work.sheet.uv[a], uv[b]) <= limit { target[uv[a]] = uv[b] }
        }
        for c in work.corners[island] { if let place = target[uv[c]] { work.sheet.uv[c] = place } }
    }

    /// La arista de las islas colocadas más cercana a alguna de esta isla.
    private static func nearestEdge(_ work: Working, _ island: Int, _ isPlaced: [Bool]) -> SharedEdge? {
        let sheet = work.sheet, others = work.islands.indices.filter { isPlaced[$0] }.flatMap { work.corners[$0] }
        var best = Double.infinity, result: SharedEdge?
        for a in work.corners[island] {
            for b in others {
                // Dos caras vecinas recorren su arista en sentidos opuestos.
                let (a1, b1) = (sheet.next(a), sheet.next(b))
                let distance = simd_distance(sheet.uv[a], sheet.uv[b1]) + simd_distance(sheet.uv[a1], sheet.uv[b])
                if distance < best { (best, result) = (distance, SharedEdge(a: (a, a1), b: (b1, b), length: 1)) }
            }
        }
        return result
    }

    // MARK: Costuras

    /// Marca como costura las aristas donde las UV están cortadas, y quita las que ya no cortan nada.
    static func seamsFromIslands(_ project: inout Project, _ faces: Set<UVFaceID>) {
        let sheet = UVSheet(project, faces)
        var changes: [NodeID: [Edge: Bool]] = [:]
        sheet.forEachEdge { group in
            guard group.count > 1 else { return }
            let first = group.first!, isCut = group.dropFirst().contains { !sheet.isConnected(first, $0) }
            edge(sheet, project, first) { changes[$0, default: [:]][$1] = isCut }
        }
        for (id, edges) in changes {
            project.edit(id) { node in
                for (edge, isCut) in edges {
                    if isCut { node.mesh!.seams[edge] = .divide } else if node.mesh!.seams[edge] == .divide { node.mesh!.seams[edge] = nil }
                }
            }
        }
    }

    /// Marca como costura las aristas entre dos caras de la selección con más de `angle` grados.
    static func markSharpSeams(_ project: inout Project, _ faces: Set<UVFaceID>, angle: Double) {
        let sheet = UVSheet(project, faces), limit = cos(radians(clamp(angle, 0, 180))) - 1e-9
        var changes: [NodeID: [Edge]] = [:]
        sheet.forEachEdge { group in
            guard group.count > 1 else { return }
            let normals = group.compactMap { corner -> V3? in
                let id = sheet.faces[sheet.owner[corner]].id
                guard let mesh = project[id.node]?.mesh else { return nil }
                return mesh.normal(mesh.faces[id.face])
            }
            guard normals.count > 1, normals.dropFirst().contains(where: { simd_dot($0, normals[0]) < limit }) else { return }
            edge(sheet, project, group.first!) { changes[$0, default: []].append($1) }
        }
        for (id, edges) in changes { project.edit(id) { node in for edge in edges { node.mesh!.seams[edge] = .divide } } }
    }

    /// Nodo y arista de la malla para la arista que empieza en la esquina. No hace nada en los cubos.
    private static func edge(_ sheet: UVSheet, _ project: Project, _ corner: Int, _ body: (NodeID, Edge) -> Void) {
        let face = sheet.faces[sheet.owner[corner]]
        guard face.shape == .polygon, let mesh = project[face.id.node]?.mesh else { return }
        let source = mesh.faces[face.id.face]
        body(face.id.node, Edge(source.vertex(corner - face.first), source.vertex(sheet.next(corner) - face.first)))
    }

    // MARK: Relajar y rectificar

    /// Reduce la deformación de cada isla partiendo de sus UV actuales. Las esquinas de `pinned` no se mueven.
    static func minimizeStretch(_ project: inout Project, _ faces: Set<UVFaceID>, iterations: Int = 20, pinned: Set<UVCornerID> = []) {
        var work = Working(project, .faces(faces))
        for i in work.islands.indices where work.isPolygonal(i) {
            let list = work.islands[i], sheet = work.sheet
            let area = list.reduce(V2.zero) { $0 + V2(sheet.area($1), sheet.signedArea($1) / 2) }
            guard area.x > 1e-12, abs(area.y) > 1e-12 else { continue }
            let patch = UVPatch(sheet, list) { sheet.isConnected($0, $1) }, topology = patch.topology()
            var solver = UVSolver(patch, topology)
            // El cálculo usa unidades del modelo, Y hacia arriba y caras sin espejar.
            let density = (abs(area.y) / area.x).squareRoot(), flip = V2(area.y > 0 ? -1 : 1, -1) / density
            var start = [V2](repeating: .zero, count: topology.count), isFixed = [Bool](repeating: false, count: topology.count)
            for (h, c) in patch.origin.enumerated() {
                start[topology.vertex[h]] = sheet.uv[c] * flip
                if !pinned.isEmpty, pinned.contains(sheet.cornerID(c)) { isFixed[topology.vertex[h]] = true }
            }
            let fixedCount = isFixed.filter { $0 }.count
            var uv = start
            if solver.isFlipped(uv) {
                // Desde una isla doblada no se puede relajar: se aplana de nuevo.
                guard let fresh = fixedCount > 1 ? solver.conformal(fixed: isFixed, guess: start) : solver.start(patch, topology) else { continue }
                uv = fresh
                if fixedCount < 2 {
                    let scale = (solver.totalArea / max(solver.area(uv), 1e-30)).squareRoot()
                    uv = uv.map { $0 * scale }
                    if solver.isFlipped(uv), topology.isDisk { uv = solver.circular(border: topology.loops[0].map { (topology.vertex[$0], patch.length($0)) }) }
                    uv = aligned(uv, to: start, pivot: isFixed.firstIndex(of: true))
                }
            }
            solver.relax(&uv, fixed: fixedCount > 0 ? isFixed : nil, iterations: max(0, iterations))
            if fixedCount == 0 { uv = aligned(uv, to: start, pivot: nil) }
            for (h, c) in patch.origin.enumerated() { work.sheet.uv[c] = uv[topology.vertex[h]] / flip }
        }
        work.sheet.write(to: &project)
    }

    /// Gira y mueve `points` para quedar lo más cerca posible de `goal`, sin mover `pivot` si se indica.
    private static func aligned(_ points: [V2], to goal: [V2], pivot: Int?) -> [V2] {
        let count = Double(max(points.count, 1))
        let from = pivot.map { points[$0] } ?? points.reduce(.zero, +) / count, to = pivot.map { goal[$0] } ?? goal.reduce(.zero, +) / count
        let turn = zip(points, goal).reduce(V2.zero) { sum, pair in
            let p = pair.0 - from, q = pair.1 - to
            return sum + V2(simd_dot(p, q), p.x * q.y - p.y * q.x)
        }
        let angle = turn.length > 1e-12 ? atan2(turn.y, turn.x) : 0
        return points.map { to + ($0 - from).rotated(angle) }
    }

    /// Continúa el cuadrilátero activo por sus vecinos, como «Follow Active Quads» de Blender.
    static func followActiveQuads(_ project: inout Project, _ faces: Set<UVFaceID>, active: UVFaceID, spacing: QuadSpacing = .lengthAverage) {
        var sheet = UVSheet(project, faces.union([active]))
        guard let first = sheet.faces.firstIndex(where: { $0.id == active }), sheet.faces[first].shape == .polygon, sheet.faces[first].count == 4 else { return }
        follow(&sheet, Array(sheet.faces.indices), from: first, spacing)
        sheet.write(to: &project)
    }

    /// Extiende el cuadrilátero `first` por aristas compartidas. Devuelve las caras alcanzadas.
    @discardableResult
    private static func follow(_ sheet: inout UVSheet, _ faces: [Int], from first: Int, _ spacing: QuadSpacing) -> Set<Int> {
        let source = sheet, allowed = Set(faces.filter { source.faces[$0].shape == .polygon && source.faces[$0].count == 4 })
        var twins = [Int](repeating: -1, count: sheet.uv.count), rows = UnionFind(sheet.uv.count)
        sheet.forEachEdge { group in
            let pair = group.filter { allowed.contains(source.owner[$0]) }
            for c in pair.dropFirst() { rows.join(pair[0], c) }
            if pair.count == 2, !source.isSameDirection(pair[0], pair[1]) { (twins[pair[0]], twins[pair[1]]) = (pair[1], pair[0]) }
        }
        func corner(_ face: Int, _ base: Int, _ offset: Int) -> Int {
            let start = source.faces[face].first
            return start + (base - start + offset) % 4
        }
        func length(_ c: Int) -> Double { simd_distance(source.points[c], source.points[source.next(c)]) }
        // Las aristas enfrentadas de un cuadrilátero son de la misma fila.
        for f in allowed.sorted() { let c = source.faces[f].first; rows.join(c, c + 2); rows.join(c + 1, c + 3) }
        var totals: [Int: V2] = [:]
        if spacing == .lengthAverage { for f in allowed { for c in source.faces[f].corners { totals[rows.root(c), default: .zero] += V2(length(c), 1) } } }
        func measure(_ c: Int) -> Double {
            switch spacing {
            case .even: return 1
            case .length: return length(c)
            case .lengthAverage: let sum = totals[rows.root(c)]!; return sum.x / sum.y
            }
        }

        var done: Set<Int> = [first], queue = [first], i = 0
        while i < queue.count {
            let face = queue[i]
            i += 1
            for a in source.faces[face].corners where twins[a] >= 0 {
                let b = twins[a], next = source.owner[b]
                guard done.insert(next).inserted else { continue }
                // La vecina recorre la arista al revés: b coincide con el final de a.
                let a1 = corner(face, a, 1), a2 = corner(face, a, 2), a3 = corner(face, a, 3)
                let b1 = corner(next, b, 1), b2 = corner(next, b, 2), b3 = corner(next, b, 3)
                let left = measure(b1) / max(measure(a3), 1e-9), right = measure(b3) / max(measure(a1), 1e-9)
                sheet.uv[b1] = sheet.uv[a]
                sheet.uv[b] = sheet.uv[a1]
                sheet.uv[b2] = sheet.uv[a] + (sheet.uv[a] - sheet.uv[a3]) * left
                sheet.uv[b3] = sheet.uv[a1] + (sheet.uv[a1] - sheet.uv[a2]) * right
                queue.append(next)
            }
        }
        return done
    }

    /// Convierte cada isla de cuadriláteros en una grilla recta, con su tamaño y posición actuales.
    static func straighten(_ project: inout Project, _ faces: Set<UVFaceID>) {
        var work = Working(project, .faces(faces))
        for i in work.islands.indices where work.isPolygonal(i) {
            let list = work.islands[i], before = work.sheet
            let quads = list.filter { before.faces[$0].count == 4 && before.area($0) > 1e-12 }
            let areas = list.reduce(V2.zero) { $0 + V2(before.area($1), abs(before.signedArea($1)) / 2) }
            guard !quads.isEmpty, areas.min() > 1e-12 else { continue }
            // Parte del cuadrilátero que ya se parece más a un rectángulo.
            func skew(_ f: Int) -> Double {
                before.faces[f].corners.reduce(0) { sum, c in
                    let p = (before.uv[before.next(c)] - before.uv[c]), q = before.uv[before.next(before.next(c))] - before.uv[before.next(c)]
                    return sum + abs(simd_dot(p, q)) / max(p.length * q.length, 1e-12)
                }
            }
            let first = quads.min { skew($0) < skew($1) }!, c = Array(before.faces[first].corners)
            func side(_ k: Int) -> Double { simd_distance(before.points[c[k]], before.points[c[(k + 1) % 4]]) }
            let density = (areas.y / areas.x).squareRoot(), width = (side(1) + side(3)) / 2 * density, height = (side(0) + side(2)) / 2 * density
            // Conserva hacia dónde apunta la primera arista, redondeado a un eje, y el espejado.
            var down = before.uv[c[1]] - before.uv[c[0]] + before.uv[c[2]] - before.uv[c[3]]
            down = abs(down.y) >= abs(down.x) ? V2(0, down.y < 0 ? -1 : 1) : V2(down.x < 0 ? -1 : 1, 0)
            let across = (before.signedArea(first) > 0 ? down.perpendicular : -down.perpendicular) * width, along = down * height
            for (k, value) in [V2.zero, along, along + across, across].enumerated() { work.sheet.uv[c[k]] = value }
            let reached = follow(&work.sheet, list, from: first, .lengthAverage)

            var places: [V2: V2] = [:]
            for f in reached.sorted() { for c in before.faces[f].corners { places[before.uv[c]] = work.sheet.uv[c] } }
            let moved = UVRect(places.values), old = UVRect(places.keys)
            // Los triángulos pegados a la grilla siguen a los vértices que comparten.
            for f in list where !reached.contains(f) { for c in before.faces[f].corners { if let place = places[before.uv[c]] { work.sheet.uv[c] = place } } }
            for f in list { for c in before.faces[f].corners where reached.contains(f) || places[before.uv[c]] != nil { work.sheet.uv[c] += old.center - moved.center } }
        }
        work.sheet.write(to: &project)
    }

    /// Endereza una línea de esquinas sobre el eje más cercano, conservando el largo de cada tramo.
    static func straighten(_ project: inout Project, _ corners: Set<UVCornerID>) {
        var work = Working(project, .corners(corners))
        let list = work.corners.indices.filter { work.shape($0) != .box }.flatMap { work.corners[$0] }, chosen = Set(list)
        // Un punto por posición, unido por las aristas con los dos extremos elegidos.
        var number: [V2: Int] = [:], places: [V2] = [], links: [Set<Int>] = []
        for c in list where number[work.sheet.uv[c]] == nil {
            number[work.sheet.uv[c]] = places.count
            places.append(work.sheet.uv[c])
            links.append([])
        }
        for c in list where chosen.contains(work.sheet.next(c)) {
            let a = number[work.sheet.uv[c]]!, b = number[work.sheet.uv[work.sheet.next(c)]]!
            if a != b { links[a].insert(b); links[b].insert(a) }
        }
        var result = places, visited = [Bool](repeating: false, count: places.count)
        for start in places.indices where links[start].count == 1 && !visited[start] {
            var path = [start]
            visited[start] = true
            while let next = links[path[path.count - 1]].filter({ !visited[$0] }).min() { visited[next] = true; path.append(next) }
            guard path.count > 2 else { continue }
            let span = places[path[path.count - 1]] - places[start], k = abs(span.x) >= abs(span.y) ? 0 : 1
            let level = path.reduce(0) { $0 + places[$1][1 - k] } / Double(path.count)
            var lengths = [0.0]
            for (a, b) in zip(path, path.dropFirst()) { lengths.append(lengths[lengths.count - 1] + simd_distance(places[a], places[b])) }
            let sign: Double = span[k] < 0 ? -1 : 1, middle = (places[start][k] + places[path[path.count - 1]][k]) / 2
            for (i, p) in path.enumerated() {
                result[p][k] = middle + sign * (lengths[i] - lengths[lengths.count - 1] / 2)
                result[p][1 - k] = level
            }
        }
        for c in list { work.sheet.uv[c] = result[number[work.sheet.uv[c]]!] }
        work.sheet.write(to: &project)
    }

    // MARK: Equivalentes de Blockbench

    /// Tamaño según la geometría. Los cubos conservan esquina, giro y espejado; las caras de malla, su centro.
    static func autoUV(_ project: inout Project, _ faces: Set<UVFaceID>, clampToTexture: Bool = true) {
        let polygons = faces.filter { project[$0.node]?.mesh != nil }
        if !polygons.isEmpty { unwrap(&project, polygons, method: .perFace, pack: false) }
        editRectangles(&project, faces) { face, size, area in
            var length = face.rotation % 180 == 0 ? size : V2(size.y, size.x)
            var low = simd_min(V2(face.uv.x, face.uv.y), V2(face.uv.z, face.uv.w))
            if clampToTexture {
                length = simd_min(length, area)
                low = simd_max(simd_min(low, area - length), .zero)
            }
            let high = low + length, isFlippedX = face.uv.x > face.uv.z, isFlippedY = face.uv.y > face.uv.w
            face.uv = V4(isFlippedX ? high.x : low.x, isFlippedY ? high.y : low.y, isFlippedX ? low.x : high.x, isFlippedY ? low.y : high.y)
        }
    }

    /// UV según la posición del cubo en el espacio, para que cubos vecinos continúen la textura.
    static func relativeAuto(_ project: inout Project, _ faces: Set<UVFaceID>) {
        for (id, list) in Dictionary(grouping: faces, by: \.node) {
            guard var cube = project[id]?.cube, !cube.boxUV else { continue }
            cube.autoUV = 2
            cube.applyAutoUV(uvSize: project.uvSize(for:))
            project.edit(id) { node in
                for face in list where (0..<6).contains(face.face) { node.cube!.faces[face.face].uv = cube.faces[face.face].uv }
                node.cube!.autoUV = 0
            }
        }
    }

    static func projectFromView(_ project: inout Project, _ faces: Set<UVFaceID>, camera: Camera, aspect: Double, texelDensity: Double = 1) {
        unwrap(&project, faces, method: .view(camera, aspect: aspect), texelDensity: texelDensity, pack: false)
    }

    /// Intercambia ancho y alto de las caras de cubos y billboards, sin salirse de la textura.
    static func turnMapping(_ project: inout Project, _ faces: Set<UVFaceID>) {
        editRectangles(&project, faces) { face, _, area in
            let old = UVRect([V2(face.uv.x, face.uv.y), V2(face.uv.z, face.uv.w)]), size = V2(old.size.y, old.size.x)
            let low = simd_max(simd_min(old.low, area - size), .zero), high = low + size
            // Como en Blockbench, el espejado de cada lado pasa al otro.
            let isFlippedX = face.uv.y > face.uv.w, isFlippedY = face.uv.x > face.uv.z
            face.uv = V4(isFlippedX ? high.x : low.x, isFlippedY ? high.y : low.y, isFlippedX ? low.x : high.x, isFlippedY ? low.y : high.y)
        }
    }

    /// Cada cara ocupa la textura entera.
    static func maximize(_ project: inout Project, _ faces: Set<UVFaceID>) {
        editRectangles(&project, faces) { face, _, area in face.uv = V4(0, 0, area.x, area.y) }
        var sheet = UVSheet(project, faces.filter { project[$0.node]?.mesh != nil })
        let sizes = areaSizes(project, sheet)
        for face in sheet.faces {
            let box = UVRect(sheet.uv[face.corners]), area = sizes[face.texture]!
            guard box.size.min() > 1e-9 else { continue }
            for c in face.corners { sheet.uv[c] = (sheet.uv[c] - box.low) / box.size * area }
        }
        sheet.write(to: &project)
    }

    /// `body` recibe la cara, su tamaño en el modelo y el de la textura. Deja afuera los cubos con Box UV.
    private static func editRectangles(_ project: inout Project, _ faces: Set<UVFaceID>, _ body: (inout CubeFace, V2, V2) -> Void) {
        for (id, list) in Dictionary(grouping: faces, by: \.node) {
            if let cube = project[id]?.cube, !cube.boxUV {
                var edited = cube.faces
                for side in list.compactMap({ Side(rawValue: $0.face) }) {
                    let size = V2(abs(cube.size[side.uvAxes.0]), abs(cube.size[side.uvAxes.1]))
                    body(&edited[side.rawValue], size, project.uvSize(for: edited[side.rawValue].texture))
                }
                project.edit(id) { $0.cube!.faces = edited; $0.cube!.autoUV = 0 }
            } else if var billboard = project[id]?.billboard {
                body(&billboard.face, simd_abs(billboard.size), project.uvSize(for: billboard.face.texture))
                project.edit(id) { $0.billboard = billboard }
            }
        }
    }
}
