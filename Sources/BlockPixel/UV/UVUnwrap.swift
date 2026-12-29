import Accelerate
import Foundation
import simd

// MARK: - Sistema disperso

/// Matriz simétrica de bloques 2×2 con el patrón de una malla. Se resuelve por gradiente
/// conjugado; el precondicionador es una factorización de Cholesky, así que converge en pocos
/// pasos aunque la malla sea larga y angosta.
private struct BlockSystem {
    private let count: Int
    private var columns: [Int] = [0]
    private var rows: [Int32] = []
    private var values: [simd_double2x2]
    /// Bloques ab, bc y ca de cada triángulo. En negativo (-1 - i) si se guarda traspuesto.
    private var slots: [SIMD3<Int>] = []

    init(count: Int, triangles: [SIMD3<Int>]) {
        self.count = count
        func key(_ a: Int, _ b: Int) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }
        var keys = (0..<count).map { key($0, $0) }
        for t in triangles { keys += [key(t.x, t.y), key(t.y, t.z), key(t.z, t.x)] }
        keys.sort()
        var unique: [UInt64] = []
        for k in keys where unique.last != k { unique.append(k) }
        for k in unique {
            while columns.count <= Int(k >> 32) { columns.append(rows.count) }
            rows.append(Int32(truncatingIfNeeded: k))
        }
        columns.append(rows.count)
        values = [simd_double2x2](repeating: simd_double2x2(), count: rows.count)
        let (starts, list) = (columns, rows)
        func slot(_ a: Int, _ b: Int) -> Int {
            var low = starts[min(a, b)], high = starts[min(a, b) + 1]
            while low < high {
                let middle = (low + high) / 2
                if Int(list[middle]) < max(a, b) { low = middle + 1 } else { high = middle }
            }
            return a >= b ? low : -1 - low
        }
        slots = triangles.map { SIMD3(slot($0.x, $0.y), slot($0.y, $0.z), slot($0.z, $0.x)) }
    }

    /// Pone la matriz en cero, con `diagonal` en la diagonal.
    mutating func reset(diagonal: Double) {
        for i in values.indices { values[i] = simd_double2x2() }
        for j in 0..<count { values[columns[j]] = simd_double2x2(diagonal: V2(diagonal, diagonal)) }
    }

    mutating func addDiagonal(_ vertex: Int, _ block: simd_double2x2) { values[columns[vertex]] += block }

    /// Suma los bloques (fila, columna) ab, bc y ca del triángulo.
    mutating func add(_ triangle: Int, _ ab: simd_double2x2, _ bc: simd_double2x2, _ ca: simd_double2x2) {
        let s = slots[triangle]
        if s.x >= 0 { values[s.x] += ab } else { values[-1 - s.x] += ab.transpose }
        if s.y >= 0 { values[s.y] += bc } else { values[-1 - s.y] += bc.transpose }
        if s.z >= 0 { values[s.z] += ca } else { values[-1 - s.z] += ca.transpose }
    }

    /// Los vértices de `fixed` conservan el valor de `guess`.
    mutating func solve(_ right: [V2], guess: [V2], fixed: [Bool]?) -> [V2] {
        var right = right
        if let fixed { eliminate(fixed, guess, &right) }
        let limit = right.reduce(0) { $0 + simd_length_squared($1) } * 1e-26
        guard limit > 0 else { return right }

        return withPreconditioner { precondition, steps in
            var x = precondition(right)
            var residual = right
            multiply(x).enumerated().forEach { residual[$0.offset] -= $0.element }
            var z = precondition(residual), direction = z
            var rho = zip(residual, z).reduce(0) { $0 + simd_dot($1.0, $1.1) }
            for _ in 0..<steps {
                if residual.reduce(0, { $0 + simd_length_squared($1) }) <= limit || !(rho > 0) { break }
                let product = multiply(direction)
                let curvature = zip(direction, product).reduce(0) { $0 + simd_dot($1.0, $1.1) }
                guard curvature > 0 else { break }
                let step = rho / curvature
                for i in x.indices { x[i] += direction[i] * step; residual[i] -= product[i] * step }
                z = precondition(residual)
                let next = zip(residual, z).reduce(0) { $0 + simd_dot($1.0, $1.1) }
                for i in x.indices { direction[i] = z[i] + direction[i] * (next / rho) }
                rho = next
            }
            return x
        }
    }

    private mutating func eliminate(_ fixed: [Bool], _ known: [V2], _ right: inout [V2]) {
        for j in 0..<count {
            for k in (columns[j] + 1)..<columns[j + 1] {
                let i = Int(rows[k])
                guard fixed[i] || fixed[j] else { continue }
                if !fixed[i] { right[i] -= values[k] * known[j] }
                if !fixed[j] { right[j] -= values[k].transpose * known[i] }
                values[k] = simd_double2x2()
            }
            if fixed[j] {
                values[columns[j]] = matrix_identity_double2x2
                right[j] = known[j]
            }
        }
    }

    private func multiply(_ x: [V2]) -> [V2] {
        var result = [V2](repeating: .zero, count: count)
        for j in 0..<count {
            var sum = values[columns[j]] * x[j]
            for k in (columns[j] + 1)..<columns[j + 1] {
                let i = Int(rows[k])
                result[i] += values[k] * x[j]
                sum += V2(simd_dot(values[k].columns.0, x[i]), simd_dot(values[k].columns.1, x[i]))
            }
            result[j] += sum
        }
        return result
    }

    /// Entrega el precondicionador y cuántos pasos vale la pena dar con él.
    private func withPreconditioner(_ body: (([V2]) -> [V2], Int) -> [V2]) -> [V2] {
        var (starts, list, data) = (columns, rows, values)
        return starts.withUnsafeMutableBufferPointer { starts in
            list.withUnsafeMutableBufferPointer { list in
                data.withUnsafeMutableBytes { data in
                    let attributes = SparseAttributes_t(transpose: false, triangle: SparseLowerTriangle, kind: SparseSymmetric, _reserved: 0, _allocatedBySparse: false)
                    let structure = SparseMatrixStructure(rowCount: Int32(count), columnCount: Int32(count), columnStarts: starts.baseAddress!,
                                                          rowIndices: list.baseAddress!, attributes: attributes, blockSize: 2)
                    let matrix = SparseMatrix_Double(structure: structure, data: data.bindMemory(to: Double.self).baseAddress!)
                    let factor = SparseFactor(SparseFactorizationCholesky, matrix)
                    defer { SparseCleanup(factor) }
                    guard factor.status == SparseStatusOK else {
                        // Matriz casi singular: alcanza con la inversa de la diagonal.
                        return body({ r in r.indices.map { r[$0] / max(values[columns[$0]].columns.0.x, 1e-12) } }, 4 * count + 20)
                    }
                    return body({ r in
                        var input = r, output = r
                        input.withUnsafeMutableBytes { input in
                            output.withUnsafeMutableBytes { output in
                                SparseSolve(factor, DenseVector_Double(count: Int32(count * 2), data: input.bindMemory(to: Double.self).baseAddress!),
                                            DenseVector_Double(count: Int32(count * 2), data: output.bindMemory(to: Double.self).baseAddress!))
                            }
                        }
                        return output
                    }, 8)
                }
            }
        }
    }
}

// MARK: - Aplanado

/// Busca posiciones 2D para los vértices de un trozo de malla. Trabaja en unidades del
/// modelo y con Y hacia arriba.
struct UVSolver {
    private struct Triangle {
        let v: SIMD3<Int>
        let shape: FlatTriangle
        let area: Double
    }

    private var triangles: [Triangle] = []
    private let count: Int
    private var system: BlockSystem
    let totalArea: Double

    init(_ patch: UVPatch, _ topology: UVPatch.Topology) {
        count = topology.count
        let polygons = (0..<patch.faceCount).map { patch.points[patch.corners($0)] }, vertex = topology.vertex
        var perimeter = 0.0, corners = 0
        for p in polygons { for i in p.indices { perimeter += simd_distance(p[i], p[i + 1 == p.endIndex ? p.startIndex : i + 1]); corners += 1 } }
        // Un triángulo sin área igual necesita una forma, para que sus vértices no queden sueltos.
        let minimum = max(perimeter / Double(max(corners, 1)) * 1e-4, 1e-7)
        for p in polygons {
            let points = Array(p), first = p.startIndex
            for t in UVTools.triangles(points) {
                guard let shape = FlatTriangle(points[t.a], points[t.b], points[t.c], minimum: minimum) else { continue }
                let v = SIMD3(vertex[first + t.a], vertex[first + t.b], vertex[first + t.c])
                if v.x != v.y, v.y != v.z, v.z != v.x { triangles.append(Triangle(v: v, shape: shape, area: shape.area * t.weight)) }
            }
        }
        totalArea = triangles.reduce(0) { $0 + $1.area }
        system = BlockSystem(count: count, triangles: triangles.map(\.v))
    }

    /// LSCM: el mapa que mejor conserva los ángulos dejando los vértices de `fixed` donde dice `guess`.
    /// Hacen falta al menos dos.
    mutating func conformal(fixed: [Bool], guess: [V2]) -> [V2] {
        system.reset(diagonal: 1e-13)
        for (i, t) in triangles.enumerated() {
            let (a, b, c) = t.shape.gradients
            system.addDiagonal(t.v.x, simd_double2x2(diagonal: V2(repeating: simd_length_squared(a) * t.area)))
            system.addDiagonal(t.v.y, simd_double2x2(diagonal: V2(repeating: simd_length_squared(b) * t.area)))
            system.addDiagonal(t.v.z, simd_double2x2(diagonal: V2(repeating: simd_length_squared(c) * t.area)))
            // Energía de Dirichlet menos el área del triángulo en la textura.
            let half = t.area / t.shape.area / 2
            func block(_ g: Double) -> simd_double2x2 { simd_double2x2(columns: (V2(g * t.area, half), V2(-half, g * t.area))) }
            system.add(i, block(simd_dot(a, b)), block(simd_dot(b, c)), block(simd_dot(c, a)))
        }
        return system.solve([V2](repeating: .zero, count: count), guess: guess, fixed: fixed)
    }

    /// LSCM con dos vértices del borde, los más lejanos, como referencia. nil si no hay borde.
    mutating func start(_ patch: UVPatch, _ topology: UVPatch.Topology) -> [V2]? {
        guard totalArea > 0, let loop = topology.loops.max(by: { $0.count < $1.count }) else { return nil }
        func farthest(from h: Int) -> Int {
            loop.max { simd_distance(patch.points[$0], patch.points[h]) < simd_distance(patch.points[$1], patch.points[h]) }!
        }
        let a = farthest(from: loop[0]), b = farthest(from: a), distance = simd_distance(patch.points[a], patch.points[b])
        guard topology.vertex[a] != topology.vertex[b], distance > 0 else { return nil }
        var fixed = [Bool](repeating: false, count: count), guess = [V2](repeating: .zero, count: count)
        fixed[topology.vertex[a]] = true
        fixed[topology.vertex[b]] = true
        guess[topology.vertex[b]] = V2(distance, 0)
        return conformal(fixed: fixed, guess: guess)
    }

    /// Reparte el borde en un círculo y promedia el interior: nunca se dobla, aunque deforma mucho.
    mutating func circular(border: [(vertex: Int, length: Double)]) -> [V2] {
        let radius = (totalArea / .pi).squareRoot(), total = border.reduce(0) { $0 + max($1.length, 1e-9) }
        var fixed = [Bool](repeating: false, count: count), guess = [V2](repeating: .zero, count: count), along = 0.0
        for item in border {
            fixed[item.vertex] = true
            guess[item.vertex] = V2(radius, 0).rotated(along / total * 2 * .pi)
            along += max(item.length, 1e-9)
        }
        system.reset(diagonal: 1e-13)
        let one = matrix_identity_double2x2
        for (i, t) in triangles.enumerated() {
            for v in [t.v.x, t.v.y, t.v.z] { system.addDiagonal(v, 2 * one) }
            system.add(i, -1 * one, -1 * one, -1 * one)
        }
        return system.solve([V2](repeating: .zero, count: count), guess: guess, fixed: fixed)
    }

    /// Área con signo en la textura, contando igual que `totalArea`.
    func area(_ uv: [V2]) -> Double {
        triangles.reduce(0) { $0 + cross2(uv[$1.v.x], uv[$1.v.y], uv[$1.v.z]) / 2 * $1.area / $1.shape.area }
    }

    func isFlipped(_ uv: [V2]) -> Bool {
        triangles.contains { cross2(uv[$0.v.x], uv[$0.v.y], uv[$0.v.z]) <= $0.shape.area * 1e-6 }
    }

    /// Dirichlet simétrica: mínima si no hay deformación e infinita si algo se da vuelta.
    private func energy(_ uv: [V2]) -> Double {
        var sum = 0.0
        for t in triangles {
            let j = t.shape.jacobian(uv[t.v.x], uv[t.v.y], uv[t.v.z]), determinant = j.determinant
            if !(determinant > 0) { return .infinity }
            let size = simd_length_squared(j.columns.0) + simd_length_squared(j.columns.1)
            sum += t.area * size * (1 + 1 / (determinant * determinant))
        }
        return sum
    }

    /// Reduce la deformación de ángulos y áreas sin doblar nada (SLIM: mínimos cuadrados
    /// repesados hacia la rotación más cercana, con búsqueda en línea).
    mutating func relax(_ uv: inout [V2], fixed: [Bool]? = nil, iterations: Int) {
        var current = energy(uv)
        guard current.isFinite else { return }
        for _ in 0..<iterations where current > totalArea * (4 + 1e-9) {
            let anchor = 1e-5
            system.reset(diagonal: anchor)
            var right = uv.map { $0 * anchor }
            for (i, t) in triangles.enumerated() {
                let (x, y) = t.shape.jacobian(uv[t.v.x], uv[t.v.y], uv[t.v.z]).columns
                // Descomposición en rotación más cercana y dos estiramientos.
                let turn = V2(x.x + y.y, x.y - y.x) / 2, skew = V2(x.x - y.y, x.y + y.x) / 2
                let q = turn.length, r = skew.length
                let c = turn / q, s = r > 1e-12 ? skew / r : V2(1, 0)
                func weight(_ s: Double) -> Double { (s + 1) * (s * s + 1) / (s * s * s) }
                let high = weight(q + r), low = weight(max(q - r, 1e-6))
                let (mean, half) = ((high + low) / 2, (high - low) / 2)
                let axis = V2(s.x * c.x - s.y * c.y, s.y * c.x + s.x * c.y) * half
                let metric = simd_double2x2(columns: (V2(mean + axis.x, axis.y), V2(axis.y, mean - axis.x)))
                let target = metric * simd_double2x2(columns: (c, c.perpendicular))
                let (g0, g1, g2) = t.shape.gradients
                right[t.v.x] += target * g0 * t.area
                right[t.v.y] += target * g1 * t.area
                right[t.v.z] += target * g2 * t.area
                system.addDiagonal(t.v.x, metric * (simd_length_squared(g0) * t.area))
                system.addDiagonal(t.v.y, metric * (simd_length_squared(g1) * t.area))
                system.addDiagonal(t.v.z, metric * (simd_length_squared(g2) * t.area))
                system.add(i, metric * (simd_dot(g0, g1) * t.area), metric * (simd_dot(g1, g2) * t.area), metric * (simd_dot(g2, g0) * t.area))
            }
            let goal = system.solve(right, guess: uv, fixed: fixed)
            let direction = zip(goal, uv).map { $0 - $1 }
            var step = min(1, longestStep(uv, direction) * 0.8), improved = false
            for _ in 0..<24 {
                let next = zip(uv, direction).map { $0 + $1 * step }, value = energy(next)
                if value < current {
                    improved = current - value > current * 1e-5
                    (uv, current) = (next, value)
                    break
                }
                step /= 2
            }
            if !improved { return }
        }
    }

    /// Cuánto se puede avanzar antes de que un triángulo se aplaste.
    private func longestStep(_ uv: [V2], _ direction: [V2]) -> Double {
        var limit = Double.infinity
        for t in triangles {
            let p = uv[t.v.y] - uv[t.v.x], q = uv[t.v.z] - uv[t.v.x]
            let dp = direction[t.v.y] - direction[t.v.x], dq = direction[t.v.z] - direction[t.v.x]
            let a = dp.x * dq.y - dp.y * dq.x, b = p.x * dq.y - p.y * dq.x + dp.x * q.y - dp.y * q.x, c = p.x * q.y - p.y * q.x
            let root = b * b - 4 * a * c
            if root < 0 { continue }
            let s = -(b + (b < 0 ? -1 : 1) * root.squareRoot()) / 2
            for t in [s / a, c / s] where t > 0 { limit = min(limit, t) }
        }
        return limit
    }

    /// Estiramiento medio según el área: 1 es perfecto.
    func stretch(_ uv: [V2]) -> Double {
        let scale = (totalArea / max(abs(area(uv)), 1e-30)).squareRoot()
        return triangles.reduce(0) { sum, t in
            let s = t.shape.singularValues(uv[t.v.x] * scale, uv[t.v.y] * scale, uv[t.v.z] * scale)
            return sum + max(s.high, 1 / max(s.low, 0.01)) * t.area
        } / max(totalArea, 1e-30)
    }
}

// MARK: - Trozos de malla

private struct Heap {
    private var items: [(cost: Double, value: Int)] = []

    mutating func push(_ cost: Double, _ value: Int) {
        items.append((cost, value))
        var i = items.count - 1
        while i > 0, items[i].cost < items[(i - 1) / 2].cost {
            items.swapAt(i, (i - 1) / 2)
            i = (i - 1) / 2
        }
    }

    mutating func pop() -> (cost: Double, value: Int)? {
        guard let first = items.first, let last = items.popLast() else { return nil }
        guard !items.isEmpty else { return first }
        items[0] = last
        var i = 0
        while true {
            var least = i
            for child in [2 * i + 1, 2 * i + 2] where child < items.count && items[child].cost < items[least].cost { least = child }
            if least == i { return first }
            items.swapAt(i, least)
            i = least
        }
    }
}

/// Caras conectadas de una malla. Cada esquina representa también la arista que empieza
/// en ella; `twin` es la misma arista vista desde la cara vecina, o -1 donde hay un corte.
struct UVPatch {
    private(set) var start = [0]
    private(set) var owner: [Int] = []
    /// Esquina en la hoja.
    private(set) var origin: [Int] = []
    private(set) var points: [V3] = []
    private(set) var twin: [Int] = []
    /// Radianes entre las dos caras de la arista.
    private(set) var angle: [Double] = []
    private(set) var joined: [Bool] = []
    private(set) var normals: [V3] = []
    private(set) var areas: [Double] = []
    /// El usuario marcó costuras aquí: no se agregan más cortes que los imprescindibles.
    var isSeamed = false

    var faceCount: Int { normals.count }

    func corners(_ face: Int) -> Range<Int> { start[face]..<start[face + 1] }
    func next(_ h: Int) -> Int { h + 1 == start[owner[h] + 1] ? start[owner[h]] : h + 1 }
    func previous(_ h: Int) -> Int { h == start[owner[h]] ? start[owner[h] + 1] - 1 : h - 1 }
    func length(_ h: Int) -> Double { simd_distance(points[h], points[next(h)]) }

    private mutating func append(_ list: some Sequence<(origin: Int, point: V3)>, normal: V3, area: Double) {
        for item in list {
            origin.append(item.origin)
            points.append(item.point)
            owner.append(normals.count)
        }
        start.append(points.count)
        normals.append(normal)
        areas.append(area)
    }

    /// `link` decide si dos caras vecinas quedan unidas por esa arista.
    init(_ sheet: UVSheet, _ faces: [Int], link: (Int, Int) -> Bool) {
        var local = [Int](repeating: -1, count: sheet.uv.count)
        for f in faces {
            let range = sheet.faces[f].corners, base = sheet.points[range.lowerBound]
            for c in range { local[c] = points.count + c - range.lowerBound }
            let area = range.reduce(V3.zero) { $0 + simd_cross(sheet.points[$1] - base, sheet.points[sheet.next($1)] - base) }
            append(range.map { ($0, sheet.points[$0]) }, normal: area.normalizedOrZero, area: area.length / 2)
        }
        twin = [Int](repeating: -1, count: points.count)
        angle = [Double](repeating: 0, count: points.count)
        joined = [Bool](repeating: false, count: points.count)
        sheet.forEachEdge { group in
            let pair = group.filter { local[$0] >= 0 }
            // Una arista con tres caras, o con dos en sentidos opuestos, no se puede aplanar unida.
            guard pair.count == 2, !sheet.isSameDirection(pair[0], pair[1]) else { return }
            let (a, b) = (local[pair[0]], local[pair[1]])
            let seam = sheet.seams.isEmpty ? nil : sheet.seams[Edge(sheet.vertices[pair[0]], sheet.vertices[sheet.next(pair[0])])]
            guard link(pair[0], pair[1]) else { return }
            (twin[a], twin[b]) = (b, a)
            angle[a] = acos(clamp(simd_dot(normals[owner[a]], normals[owner[b]]), -1, 1))
            angle[b] = angle[a]
            joined[a] = seam == .join
            joined[b] = joined[a]
        }
    }

    private init() {}

    mutating func cut(_ h: Int) {
        guard twin[h] >= 0 else { return }
        twin[twin[h]] = -1
        twin[h] = -1
    }

    /// Numera las partes conectadas, separando las caras con distinta etiqueta.
    private func parts(by label: [Int]?) -> (number: [Int], groups: [[Int]]) {
        var number = [Int](repeating: -1, count: faceCount), groups: [[Int]] = []
        for seed in 0..<faceCount where number[seed] < 0 {
            number[seed] = groups.count
            var list = [seed], i = 0
            while i < list.count {
                for h in corners(list[i]) where twin[h] >= 0 {
                    let other = owner[twin[h]]
                    if number[other] < 0, label == nil || label![other] == label![seed] {
                        number[other] = groups.count
                        list.append(other)
                    }
                }
                i += 1
            }
            groups.append(list.sorted())
        }
        return (number, groups)
    }

    /// Separa las caras con distinta etiqueta y devuelve cada parte conectada.
    func pieces(by label: [Int]? = nil) -> [UVPatch] {
        let (number, groups) = parts(by: label)
        if groups.count == 1 { return [self] }
        var place = [Int](repeating: -1, count: points.count)
        return groups.map { list in
            var part = UVPatch()
            part.isSeamed = isSeamed
            for f in list {
                for h in corners(f) { place[h] = part.points.count + h - start[f] }
                part.append(corners(f).map { (origin[$0], points[$0]) }, normal: normals[f], area: areas[f])
            }
            for f in list {
                for h in corners(f) {
                    part.twin.append(twin[h] >= 0 && number[owner[twin[h]]] == number[f] ? place[twin[h]] : -1)
                    part.angle.append(angle[h])
                    part.joined.append(joined[h])
                }
            }
            return part
        }
    }

    // MARK: Topología

    struct Topology {
        /// Vértice de cada esquina. Un corte duplica los vértices que atraviesa.
        var vertex: [Int]
        var count: Int
        var isBorder: [Bool]
        /// Aristas de cada borde, en orden.
        var loops: [[Int]]
        var isDisk: Bool
    }

    func topology() -> Topology {
        var sets = UnionFind(points.count)
        for h in twin.indices where twin[h] >= 0 { sets.join(h, next(twin[h])) }
        let (vertex, count) = sets.labels()
        var isBorder = [Bool](repeating: false, count: count), loops: [[Int]] = []
        var visited = [Bool](repeating: false, count: points.count), open = 0
        for h in twin.indices where twin[h] < 0 {
            open += 1
            isBorder[vertex[h]] = true
            isBorder[vertex[next(h)]] = true
            if visited[h] { continue }
            var loop: [Int] = [], current = h
            while !visited[current] {
                visited[current] = true
                loop.append(current)
                current = next(current)
                while twin[current] >= 0 { current = next(twin[current]) }
            }
            loops.append(loop)
        }
        let edges = (points.count + open) / 2
        return Topology(vertex: vertex, count: count, isBorder: isBorder, loops: loops, isDisk: loops.count == 1 && count - edges + faceCount == 1)
    }

    // MARK: Cortes automáticos

    /// Vértices interiores que no se pueden aplanar sin deformar: puntas y esquinas de aristas marcadas.
    func corners(needingCut topology: Topology) -> [Int] {
        var total = [Double](repeating: 0, count: topology.count), sharpest = total
        for h in points.indices {
            let a = (points[next(h)] - points[h]).normalizedOrZero, b = (points[previous(h)] - points[h]).normalizedOrZero
            total[topology.vertex[h]] += acos(clamp(simd_dot(a, b), -1, 1))
            sharpest[topology.vertex[h]] = max(sharpest[topology.vertex[h]], angle[h])
        }
        return total.indices.filter { v in
            let missing = abs(2 * .pi - total[v])
            return !topology.isBorder[v] && (missing > radians(35) || (missing > radians(3) && sharpest[v] > radians(50)))
        }
    }

    /// Costo de cortar una arista: barato en las marcadas y algo más caro en las verticales,
    /// para que los laterales de una caja salgan como una tira con las tapas arriba y abajo.
    private func cutCost(_ h: Int) -> Double {
        let edge = points[next(h)] - points[h], size = edge.length
        return (size + abs(edge.y) / 2 + 1e-9) / (1 + angle[h] * 3)
    }

    /// Une los vértices indicados entre sí y con el borde por el árbol de cortes más corto.
    mutating func cut(through special: [Int], _ topology: Topology) {
        var pending = Set(special), distance = [Double](repeating: .infinity, count: topology.count)
        var arrival = [Int](repeating: -1, count: topology.count), heap = Heap(), path: [Int] = []
        var outgoing = [[Int]](repeating: [], count: topology.count)
        for h in twin.indices where twin[h] >= 0 && !joined[h] { outgoing[topology.vertex[h]].append(h) }
        var sources = topology.isBorder.indices.filter { topology.isBorder[$0] }
        if sources.isEmpty, let first = special.first { sources = [first] }
        for v in sources { distance[v] = 0; pending.remove(v); heap.push(0, v) }
        while !pending.isEmpty, let (cost, v) = heap.pop() {
            if cost > distance[v] { continue }
            if pending.contains(v) {
                var u = v
                while arrival[u] >= 0 {
                    let h = arrival[u]
                    path.append(h)
                    pending.remove(u)
                    arrival[u] = -1
                    distance[u] = 0
                    heap.push(0, u)
                    u = topology.vertex[h]
                }
                continue
            }
            for h in outgoing[v] {
                let to = topology.vertex[next(h)], next = cost + cutCost(h)
                if next < distance[to] { distance[to] = next; arrival[to] = h; heap.push(next, to) }
            }
        }
        for h in path { cut(h) }
    }

    /// Corta lo mínimo para que quede un disco: las aristas que no cruza un árbol de caras,
    /// sin las ramas que terminan en el aire.
    mutating func openToDisk(_ topology: Topology) {
        var distance = [Double](repeating: .infinity, count: faceCount), arrival = [Int](repeating: -1, count: faceCount)
        let centers = (0..<faceCount).map { f in corners(f).reduce(V3.zero) { $0 + points[$1] } / Double(corners(f).count) }
        var heap = Heap(), crossed = [Bool](repeating: false, count: points.count)
        distance[0] = 0
        heap.push(0, 0)
        while let (cost, f) = heap.pop() {
            if cost > distance[f] { continue }
            for h in corners(f) where twin[h] >= 0 {
                let other = owner[twin[h]]
                let next = cost + (joined[h] ? 0 : simd_distance(centers[f], centers[other]) * (1 + angle[h] * 3) + 1e-9)
                if next < distance[other] { distance[other] = next; arrival[other] = h; heap.push(next, other) }
            }
        }
        for h in arrival where h >= 0 { crossed[h] = true; crossed[twin[h]] = true }

        var left: [[Int]] = Array(repeating: [], count: topology.count)
        for h in twin.indices where twin[h] >= 0 && !crossed[h] { left[topology.vertex[h]].append(h) }
        var degree = left.map(\.count), removed = crossed
        var ends = degree.indices.filter { degree[$0] == 1 && !topology.isBorder[$0] }
        while let v = ends.popLast() {
            guard degree[v] == 1, let h = left[v].first(where: { !removed[$0] }) else { continue }
            removed[h] = true
            removed[twin[h]] = true
            degree[v] = 0
            let other = topology.vertex[next(h)]
            degree[other] -= 1
            if degree[other] == 1, !topology.isBorder[other] { ends.append(other) }
        }
        for h in twin.indices where twin[h] >= 0 && !removed[h] { cut(h) }
    }

    /// Une las partes con menos del 0,5 % del área a la vecina con la que mejor continúan, para
    /// que una superficie rugosa no se deshaga en retazos.
    private func absorbingSmall(_ number: [Int], _ groups: [[Int]]) -> [Int] {
        let smallest = areas.reduce(0, +) * 0.005
        var size = groups.map { $0.reduce(0) { $0 + areas[$1] } }, sets = UnionFind(groups.count), members = groups
        for i in groups.indices.sorted(by: { size[$0] == size[$1] ? $0 < $1 : size[$0] < size[$1] }) {
            let own = sets.root(i)
            guard size[own] < smallest else { continue }
            var pull: [Int: Double] = [:]
            for f in members[own] {
                for h in corners(f) where twin[h] >= 0 {
                    let other = sets.root(number[owner[twin[h]]])
                    if other != own { pull[other, default: 0] += length(h) * (1.1 + cos(angle[h])) }
                }
            }
            guard let best = pull.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key else { continue }
            sets.join(own, best)
            let root = sets.root(own), other = root == own ? best : own
            size[root] += size[other]
            members[root] += members[other]
            members[other] = []
        }
        return number.map { sets.root($0) }
    }

    /// Corta las aristas con más ángulo que `limit`, o solo las que forman un rincón; nil si eso no separa nada.
    func splitAtSharpEdges(_ limit: Double, onlyConcave: Bool = false) -> [UVPatch]? {
        let sharp = twin.indices.filter { h in
            guard twin[h] > h, angle[h] > limit, !joined[h] else { return false }
            return !onlyConcave || simd_dot(normals[owner[h]], points[previous(twin[h])] - points[h]) > 0
        }
        var cutAll = self
        for h in sharp { cutAll.cut(h) }
        let (number, groups) = cutAll.parts(by: nil)
        guard groups.count > 1 else { return nil }
        let merged = absorbingSmall(number, groups)
        var result = self
        for h in sharp {
            let a = owner[h], b = owner[twin[h]]
            // Dentro de una misma parte el corte queda, salvo donde se acaba de unir un retazo.
            if number[a] == number[b] || merged[a] != merged[b] { result.cut(h) }
        }
        let parts = result.pieces()
        return parts.count > 1 ? parts : nil
    }

    /// Parte en dos según hacia dónde miran las caras; si todas miran igual, por el lado más largo.
    /// Solo es nil si no hay nada que separar.
    func halves(keepingJoins: Bool) -> [UVPatch]? {
        guard faceCount > 1 else { return nil }
        // Las caras unidas a mano se mueven en bloque.
        var sets = UnionFind(faceCount)
        if keepingJoins { for h in twin.indices where joined[h] && twin[h] >= 0 { sets.join(owner[h], owner[twin[h]]) } }
        let (block, blockCount) = sets.labels()
        guard blockCount > 1 else { return nil }
        var normal = [V3](repeating: .zero, count: blockCount), center = normal, area = [Double](repeating: 0, count: blockCount)
        for f in 0..<faceCount {
            let weight = areas[f] + 1e-12
            normal[block[f]] += normals[f] * weight
            center[block[f]] += corners(f).reduce(V3.zero) { $0 + points[$1] } / Double(corners(f).count) * weight
            area[block[f]] += weight
        }
        let total = area.reduce(0, +)
        func deviation(_ values: [V3], _ axis: V3) -> (sides: [Double], spread: Double) {
            let mean = simd_dot(values.reduce(.zero, +), axis) / total
            let sides = values.indices.map { simd_dot(values[$0], axis) / area[$0] - mean }
            return (sides, zip(sides, area).reduce(0) { $0 + abs($1.0) * $1.1 } / total)
        }
        // Los ejes del modelo tienen ventaja, y Z más: una esfera se parte en frente y espalda.
        var axes: [(V3, Double)] = [(.unitZ, 1.12), (.unitX, 1.11), (.unitY, 1.1)]
        for a in [-1.0, 1] { axes += [(V3(1, a, 0), 1), (V3(0, 1, a), 1), (V3(a, 0, 1), 1), (V3(1, 1, a), 1), (V3(1, -1, a), 1)] }
        let turned = axes.map { deviation(normal, $0.0.normalizedOrZero) }
        // Un corte que pasa por el medio de muchas caras queda desparejo.
        let scores = turned.indices.map { i -> Double in
            let doubtful = zip(turned[i].sides, area).reduce(0) { $0 + (abs($1.0) < 0.05 ? $1.1 : 0) } / total
            return turned[i].spread * axes[i].1 * (1 - doubtful / 2)
        }
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        var sides = turned[best].sides
        if turned[best].spread < 0.05 {
            var box = AABB()
            for p in points { box.add(p) }
            let longest = (0..<3).max { box.size[$0] < box.size[$1] }!
            sides = deviation(center, V3.unit(longest)).sides
        }
        var start = sides.map { $0 >= -1e-6 ? 1 : 0 }
        if Set(start).count == 1 { start = sides.indices.map { $0 < blockCount / 2 ? 0 : 1 } }
        var label = block.map { start[$0] }
        // Suaviza la frontera: una cara rodeada por la otra mitad se pasa de lado.
        for _ in 0..<3 {
            for f in 0..<faceCount where !corners(f).contains(where: { joined[$0] }) {
                var same = 0.0, other = 0.0
                for h in corners(f) where twin[h] >= 0 { if label[owner[twin[h]]] == label[f] { same += length(h) } else { other += length(h) } }
                if other > same * 1.5 { label[f] = 1 - label[f] }
            }
        }
        return pieces(by: Set(label).count > 1 ? label : block.map { start[$0] })
    }

    /// Regiones que miran hacia el mismo lado: ninguna cara se aparta más de `limit` de la dirección media.
    func regions(_ limit: Double) -> [UVPatch] {
        let least = cos(limit) - 1e-9
        var label = [Int](repeating: -1, count: faceCount), means: [V3] = []

        // Con `isFrozen` la dirección de cada región queda fija y las caras van a la más parecida.
        func grow(_ seeds: [Int], isFrozen: Bool) {
            var heap = Heap()
            func enqueue(_ f: Int) {
                for h in corners(f) where twin[h] >= 0 && label[owner[twin[h]]] < 0 && (joined[h] || cos(angle[h]) >= least) {
                    let fit = isFrozen ? 1 - simd_dot(normals[owner[twin[h]]], means[label[f]]) : angle[h]
                    heap.push(joined[h] ? -1 : fit, h)
                }
            }
            for f in seeds where label[f] >= 0 { enqueue(f) }
            while let (cost, h) = heap.pop() {
                let f = owner[twin[h]], region = label[owner[h]]
                if label[f] >= 0 || (cost >= 0 && simd_dot(normals[f], means[region].normalizedOrZero) < least) { continue }
                label[f] = region
                if !isFrozen { means[region] += normals[f] * areas[f] }
                enqueue(f)
            }
        }
        func growRest() {
            for seed in (0..<faceCount).sorted(by: { areas[$0] == areas[$1] ? $0 < $1 : areas[$0] > areas[$1] }) where label[seed] < 0 {
                label[seed] = means.count
                means.append(normals[seed] * max(areas[seed], 1e-12))
                grow([seed], isFrozen: false)
            }
        }

        growRest()
        for _ in 0..<4 where means.count > 1 {
            // Vuelve a crecer desde la cara más representativa de cada región, para que queden parejas.
            means = [V3](repeating: .zero, count: means.count)
            for f in 0..<faceCount { means[label[f]] += normals[f] * areas[f] }
            means = means.map(\.normalizedOrZero)
            var seeds = [Int](repeating: -1, count: means.count)
            for f in 0..<faceCount {
                let l = label[f], best = seeds[l]
                if best < 0 || simd_dot(normals[f], means[l]) > simd_dot(normals[best], means[l]) + 1e-9 { seeds[l] = f }
            }
            label = [Int](repeating: -1, count: faceCount)
            for (l, f) in seeds.enumerated() where f >= 0 { label[f] = l }
            grow(seeds.filter { $0 >= 0 }, isFrozen: true)
            growRest()
        }
        let (number, groups) = parts(by: label)
        return pieces(by: absorbingSmall(number, groups))
    }
}

// MARK: - Despliegue de un trozo

/// Trozo ya aplanado: una posición por esquina, en unidades del modelo y con Y hacia arriba.
private struct FlatPatch {
    var patch: UVPatch
    var uv: [V2]
    /// Estiramiento medio; 1 es perfecto.
    var stretch = 1.0

    var bounds: UVRect { UVRect(uv) }

    /// Proyecta sobre el plano medio. Exacto si todas las caras son coplanares.
    init(projecting patch: UVPatch) {
        self.patch = patch
        let normal = FlatPatch.meanNormal(patch)
        let x = simd_cross(abs(normal.y) > 0.99 ? V3.unitZ : V3.unitY, normal).normalizedOrZero, y = simd_cross(normal, x)
        uv = patch.points.map { V2(simd_dot($0 - patch.points[0], x), simd_dot($0 - patch.points[0], y)) }
    }

    init(_ patch: UVPatch, _ uv: [V2], stretch: Double) { (self.patch, self.uv, self.stretch) = (patch, uv, stretch) }

    static func meanNormal(_ patch: UVPatch) -> V3 {
        let normal = zip(patch.normals, patch.areas).reduce(V3.zero) { $0 + $1.0 * $1.1 }.normalizedOrZero
        return normal == .zero ? .unitY : normal
    }

    static func isPlanar(_ patch: UVPatch) -> Bool {
        let normal = meanNormal(patch), base = patch.points[0]
        let size = patch.points.reduce(0) { max($0, simd_distance($1, base)) }
        return patch.points.allSatisfy { abs(simd_dot($0 - base, normal)) <= size * 1e-4 }
            && zip(patch.normals, patch.areas).allSatisfy { $0.1 <= size * size * 1e-12 || simd_dot($0.0, normal) > 0.999 }
    }

    /// Parte de su rectángulo que ocupa.
    var fill: Double {
        let size = bounds.size
        return patch.areas.reduce(0, +) / max(size.x * size.y, 1e-30)
    }

    func hasOverlaps() -> Bool {
        let polygons = (0..<patch.faceCount).map { Array(uv[patch.corners($0)]) }
        let size = (patch.areas.reduce(0, +) / Double(patch.faceCount)).squareRoot()
        var found = false
        UVTools.forEachOverlap(polygons, tolerance: size * 1e-3, skip: { _, _ in found }) { _, _ in found = true }
        return found
    }

    /// Gira para que las aristas sigan los ejes de la textura y lo que está arriba en el modelo quede arriba.
    mutating func orient() {
        let angle = UVTools.dominantAngle(uv, edges: uv.indices.map { uv[patch.next($0)] - uv[$0] })
        let normal = FlatPatch.meanNormal(patch), up = V3(0, 1, normal.y > 0 ? -abs(normal.y) * 0.3 : abs(normal.y) * 0.3)
        var gradient = V2.zero
        for f in 0..<patch.faceCount {
            let range = patch.corners(f)
            for c in (range.lowerBound + 1)..<(range.upperBound - 1) {
                let list = [range.lowerBound, c, c + 1]
                for i in 0..<3 { gradient += (uv[list[(i + 2) % 3]] - uv[list[(i + 1) % 3]]).perpendicular * simd_dot(patch.points[list[i]] - patch.points[0], up) }
            }
        }
        let turned = gradient.rotated(-angle)
        let quarter = (0..<4).max { turned.rotated(Double($0) * .pi / 2).y < turned.rotated(Double($1) * .pi / 2).y - 1e-9 }!
        uv = uv.map { $0.rotated(Double(quarter) * .pi / 2 - angle) }
    }

    // MARK: Solución

    /// Aplana el trozo tal como está cortado. nil si no tiene borde. Con `insists`, si el primer
    /// intento se dobla vuelve a empezar desde un círculo, que es más lento.
    static func solve(_ patch: UVPatch, conformal: Bool, insists: Bool = false) -> (flat: FlatPatch, isFolded: Bool)? {
        let topology = patch.topology()
        var solver = UVSolver(patch, topology)
        guard var uv = solver.start(patch, topology) else { return nil }
        func normalize() {
            let scale = (solver.totalArea / max(solver.area(uv), 1e-30)).squareRoot()
            uv = uv.map { $0 * scale }
        }
        normalize()
        let isFolded = solver.isFlipped(uv)
        if isFolded, !insists { return (flat(patch), true) }
        if isFolded, topology.isDisk { uv = solver.circular(border: topology.loops[0].map { (topology.vertex[$0], patch.length($0)) }) }
        if isFolded || !conformal {
            solver.relax(&uv, iterations: isFolded ? 60 : 25)
            normalize()
        }
        var flat = FlatPatch(patch, topology.vertex.map { uv[$0] }, stretch: solver.stretch(uv))
        guard flat.uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        flat.orient()
        return (flat, solver.isFlipped(uv) || flat.hasOverlaps())
    }

    /// Despliega un trozo conectado. Respeta las costuras del usuario; si no hay, corta donde
    /// haga falta para que nada se doble ni se estire de más.
    static func unfold(_ patch: UVPatch, conformal: Bool) -> [FlatPatch] {
        if isPlanar(patch) { return [flat(patch)] }
        let topology = patch.topology()
        if patch.isSeamed { return divide(patch, conformal: conformal) }
        if topology.isDisk, let result = solve(patch, conformal: conformal), !result.isFolded, result.flat.stretch < 1.1 { return [result.flat] }

        // Una caja o un cilindro salen de una pieza y sin deformar si se cortan sus esquinas.
        let special = patch.corners(needingCut: topology)
        if !special.isEmpty, special.count <= 400 {
            var net = patch
            net.cut(through: special, topology)
            net.openToDisk(net.topology())
            if let result = solve(net, conformal: conformal), !result.isFolded, result.flat.stretch < 1.1, result.flat.fill > 0.3 { return [result.flat] }
        }
        // Un brazo o una cabeza se unen al cuerpo por un rincón: separados, cada uno se abre como una caja.
        if let parts = patch.splitAtSharpEdges(radians(50), onlyConcave: true) {
            return UVTools.parallel(parts) { unfold($0, conformal: conformal) }.flatMap { $0 }
        }
        return UVTools.parallel(patch.splitAtSharpEdges(radians(75)) ?? [patch]) { divide($0, conformal: conformal) }.flatMap { $0 }
    }

    /// Aplana de una pieza o en partes, lo que dé el mejor equilibrio entre deformación y cantidad de islas.
    /// Solo la primera vez prueba con regiones: hacerlo en cada nivel duplicaría el trabajo.
    static func divide(_ patch: UVPatch, conformal: Bool, triesRegions: Bool = true) -> [FlatPatch] {
        if isPlanar(patch) { return [flat(patch)] }
        let topology = patch.topology()
        var open = patch
        if !topology.isDisk { open.openToDisk(topology) }
        let whole = solve(open, conformal: conformal, insists: patch.isSeamed || patch.faceCount <= 100)
        if let whole, !whole.isFolded, patch.isSeamed || whole.flat.stretch < 1.1 { return [whole.flat] }

        var options: [[FlatPatch]] = []
        if let whole, !whole.isFolded { options.append([whole.flat]) }
        // Las uniones del usuario solo se ignoran si no hay otra forma de que no se doble.
        var splits = [patch.halves(keepingJoins: true) ?? (options.isEmpty ? patch.halves(keepingJoins: false) : nil)]
        if !patch.isSeamed, triesRegions { splits.append(patch.regions(radians(55))) }
        for case let parts? in splits where parts.count > 1 {
            options.append(UVTools.parallel(parts) { divide($0, conformal: conformal, triesRegions: false) }.flatMap { $0 })
        }
        func cost(_ list: [FlatPatch]) -> Double {
            let areas = list.map { $0.patch.areas.reduce(0, +) }
            return zip(list, areas).reduce(0) { $0 + $1.0.stretch * $1.1 } / max(areas.reduce(0, +), 1e-30) + Double(list.count) * 0.1
        }
        return options.min { cost($0) < cost($1) } ?? [whole?.flat ?? flat(patch)]
    }

    static func flat(_ patch: UVPatch) -> FlatPatch {
        var result = FlatPatch(projecting: patch)
        result.orient()
        return result
    }
}

// MARK: - Desplegar

extension UVTools {
    enum Method {
        /// Conserva ángulos y tamaños lo mejor posible. La opción general.
        case angleBased
        /// LSCM: conserva los ángulos aunque cambie el tamaño.
        case conformal
        /// Una isla por zona que mira hacia el mismo lado. En grados.
        case smart(angleLimit: Double)
        case perFace
        case cube
        /// Alrededor del eje Y del elemento, con las tapas aparte.
        case cylinder
        case sphere
        /// `aspect` es ancho entre alto de la vista.
        case view(Camera, aspect: Double)
        /// Un rectángulo propio por cara, con lados de píxeles enteros.
        case lightmap
    }

    /// Calcula UV nuevas para las caras. `texelDensity` son unidades UV por unidad del modelo.
    /// Sin `pack`, cada isla queda centrada donde estaban sus caras.
    @discardableResult
    static func unwrap(_ project: inout Project, _ faces: Set<UVFaceID>, method: Method = .angleBased, texelDensity: Double = 1,
                       margin: Double = 1, pack: Bool = true, packing: PackOptions = PackOptions()) -> PackResult {
        var sheet = UVSheet(project, faces, drawnOnly: true)
        let density = texelDensity.isFinite && texelDensity > 0 ? texelDensity : 1
        let groups = layOut(&sheet, project, method, density)
        var result = PackResult()
        if pack {
            var options = packing
            options.margin = margin
            result = UVTools.pack(&sheet, groups, project, options)
        } else {
            recenter(&sheet, groups, project)
        }
        sheet.write(to: &project)
        return result
    }

    /// Radianes, de 0 a 90°, que hay que deshacer para que las aristas sigan los ejes. Si ninguna
    /// dirección domina, pesa más que la isla entre en un rectángulo chico.
    static func dominantAngle(_ points: [V2], edges: [V2]) -> Double {
        var weights = [Double](repeating: 0, count: 90), offsets = weights, total = 0.0
        for edge in edges {
            let size = edge.length
            guard size > 1e-9 else { continue }
            var angle = degrees(atan2(edge.y, edge.x)).truncatingRemainder(dividingBy: 90)
            if angle < 0 { angle += 90 }
            let bin = Int(angle.rounded()) % 90
            weights[bin] += size
            offsets[bin] += size * (angle - angle.rounded())
            total += size
        }
        guard total > 0 else { return 0 }
        let peaks = weights.indices.sorted { weights[$0] == weights[$1] ? $0 < $1 : weights[$0] > weights[$1] }.prefix(6)
        var options = peaks.filter { weights[$0] > 0 }.map { (angle: Double($0) + offsets[$0] / weights[$0], share: weights[$0] / total) }
        options += stride(from: 0.0, to: 90, by: 7.5).map { ($0, 0) }
        var best = (score: Double.infinity, angle: 0.0)
        for option in options {
            let size = UVRect(points.lazy.map { $0.rotated(-radians(option.angle)) }).size
            let score = size.x * size.y * (1 - option.share * 0.7)
            if score < best.score * (1 - 1e-9) { best = (score, option.angle) }
        }
        return radians(best.angle)
    }

    /// Escribe las UV nuevas en la hoja y devuelve las islas.
    private static func layOut(_ sheet: inout UVSheet, _ project: Project, _ method: Method, _ density: Double) -> [[Int]] {
        var groups: [[Int]] = [], polygons: [[Int]] = []
        var boxes: [NodeID: [Int]] = [:]
        for (i, face) in sheet.faces.enumerated() {
            switch face.shape {
            case .polygon: polygons.append([i])
            case .box: boxes[face.id.node, default: []].append(i)
            case .rectangle:
                if case .view = method { polygons.append([i]); continue }
                let p = Array(sheet.points[face.corners])
                var size = V2(simd_distance(p[1], p[2]), simd_distance(p[0], p[1])) * density
                if case .lightmap = method { size = simd_max(size.rounded(.up), V2(1, 1)) }
                setRectangle(&sheet, i, size)
                groups.append([i])
            }
        }
        for face in sheet.faces where boxes[face.id.node] != nil { groups.append(boxes.removeValue(forKey: face.id.node)!) }
        guard !polygons.isEmpty else { return groups }
        let list = polygons.map { $0[0] }

        switch method {
        case .angleBased, .conformal:
            var conformal = false
            if case .conformal = method { conformal = true }
            return groups + solve(&sheet, list, density) { FlatPatch.unfold($0, conformal: conformal) }
        case .smart(let limit):
            let limit = radians(clamp(limit, 1, 89))
            return groups + solve(&sheet, list, density) { patch in
                // Una región con caras unidas a mano puede doblar esquinas; el resto ya es casi plano.
                patch.regions(limit).flatMap {
                    $0.joined.contains(true) ? FlatPatch.unfold($0, conformal: false) : FlatPatch.divide($0, conformal: false)
                }
            }
        case .perFace:
            return groups + solve(&sheet, list, density) { patch in
                patch.pieces(by: Array(0..<patch.faceCount)).map(FlatPatch.flat)
            }
        case .lightmap:
            for i in list { setLightmap(&sheet, i, density) }
            return groups + polygons
        case .cube:
            var sets = UnionFind(sheet.faces.count)
            sheet.forEachEdge { if $0.count == 2, seam(sheet, $0.first!) == .join { sets.join(sheet.owner[$0.first!], sheet.owner[$0.last!]) } }
            var normals = [V3](repeating: .zero, count: sheet.faces.count)
            for i in list { normals[sets.root(i)] += areaNormal(sheet, i) }
            let sides = sheet.faces.indices.map { nearestSide(normals[sets.root($0)]) }
            for i in list { for c in sheet.faces[i].corners { sheet.uv[c] = project2D(sheet.points[c], sides[i]) * density } }
            return groups + connected(sheet, list) { sides[sheet.owner[$0]] == sides[sheet.owner[$1]] }
        case .cylinder, .sphere:
            var isSphere = false
            if case .sphere = method { isSphere = true }
            return groups + wrapAround(&sheet, list, isSphere: isSphere, density)
        case .view(let camera, let aspect):
            for (_, faces) in Dictionary(grouping: list, by: { sheet.faces[$0].id.node }).sorted(by: { $0.key < $1.key }) {
                projectView(&sheet, faces, project, camera, aspect, density)
            }
            return groups + connected(sheet, list) { sheet.isConnected($0, $1) }
        }
    }

    // MARK: Trozos

    private static func seam(_ sheet: UVSheet, _ corner: Int) -> Seam? {
        sheet.seams.isEmpty ? nil : sheet.seams[Edge(sheet.vertices[corner], sheet.vertices[sheet.next(corner)])]
    }

    /// Reparte las caras en trozos conectados, los aplana en paralelo y escribe el resultado.
    private static func solve(_ sheet: inout UVSheet, _ faces: [Int], _ density: Double, _ unfold: (UVPatch) -> [FlatPatch]) -> [[Int]] {
        let source = sheet
        var seamed = [Bool](repeating: false, count: sheet.faces.count)
        if !sheet.seams.isEmpty {
            for c in sheet.uv.indices where seam(source, c) == .divide { seamed[source.owner[c]] = true }
        }
        let whole = UVPatch(sheet, faces) { a, b in
            source.faces[source.owner[a]].texture == source.faces[source.owner[b]].texture && seam(source, a) != .divide
        }
        var patches = whole.pieces()
        for i in patches.indices { patches[i].isSeamed = patches[i].origin.contains { seamed[source.owner[$0]] } }
        var groups: [[Int]] = []
        for flat in parallel(patches, unfold).joined() {
            for (c, value) in zip(flat.patch.origin, flat.uv) { sheet.uv[c] = V2(value.x, -value.y) * density }
            groups.append((0..<flat.patch.faceCount).map { source.owner[flat.patch.origin[flat.patch.corners($0).lowerBound]] })
        }
        return groups
    }

    /// `map` repartido entre los núcleos.
    static func parallel<T, R>(_ items: [T], _ body: (T) -> R) -> [R] {
        var results = [R?](repeating: nil, count: items.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let (buffer, items, body) = (buffer, items, body)
            DispatchQueue.concurrentPerform(iterations: items.count) { buffer[$0] = body(items[$0]) }
        }
        return results.map { $0! }
    }

    /// Grupos de caras vecinas para las que `link` acepta la arista compartida.
    private static func connected(_ sheet: UVSheet, _ faces: [Int], link: (Int, Int) -> Bool) -> [[Int]] {
        UVPatch(sheet, faces) { seam(sheet, $0) != .divide && link($0, $1) }.pieces().map { patch in
            (0..<patch.faceCount).map { sheet.owner[patch.origin[patch.corners($0).lowerBound]] }
        }
    }

    /// Sin empaquetar: cada isla vuelve al centro de lo que ocupaba, sin salirse de la textura si entra.
    private static func recenter(_ sheet: inout UVSheet, _ groups: [[Int]], _ project: Project) {
        let sizes = areaSizes(project, sheet)
        for group in groups where sheet.faces[group[0]].shape != .box {
            let corners = sheet.corners(group), old = UVRect(corners.map { sheet.original[$0] }), new = UVRect(corners.map { sheet.uv[$0] })
            let area = sizes[sheet.faces[group[0]].texture]!
            var low = (old.center - new.size / 2).rounded(.toNearestOrAwayFromZero)
            low = simd_max(simd_min(low, area - new.size), .zero)
            for c in corners { sheet.uv[c] += low - new.low }
        }
    }

    // MARK: Proyecciones

    private static func setRectangle(_ sheet: inout UVSheet, _ face: Int, _ size: V2) {
        for (c, value) in zip(sheet.faces[face].corners, [V2.zero, V2(0, size.y), size, V2(size.x, 0)]) { sheet.uv[c] = value }
    }

    private static func setLightmap(_ sheet: inout UVSheet, _ face: Int, _ density: Double) {
        let range = sheet.faces[face].corners, p = Array(sheet.points[range]), n = p.count
        func side(_ i: Int) -> Double { simd_distance(p[i % n], p[(i + 1) % n]) }
        func pixels(_ value: Double) -> Double { max(1, (value * density - 1e-6).rounded(.up)) }
        if n == 4 {
            setRectangle(&sheet, face, V2(pixels((side(1) + side(3)) / 2), pixels((side(0) + side(2)) / 2)))
            return
        }
        // El lado largo va en diagonal: así dos triángulos completan un rectángulo.
        let longest = (0..<3).max { side($0) < side($1) }!, first = range.lowerBound
        sheet.uv[first + (longest + 1) % 3] = V2(0, 0)
        sheet.uv[first + (longest + 2) % 3] = V2(0, pixels(side(longest + 1)))
        sheet.uv[first + longest] = V2(pixels(side(longest + 2)), pixels(side(longest + 1)))
    }

    private static func areaNormal(_ sheet: UVSheet, _ face: Int) -> V3 {
        let range = sheet.faces[face].corners, base = sheet.points[range.lowerBound]
        return range.reduce(V3.zero) { $0 + simd_cross(sheet.points[$1] - base, sheet.points[sheet.next($1)] - base) }
    }

    static func nearestSide(_ normal: V3) -> Side {
        Side.allCases.max { simd_dot($0.normal, normal) < simd_dot($1.normal, normal) - 1e-9 }!
    }

    /// Vista de frente a un lado, con la misma orientación que las caras de un cubo.
    static func project2D(_ p: V3, _ side: Side) -> V2 {
        switch side {
        case .north: return V2(-p.x, -p.y)
        case .south: return V2(p.x, -p.y)
        case .east: return V2(-p.z, -p.y)
        case .west: return V2(p.z, -p.y)
        case .up: return V2(p.x, p.z)
        case .down: return V2(p.x, -p.z)
        }
    }

    /// Proyección cilíndrica o esférica alrededor del eje Y de cada elemento, a la escala del radio medio.
    private static func wrapAround(_ sheet: inout UVSheet, _ faces: [Int], isSphere: Bool, _ density: Double) -> [[Int]] {
        enum Zone: Hashable { case outside, inside, cap(Side) }
        var zones = [Zone](repeating: .outside, count: sheet.faces.count)
        for (_, list) in Dictionary(grouping: faces, by: { sheet.faces[$0].id.node }).sorted(by: { $0.key < $1.key }) {
            var box = AABB(), turns: [Int: Double] = [:], sums: [Zone: V2] = [:]
            for c in sheet.corners(list) { box.add(sheet.points[c]) }
            for i in list {
                let points = sheet.faces[i].corners.map { sheet.points[$0] - box.center }
                let middle = points.reduce(.zero, +), turn = atan2(middle.x, middle.z), normal = areaNormal(sheet, i)
                let facing = simd_dot(normal.normalizedOrZero, (isSphere ? middle : V3(middle.x, 0, middle.z)).normalizedOrZero)
                // Lo que contiene el eje o se ve de canto no se puede enrollar: se proyecta de frente.
                let containsAxis = points.contains { V2($0.x, $0.z).length > 1e-6 && abs(trimDegrees(degrees(atan2($0.x, $0.z) - turn))) > 100 }
                if containsAxis || abs(facing) < 0.35 { zones[i] = .cap(nearestSide(normal)); continue }
                zones[i] = facing > 0 ? .outside : .inside
                turns[i] = turn
                let radius = points.reduce(0) { $0 + (isSphere ? $1.length : V2($1.x, $1.z).length) } / Double(points.count)
                sums[zones[i], default: .zero] += V2(radius, 1) * normal.length
            }
            for i in list {
                let zone = zones[i]
                for c in sheet.faces[i].corners {
                    let p = sheet.points[c] - box.center
                    if case .cap(let side) = zone { sheet.uv[c] = project2D(p, side) * density; continue }
                    let turn = turns[i]!, radius = sums[zone]!.x / max(sums[zone]!.y, 1e-12), isOnAxis = V2(p.x, p.z).length < radius * 1e-6
                    let angle = isOnAxis ? turn : turn + radians(trimDegrees(degrees(atan2(p.x, p.z) - turn)))
                    let height = isSphere ? asin(clamp(p.y / max(p.length, 1e-12), -1, 1)) * radius : p.y
                    // Las paredes de adentro se ven al revés que las de afuera.
                    sheet.uv[c] = V2(zone == .inside ? -angle * radius : angle * radius, -height) * density
                }
            }
        }
        return connected(sheet, faces) { a, b in
            let first = zones[sheet.owner[a]], second = zones[sheet.owner[b]]
            if case .cap = first { return first == second }
            // En el eje cada cara tiene su propia punta: alcanza con que coincida el otro extremo.
            return first == second && sheet.isConnected(a, b, atBothEnds: false)
        }
    }

    /// Lo que ve la cámara, con una unidad del modelo a la distancia del centro igual a `density`.
    private static func projectView(_ sheet: inout UVSheet, _ faces: [Int], _ project: Project, _ camera: Camera, _ aspect: Double, _ density: Double) {
        let world = project.worldMatrix(sheet.faces[faces[0]].id.node), corners = sheet.corners(faces)
        let matrix = camera.viewProjection(aspect: max(aspect, 1e-6))
        let center = world.point(corners.reduce(V3.zero) { $0 + sheet.points[$1] } / Double(corners.count))
        let depth = max(camera.isOrthographic ? camera.distance : simd_dot(center - camera.eye, camera.forward), 1e-3)
        let half = depth * tan(radians(camera.fov) / 2) * density
        for c in corners {
            let point = world.point(sheet.points[c]), offset = point - camera.eye
            // Lo que queda detrás de la cámara no tiene proyección en perspectiva.
            let isBehind = !camera.isOrthographic && simd_dot(offset, camera.forward) < depth * 1e-3
            let p = matrix.project(point)
            sheet.uv[c] = isBehind ? V2(simd_dot(offset, camera.right), -simd_dot(offset, camera.up)) * density : V2(p.x * half * aspect, -p.y * half)
        }
    }
}
