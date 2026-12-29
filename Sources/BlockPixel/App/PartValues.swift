import AppKit
import simd

/// Reparte un cambio entre los vértices y puntos elegidos: edición proporcional, simetría y controles de spline.
struct PartInfluence {
    /// Estado del que parte el cambio, con los cubos ya convertidos en mallas.
    let start: Project
    let selection: Selection
    let weights: [NodeID: [Int: Double]]
    /// Vértice espejado de cada vértice movido, para la simetría dentro de una malla.
    let mirrored: [NodeID: [Int: Int]]

    init(_ editor: Editor, _ start: Project, _ selection: Selection) {
        var weights: [NodeID: [Int: Double]] = [:], mirrored: [NodeID: [Int: Int]] = [:]
        for id in selection.nodes {
            guard let mesh = start[id]?.mesh else { continue }
            let chosen = mesh.affectedVertices(selection.mesh[id] ?? MeshSelection())
            var own = Dictionary(uniqueKeysWithValues: chosen.map { ($0, 1.0) })
            if editor.proportional {
                own.merge(mesh.proportionalWeights(chosen, range: editor.proportionalRange, falloff: editor.proportionalFalloff, connectedOnly: true)) { a, _ in a }
            }
            weights[id] = own
            if editor.mirrorModeling {
                let matrix = start.worldMatrix(id), world = mesh.points.map(matrix.point)
                for i in own.keys {
                    let target = world[i] * V3(-1, 1, 1)
                    if let match = world.indices.first(where: { (world[$0] - target).length < 0.01 }) { mirrored[id, default: [:]][i] = match }
                }
            }
        }
        (self.start, self.selection, self.weights, self.mirrored) = (start, selection, weights, mirrored)
    }

    /// Mueve vértices y puntos de spline según una función del mundo.
    func transform(_ project: inout Project, _ body: (V3) -> V3) {
        for (id, own) in weights {
            let matrix = start.worldMatrix(id), inverse = matrix.inverse, mesh = start[id]!.mesh!
            project.edit(id) { node in
                for (i, weight) in own {
                    let world = matrix.point(mesh.points[i])
                    let moved = world + (body(world) - world) * weight
                    node.mesh!.points[i] = roundTo(inverse.point(moved), 6)
                    if let partner = mirrored[id]?[i], partner == i || own[partner] == nil {
                        let flat = partner == i ? V3(0, moved.y, moved.z) : moved * V3(-1, 1, 1)
                        node.mesh!.points[partner] = roundTo(inverse.point(flat), 6)
                    }
                }
            }
        }
        for id in selection.nodes {
            guard let spline = start[id]?.spline else { continue }
            let matrix = start.worldMatrix(id), inverse = matrix.inverse
            var chosen = selection.spline[id] ?? []
            // Mover la unión arrastra sus dos controles.
            for point in chosen where point.part == 1 { chosen.insert(SplinePointID(handle: point.handle, part: 0)); chosen.insert(SplinePointID(handle: point.handle, part: 2)) }
            project.edit(id) { node in
                for point in chosen { node.spline!.handles[point.handle][point.part] = roundTo(inverse.point(body(matrix.point(spline.handles[point.handle][point.part]))), 6) }
                for point in chosen where point.part != 1 && !chosen.contains(SplinePointID(handle: point.handle, part: 1)) {
                    // Los controles se mantienen alineados a través de la unión.
                    let handle = node.spline!.handles[point.handle], other = 2 - point.part
                    let length = (handle[other] - handle[1]).length, direction = (handle[1] - handle[point.part]).normalizedOrZero
                    if direction != .zero, !chosen.contains(SplinePointID(handle: point.handle, part: other)) {
                        node.spline!.handles[point.handle][other] = handle[1] + direction * length
                    }
                }
            }
        }
    }
}

/// Posición y tamaño de lo elegido dentro de un elemento, como se ven y se escriben en el panel.
struct PartValues: Equatable {
    /// Lleva de las coordenadas mostradas al mundo.
    let basis: M4
    let center: V3
    let size: V3
    /// Cuántos vértices, aristas o caras hay elegidos.
    let count: Int
}

extension Editor {
    /// Nil si no hay ninguna parte elegida: ahí vale la posición del elemento entero.
    ///
    /// Los ejes son los mismos que muestran las flechas. En Global es el lugar en la rejilla, así que dos
    /// partes con el mismo número están alineadas aunque sean de elementos distintos.
    var partValues: PartValues? {
        guard mode == .edit, meshMode != .object, let id = (editedMeshes + editedSplines + editedCubes).last, let node = project[id] else { return nil }
        let points = selectedPoints
        guard !points.isEmpty else { return nil }
        let fromPivot = Settings.shared.bool("local_position_values"), parentOrigin = node.parent.flatMap { project[$0]?.origin } ?? .zero
        let basis: M4
        switch space {
        case .local: basis = project.worldMatrix(id) * M4(translation: fromPivot ? .zero : -node.origin)
        case .parent: basis = project.parentMatrix(id) * M4(translation: fromPivot ? node.origin - parentOrigin : -parentOrigin)
        case .global, .normal: basis = M4(translation: fromPivot ? project.worldMatrix(id).translation : .zero)
        }
        let inverse = basis.inverse
        var box = AABB()
        for point in points { box.add(inverse.point(point)) }
        var count = 0
        for id in editedMeshes {
            let part = selection.mesh[id] ?? MeshSelection()
            count += meshMode == .vertex ? part.vertices.count : meshMode == .edge ? part.edges.count : part.faces.count
        }
        for id in editedCubes { count += selection.sides[id]?.count ?? 0 }
        for id in editedSplines { count += selection.spline[id]?.count ?? 0 }
        return PartValues(basis: basis, center: roundTo(box.center, 6), size: roundTo(box.high - box.low, 6), count: count)
    }

    /// Mueve las partes elegidas. Empujar derecho un lado de cubo solo le cambia el tamaño; lo demás lo vuelve malla.
    func moveParts(_ project: inout Project, _ selection: inout Selection, by delta: V3) {
        let onlySides = meshMode == .face && selection.nodes.contains { project[$0]?.cube != nil && selection.sides[$0]?.isEmpty == false }
            && !selection.nodes.contains { project[$0]?.mesh != nil || project[$0]?.spline != nil }
        guard onlySides, project.keepsCubes(selection, moving: delta) else { return transformParts(&project, &selection) { $0 + delta } }
        var partners: [NodeID: NodeID] = [:]
        if mirrorModeling { for id in selection.nodes { partners[id] = project.mirrorPartner(of: id) } }
        project.pushSides(selection, by: delta, allowNegative: Settings.shared.bool("negative_size"))
        if mirrorModeling { project.applyMirror(selection.nodes, partners: partners) }
    }

    /// Lleva el centro de lo elegido a `value` en un eje.
    func placeParts(_ project: inout Project, _ selection: inout Selection, _ shown: PartValues, axis: Int, at value: Double) {
        moveParts(&project, &selection, by: shown.basis.direction(V3.unit(axis) * (value - shown.center[axis])))
    }

    /// Estira lo elegido desde su centro hasta medir `value` en un eje. Con cero queda todo alineado.
    func resizeParts(_ project: inout Project, _ selection: inout Selection, _ shown: PartValues, axis: Int, to value: Double) {
        guard shown.size[axis] > 1e-9 else { return }
        let factor = value / shown.size[axis], inverse = shown.basis.inverse
        transformParts(&project, &selection) { point in
            var local = inverse.point(point)
            local[axis] = shown.center[axis] + (local[axis] - shown.center[axis]) * factor
            return shown.basis.point(local)
        }
    }

    private func transformParts(_ project: inout Project, _ selection: inout Selection, _ body: (V3) -> V3) {
        Editor.meshed(&project, &selection)
        PartInfluence(self, project, selection).transform(&project, body)
    }
}
