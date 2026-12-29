import AppKit
import simd

extension Editor {
    /// Nodos que mueve el gizmo en modo objeto o animación.
    var gizmoNodes: [NodeID] {
        if mode == .animate { return document.topSelection.filter { project[$0]?.kind.canAnimate == true } }
        return document.topSelection.filter { !project.isLocked($0) }
    }

    /// Posiciones en el mundo de los vértices o puntos de spline elegidos.
    var selectedPoints: [V3] {
        var result: [V3] = []
        for id in editedMeshes {
            let mesh = project.editMesh(id)!, matrix = project.worldMatrix(id)
            result += mesh.affectedVertices(selection.mesh[id] ?? MeshSelection()).map { matrix.point(mesh.points[$0]) }
        }
        for id in editedCubes {
            let node = project[id]!, matrix = project.worldMatrix(id)
            for side in selection.sides[id]! { result += node.cube!.corners(side).map { matrix.point($0 - node.origin) } }
        }
        for id in editedSplines {
            let spline = project[id]!.spline!, matrix = project.worldMatrix(id)
            result += (selection.spline[id] ?? []).map { matrix.point(spline.handles[$0.handle][$0.part]) }
        }
        return result
    }

    func currentGizmo() -> Gizmo? {
        guard tool.usesGizmo, mode != .paint else { return nil }
        let kind: Gizmo.Kind = tool == .move || tool == .pivot ? .move : tool == .rotate ? .rotate : .scale

        // Vértices, aristas, caras, lados de cubo y puntos de spline se mueven igual: en cualquier dirección.
        let onlyCubes = editedMeshes.isEmpty && editedSplines.isEmpty
        if mode == .edit, meshMode != .object, !(onlyCubes && (editedCubes.isEmpty || tool == .stretch)) {
            let points = selectedPoints
            guard !points.isEmpty, tool != .stretch, let id = (editedMeshes + editedSplines + editedCubes).last else { return nil }
            if tool == .pivot { return Gizmo(kind: .move, position: project.worldMatrix(id).translation, orientation: orientation(of: id)) }
            var box = AABB()
            points.forEach { box.add($0) }
            return Gizmo(kind: kind, position: box.center, orientation: orientation(of: id), uniform: kind == .scale, movesSides: kind == .move && onlyCubes, centerColor: Palette.outline)
        }

        // Sin una parte elegida no hay manijas: taparían justo lo que se quiere elegir.
        if awaitsPart { return nil }

        guard let id = gizmoNodes.last, let node = project[id] else { return nil }
        if mode == .animate {
            guard document.activeAnimation != nil, let matrix = project.worldMatrices(pose: pose)[id] else { return nil }
            let parent = node.parent.flatMap { project.worldMatrices(pose: pose)[$0] } ?? .identity
            let orientation = space == .global ? Quat.identity : tool == .move || space == .parent ? parent.rotation : matrix.rotation
            return Gizmo(kind: kind, position: matrix.translation, orientation: orientation, uniform: kind == .scale)
        }
        let matrix = project.worldMatrix(id)
        switch tool {
        case .resize, .stretch:
            if let cube = node.cube {
                let (a, b) = cube.inflated
                return Gizmo(kind: .scale, position: matrix.translation, orientation: matrix.rotation, extent: (a - node.origin, b - node.origin))
            }
            if let box = node.box { return Gizmo(kind: .scale, position: matrix.translation, orientation: matrix.rotation, extent: (box.from, box.to)) }
            guard node.mesh != nil || node.spline != nil || node.billboard != nil || node.bone != nil else { return nil }
            return Gizmo(kind: .scale, position: matrix.translation, orientation: matrix.rotation, uniform: true)
        case .move:
            let box = project.worldBounds(gizmoNodes.flatMap(project.subtree).filter { project[$0]?.kind.canHaveChildren == false })
            let position = node.kind.isPaintable || node.kind == .boundingBox || gizmoNodes.count > 1 ? box.center : matrix.translation
            return Gizmo(kind: .move, position: position, orientation: orientation(of: id))
        default:
            return Gizmo(kind: kind, position: matrix.translation, orientation: orientation(of: id))
        }
    }

    private func orientation(of id: NodeID) -> Quat {
        switch space {
        case .global: return .identity
        case .local: return project.worldMatrix(id).rotation
        case .parent: return project.parentMatrix(id).rotation
        case .normal:
            guard let mesh = project.editMesh(id), let part = selection.sides[id].map({ mesh.selecting(sides: $0) }) ?? selection.mesh[id] else { return project.worldMatrix(id).rotation }
            let chosen = part.faces.isEmpty ? Set(mesh.faces.indices.filter { mesh.faces[$0].vertices.contains(where: part.vertices.contains) }) : part.faces
            let normal = chosen.reduce(V3.zero) { $0 + mesh.normal(mesh.faces[$1]) }
            guard normal.length > 1e-9 else { return project.worldMatrix(id).rotation }
            return project.worldMatrix(id).rotation * Quat(shortestFrom: .unitY, to: normal)
        }
    }
}

/// Un arrastre del gizmo. Cada actualización parte del estado inicial, así no se acumulan redondeos.
final class TransformSession {
    private let editor: Editor
    let gizmo: Gizmo
    let handle: Gizmo.Handle
    /// Estado inicial tal como estaba, y con los cubos ya convertidos en mallas.
    private let plain: (project: Project, selection: Selection)
    private let meshed: (project: Project, selection: Selection)
    /// Cuál de los dos se usa. Al mover un lado de cubo depende de hacia dónde va en cada momento.
    private var usesMesh: Bool
    private var start: Project { usesMesh ? meshed.project : plain.project }
    private var selection: Selection { usesMesh ? meshed.selection : plain.selection }
    private let startPoint: CGPoint
    private let startRay: Ray
    private let startSize: Double
    private let nodes: [NodeID]
    private let partners: [NodeID: NodeID]
    private let influence: PartInfluence
    private let time: Double
    private let viewHeight: Double

    init(editor: Editor, gizmo: Gizmo, handle: Gizmo.Handle, point: CGPoint, camera: Camera, size: CGSize) {
        self.editor = editor
        self.gizmo = gizmo
        self.handle = handle
        let changesParts = editor.mode == .edit && editor.meshMode != .object && editor.tool != .pivot
        var base = editor.project, chosen = editor.selection
        plain = (base, chosen)
        if changesParts { Editor.meshed(&base, &chosen) }
        meshed = (base, chosen)
        usesMesh = changesParts && !gizmo.movesSides
        startPoint = point
        startRay = camera.ray(at: point, in: size)
        startSize = gizmo.size(camera, viewHeight: Double(size.height))
        nodes = editor.gizmoNodes
        time = editor.document.time
        viewHeight = Double(size.height)
        var partners: [NodeID: NodeID] = [:]
        if editor.mirrorModeling, editor.mode == .edit {
            for id in nodes { partners[id] = base.mirrorPartner(of: id) }
        }
        self.partners = partners
        // Fuera de los modos de partes no se reparte nada.
        influence = PartInfluence(editor, changesParts ? base : Project(), changesParts ? chosen : Selection())
        editor.document.begin(editor.tool.title)
    }

    private var editsParts: Bool { editor.mode == .edit && editor.meshMode != .object && ((usesMesh && !influence.weights.isEmpty) || !editor.editedSplines.isEmpty) }

    func update(to point: CGPoint, flags: NSEvent.ModifierFlags, camera: Camera, size: CGSize) {
        let ray = camera.ray(at: point, in: size), document = editor.document
        switch gizmo.kind {
        case .rotate:
            guard var angle = gizmo.angle(handle, from: startPoint, to: point, camera: camera, size: size) else { return }
            let step = editor.rotationStep(flags)
            angle = (angle / step).rounded() * step
            let axis = handle == .screenRing ? (camera.isOrthographic ? -camera.forward : (camera.eye - gizmo.position).normalizedOrZero) : gizmo.axis(handle.axis ?? 0)
            let turn = Quat(angle: radians(angle), axis: axis)
            document.update(change) { [self] project, chosen in
                (project, chosen) = (start, isEditingParts ? selection : chosen)
                if editor.mode == .animate { rotateKeyframes(&project, turn) }
                else if editsParts { influence.transform(&project) { gizmo.position + turn.act($0 - gizmo.position) } }
                else { project.rotate(nodes, by: turn, pivot: gizmo.position); applyPartners(&project) }
            }
            editor.measurement = Measurement(parts: [.init(label: handle.axis.map { ["X", "Y", "Z"][$0] } ?? "", value: Measurement.signed(angle, 2) + "°", axis: handle.axis)], anchor: gizmo.position)
        case .move:
            guard let raw = gizmo.translation(handle, from: startRay, to: ray, camera: camera) else { return }
            let delta = snapped(raw, editor.moveStep(flags))
            if gizmo.movesSides { usesMesh = !plain.project.keepsCubes(plain.selection, moving: delta) && influence.weights.values.contains { !$0.isEmpty } }
            document.update(change) { [self] project, chosen in
                (project, chosen) = (start, isEditingParts ? selection : chosen)
                if editor.mode == .animate { moveKeyframes(&project, delta) }
                else if editor.tool == .pivot { movePivots(&project, delta) }
                else if editsParts { influence.transform(&project) { $0 + delta } }
                else if gizmo.movesSides {
                    project.pushSides(selection, by: delta, allowNegative: Settings.shared.bool("negative_size"))
                    applyPartners(&project)
                }
                else { project.translate(nodes, by: delta); applyPartners(&project) }
            }
            let local = gizmo.orientation.inverse.act(delta)
            var parts = Measurement.offset(local)
            // Al empujar un lado interesa también cuánto queda midiendo el cubo.
            if gizmo.movesSides, !usesMesh, let node = editor.activeNode, let size = node.cube?.size, let side = selection.sides[node.id]?.first, selection.sides[node.id]?.count == 1 {
                parts = [sizePart(side.axis, size[side.axis], size[side.axis] - (start[node.id]?.cube?.size[side.axis] ?? 0))]
            }
            editor.measurement = Measurement(parts: parts, anchor: editor.currentGizmo()?.position ?? gizmo.position + delta, origin: gizmo.position)
        case .scale:
            scale(ray, flags, camera)
        }
    }

    private var isEditingParts: Bool { editor.mode == .edit && editor.meshMode != .object }
    private var change: Change { isEditingParts ? [.nodes, .selection] : .nodes }

    func finish() {
        editor.measurement = nil
        editor.document.commit()
        editor.announceConversion(from: plain.project)
    }
    func cancel() { editor.measurement = nil; editor.document.cancel() }

    /// Tamaño resultante y, entre paréntesis, cuánto cambió.
    private func sizePart(_ axis: Int, _ size: Double, _ change: Double) -> Measurement.Part {
        .init(label: ["X", "Y", "Z"][axis], value: "\(JSON.format(roundTo(size, 3)))  (\(Measurement.signed(change)))", axis: axis)
    }

    /// Redondea el desplazamiento en los ejes del gizmo.
    private func snapped(_ delta: V3, _ step: Double) -> V3 {
        var local = gizmo.orientation.inverse.act(delta)
        for axis in 0..<3 { local[axis] = (local[axis] / step).rounded() * step }
        return gizmo.orientation.act(local)
    }

    private func applyPartners(_ project: inout Project) {
        guard editor.mirrorModeling else { return }
        project.applyMirror(nodes, partners: partners)
    }

    private func movePivots(_ project: inout Project, _ delta: V3) {
        for id in editsParts ? editor.editedMeshes + editor.editedSplines : nodes {
            guard let node = project[id] else { continue }
            project.setOrigin(id, to: roundTo(node.origin + project.parentMatrix(id).inverse.direction(delta), 6))
        }
    }

    private func scale(_ ray: Ray, _ flags: NSEvent.ModifierFlags, _ camera: Camera) {
        guard let raw = gizmo.translation(handle, from: startRay, to: ray, camera: camera) else { return }
        let step = editor.moveStep(flags)
        let axis = handle.axis, side: Int
        if case .side(_, let value) = handle { side = value } else { side = 1 }
        var amount = 0.0
        if let axis { amount = simd_dot(raw, gizmo.axis(axis)) * Double(side) } else { amount = simd_dot(raw, camera.right) + simd_dot(raw, camera.up) }
        let both = flags.contains(.option) != Settings.shared.bool("transform_cube_from_center")
        let factor: V3 = {
            let value = max(0.001, 1 + ((amount / startSize) / 0.05).rounded() * 0.05)
            guard let axis else { return V3(repeating: value) }
            var result = V3(1, 1, 1)
            result[axis] = value
            return result
        }()
        let snap = (amount / step).rounded() * step
        editor.document.update(change) { [self] project, chosen in
            (project, chosen) = (start, isEditingParts ? selection : chosen)
            if editor.mode == .animate { scaleKeyframes(&project, factor); return }
            if editsParts {
                let q = gizmo.orientation
                influence.transform(&project) { gizmo.position + q.act(q.inverse.act($0 - gizmo.position) * factor) }
                return
            }
            for id in nodes {
                guard let node = project[id] else { continue }
                if editor.tool == .stretch, node.cube != nil {
                    guard let axis else { continue }
                    project.edit(id) { item in
                        let size = max(item.cube!.size[axis], 1e-6)
                        let stretch = max(0, item.cube!.stretch[axis] + snap * 2 / size)
                        if Settings.shared.bool("stretch_linked"), flags.contains(.option) { item.cube!.stretch = V3(repeating: stretch) } else { item.cube!.stretch[axis] = stretch }
                    }
                } else if node.cube != nil || node.box != nil {
                    guard let axis else { continue }
                    project.resize(id, axis: axis, by: snap, side: both ? 0 : side, allowNegative: Settings.shared.bool("negative_size"))
                } else {
                    project.edit(id) { item in
                        if item.mesh != nil { for i in item.mesh!.points.indices { item.mesh!.points[i] = roundTo(item.mesh!.points[i] * factor, 6) } }
                        if item.spline != nil { for i in item.spline!.handles.indices { for part in 0..<3 { item.spline!.handles[i][part] *= factor } } }
                        if item.billboard != nil { item.billboard!.size = roundTo(item.billboard!.size * V2(factor.x, factor.y), 4) }
                        if item.bone != nil { item.bone!.length = roundTo(item.bone!.length * factor.y, 4); item.bone!.width = roundTo(item.bone!.width * factor.x, 4) }
                    }
                }
            }
            applyPartners(&project)
        }
        let usesSize = !editsParts && editor.mode == .edit && gizmo.extent != nil
        var parts = [Measurement.Part(label: axis.map { ["X", "Y", "Z"][$0] } ?? "", value: "× \(JSON.format(roundTo(axis.map { factor[$0] } ?? factor.x, 3)))", axis: axis)]
        if usesSize, let axis, let id = nodes.last, let after = editor.project[id], let before = start[id] {
            func size(_ node: Node) -> Double { editor.tool == .stretch ? node.cube?.stretch[axis] ?? 0 : node.cube?.size[axis] ?? node.box.map { ($0.to - $0.from)[axis] } ?? 0 }
            parts = [sizePart(axis, size(after), size(after) - size(before))]
        }
        let now = editor.currentGizmo() ?? gizmo
        editor.measurement = Measurement(parts: parts, anchor: now.anchor(handle, camera: camera, viewHeight: viewHeight))
    }

    // MARK: Keyframes

    private func rotateKeyframes(_ project: inout Project, _ turn: Quat) {
        guard let animation = start.animations.first(where: { $0.id == selection.animation }) else { return }
        let world = start.worldMatrices(pose: start.pose(animation: animation, time: time))
        for id in nodes {
            guard let node = start[id], let matrix = world[id] else { continue }
            let parent = node.parent.flatMap { world[$0] }?.rotation ?? .identity
            let global = animation.animator(id)?.rotationGlobal ?? false
            let local = global ? turn * matrix.rotation : parent.inverse * turn * matrix.rotation
            let current = editor.channelValueAtStart(start, id, .rotation, time)
            editor.setKeyframe(&project, node: id, .rotation, value: local.eulerZYX(near: node.rotation + current) - node.rotation)
        }
    }

    private func moveKeyframes(_ project: inout Project, _ delta: V3) {
        guard let animation = start.animations.first(where: { $0.id == selection.animation }) else { return }
        let world = start.worldMatrices(pose: start.pose(animation: animation, time: time))
        for id in nodes {
            let parent = start[id]?.parent.flatMap { world[$0] } ?? .identity
            editor.setKeyframe(&project, node: id, .position, value: editor.channelValueAtStart(start, id, .position, time) + parent.inverse.direction(delta))
        }
    }

    private func scaleKeyframes(_ project: inout Project, _ factor: V3) {
        for id in nodes { editor.setKeyframe(&project, node: id, .scale, value: editor.channelValueAtStart(start, id, .scale, time) * factor) }
    }
}

extension Editor {
    fileprivate func channelValueAtStart(_ project: Project, _ id: NodeID, _ channel: Channel, _ time: Double) -> V3 {
        guard let animation = project.animations.first(where: { $0.id == selection.animation }), let animator = animation.animator(id) else {
            return V3(repeating: channel.rest)
        }
        return animator.sample(channel, time: time, loops: animation.loop == .loop, context: Molang.Context(time: time, length: animation.length))
            ?? V3(repeating: channel.rest)
    }
}
