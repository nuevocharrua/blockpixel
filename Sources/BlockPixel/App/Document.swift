import Foundation

struct MeshSelection: Equatable {
    var vertices = Set<Int>()
    var edges = Set<Edge>()
    var faces = Set<Int>()

    var isEmpty: Bool { vertices.isEmpty && edges.isEmpty && faces.isEmpty }
}

/// Punto de una spline: manija y parte (0 control de entrada, 1 unión, 2 control de salida).
struct SplinePointID: Hashable {
    var handle: Int
    var part: Int
}

struct Selection: Equatable {
    /// En orden de selección; el último es el activo.
    var nodes: [NodeID] = []
    var mesh: [NodeID: MeshSelection] = [:]
    var spline: [NodeID: Set<SplinePointID>] = [:]
    /// Lados elegidos de cada cubo, en modo cara.
    var sides: [NodeID: Set<Side>] = [:]
    var texture: String?
    var animation: String?
    var animator: String?
    var keyframes: Set<String> = []

    var active: NodeID? { nodes.last }

    /// Quita lo que ya no existe, por ejemplo después de deshacer.
    mutating func prune(_ project: Project) {
        nodes.removeAll { project[$0] == nil }
        for (id, part) in mesh {
            guard let mesh = project.editMesh(id) else { self.mesh[id] = nil; continue }
            let count = mesh.points.count
            var part = part
            part.vertices = part.vertices.filter { $0 < count }
            part.edges = part.edges.filter { $0.b < count }
            part.faces = part.faces.filter { $0 < mesh.faces.count }
            self.mesh[id] = part
        }
        sides = sides.filter { project[$0.key]?.cube != nil }
        for (id, points) in spline {
            guard let spline = project[id]?.spline else { self.spline[id] = nil; continue }
            self.spline[id] = points.filter { $0.handle < spline.handles.count }
        }
        if project.textureIndex(texture) == nil { texture = project.textures.first?.id }
        if !project.animations.contains(where: { $0.id == animation }) { animation = project.animations.first?.id }
    }
}

struct Change: OptionSet {
    let rawValue: Int
    static let nodes = Change(rawValue: 1)
    static let selection = Change(rawValue: 2)
    static let textures = Change(rawValue: 4)
    static let animation = Change(rawValue: 8)
    static let time = Change(rawValue: 16)
    static let view = Change(rawValue: 32)
    static let file = Change(rawValue: 64)
    static let mode = Change(rawValue: 128)
    static let all = Change(rawValue: 255)
}

enum Mode: String, CaseIterable {
    case edit, paint, animate

    var title: String { tl("mode.\(rawValue)") }
    var symbol: String { self == .edit ? "cube" : self == .paint ? "paintbrush.pointed" : "play.rectangle" }
}

/// Un proyecto abierto: su estado, selección, historial y archivo.
final class Document {
    struct Step {
        let name: String
        let project: Project
        let selection: Selection
        let pixels: PixelState
        /// Movió la selección de píxeles junto con el dibujo: deshacer la trae de vuelta.
        var movesPixels = false
        let date = Date()
    }

    private(set) var project: Project
    private(set) var selection = Selection()
    /// Selección de píxeles; se deshace junto con lo que se movió con ella.
    var pixels = PixelState()
    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []

    var url: URL? { didSet { notify(.file) } }
    /// Identifica el estado guardado; compara contra `revision`.
    private var savedRevision = 0
    private(set) var revision = 0
    private var pending: Step?

    var mode = Mode.edit { didSet { if mode != oldValue { notify(.mode) } } }
    var time = 0.0 { didSet { if time != oldValue { notify(.time) } } }

    private var observers: [(owner: () -> AnyObject?, body: (Change) -> Void)] = []

    init(project: Project = Project(), url: URL? = nil) {
        self.project = project
        self.url = url
        selection.prune(project)
    }

    var isModified: Bool { revision != savedRevision }
    var title: String { url?.deletingPathExtension().lastPathComponent ?? project.name }
    var folder: URL? { url?.deletingLastPathComponent() }

    func markSaved() {
        savedRevision = revision
        notify(.file)
    }

    // MARK: Avisos

    func observe(_ owner: AnyObject, _ body: @escaping (Change) -> Void) {
        observers.append(({ [weak owner] in owner }, body))
    }

    func notify(_ change: Change) {
        observers.removeAll { $0.owner() == nil }
        for observer in observers { observer.body(change) }
    }

    // MARK: Edición con historial

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }
    var isEditing: Bool { pending != nil }

    /// Edición de un solo paso.
    func perform(_ name: String, _ change: Change = .nodes, _ body: (inout Project, inout Selection) -> Void) {
        let nested = pending != nil
        if !nested { begin(name) }
        apply(body)
        notify(change.union(.selection))
        if !nested { commit() }
    }

    /// Empieza una edición continua, como arrastrar o pintar.
    func begin(_ name: String) {
        if pending != nil { commit() }
        pending = Step(name: name, project: project, selection: selection, pixels: pixels)
    }

    /// Cambia el proyecto dentro de una edición continua.
    func update(_ change: Change = .nodes, _ body: (inout Project, inout Selection) -> Void) {
        apply(body)
        notify(change)
    }

    /// Edita sobre una copia: así el código de la edición puede consultar el estado anterior.
    private func apply(_ body: (inout Project, inout Selection) -> Void) {
        var next = project, chosen = selection
        body(&next, &chosen)
        (project, selection) = (next, chosen)
    }

    func commit() {
        guard var step = pending else { return }
        pending = nil
        step.movesPixels = !step.pixels.isSame(as: pixels)
        undoSteps.append(step)
        redoSteps = []
        let limit = max(1, Settings.shared.int("undo_limit"))
        if undoSteps.count > limit { undoSteps.removeFirst(undoSteps.count - limit) }
        revision += 1
        notify(.file)
    }

    /// Rehace la última edición con otros valores, sin agregar un paso.
    func amendLast(_ body: (inout Project, inout Selection) -> Void) {
        guard let step = undoSteps.last, pending == nil else { return }
        var next = step.project, chosen = step.selection
        body(&next, &chosen)
        (project, selection) = (next, chosen)
        redoSteps = []
        revision += 1
        notify([.nodes, .textures, .selection, .file])
    }

    /// Abandona la edición continua y vuelve a como estaba.
    func cancel() {
        guard let step = pending else { return }
        pending = nil
        project = step.project
        selection = step.selection
        pixels = step.pixels
        notify(.all)
    }

    func undo() { travel(from: &undoSteps, to: &redoSteps, by: -1) }
    func redo() { travel(from: &redoSteps, to: &undoSteps, by: 1) }

    private func travel(from source: inout [Step], to target: inout [Step], by delta: Int) {
        if pending != nil { cancel(); return }
        guard let step = source.popLast() else { return }
        target.append(Step(name: step.name, project: project, selection: selection, pixels: pixels, movesPixels: step.movesPixels))
        if step.movesPixels { pixels = step.pixels }
        project = step.project
        selection = step.selection
        selection.prune(project)
        revision += delta
        notify(.all)
    }

    // MARK: Selección

    func select(_ change: Change = .selection, _ body: (inout Selection) -> Void) {
        let before = selection
        var next = selection
        body(&next)
        guard next != before else { return }
        selection = next
        if Settings.shared.bool("undo_selections"), pending == nil {
            undoSteps.append(Step(name: tr("Selección", "Selection"), project: project, selection: before, pixels: pixels))
            redoSteps = []
        }
        notify(change)
    }

    var activeNode: Node? { selection.active.flatMap { project[$0] } }
    var activeTexture: Texture? { project.textureIndex(selection.texture).map { project.textures[$0] } }
    var animationIndex: Int? { project.animations.firstIndex { $0.id == selection.animation } }
    var activeAnimation: Animation? { animationIndex.map { project.animations[$0] } }

    /// Nodos seleccionados sin los que ya están dentro de otro seleccionado.
    var topSelection: [NodeID] {
        let chosen = Set(selection.nodes)
        return selection.nodes.filter { id in !chosen.contains { $0 != id && project.isDescendant(id, of: $0) } }
    }

    /// Elementos editables de la selección, entrando en los grupos.
    var selectedElements: [NodeID] {
        var seen = Set<NodeID>()
        return selection.nodes.flatMap(project.subtree).filter { project[$0]?.kind.canHaveChildren == false && seen.insert($0).inserted }
    }
}
