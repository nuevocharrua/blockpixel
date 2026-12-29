import Foundation
import simd

/// Forma de una isla sobre la grilla: tramos de celdas que toca en cada fila.
private struct Mask: Hashable {
    struct Run: Hashable {
        var y: Int32
        var x: Int32
        var length: Int32
    }

    var width = 0
    var height = 0
    /// Los tramos largos primero: descartan posiciones antes.
    var runs: [Run] = []
    /// Esquina superior izquierda de la forma, en celdas.
    var low = V2.zero

    /// Con `low` la forma empieza en esa celda y no donde empiezan los polígonos.
    init(_ polygons: [[V2]], low start: V2? = nil) {
        let box = UVRect(polygons.lazy.joined())
        low = start ?? box.low
        // La tolerancia evita ocupar una celda más por el ruido del cálculo.
        let slack = 1e-3, size = simd_max((box.high - low - slack).rounded(.up), V2(1, 1))
        (width, height) = (Int(saturating: size.x), Int(saturating: size.y))
        var rows = [[(Int32, Int32)]](repeating: [], count: height)
        for polygon in polygons {
            let points = polygon.map { $0 - low }, range = UVRect(points)
            let first = clamp(Int(saturating: (range.low.y + slack).rounded(.down)), 0, height - 1)
            let last = clamp(Int(saturating: (range.high.y - slack).rounded(.up)) - 1, first, height - 1)
            for y in first...last {
                var from = Double.infinity, to = -Double.infinity
                for i in points.indices {
                    let a = points[i], b = points[(i + 1) % points.count], top = Double(y), bottom = Double(y + 1)
                    if max(a.y, b.y) < top || min(a.y, b.y) > bottom { continue }
                    for limit in [a.y, b.y] {
                        let t = abs(b.y - a.y) < 1e-12 ? (limit == a.y ? 0 : 1) : (clamp(limit, top, bottom) - a.y) / (b.y - a.y)
                        let x = a.x + (b.x - a.x) * t
                        (from, to) = (min(from, x), max(to, x))
                    }
                    if a.y == b.y { (from, to) = (min(from, a.x, b.x), max(to, a.x, b.x)) }
                }
                guard from <= to else { continue }
                let start = clamp(Int32((from + slack).rounded(.down)), 0, Int32(width - 1))
                rows[y].append((start, clamp(Int32((to - slack).rounded(.up)), start + 1, Int32(width))))
            }
        }
        for (y, list) in rows.enumerated() {
            var open: (Int32, Int32)?
            for item in list.sorted(by: { $0.0 < $1.0 }) {
                if let current = open, item.0 <= current.1 { open = (current.0, max(current.1, item.1)); continue }
                if let current = open { runs.append(Run(y: Int32(y), x: current.0, length: current.1 - current.0)) }
                open = item
            }
            if let current = open { runs.append(Run(y: Int32(y), x: current.0, length: current.1 - current.0)) }
        }
        runs.sort { $0.length == $1.length ? $0.y < $1.y : $0.length > $1.length }
    }

    /// Dos formas iguales entran en los mismos lugares, estén donde estén.
    static func == (a: Mask, b: Mask) -> Bool { a.width == b.width && a.height == b.height && a.runs == b.runs }
    func hash(into hasher: inout Hasher) { hasher.combine(runs) }

    var cells: Int { runs.reduce(0) { $0 + Int($1.length) } }
}

/// Celdas ocupadas, un bit por celda. Busca lugar para una fila entera de posiciones a la vez.
private struct Board {
    let width: Int
    let height: Int
    private let words: Int
    private var bits: [UInt64]
    private var isUsed: [Bool]

    init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        words = (width + 63) / 64
        bits = [UInt64](repeating: 0, count: words * height)
        isUsed = [Bool](repeating: false, count: height)
    }

    /// Ocupa la forma con `margin` celdas de más en cada lado.
    mutating func fill(_ mask: Mask, x: Int, y: Int, margin: Int) {
        for run in mask.runs {
            let from = max(0, x + Int(run.x) - margin), to = min(width, x + Int(run.x + run.length) + margin)
            guard from < to else { continue }
            for row in max(0, y + Int(run.y) - margin)...max(0, y + Int(run.y) + margin) where row < height {
                isUsed[row] = true
                for word in (from / 64)...((to - 1) / 64) {
                    let low = max(from - word * 64, 0), high = min(to - word * 64, 64)
                    bits[row * words + word] |= (high - low == 64 ? ~0 : (1 << UInt64(high - low)) - 1) << UInt64(low)
                }
            }
        }
    }

    /// Primer lugar libre de arriba hacia abajo y de izquierda a derecha, dentro de `limit`.
    func place(_ mask: Mask, from first: Int, limit: SIMD2<Int>) -> SIMD2<Int>? {
        let lastX = limit.x - mask.width, lastY = limit.y - mask.height
        guard lastX >= 0, first <= lastY else { return nil }
        let used = lastX / 64 + 1
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: words + used) { buffer in
            let smear = buffer.baseAddress!, blocked = smear + words
            return bits.withUnsafeBufferPointer { bits in
                for y in first...lastY {
                    for w in 0..<used { blocked[w] = 0 }
                    if lastX % 64 < 63 { blocked[used - 1] = ~0 << UInt64(lastX % 64 + 1) }
                    var isFull = false
                    for run in mask.runs {
                        let row = y + Int(run.y)
                        if !isUsed[row] { continue }
                        let source = bits.baseAddress! + row * words
                        for w in 0..<words { smear[w] = source[w] }
                        // Tras esto, el bit x indica si hay algo entre x y x + length.
                        var have = 1
                        let length = Int(run.length)
                        while have < length {
                            let step = min(have, length - have)
                            shiftOr(smear, step)
                            have += step
                        }
                        let skip = Int(run.x) / 64, shift = UInt64(run.x % 64)
                        var all: UInt64 = ~0
                        for w in 0..<used {
                            let a = w + skip < words ? smear[w + skip] : 0, b = w + skip + 1 < words ? smear[w + skip + 1] : 0
                            blocked[w] |= shift == 0 ? a : a >> shift | b << (64 - shift)
                            all &= blocked[w]
                        }
                        if all == ~0 { isFull = true; break }
                    }
                    if isFull { continue }
                    for w in 0..<used where blocked[w] != ~0 { return SIMD2(w * 64 + (~blocked[w]).trailingZeroBitCount, y) }
                }
                return nil
            }
        }
    }

    @inline(__always)
    private func shiftOr(_ row: UnsafeMutablePointer<UInt64>, _ amount: Int) {
        let skip = amount / 64, shift = UInt64(amount % 64)
        for w in 0..<words {
            let a = w + skip < words ? row[w + skip] : 0, b = w + skip + 1 < words ? row[w + skip + 1] : 0
            row[w] |= shift == 0 ? a : a >> shift | b << (64 - shift)
        }
    }
}

/// Lo que se mueve en bloque al acomodar: una isla, o varias superpuestas.
private struct Piece {
    var corners: [Int]
    /// Partes convexas, en unidades UV.
    var polygons: [[V2]]
    /// Una plantilla de Box UV no puede girar ni cambiar de tamaño.
    var isRigid: Bool

    var area: Double {
        var total = 0.0
        for p in polygons {
            var sum = 0.0
            for i in p.indices.dropFirst().dropLast() { sum += cross2(p[0], p[i], p[i + 1]) }
            total += abs(sum) / 2
        }
        return total
    }

    func polygons(turns: Int, scale: Double, cell: V2) -> [[V2]] {
        polygons.map { $0.map { Piece.turn($0 * (isRigid ? 1 : scale), turns) / cell } }
    }

    /// Cuartos de vuelta exactos, sin el ruido del seno y el coseno.
    static func turn(_ p: V2, _ turns: Int) -> V2 {
        switch turns & 3 {
        case 0: return p
        case 1: return V2(-p.y, p.x)
        case 2: return -p
        default: return V2(p.y, -p.x)
        }
    }
}

private struct Placement {
    var turns = 0
    var offset = V2.zero
}

/// Zona de la textura donde acomodar, dividida en celdas de uno o más píxeles.
private struct PackRegion {
    var origin: V2
    var size: V2
    var pixel: V2
    var options: UVTools.PackOptions
    var obstacles: [[V2]]

    /// Busca lugar para todas las piezas. Con `isCompact` prefiere ocupar un rincón y no toda la zona.
    func place(_ pieces: [Piece], scale: Double, isCompact: Bool) -> [Placement]? {
        let pixels = size / pixel, longest = pixels.max()
        guard longest >= 1, longest.isFinite else { return nil }
        // Las celdas son píxeles enteros o fracciones exactas de píxel, según se pida.
        let cell = pixel * (longest > 1024 ? (longest / 1024).rounded(.up) : options.snapToPixels ? 1 : 1 / clamp((512 / longest).rounded(.down), 1, 8))
        let low = options.snapToPixels ? (origin / pixel - 1e-6).rounded(.up) * pixel : origin
        let cells = ((origin + size - low) / cell + 1e-6).rounded(.down)
        guard cells.min() >= 1 else { return nil }
        let space = options.margin.isFinite ? clamp(options.margin, 0, 256) : 0
        let margin = Int(saturating: (space * (pixel / cell).max() - 1e-6).rounded(.up))

        var board = Board(width: Int(saturating: cells.x), height: Int(saturating: cells.y))
        for polygon in obstacles {
            let points = polygon.map { ($0 - low) / cell }, box = UVRect(points)
            guard box.high.min() > 0, box.low.x < cells.x, box.low.y < cells.y, box.size.max() < 1e5 else { continue }
            let corner = box.low.rounded(.down)
            board.fill(Mask([points], low: corner), x: Int(corner.x), y: Int(corner.y), margin: margin)
        }

        let masks = pieces.map { piece -> [(turns: Int, mask: Mask)] in
            var list: [(turns: Int, mask: Mask)] = []
            for turns in 0..<(options.rotate && !piece.isRigid ? 4 : 1) {
                let mask = Mask(piece.polygons(turns: turns, scale: scale, cell: cell))
                if !list.contains(where: { $0.mask == mask }) { list.append((turns, mask)) }
            }
            return list
        }
        let area = masks.reduce(0) { $0 + $1[0].mask.cells }
        guard Double(area) <= cells.x * cells.y else { return nil }
        func order(_ key: (Mask) -> Int) -> [Int] {
            let keys = masks.map { key($0[0].mask) }
            return keys.indices.sorted { keys[$0] == keys[$1] ? $0 < $1 : keys[$0] > keys[$1] }
        }
        var orders = [order { max($0.width, $0.height) * 4096 + min($0.width, $0.height) }]
        if pieces.count <= 1000 { orders += [order(\.cells), order { $0.width + $0.height }, order(\.height)] }

        var fraction = isCompact ? min(1, (Double(area) / (cells.x * cells.y)).squareRoot()) : 1
        let upright = masks.map { [$0[0]] }, canTurn = masks.contains { $0.count > 1 }
        while true {
            // Girar una isla complica pintarla: solo vale la pena si ahorra lugar de verdad.
            for (masks, share) in canTurn ? [(upright, isCompact ? fraction * 1.12 : 1), (masks, fraction)] : [(masks, fraction)] {
                let size = (cells * min(1, share)).rounded(.up), limit = SIMD2(Int(saturating: size.x), Int(saturating: size.y))
                for order in orders {
                    guard let spots = run(order, masks, board, margin, limit) else { continue }
                    return zip(spots, masks).map { spot, options in
                        let option = options[spot.z]
                        return Placement(turns: option.turns, offset: low + (V2(Double(spot.x), Double(spot.y)) - option.mask.low) * cell)
                    }
                }
            }
            if fraction >= 1 { return nil }
            fraction = min(1, fraction * 1.06)
        }
    }

    /// Cada pieza va donde su borde inferior queda más arriba. nil si alguna no entra.
    private func run(_ order: [Int], _ masks: [[(turns: Int, mask: Mask)]], _ empty: Board, _ margin: Int, _ limit: SIMD2<Int>) -> [SIMD3<Int>]? {
        var board = empty, spots = [SIMD3<Int>](repeating: .zero, count: masks.count)
        // Una forma repetida nunca entra más arriba que la anterior igual.
        var start: [Mask: Int] = [:]
        for i in order {
            var best: SIMD3<Int>?, bottom = limit.y
            for (k, option) in masks[i].enumerated() {
                let isShared = masks.count > 32
                guard let spot = board.place(option.mask, from: isShared ? start[option.mask] ?? 0 : 0, limit: SIMD2(limit.x, bottom)) else { continue }
                if isShared { start[option.mask] = spot.y }
                best = SIMD3(spot.x, spot.y, k)
                // Otra rotación solo interesa si termina más arriba.
                bottom = spot.y + option.mask.height - 1
            }
            guard let best else { return nil }
            spots[i] = best
            board.fill(masks[i][best.z].mask, x: best.x, y: best.y, margin: margin)
        }
        return spots
    }
}

extension UVTools {
    struct PackOptions {
        /// Píxeles libres entre islas.
        var margin = 1.0
        /// Permite girar las islas de a 90° cuando eso ahorra lugar.
        var rotate = true
        /// Cambia el tamaño de todas las islas por igual para que entren en la zona.
        var scaleToFit = false
        /// Con `scaleToFit`, solo achica si no entran. En falso también las agranda hasta llenar.
        var keepTexelDensity = true
        /// Las islas empiezan en píxeles enteros.
        var snapToPixels = true
        /// Zona donde acomodar, en unidades UV. nil es la textura entera.
        var area: UVRect?
        /// Trata a las demás caras de la misma textura como lugar ocupado.
        var avoidUnselected = false
        /// Las islas que ya se pisan se mueven juntas y siguen superpuestas.
        var mergeOverlapping = false
    }

    struct PackResult {
        var islands = 0
        /// Parte de la zona que ocupan las islas, de 0 a 1.
        var coverage = 0.0
        var fits = true
        /// Cuánto cambió el tamaño de las islas.
        var scale = 1.0
        /// Tamaño UV de textura donde entra todo. Si `fits` es falso, las islas ya quedaron
        /// acomodadas para ese tamaño y solo falta agrandar la textura.
        var suggestedSize = V2.zero
    }

    /// Acomoda las islas de la selección sin que se pisen. Cada textura se acomoda por separado.
    @discardableResult
    static func pack(_ project: inout Project, _ faces: Set<UVFaceID>, options: PackOptions = PackOptions()) -> PackResult {
        var sheet = UVSheet(project, faces, drawnOnly: true)
        let result = pack(&sheet, sheet.islands(), project, options)
        sheet.write(to: &project)
        return result
    }

    static func pack(_ sheet: inout UVSheet, _ groups: [[Int]], _ project: Project, _ options: PackOptions) -> PackResult {
        var result = PackResult(), covered = 0.0, available = 0.0, seen = Set<TextureRef>()
        for texture in groups.map({ sheet.faces[$0[0]].texture }) where seen.insert(texture).inserted {
            let list = groups.filter { sheet.faces[$0[0]].texture == texture }
            let pieces = pieces(sheet, list, options)
            result.suggestedSize = simd_max(result.suggestedSize, project.uvSize(for: texture))
            guard !pieces.isEmpty else { continue }
            let (placements, part) = arrange(pieces, sheet, project, texture, options)
            result.islands += list.count
            result.fits = result.fits && part.fits
            result.scale = min(result.scale == 1 ? .infinity : result.scale, part.scale)
            result.suggestedSize = simd_max(result.suggestedSize, part.suggestedSize)
            let size = part.fits ? options.area?.size ?? part.suggestedSize : part.suggestedSize
            covered += part.coverage * size.x * size.y
            available += size.x * size.y
            for (piece, placement) in zip(pieces, placements) {
                for c in piece.corners { sheet.uv[c] = Piece.turn(sheet.uv[c] * (piece.isRigid ? 1 : part.scale), placement.turns) + placement.offset }
            }
        }
        result.coverage = available > 0 ? min(1, covered / available) : 0
        return result
    }

    private static func pieces(_ sheet: UVSheet, _ groups: [[Int]], _ options: PackOptions) -> [Piece] {
        var merged = groups
        if options.mergeOverlapping {
            var owner = [Int](repeating: -1, count: sheet.faces.count), sets = UnionFind(groups.count)
            for (g, list) in groups.enumerated() { for f in list { owner[f] = g } }
            sheet.forEachOverlap(tolerance: 0.01, skip: { owner[$0] < 0 || owner[$1] < 0 || owner[$0] == owner[$1] }) { sets.join(owner[$0], owner[$1]) }
            merged = sets.groups().map { $0.flatMap { groups[$0] } }
        }
        return merged.compactMap { list in
            let boxes = Set(list.filter { sheet.faces[$0].shape == .box }.map { sheet.faces[$0].id.node })
            var polygons = list.filter { sheet.faces[$0].shape != .box }.flatMap { convexParts(sheet.polygon($0)) }
            for node in boxes {
                let rect = sheet.bounds(list.filter { sheet.faces[$0].id.node == node })
                polygons.append([rect.low, V2(rect.high.x, rect.low.y), rect.high, V2(rect.low.x, rect.high.y)])
            }
            // Una isla sin área no ocupa lugar.
            guard UVRect(polygons.lazy.joined()).size.min() > 1e-9 else { return nil }
            return Piece(corners: sheet.corners(list), polygons: polygons, isRigid: !boxes.isEmpty)
        }
    }

    /// Píxel de la textura en unidades UV.
    static func pixelSize(_ project: Project, _ reference: TextureRef) -> V2 {
        guard let texture = project.texture(for: reference), texture.width > 0, texture.uvWidth > 0, texture.uvHeight > 0 else { return V2(1, 1) }
        return V2(texture.uvWidth / Double(texture.width), texture.uvHeight / Double(texture.frameHeight))
    }

    private static func arrange(_ pieces: [Piece], _ sheet: UVSheet, _ project: Project, _ texture: TextureRef, _ options: PackOptions) -> ([Placement], PackResult) {
        let whole = project.uvSize(for: texture), area = options.area ?? UVRect(low: .zero, high: whole)
        var obstacles: [[V2]] = []
        if options.avoidUnselected {
            let chosen = Set(sheet.faces.map(\.id))
            let others = allFaces(project, project.ordered).subtracting(chosen), rest = UVSheet(project, others, drawnOnly: true)
            obstacles = rest.faces.indices.filter { rest.faces[$0].texture == texture && !chosen.contains(rest.faces[$0].id) }.flatMap { convexParts(rest.polygon($0)) }
        }
        var region = PackRegion(origin: area.low, size: area.size, pixel: pixelSize(project, texture), options: options, obstacles: obstacles)
        let rigid = pieces.filter(\.isRigid).map(\.area).reduce(0, +), free = pieces.filter { !$0.isRigid }.map(\.area).reduce(0, +)
        func used(_ scale: Double) -> Double { rigid + free * scale * scale }
        func result(_ scale: Double, _ size: V2, fits: Bool) -> PackResult {
            PackResult(coverage: used(scale) / max(size.x * size.y, 1e-12), fits: fits, scale: scale, suggestedSize: fits ? whole : size)
        }

        let fills = options.scaleToFit && !options.keepTexelDensity
        if !fills, let placements = region.place(pieces, scale: 1, isCompact: true) { return (placements, result(1, area.size, fits: true)) }
        if options.scaleToFit, area.size.min() > 0 {
            var low = 0.0, high = (area.size.x * area.size.y / max(used(1), 1e-12)).squareRoot(), best: [Placement]?
            if !fills { high = min(high, 1) }
            for _ in 0..<12 where high - low > high * 1e-3 {
                let middle = (low + high) / 2
                if let placements = region.place(pieces, scale: middle, isCompact: false) { (low, best) = (middle, placements) } else { high = middle }
            }
            if let best { return (best, result(low, area.size, fits: true)) }
        }
        // No entra: prueba texturas cada vez más grandes, sin alargarlas demasiado.
        let need = used(1)
        var sizes: [V2] = []
        for a in 0...12 { for b in max(0, a - 1)...(a + 1) { sizes.append(whole * V2(pow(2, Double(a)), pow(2, Double(b)))) } }
        sizes = sizes.filter { $0.x * $0.y >= need && $0 != whole }
        sizes.sort { a, b in a.x * a.y == b.x * b.y ? a.x > b.x : a.x * a.y < b.x * b.y }
        region.origin = .zero
        for size in sizes {
            region.size = size
            if let placements = region.place(pieces, scale: 1, isCompact: false) { return (placements, result(1, size, fits: false)) }
        }
        return (pieces.map { _ in Placement() }, result(1, whole, fits: false))
    }
}
