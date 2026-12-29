import Foundation
import simd

extension CubeFace {
    /// Espeja lo que se ve en la cara, teniendo en cuenta su rotación.
    mutating func flip(horizontal: Bool) {
        if horizontal != (rotation == 90 || rotation == 270) { uv = V4(uv.z, uv.y, uv.x, uv.w) } else { uv = V4(uv.x, uv.w, uv.z, uv.y) }
    }
}

extension Cube {
    /// Espeja la geometría en `axis` alrededor de `center`, con sus texturas.
    mutating func flip(_ axis: Int, center: Double) {
        (from[axis], to[axis]) = (2 * center - to[axis], 2 * center - from[axis])
        if boxUV {
            if axis == 0 { mirrorUV.toggle() }
            applyBoxUV()
            return
        }
        let pair = [(Side.east, Side.west), (.up, .down), (.north, .south)][axis]
        (self[pair.0], self[pair.1]) = (self[pair.1], self[pair.0])
        for side in Side.allCases {
            let vertical = axis == 1 || (axis == 2 && (side == .up || side == .down))
            self[side].flip(horizontal: !vertical)
        }
    }

    /// Gira un cubo sin rotación en pasos de 90°, moviendo las caras a su nuevo lado.
    mutating func quarterTurn(_ rotation: Quat, pivot: V3) {
        let old = self, oldCorners = Side.allCases.map(old.corners)
        func turn(_ p: V3) -> V3 { roundTo(pivot + rotation.act(p - pivot), 6) }
        let a = turn(from), b = turn(to)
        (from, to) = (simd_min(a, b), simd_max(a, b))
        // El estiramiento cambia de eje con el giro.
        let s = rotation.act(stretch)
        stretch = V3(abs(s.x), abs(s.y), abs(s.z))
        for side in Side.allCases {
            let normal = rotation.act(side.normal)
            guard let target = Side.allCases.first(where: { simd_dot($0.normal, normal) > 0.9 }) else { continue }
            let moved = oldCorners[side.rawValue].map(turn), corners = self.corners(target)
            let wanted = corners.map { corner -> V2 in
                let nearest = moved.indices.min { (moved[$0] - corner).length < (moved[$1] - corner).length }!
                return old[side].corners[nearest]
            }
            var face = old[side]
            for step in 0..<4 {
                face.rotation = (old[side].rotation + step * 90) % 360
                if zip(face.corners, wanted).allSatisfy({ ($0 - $1).length < 1e-6 }) { break }
            }
            self[target] = face
        }
        if boxUV { applyBoxUV() }
    }
}

extension Project {
    // MARK: Mover

    /// Desplaza un nodo en las coordenadas de su padre. Los grupos arrastran a su contenido,
    /// porque los hijos guardan posiciones absolutas.
    mutating func shift(_ id: NodeID, by delta: V3) {
        guard let kind = nodes[id]?.kind, delta != .zero else { return }
        edit(id) { node in
            if kind != .armature { node.origin = roundTo(node.origin + delta, 6) }
            if node.cube != nil {
                node.cube!.from = roundTo(node.cube!.from + delta, 6)
                node.cube!.to = roundTo(node.cube!.to + delta, 6)
            }
            if node.box != nil {
                node.box!.from = roundTo(node.box!.from + delta, 6)
                node.box!.to = roundTo(node.box!.to + delta, 6)
            }
        }
        if kind == .group { for child in nodes[id]!.children { shift(child, by: delta) } }
    }

    /// Desplaza en el mundo.
    mutating func translate(_ ids: [NodeID], by delta: V3) {
        for id in ids { shift(id, by: parentMatrix(id).inverse.direction(delta)) }
    }

    /// Gira en el mundo alrededor de `pivot`.
    mutating func rotate(_ ids: [NodeID], by rotation: Quat, pivot: V3) {
        for id in ids {
            guard let node = nodes[id] else { continue }
            let parent = parentMatrix(id), inverse = parent.inverse
            let position = worldMatrix(id).translation
            let moved = pivot + rotation.act(position - pivot)
            let delta = inverse.point(moved) - inverse.point(position)
            if delta.length > 1e-7 { shift(id, by: delta) }
            let frame = parent.rotation
            let local = frame.inverse * rotation * frame * node.orientation()
            guard node.kind != .boundingBox, node.kind != .armature, node.kind != .nullObject, node.kind != .billboard else { continue }
            edit(id) { $0.rotation = roundTo($0.angles(of: local), 4) }
        }
    }

    /// Cambia el pivote sin mover lo que se ve.
    mutating func setOrigin(_ id: NodeID, to origin: V3) {
        guard let node = nodes[id] else { return }
        let delta = origin - node.origin
        let shift = delta - node.orientation().inverse.act(delta)
        guard delta.length > 1e-9 else { return }
        edit(id) { node in
            node.origin = origin
            if node.cube != nil {
                node.cube!.from = roundTo(node.cube!.from + shift, 6)
                node.cube!.to = roundTo(node.cube!.to + shift, 6)
            }
            // Mallas y splines guardan los puntos relativos al origen.
            let offset = shift - delta
            if node.mesh != nil { for i in node.mesh!.points.indices { node.mesh!.points[i] = roundTo(node.mesh!.points[i] + offset, 6) } }
            if node.spline != nil { for i in node.spline!.handles.indices { for part in 0..<3 { node.spline!.handles[i][part] += offset } } }
        }
        if node.kind == .group { for child in node.children { self.shift(child, by: shift) } }
    }

    /// Lleva el pivote al centro de la geometría.
    mutating func originToGeometry(_ id: NodeID) {
        guard let node = nodes[id] else { return }
        var box = AABB()
        let inverse = worldMatrix(id).inverse
        for child in node.kind == .group ? subtree(id).dropFirst().filter({ nodes[$0]?.kind != .group }) : [id] {
            let matrix = inverse * worldMatrix(child)
            for point in nodes[child]!.localPoints { box.add(matrix.point(point)) }
        }
        guard !box.isEmpty else { return }
        setOrigin(id, to: roundTo(node.origin + node.orientation().act(box.center), 4))
    }

    // MARK: Tamaño

    /// Agranda un lado del cubo o caja. `side` es 1 (positivo), -1 (negativo) o 0 (ambos).
    mutating func resize(_ id: NodeID, axis: Int, by amount: Double, side: Int, allowNegative: Bool) {
        guard let node = nodes[id] else { return }
        func apply(_ from: inout V3, _ to: inout V3) {
            if side >= 0 { to[axis] = roundTo(to[axis] + amount, 6) }
            if side <= 0 { from[axis] = roundTo(from[axis] - amount, 6) }
            if !allowNegative, to[axis] < from[axis] {
                if side >= 0 { to[axis] = from[axis] } else { from[axis] = to[axis] }
            }
        }
        if node.cube != nil {
            let sizes = Side.allCases.map { uvSize(for: node.cube![$0].texture) }
            edit(id) { node in
                var cube = node.cube!
                apply(&cube.from, &cube.to)
                let faces = cube.faces
                cube.applyAutoUV(uvSize: { texture in sizes[faces.firstIndex { $0.texture == texture } ?? 0] }, axis: axis, direction: side)
                node.cube = cube
            }
        } else if node.box != nil {
            edit(id) { node in
                var box = node.box!
                apply(&box.from, &box.to)
                node.box = box
            }
        }
    }

    /// Cambia cuánto mide una malla en uno de sus ejes, desde su centro.
    mutating func stretchMesh(_ id: NodeID, axis: Int, by amount: Double) {
        guard let box = nodes[id]?.mesh?.bounds, box.size[axis] > 1e-9 else { return }
        let factor = max(0, box.size[axis] + amount) / box.size[axis], center = box.center[axis]
        edit(id) { node in
            for i in node.mesh!.points.indices { node.mesh!.points[i][axis] = roundTo(center + (node.mesh!.points[i][axis] - center) * factor, 6) }
        }
    }

    /// Escala geometría y posiciones respecto de `pivot`, en coordenadas de la raíz.
    mutating func scale(_ ids: [NodeID], by factor: V3, pivot: V3) {
        for id in Set(ids.flatMap(subtree)) {
            guard let node = nodes[id] else { continue }
            let relative = armature(of: id) != nil && node.kind != .armature
            func place(_ p: V3) -> V3 { relative ? p * factor : pivot + (p - pivot) * factor }
            edit(id) { node in
                node.origin = roundTo(place(node.origin), 6)
                if node.cube != nil {
                    let a = place(node.cube!.from), b = place(node.cube!.to)
                    node.cube!.from = roundTo(simd_min(a, b), 6)
                    node.cube!.to = roundTo(simd_max(a, b), 6)
                }
                if node.box != nil { node.box!.from = place(node.box!.from); node.box!.to = place(node.box!.to) }
                if node.mesh != nil { for i in node.mesh!.points.indices { node.mesh!.points[i] = roundTo(node.mesh!.points[i] * factor, 6) } }
                if node.spline != nil {
                    for i in node.spline!.handles.indices { for part in 0..<3 { node.spline!.handles[i][part] *= factor } }
                    node.spline!.radiusMultiplier *= (abs(factor.x) + abs(factor.y) + abs(factor.z)) / 3
                }
                if node.billboard != nil { node.billboard!.size *= V2(abs(factor.x), abs(factor.y)) }
                if node.bone != nil { node.bone!.length *= abs(factor.y); node.bone!.width *= abs(factor.x) }
            }
        }
    }

    // MARK: Espejar y girar

    static func mirroredName(_ name: String) -> String {
        for (a, b) in [("left", "right"), ("Left", "Right"), ("LEFT", "RIGHT"), ("izquierda", "derecha"), ("izquierdo", "derecho"),
                       ("Izquierda", "Derecha"), ("Izquierdo", "Derecho")] {
            if name.contains(a) { return name.replacingOccurrences(of: a, with: b) }
            if name.contains(b) { return name.replacingOccurrences(of: b, with: a) }
        }
        for (a, b) in [("_l", "_r"), ("_L", "_R"), (".L", ".R"), (".l", ".r")] {
            if name.hasSuffix(a) { return name.dropLast(a.count) + b }
            if name.hasSuffix(b) { return name.dropLast(b.count) + a }
        }
        return name
    }

    /// Espeja nodos con todo su contenido en un eje, alrededor de `center`.
    mutating func flip(_ ids: [NodeID], axis: Int, center: Double, rename: Bool = false) {
        for id in ids.flatMap(subtree) {
            guard let node = nodes[id] else { continue }
            let relative = armature(of: id) != nil && node.kind != .armature
            let middle = relative ? 0 : center
            edit(id) { node in
                node.origin[axis] = roundTo(2 * middle - node.origin[axis], 6)
                for other in 0..<3 where other != axis { node.rotation[other] = node.rotation[other] == 0 ? 0 : -node.rotation[other] }
                node.cube?.flip(axis, center: middle)
                if node.box != nil {
                    (node.box!.from[axis], node.box!.to[axis]) = (2 * middle - node.box!.to[axis], 2 * middle - node.box!.from[axis])
                }
                if node.mesh != nil {
                    for i in node.mesh!.points.indices { node.mesh!.points[i][axis] *= -1 }
                    for i in node.mesh!.faces.indices { node.mesh!.faces[i].invert() }
                }
                if node.spline != nil {
                    for i in node.spline!.handles.indices {
                        for part in 0..<3 { node.spline!.handles[i][part][axis] *= -1 }
                        node.spline!.handles[i].tilt *= -1
                    }
                }
                if rename { node.name = Project.mirroredName(node.name) }
            }
        }
    }

    /// Gira 90° alrededor de un eje del mundo. Los cubos rectos siguen rectos.
    mutating func quarterTurn(_ ids: [NodeID], axis: Int, clockwise: Bool, pivot: V3) {
        let rotation = Quat(angle: clockwise ? -.pi / 2 : .pi / 2, axis: .unit(axis))
        for id in ids {
            guard let node = nodes[id] else { continue }
            if node.cube != nil, node.rotation == .zero, parentMatrix(id).rotation.angle < 1e-6 {
                let local = parentMatrix(id).inverse.point(pivot) + (node.parent.flatMap { nodes[$0]?.origin } ?? .zero)
                edit(id) { node in
                    node.origin = roundTo(local + rotation.act(node.origin - local), 6)
                    node.cube!.quarterTurn(rotation, pivot: local)
                }
            } else {
                rotate([id], by: rotation, pivot: pivot)
            }
        }
    }

    /// Centra la selección en los ejes pedidos.
    mutating func center(_ ids: [NodeID], axes: [Int], at target: V3 = .zero) {
        let box = worldBounds(ids.flatMap(subtree).filter { nodes[$0]?.kind.canHaveChildren == false })
        guard !box.isEmpty else { return }
        var delta = V3.zero
        for axis in axes { delta[axis] = target[axis] - box.center[axis] }
        translate(ids, by: delta)
    }

    // MARK: Crear, duplicar y agrupar

    /// Copia nodos con su contenido y devuelve las copias, junto a los originales.
    mutating func duplicate(_ ids: [NodeID]) -> [NodeID] {
        ids.compactMap { id in
            guard let node = nodes[id] else { return nil }
            let position = siblings(of: id).firstIndex(of: id).map { $0 + 1 }
            return insert(copying: subtree(id).compactMap { nodes[$0] }, parent: node.parent, at: position)
        }
    }

    /// Inserta una copia de un subárbol (raíz primero) con identificadores nuevos.
    @discardableResult
    mutating func insert(copying tree: [Node], parent: NodeID?, at index: Int? = nil) -> NodeID? {
        guard let root = tree.first else { return nil }
        let ids = Dictionary(uniqueKeysWithValues: tree.map { ($0.id, newUUID()) })
        for source in tree {
            var node = Node(source.kind, name: source.name, id: ids[source.id]!)
            (node.isOpen, node.visible, node.locked, node.exports, node.allowsMirror) = (source.isOpen, source.visible, source.locked, source.exports, source.allowsMirror)
            (node.color, node.origin, node.rotation, node.extra) = (source.color, source.origin, source.rotation, source.extra)
            (node.cube, node.mesh, node.spline, node.billboard, node.box, node.ik, node.bone) =
                (source.cube, source.mesh, source.spline, source.billboard, source.box, source.ik, source.bone)
            if var ik = node.ik {
                ik.target = ids[ik.target] ?? ik.target
                ik.source = ids[ik.source] ?? ik.source
                ik.pole = ids[ik.pole] ?? ik.pole
                node.ik = ik
            }
            if source.id == root.id {
                node.name = uniqueName(source.name, kind: source.kind)
                add(node, parent: parent, at: index)
            } else {
                add(node, parent: source.parent.flatMap { ids[$0] })
            }
        }
        // Los pesos nombran la malla por su uuid.
        for source in tree where source.bone != nil {
            edit(ids[source.id]!) { node in
                var weights: [String: Double] = [:]
                for (key, value) in source.bone!.weights {
                    let mesh = tree.first { $0.mesh != nil && key.hasPrefix("\($0.id.prefix(6)):") }
                    weights[mesh.map { Bone.weightKey(mesh: ids[$0.id]!, vertex: String(key.dropFirst(7))) } ?? key] = value
                }
                node.bone!.weights = weights
            }
        }
        return ids[root.id]
    }

    /// Mete los nodos en un grupo nuevo, en el lugar del primero.
    mutating func group(_ ids: [NodeID], name: String = "group") -> NodeID? {
        let ordered = ordered.filter(Set(ids).contains)
        guard let first = ordered.first, let parent = nodes[first].map(\.parent) else { return nil }
        var group = Node(.group, name: uniqueName(name, kind: .group))
        group.isOpen = true
        group.origin = nodes[first]!.origin
        if let parent, nodes[parent]?.kind != .group { return nil }
        add(group, parent: parent, at: siblings(of: first).firstIndex(of: first))
        for id in ordered { reparent(id, to: group.id) }
        return group.id
    }

    /// Cambia de padre conservando la posición en el mundo.
    @discardableResult
    mutating func reparent(_ id: NodeID, to parent: NodeID?, at index: Int? = nil) -> Bool {
        let before = worldMatrix(id)
        guard move(id, to: parent, at: index) else { return false }
        let matrix = parentMatrix(id).inverse * before
        let position = matrix.translation - localPosition(nodes[id]!)
        if position.length > 1e-6 { shift(id, by: position) }
        let node = nodes[id]!
        guard node.kind != .boundingBox, node.kind != .armature else { return true }
        if (matrix.rotation.inverse * node.orientation()).angle.truncatingRemainder(dividingBy: 2 * .pi) > 1e-5 {
            edit(id) { $0.rotation = roundTo($0.angles(of: matrix.rotation), 4) }
        }
        return true
    }

    /// Saca el contenido de un grupo y lo borra.
    mutating func ungroup(_ id: NodeID) -> [NodeID] {
        guard let group = nodes[id], group.kind == .group else { return [] }
        var position = siblings(of: id).firstIndex(of: id) ?? 0
        for child in group.children {
            reparent(child, to: group.parent, at: position)
            position += 1
        }
        remove(id)
        return group.children
    }

    /// Aplica la rotación a la geometría y la deja en cero.
    mutating func applyRotation(_ id: NodeID) {
        guard let node = nodes[id] else { return }
        let q = node.orientation()
        edit(id) { node in
            if node.mesh != nil { for i in node.mesh!.points.indices { node.mesh!.points[i] = roundTo(q.act(node.mesh!.points[i]), 6) } }
            if node.spline != nil { for i in node.spline!.handles.indices { for part in 0..<3 { node.spline!.handles[i][part] = q.act(node.spline!.handles[i][part]) } } }
            if node.mesh != nil || node.spline != nil { node.rotation = .zero }
        }
    }

    /// Reemplaza cubos y splines por mallas iguales. Devuelve los nodos nuevos.
    /// Mover así los lados elegidos solo cambia el tamaño de los cubos: va derecho por la normal de cada lado.
    func keepsCubes(_ selection: Selection, moving delta: V3) -> Bool {
        selection.sides.allSatisfy { id, sides in
            guard selection.nodes.contains(id), nodes[id]?.cube != nil else { return true }
            let local = worldMatrix(id).rotation.inverse.act(delta)
            return sides.allSatisfy { (local - $0.normal * simd_dot(local, $0.normal)).length < 1e-6 }
        }
    }

    /// Empuja los lados elegidos de cada cubo a lo largo de su normal.
    mutating func pushSides(_ selection: Selection, by delta: V3, allowNegative: Bool) {
        for (id, sides) in selection.sides where selection.nodes.contains(id) && nodes[id]?.cube != nil {
            let local = worldMatrix(id).rotation.inverse.act(delta)
            for side in sides {
                resize(id, axis: side.axis, by: roundTo(simd_dot(local, side.normal), 6), side: side.normal[side.axis] > 0 ? 1 : -1, allowNegative: allowNegative)
            }
        }
    }

    /// Zona de la textura que ocupa cada cara de cada cubo y malla.
    var uvAreas: Mesh.UVAreas {
        var result: Mesh.UVAreas = [:]
        for id in ordered {
            for face in editMesh(id)?.faces ?? [] where face.count >= 3 { if let texture = face.texture.id { result[texture, default: []].append(Mesh.area(face.uv)) } }
        }
        return result
    }

    /// Malla de un elemento para elegir sus partes. La de un cubo es la que tendría al convertirlo, con los
    /// mismos índices: se puede seleccionar un vértice suyo sin cambiarlo todavía.
    func editMesh(_ id: NodeID) -> Mesh? {
        guard let node = self[id] else { return nil }
        return node.mesh ?? node.cube.map { .from($0, origin: node.origin) }
    }

    mutating func convertToMesh(_ ids: [NodeID]) -> [NodeID] {
        ids.map { id in
            guard let node = nodes[id], node.cube != nil || node.spline != nil else { return id }
            // Conserva la identidad: sigue en sus colecciones y animaciones.
            var result = Node(.mesh, name: node.name, id: id)
            (result.origin, result.color, result.visible, result.exports) = (node.origin, node.color, node.visible, node.exports)
            if let cube = node.cube { result.mesh = .from(cube, origin: node.origin) }
            if let spline = node.spline { result.mesh = .from(spline, uvSize: uvSize(for: spline.texture)) }
            // El orden de los ejes cambia de cubo a malla.
            result.rotation = roundTo(result.angles(of: node.orientation()), 4)
            let place = siblings(of: id).firstIndex(of: id)
            remove(id)
            add(result, parent: node.parent, at: place)
            return id
        }
    }

    /// Une varias mallas en la primera.
    mutating func mergeMeshes(_ ids: [NodeID]) -> NodeID? {
        let meshes = ids.filter { nodes[$0]?.mesh != nil }
        guard let target = meshes.first, meshes.count > 1 else { return nil }
        let inverse = worldMatrix(target).inverse
        for id in meshes.dropFirst() {
            let matrix = inverse * worldMatrix(id), other = nodes[id]!.mesh!
            edit(target) { $0.mesh!.append(other, matrix: matrix) }
            remove(id)
        }
        return target
    }

    /// Quita las caras de cubo cuyos píxeles son todos transparentes.
    mutating func removeBlankFaces(_ ids: [NodeID]) {
        for id in ids {
            guard let cube = nodes[id]?.cube else { continue }
            let blank = Side.allCases.filter { side in
                guard let texture = texture(for: cube[side].texture) else { return false }
                let uv = cube[side].uv / V4(texture.uvWidth, texture.uvHeight, texture.uvWidth, texture.uvHeight)
                let w = Double(texture.width), h = Double(texture.frameHeight)
                let x0 = Int(saturating: (min(uv.x, uv.z) * w).rounded(.down)), x1 = Int(saturating: (max(uv.x, uv.z) * w).rounded(.up))
                let y0 = Int(saturating: (min(uv.y, uv.w) * h).rounded(.down)), y1 = Int(saturating: (max(uv.y, uv.w) * h).rounded(.up))
                return !(y0..<max(y0 + 1, y1)).contains { y in (x0..<max(x0 + 1, x1)).contains { texture.bitmap[$0, y].w > 0 } }
            }
            if !blank.isEmpty { edit(id) { node in for side in blank { node.cube![side].texture = .none } } }
        }
    }

    // MARK: Simetría

    /// Elemento que ocupa el lugar espejado en X, si existe.
    func mirrorPartner(of id: NodeID, tolerance: Double = 0.01) -> NodeID? {
        guard let node = nodes[id], node.allowsMirror else { return nil }
        let points = node.localPoints.map { worldMatrix(id).point($0) * V3(-1, 1, 1) }
        var target = AABB()
        for point in points { target.add(point) }
        return ordered.first { other in
            guard other != id, let candidate = nodes[other], candidate.kind == node.kind, candidate.allowsMirror else { return false }
            let box = worldBounds([other])
            return (box.low - target.low).length < tolerance && (box.high - target.high).length < tolerance
        }
    }

    /// Copia al otro lado los nodos, reemplazando los que ya estaban allí.
    mutating func applyMirror(_ ids: [NodeID], partners: [NodeID: NodeID] = [:]) {
        for id in ids {
            guard let node = nodes[id], node.allowsMirror else { continue }
            let box = worldBounds([id])
            // Lo que cruza el centro ya es simétrico por sí mismo.
            guard !box.isEmpty, box.low.x > -1e-6 || box.high.x < 1e-6 else { continue }
            let parent = node.parent.flatMap { mirroredGroup($0) } ?? node.parent
            if let old = partners[id] ?? mirrorPartner(of: id) { remove(old) }
            guard let copy = insert(copying: subtree(id).compactMap { nodes[$0] }, parent: parent) else { continue }
            flip([copy], axis: 0, center: 0)
            edit(copy) { $0.name = Project.mirroredName(node.name) }
        }
    }

    private func mirroredGroup(_ id: NodeID) -> NodeID? {
        guard let group = nodes[id] else { return nil }
        let name = Project.mirroredName(group.name)
        guard name != group.name else { return nil }
        return nodes.values.first { $0.kind == .group && $0.name == name }?.id
    }

    // MARK: Pesos

    /// Reparte pesos según la distancia a cada hueso.
    mutating func calculateWeights(armature id: NodeID, falloff: Double = 4) {
        let members = subtree(id)
        let bones = members.filter { nodes[$0]?.kind == .armatureBone }
        guard !bones.isEmpty else { return }
        let segments = bones.map { bone -> (NodeID, V3, V3) in
            let matrix = worldMatrix(bone), node = nodes[bone]!
            let connected = node.children.compactMap { nodes[$0] }.filter { $0.bone?.connected == true }
            let tail = connected.first?.origin ?? V3(0, node.bone!.length, 0)
            return (bone, matrix.translation, matrix.point(tail))
        }
        var weights: [NodeID: [String: Double]] = [:]
        for member in members {
            guard let mesh = nodes[member]?.mesh else { continue }
            let matrix = worldMatrix(member)
            for i in mesh.points.indices {
                let p = matrix.point(mesh.points[i])
                let distances = segments.map { bone, a, b -> (NodeID, Double) in
                    let line = b - a, size = simd_dot(line, line)
                    let t = size > 0 ? clamp(simd_dot(p - a, line) / size, 0, 1) : 0
                    return (bone, max(1e-4, (a + line * t - p).length))
                }.sorted { $0.1 < $1.1 }.prefix(4)
                let raw = distances.map { ($0.0, pow(distances[0].1 / $0.1, falloff)) }.filter { $0.1 > 0.02 }
                let total = raw.reduce(0) { $0 + $1.1 }
                for (bone, weight) in raw { weights[bone, default: [:]][Bone.weightKey(mesh: member, vertex: mesh.keys[i])] = roundTo(weight / total, 3) }
            }
        }
        for bone in bones { edit(bone) { $0.bone!.weights = weights[bone] ?? [:] } }
    }

    // MARK: Desde una imagen

    /// Convierte una textura en cubos de un píxel de espesor, uniendo los píxeles vecinos en rectángulos.
    mutating func extrudeTexture(_ id: String, thickness: Double = 1, tolerance: Int = 0) -> NodeID? {
        guard let texture = textures.first(where: { $0.id == id }) else { return nil }
        let w = texture.width, h = texture.frameHeight, scale = V2(texture.uvWidth / Double(w), texture.uvHeight / Double(h))
        var free = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { free[y * w + x] = Int(texture.bitmap[x, y].w) > tolerance } }
        var group = Node(.group, name: (texture.name as NSString).deletingPathExtension)
        group.isOpen = false
        add(group)
        for y in 0..<h {
            for x in 0..<w where free[y * w + x] {
                var x1 = x
                while x1 + 1 < w, free[y * w + x1 + 1] { x1 += 1 }
                var y1 = y
                while y1 + 1 < h, (x...x1).allSatisfy({ free[(y1 + 1) * w + $0] }) { y1 += 1 }
                for row in y...y1 { for column in x...x1 { free[row * w + column] = false } }
                var node = Node(.cube, name: group.name)
                let low = V2(Double(x), Double(h - 1 - y1)) * scale, high = V2(Double(x1 + 1), Double(h - y)) * scale
                node.cube!.from = V3(low.x - texture.uvWidth / 2, low.y, -thickness / 2)
                node.cube!.to = V3(high.x - texture.uvWidth / 2, high.y, thickness / 2)
                node.cube!.autoUV = 0
                node.color = group.color
                let a = V2(Double(x), Double(y)) * scale, b = V2(Double(x1 + 1), Double(y1 + 1)) * scale
                let uv: [Side: V4] = [.south: V4(a.x, a.y, b.x, b.y), .north: V4(b.x, a.y, a.x, b.y), .east: V4(b.x - scale.x, a.y, b.x, b.y),
                                      .west: V4(a.x, a.y, a.x + scale.x, b.y), .up: V4(a.x, a.y, b.x, a.y + scale.y), .down: V4(a.x, b.y - scale.y, b.x, b.y)]
                for side in Side.allCases { node.cube![side].uv = uv[side]!; node.cube![side].texture = .id(id) }
                add(node, parent: group.id)
            }
        }
        return group.id
    }
}
