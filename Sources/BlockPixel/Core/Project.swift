import Foundation
import simd

/// Estado completo de un proyecto. Es un valor con copia al escribir, así que
/// el historial guarda estados enteros compartiendo todo lo que no cambió.
struct Project {
    var name = tr("Sin título", "Untitled")
    /// Box UV para los cubos nuevos.
    var boxUV = false
    var textureWidth = 16.0
    var textureHeight = 16.0

    private(set) var nodes: [NodeID: Node] = [:] { didSet { version = Project.nextVersion() } }
    private(set) var root: [NodeID] = [] { didSet { version = Project.nextVersion() } }
    /// Identifica el contenido del árbol: dos estados con la misma versión tienen los mismos nodos.
    private(set) var version: UInt64 = 0
    var textures: [Texture] = []
    var textureGroups: [TextureGroup] = []
    var animations: [Animation] = []
    var collections: [Collection] = []
    var references: [ReferenceImage] = []
    /// Últimas opciones de exportación por formato; se guardan dentro del .bbmodel.
    var exportOptions: [String: JSONObject] = [:]
    var extra = JSONObject()

    /// Píxeles por unidad del modelo en las texturas nuevas.
    var pixelDensity: Int {
        get { max(1, extra["blockpixel_density"]?.int ?? 1) }
        set { extra["blockpixel_density"] = newValue == 1 ? nil : JSON(newValue) }
    }

    nonisolated(unsafe) private static var clock: UInt64 = 0

    private static func nextVersion() -> UInt64 { clock += 1; return clock }

    // MARK: Nodos

    subscript(id: NodeID) -> Node? { nodes[id] }

    /// Marca de cambio de un nodo, sin copiarlo.
    func stamp(of id: NodeID) -> UInt64? { nodes.index(forKey: id).map { nodes.values[$0].stamp } }

    /// Edita un nodo y lo marca como cambiado.
    mutating func edit(_ id: NodeID, _ body: (inout Node) -> Void) {
        guard nodes[id] != nil else { return }
        body(&nodes[id]!)
        Project.clock += 1
        nodes[id]!.stamp = Project.clock
    }

    mutating func touch(_ id: NodeID) { edit(id) { _ in } }

    /// Agrega el nodo al final de su padre, o en `index`.
    mutating func add(_ node: Node, parent: NodeID? = nil, at index: Int? = nil) {
        var node = node
        Project.clock += 1
        node.stamp = Project.clock
        let parent = parent.flatMap { nodes[$0]?.kind.canHaveChildren == true ? $0 : nil }
        node.parent = parent
        nodes[node.id] = node
        insertLink(node.id, parent: parent, at: index)
    }

    private mutating func insertLink(_ id: NodeID, parent: NodeID?, at index: Int?) {
        if let parent {
            let position = clamp(index ?? .max, 0, nodes[parent]!.children.count)
            nodes[parent]!.children.insert(id, at: position)
        } else {
            root.insert(id, at: clamp(index ?? .max, 0, root.count))
        }
    }

    private mutating func unlink(_ id: NodeID) {
        if let parent = nodes[id]?.parent { nodes[parent]?.children.removeAll { $0 == id } } else { root.removeAll { $0 == id } }
    }

    /// Mueve un nodo dentro del árbol. No hace nada si el destino está dentro del propio nodo.
    @discardableResult
    mutating func move(_ id: NodeID, to parent: NodeID?, at index: Int? = nil) -> Bool {
        guard nodes[id] != nil, parent != id, parent.map({ !isDescendant($0, of: id) }) ?? true else { return false }
        if let parent, nodes[parent]?.kind.canHaveChildren != true { return false }
        var index = index
        if let old = index, nodes[id]!.parent == parent, let current = siblings(of: id).firstIndex(of: id), current < old { index = old - 1 }
        unlink(id)
        nodes[id]!.parent = parent
        insertLink(id, parent: parent, at: index)
        touch(id)
        return true
    }

    /// Quita el nodo con todo lo que contiene.
    mutating func remove(_ id: NodeID) {
        guard nodes[id] != nil else { return }
        unlink(id)
        for child in subtree(id) { nodes[child] = nil }
    }

    func siblings(of id: NodeID) -> [NodeID] { nodes[id]?.parent.flatMap { nodes[$0]?.children } ?? root }

    func isDescendant(_ id: NodeID, of ancestor: NodeID) -> Bool {
        var current = nodes[id]?.parent
        while let parent = current {
            if parent == ancestor { return true }
            current = nodes[parent]?.parent
        }
        return false
    }

    /// El nodo y sus descendientes, en orden del outliner.
    func subtree(_ id: NodeID) -> [NodeID] {
        var result: [NodeID] = [], stack = [id]
        while let next = stack.popLast() {
            guard let node = nodes[next] else { continue }
            result.append(next)
            stack.append(contentsOf: node.children.reversed())
        }
        return result
    }

    /// Todos los nodos en orden del outliner.
    var ordered: [NodeID] { outline.ordered }

    /// Los que se dibujan: con superficie y sin ningún grupo oculto por encima.
    var drawable: [NodeID] { outline.drawable }
    var bones: [NodeID] { outline.bones }
    var billboards: [NodeID] { outline.billboards }

    private struct Outline {
        var version: UInt64
        var ordered: [NodeID] = []
        var drawable: [NodeID] = []
        var bones: [NodeID] = []
        var billboards: [NodeID] = []
    }

    /// Últimos recorridos del árbol. Se consultan muchas veces por cuadro sobre el mismo estado.
    nonisolated(unsafe) private static var outlines: [Outline] = []

    private var outline: Outline {
        if let known = Project.outlines.first(where: { $0.version == version }) { return known }
        var result = Outline(version: version)
        result.ordered.reserveCapacity(nodes.count)
        func visit(_ id: NodeID, _ visible: Bool) {
            guard let node = nodes[id] else { return }
            let shows = visible && node.visible
            result.ordered.append(id)
            if shows, node.kind.isPaintable { result.drawable.append(id) }
            if node.kind == .armatureBone { result.bones.append(id) }
            if node.kind == .billboard { result.billboards.append(id) }
            for child in node.children { visit(child, shows) }
        }
        for id in root { visit(id, true) }
        if version != 0 { Project.outlines = [result] + Project.outlines.prefix(3) }
        return result
    }

    func all(_ kind: NodeKind) -> [Node] { ordered.compactMap { nodes[$0] }.filter { $0.kind == kind } }

    func isVisible(_ id: NodeID) -> Bool { everyAncestor(id) { $0.visible } }
    func isLocked(_ id: NodeID) -> Bool { !everyAncestor(id) { !$0.locked } }
    func isExported(_ id: NodeID) -> Bool { everyAncestor(id) { $0.exports } }

    private func everyAncestor(_ id: NodeID, _ test: (Node) -> Bool) -> Bool {
        var current: NodeID? = id
        while let next = current, let node = nodes[next] {
            if !test(node) { return false }
            current = node.parent
        }
        return true
    }

    func armature(of id: NodeID) -> NodeID? {
        var current: NodeID? = id
        while let next = current, let node = nodes[next] {
            if node.kind == .armature { return next }
            current = node.parent
        }
        return nil
    }

    /// Ordena cada nivel del árbol por nombre, con los grupos primero.
    mutating func sortByName() {
        func sorted(_ list: [NodeID]) -> [NodeID] {
            list.sorted { a, b in
                let x = nodes[a]!, y = nodes[b]!
                if x.kind.canHaveChildren != y.kind.canHaveChildren { return x.kind.canHaveChildren }
                return x.name.localizedStandardCompare(y.name) == .orderedAscending
            }
        }
        root = sorted(root)
        for id in Array(nodes.keys) where !nodes[id]!.children.isEmpty { nodes[id]!.children = sorted(nodes[id]!.children) }
    }

    // MARK: Transformaciones

    /// Los hijos de un grupo guardan posiciones absolutas; los de un hueso o armature, relativas.
    func localPosition(_ node: Node) -> V3 {
        if node.kind == .armature { return .zero }
        let position = node.kind == .boundingBox ? .zero : node.origin
        if let parent = node.parent, let group = nodes[parent], group.kind == .group { return position - group.origin }
        return position
    }

    func localMatrix(_ node: Node) -> M4 {
        node.kind == .armature || node.kind == .boundingBox
            ? M4(translation: localPosition(node)) : M4(translation: localPosition(node)) * M4(rotation: node.orientation())
    }

    func worldMatrix(_ id: NodeID) -> M4 {
        guard let node = nodes[id] else { return .identity }
        return (node.parent.map(worldMatrix) ?? .identity) * localMatrix(node)
    }

    func parentMatrix(_ id: NodeID) -> M4 { nodes[id]?.parent.map(worldMatrix) ?? .identity }

    /// Matrices de todos los nodos con la pose dada (rotación, posición y escala sumadas por la animación).
    func worldMatrices(pose: Pose? = nil) -> [NodeID: M4] {
        var result: [NodeID: M4] = [:]
        result.reserveCapacity(nodes.count)
        func visit(_ id: NodeID, _ parent: M4) {
            guard let node = nodes[id] else { return }
            var local = localMatrix(node)
            if let offset = pose?.offsets[id] {
                var rotation = node.orientation(adding: offset.rotation)
                if offset.globalRotation { rotation = parent.rotation.inverse * rotation }
                local = M4(translation: localPosition(node) + offset.position) * M4(rotation: rotation) * M4(scale: offset.scale)
            }
            if let override = pose?.rotations[id] { local = M4(translation: local.translation) * M4(rotation: override) * M4(scale: local.scale) }
            let world = parent * local
            result[id] = world
            for child in node.children { visit(child, world) }
        }
        for id in root { visit(id, .identity) }
        return result
    }

    func worldBounds(_ ids: [NodeID]) -> AABB {
        var box = AABB()
        for id in ids {
            guard let node = nodes[id] else { continue }
            let matrix = worldMatrix(id)
            for point in node.localPoints { box.add(matrix.point(point)) }
        }
        return box
    }

    // MARK: Texturas

    func textureIndex(_ id: String?) -> Int? { id.flatMap { id in textures.firstIndex { $0.id == id } } }

    var defaultTexture: Texture? { textures.first(where: \.useAsDefault) ?? textures.first }

    /// Textura que usa una cara; nil si no lleva ninguna.
    func texture(for reference: TextureRef) -> Texture? {
        switch reference {
        case .none, .unset: return nil
        case .id(let id): return textures.first { $0.id == id }
        }
    }

    func uvSize(for reference: TextureRef) -> V2 { texture(for: reference)?.uvSize ?? V2(textureWidth, textureHeight) }

    mutating func removeTexture(_ id: String) {
        textures.removeAll { $0.id == id }
        for nodeID in Array(nodes.keys) {
            edit(nodeID) { node in
                if node.cube != nil { for i in 0..<6 where node.cube!.faces[i].texture == .id(id) { node.cube!.faces[i].texture = .unset } }
                if node.mesh != nil { for i in node.mesh!.faces.indices where node.mesh!.faces[i].texture == .id(id) { node.mesh!.faces[i].texture = .unset } }
                if node.spline?.texture == .id(id) { node.spline!.texture = .unset }
                if node.billboard?.face.texture == .id(id) { node.billboard!.face.texture = .unset }
            }
        }
    }

    // MARK: Nombres

    func uniqueName(_ base: String, kind: NodeKind) -> String {
        let used = Set(nodes.values.filter { $0.kind == kind }.map(\.name))
        guard used.contains(base) else { return base }
        let stem = base.replacingOccurrences(of: "[0-9]+$", with: "", options: .regularExpression)
        var number = 2
        while used.contains("\(stem)\(number)") { number += 1 }
        return "\(stem)\(number)"
    }
}

/// Lo que la animación suma a cada nodo sobre su posición de reposo.
struct Pose {
    struct Offset {
        var rotation = V3.zero
        var position = V3.zero
        var scale = V3(1, 1, 1)
        var globalRotation = false
    }

    var offsets: [NodeID: Offset] = [:]
    /// Rotaciones locales finales, puestas por la cinemática inversa.
    var rotations: [NodeID: Quat] = [:]
}
