import AppKit
import Combine
import simd

enum Tool: String, CaseIterable {
    // Edición
    case move = "move_tool", resize = "resize_tool", rotate = "rotate_tool", pivot = "pivot_tool", stretch = "stretch_tool"
    case extrude = "extrude_tool", inset = "inset_tool", loopCut = "loop_cut_tool"
    case vertexSnap = "vertex_snap_tool", knife = "knife_tool", seam = "seam_tool", weight = "weight_brush"
    // Pintura
    case pencil = "brush_tool", eraser, spray, blur, clone = "copy_brush", fill = "fill_tool", picker = "color_picker"
    case shape = "draw_shape_tool", gradient = "gradient_tool", select = "selection_tool", moveLayer = "move_layer_tool", pan = "pan_tool"

    static let edit: [Tool] = [.move, .resize, .rotate, .pivot, .stretch, .extrude, .inset, .loopCut, .knife, .vertexSnap, .seam, .weight]
    static let paint: [Tool] = [.pencil, .eraser, .spray, .blur, .clone, .fill, .picker, .shape, .gradient, .select, .moveLayer, .pan]
    static let animate: [Tool] = [.rotate, .move, .resize]

    static func available(_ mode: Mode) -> [Tool] { mode == .edit ? edit : mode == .paint ? paint : animate }

    var title: String {
        switch self {
        case .spray: return tr("Aerógrafo", "Spray")
        case .blur: return tr("Difuminar", "Blur")
        case .extrude: return tl("action.extrude_mesh_selection")
        case .inset: return tl("action.inset_mesh_selection")
        case .loopCut: return tl("action.loop_cut")
        default: return tl("action.\(rawValue)")
        }
    }

    /// Con qué se puede usar: extruir necesita partes, insertar trabaja con caras y el corte en bucle con aristas o caras.
    func works(with mode: MeshMode) -> Bool {
        switch self {
        case .extrude: return mode != .object
        case .inset: return mode == .face
        case .loopCut: return mode == .edge || mode == .face
        default: return true
        }
    }

    /// Qué hay que elegir para poder usarla.
    var requirement: String {
        switch self {
        case .extrude: return tr("elige Vértice, Arista o Cara", "choose Vertex, Edge or Face")
        case .inset: return tr("elige Cara", "choose Face")
        case .loopCut: return tr("elige Arista o Cara", "choose Edge or Face")
        default: return ""
        }
    }

    var symbol: String {
        switch self {
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .resize: return "arrow.up.left.and.arrow.down.right"
        case .rotate: return "arrow.triangle.2.circlepath"
        case .pivot: return "scope"
        case .stretch: return "arrow.left.and.right.square"
        case .vertexSnap: return "point.topleft.down.to.point.bottomright.filled.curvepath"
        case .extrude: return "arrow.up.to.line"
        case .inset: return "square.inset.filled"
        case .loopCut: return "square.split.2x1"
        case .knife: return "scissors"
        case .seam: return "line.diagonal"
        case .weight: return "dumbbell"
        case .pencil: return "pencil"
        case .eraser: return "eraser"
        case .spray: return "aqi.medium"
        case .blur: return "drop"
        case .clone: return "doc.on.doc"
        // El balde llegó con macOS 26.
        case .fill: if #available(macOS 26, *) { return "paint.bucket.classic" } else { return "paintbrush.fill" }
        case .picker: return "eyedropper"
        case .shape: return "square.on.circle"
        case .gradient: return "square.bottomhalf.filled"
        case .select: return "rectangle.dashed"
        case .moveLayer: return "arrow.up.and.down.and.arrow.left.and.right"
        case .pan: return "hand.raised"
        }
    }

    var usesGizmo: Bool { [.move, .resize, .rotate, .pivot, .stretch].contains(self) }
    var isBrush: Bool { [.pencil, .eraser, .spray, .blur, .clone].contains(self) }
}

enum MeshMode: String, CaseIterable {
    case object, vertex, edge, face

    // La traducción de Blockbench llama “eje” a las aristas y se confunde con los ejes X, Y, Z.
    var title: String { self == .object ? tr("Objeto", "Object") : self == .edge ? tr("Arista", "Edge") : tl("action.selection_mode.\(rawValue)") }
    var symbol: String { ["cube", "smallcircle.filled.circle", "line.diagonal", "square.fill"][MeshMode.allCases.firstIndex(of: self)!] }
}

enum TransformSpace: String, CaseIterable {
    case global, local, parent = "bone", normal

    var title: String {
        switch self {
        case .global: return tr("Global", "Global")
        case .local: return tr("Local", "Local")
        case .parent: return tr("Grupo", "Group")
        case .normal: return tr("Normal", "Normal")
        }
    }
}

/// Qué se ve en el centro al pintar.
enum PaintLayout: String, CaseIterable {
    case model, split, texture

    var title: String { self == .model ? tr("Modelo", "Model") : self == .split ? tr("Ambos", "Both") : tr("Textura", "Texture") }
    var symbol: String { self == .model ? "cube" : self == .split ? "rectangle.split.2x1" : "photo" }
}

enum ShapeKind: String, CaseIterable {
    case line, rectangle = "rectangle_h", filledRectangle = "rectangle", ellipse = "ellipse_h", filledEllipse = "ellipse"

    var title: String {
        switch self {
        case .line: return tr("Línea", "Line")
        case .rectangle: return tr("Rectángulo", "Rectangle")
        case .filledRectangle: return tr("Rectángulo relleno", "Filled rectangle")
        case .ellipse: return tr("Elipse", "Ellipse")
        case .filledEllipse: return tr("Elipse rellena", "Filled ellipse")
        }
    }
}

enum SelectionShape: String, CaseIterable {
    case rectangle, ellipse, lasso, polygon, wand, color

    var title: String {
        switch self {
        case .rectangle: return tr("Rectángulo", "Rectangle")
        case .ellipse: return tr("Elipse", "Ellipse")
        case .lasso: return tr("Lazo", "Lasso")
        case .polygon: return tr("Lazo por puntos", "Polygonal lasso")
        case .wand: return tr("Varita", "Wand")
        case .color: return tr("Por color", "By color")
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: return "rectangle.dashed"
        case .ellipse: return "circle.dashed"
        case .lasso: return "lasso"
        case .polygon: return "pentagon"
        case .wand: return "wand.and.stars"
        case .color: return "drop.halffull"
        }
    }
}

enum FillMode: String, CaseIterable {
    case connected = "color_connected", color, face, element

    var title: String { tl("action.fill_mode.\(rawValue)") }
}

/// Estado de trabajo de una ventana: herramienta, cámara, pincel y reproducción.
final class Editor: ObservableObject {
    let document: Document

    // Los paneles SwiftUI se refrescan con objectWillChange; el visor, con `redraw`.
    @Published var tool = Tool.move { didSet { if tool != oldValue { toolChanged(from: oldValue) } } }
    @Published var meshMode = MeshMode.object {
        didSet {
            carryParts(from: oldValue)
            // Una herramienta que no trabaja con lo que ahora se elige deja su lugar a Mover.
            if mode == .edit, !tool.works(with: meshMode) { tool = .move }
            redraw()
        }
    }
    @Published var space = TransformSpace.global { didSet { redraw() } }
    @Published var viewMode = ViewMode.textured { didSet { redraw() } }
    @Published var paintLayout = PaintLayout.split
    @Published var proportional = false
    @Published var proportionalRange = 8.0
    @Published var proportionalFalloff = Mesh.Falloff.smooth
    @Published var mirrorModeling = false
    @Published var seamKind: Seam? = .divide

    // Pintura
    @Published var brush = Brush()
    @Published var eraserSize = 1
    @Published var color = Pixel(hex: "#2f2b3a")! { didSet { brush.color = color } }
    @Published var secondaryColor = Pixel.white
    @Published var palette: [Pixel] = PaletteMemory.load() { didSet { if palette != oldValue { PaletteMemory.save(palette) } } }
    @Published var paletteSelection: Set<Int> = []
    @Published var symmetry = Symmetry() { didSet { redraw() } }
    @Published var mirrorPaint = false
    @Published var tiled = false { didSet { redraw() } }
    @Published var fillMode = FillMode.connected
    @Published var tolerance = 0
    @Published var shapeKind = ShapeKind.line
    @Published var gradientKind = Gradient.Kind.linear
    @Published var gradientDither = false
    @Published var selectionShape = SelectionShape.rectangle
    @Published var selectionOperation = PixelMask.Operation.replace
    /// Píxeles elegidos en cada textura. Los guarda el documento para poder deshacer lo que se mueve con ellos.
    var maskByTexture: [String: PixelMask] {
        get { document.pixels.masks }
        set { objectWillChange.send(); document.pixels.masks = newValue; redraw() }
    }
    @Published var onionSkin = false { didSet { redraw() } }
    @Published var cloneSource: PixelPoint?

    // UV
    @Published var showsUV = true
    @Published var showsStretch = false { didSet { redraw() } }
    @Published var movesTextureWithUV = false
    @Published var uvMode = UVMode.face { didSet { redraw() } }
    @Published var uvSelection: Set<UVCornerID> = [] { didSet { redraw() } }

    // Pesos
    @Published var weightSize = 40.0
    @Published var weightStrength = 0.5
    @Published var weightSubtracts = false
    @Published var weightXray = false

    // Animación
    @Published var isPlaying = false
    @Published var playbackSpeed = 1.0
    @Published var mutedAnimators: Set<String> = []
    @Published var showsGraph = false
    @Published var animationOnion = false { didSet { redraw() } }
    /// Repite en el lado contrario lo que se anima, buscando el hueso por su nombre.
    @Published var mirrorAnimating = false
    @Published var loopsPlayback = false
    /// Tramo que se reproduce en bucle.
    @Published var playRange: ClosedRange<Double>? { didSet { redraw() } }
    @Published var playsTextures = false { didSet { textureClock() } }
    private var textureTimer: Timer?
    @Published var graphChannel = Channel.rotation
    @Published var textureFrame = 0
    private var playbackTimer: Timer?
    private var playbackStart = (clock: 0.0, time: 0.0)

    /// Hay un diálogo con vista previa abierto: el modelo espera su respuesta.
    @Published var isPrompting = false
    /// Opciones de la última operación, mientras se puedan cambiar.
    @Published var amendment: Amendment?
    /// Corte con el cuchillo que todavía no se aplicó.
    @Published var knife = KnifePath() { didSet { redraw() } }
    /// Cantidad de cortes de la herramienta de corte en bucle.
    @Published var loopCuts = 1 { didSet { redraw() } }
    @Published private(set) var statusText = ""
    private var statusTimer: Timer?
    @Published private(set) var refresh = 0
    private var refreshScheduled = false

    /// Cámara de la vista activa.
    var camera: Camera {
        get { viewport?.camera ?? initialCamera }
        set { if let viewport { viewport.camera = newValue } else { initialCamera = newValue } }
    }
    private(set) var initialCamera = Camera()
    @Published var splitView = SplitView.single
    /// Herramienta anterior, para alternar entre dos.
    private var previousTool = Tool.resize
    var hovered: NodeID? { didSet { if hovered != oldValue { redraw() } } }

    /// Vistas que se vuelven a dibujar cuando cambia algo visible.
    let onRedraw = PassthroughSubject<Void, Never>()
    weak var window: NSWindow?
    weak var viewport: ViewportView?
    weak var canvas: TextureCanvas?

    init(document: Document) {
        self.document = document
        document.observe(self) { [weak self] change in self?.documentChanged(change) }
        Settings.shared.observe(self) { [weak self] id in
            if id == "fov" { self?.camera.fov = Settings.shared.double(id) }
            if id == "camera_near_plane" { self?.camera.near = Settings.shared.double(id) }
            self?.redraw()
            self?.scheduleRefresh()
        }
        initialCamera.fov = Settings.shared.double("fov")
        initialCamera.near = Settings.shared.double("camera_near_plane")
        brush.color = color
    }

    var project: Project { document.project }
    var selection: Selection { document.selection }
    var mode: Mode { document.mode }

    func redraw() { onRedraw.send() }

    private func documentChanged(_ change: Change) {
        redraw()
        if let amendment, !amendment.isApplying, change != .time, change != .view, !amendment.isCurrent { self.amendment = nil }
        if !uvSelection.isEmpty, !change.intersection([.selection, .nodes]).isEmpty, !document.isEditing {
            // Descarta las esquinas de caras que ya no se ven o no existen.
            let visible = Set(uvFaces), kept = uvSelection.filter { visible.contains($0.faceID) }
            if kept.count != uvSelection.count { uvSelection = kept }
        }
        if change.contains(.mode) {
            if !Tool.available(mode).contains(tool) { tool = Tool.available(mode)[0] }
            if mode != .animate { stop() }
        }
        // El tiempo cambia en cada cuadro: los paneles pesados no lo siguen.
        if change != .time || !isPlaying { scheduleRefresh() }
    }

    /// Junta los avisos de un mismo ciclo para refrescar los paneles una sola vez.
    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refresh += 1
        }
    }

    private func toolChanged(from old: Tool) {
        status("")
        previousTool = old
        // Como en Blockbench, cambiar de herramienta termina el corte en vez de perderlo.
        if old == .knife { finishKnife() }
        viewport?.cancelInteraction()
        viewport.map { $0.window?.invalidateCursorRects(for: $0) }
        if tool == .knife || tool == .seam || tool == .weight, meshMode == .object { meshMode = tool == .weight ? .vertex : .edge }
        redraw()
    }

    /// Cambia de herramienta, o explica qué hay que elegir antes de poder usarla.
    func use(_ next: Tool) {
        guard mode != .edit || next.works(with: meshMode) else { status("\(next.title): \(next.requirement)"); return }
        tool = next
    }

    func swapTools() { tool = Tool.available(mode).contains(previousTool) && previousTool != tool ? previousTool : tool == .move ? .resize : .move }

    /// Mensaje breve que se borra solo.
    func status(_ text: String) {
        statusTimer?.invalidate()
        if statusText != text { statusText = text }
        guard !text.isEmpty else { return }
        let timer = Timer(timeInterval: 3.5, repeats: false) { [weak self] _ in self?.statusText = "" }
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    /// Medida del arrastre en curso; se dibuja junto al objeto.
    var measurement: Measurement? { didSet { if measurement != oldValue { redraw() } } }

    // MARK: Datos derivados

    /// Pose actual; nil fuera del modo animación.
    var pose: Pose? {
        guard mode == .animate, let animation = document.activeAnimation else { return nil }
        return project.pose(animation: animation, time: document.time, muted: mutedAnimators)
    }

    /// Elementos seleccionados cuando se editan sus partes. Los cubos cuentan para vértices y aristas; por caras se
    /// editan como lados, sin dejar de ser cubos.
    var editedMeshes: [NodeID] {
        guard mode == .edit, meshMode != .object else { return [] }
        return selection.nodes.filter { project[$0]?.mesh != nil || (meshMode != .face && project[$0]?.cube != nil) }
    }

    /// Las partes elegidas, según el modo.
    func chosenPart(_ id: NodeID) -> MeshSelection {
        let part = selection.mesh[id] ?? MeshSelection()
        switch meshMode {
        case .vertex: return MeshSelection(vertices: part.vertices)
        case .edge: return MeshSelection(edges: part.edges)
        default: return MeshSelection(faces: part.faces)
        }
    }

    /// Cubos que se editan por caras: cada lado se elige y se arrastra.
    var editedCubes: [NodeID] {
        guard mode == .edit, meshMode == .face else { return [] }
        return selection.nodes.filter { project[$0]?.cube != nil && selection.sides[$0]?.isEmpty == false }
    }

    /// En los modos de partes, el elemento entero no se mueve ni se borra hasta elegir algo suyo.
    var awaitsPart: Bool {
        mode == .edit && meshMode != .object && !selection.nodes.isEmpty && !Actions.hasPart(self) && (selection.spline.values.allSatisfy(\.isEmpty))
            && selection.nodes.contains { project[$0]?.mesh != nil || project[$0]?.cube != nil || project[$0]?.spline != nil }
    }

    var editedSplines: [NodeID] {
        guard mode == .edit, meshMode != .object else { return [] }
        return selection.nodes.filter { project[$0]?.spline != nil }
    }

    var activeTexture: Texture? { document.activeTexture }
    var mask: PixelMask? { activeTexture.flatMap { maskByTexture[$0.id] }.flatMap { $0.isEmpty ? nil : $0 } }

    /// Pincel con el tamaño y la tinta que corresponden a la herramienta.
    func effectiveBrush(secondary: Bool = false) -> Brush {
        var result = brush
        result.color = secondary ? secondaryColor : color
        if tool == .eraser || (secondary && Settings.shared.string("right_click_paint") == "eraser") {
            result.ink = .erase
            result.color = .black
            result.blend = .normal
            result.size = tool == .eraser ? eraserSize : brush.size
            result.shape = brush.shape == .custom ? .square : brush.shape
        }
        if result.ink == .shading {
            result.ramp = paletteSelection.count > 1 ? paletteSelection.sorted().filter(palette.indices.contains).map { palette[$0] } : palette
            result.rampStep = secondary ? -1 : 1
        }
        return result
    }

    /// Cuadro de cada textura animada que toca mostrar.
    func textureFrames() -> [String: (current: Int, next: Int, mix: Double)] {
        var result: [String: (current: Int, next: Int, mix: Double)] = [:]
        for texture in project.textures where texture.frameCount > 1 {
            let frames = texture.playbackFrames
            if mode != .animate, playsTextures {
                result[texture.id] = (frames[Int(CACurrentMediaTime() * texture.fps / max(texture.frameTime, 0.001)) % frames.count], 0, 0)
                continue
            }
            guard mode == .animate, Settings.shared.bool("flipbook_textures_in_animation") else {
                result[texture.id] = (min(textureFrame, texture.frameCount - 1), 0, 0)
                continue
            }
            let position = document.time * texture.fps / max(texture.frameTime, 0.001)
            let index = Int(position) % frames.count
            result[texture.id] = (frames[index], frames[(index + 1) % frames.count], texture.frameInterpolate ? position.truncatingRemainder(dividingBy: 1) : 0)
        }
        return result
    }

    // MARK: Ajuste a la rejilla

    /// Paso de movimiento según las teclas pulsadas.
    func moveStep(_ flags: NSEvent.ModifierFlags) -> Double {
        let settings = Settings.shared
        let fine = flags.contains(.shift), extra = flags.contains(.command) || flags.contains(.control)
        return 16 / settings.double(fine && extra ? "ctrl_shift_size" : extra ? "ctrl_size" : fine ? "shift_size" : "edit_size")
    }

    func rotationStep(_ flags: NSEvent.ModifierFlags) -> Double {
        let shift = flags.contains(.shift), extra = flags.contains(.command) || flags.contains(.control)
        return shift && extra ? 0.25 : shift ? 22.5 : extra ? 1 : 2.5
    }

    // MARK: Selección

    func select(_ id: NodeID?, extending: Bool = false) {
        document.select { selection in
            guard let id else {
                if !extending { selection.nodes = []; selection.mesh = [:]; selection.spline = [:]; selection.sides = [:] }
                return
            }
            if extending {
                if let index = selection.nodes.firstIndex(of: id) { selection.nodes.remove(at: index) } else { selection.nodes.append(id) }
            } else {
                if selection.nodes != [id] { selection.mesh = selection.mesh.filter { $0.key == id }; selection.sides = selection.sides.filter { $0.key == id } }
                selection.nodes = [id]
            }
            if let node = project[id] { selectAnimator(for: node, &selection) }
        }
    }

    private func selectAnimator(for node: Node, _ selection: inout Selection) {
        guard mode == .animate, node.kind.canAnimate else { return }
        selection.animator = node.id
    }

    /// El teclado está en el editor UV y no en el visor.
    var isEditingUV: Bool { mode == .edit && showsUV && window?.firstResponder === canvas }

    func selectAll() {
        if isEditingUV { uvSelection = Set(uvFaces.flatMap { uvContour($0).map(\.id) }); return }
        if mode == .paint { selectAllPixels(); return }
        if mode == .animate { selectAllKeyframes(); return }
        document.select { selection in
            let cubes = meshMode == .face && mode == .edit ? selection.nodes.filter { project[$0]?.cube != nil } : []
            for id in cubes { selection.sides[id] = Set(Side.allCases) }
            if !editedMeshes.isEmpty || !editedSplines.isEmpty || !cubes.isEmpty {
                for id in editedMeshes { let mesh = project.editMesh(id)!; selection.mesh[id] = mesh.completed(Set(mesh.points.indices)) }
                for id in editedSplines {
                    selection.spline[id] = Set(project[id]!.spline!.handles.indices.map { SplinePointID(handle: $0, part: 1) })
                }
            } else {
                selection.nodes = project.ordered.filter { !project.isLocked($0) && project[$0]?.kind != .group }
            }
        }
    }

    func selectNone() {
        if isEditingUV { uvSelection = []; return }
        if mode == .paint { setMask(nil); return }
        document.select { selection in
            if mode == .animate, !selection.keyframes.isEmpty { selection.keyframes = []; return }
            if !selection.mesh.isEmpty || !selection.spline.isEmpty || !selection.sides.isEmpty { selection.mesh = [:]; selection.spline = [:]; selection.sides = [:] } else { selection.nodes = [] }
        }
    }

    func invertSelection() {
        if mode == .paint, let texture = activeTexture {
            var mask = maskByTexture[texture.id] ?? PixelMask(width: texture.width, height: texture.height)
            mask.invert()
            maskByTexture[texture.id] = mask
            return
        }
        document.select { selection in
            for (id, sides) in selection.sides where !sides.isEmpty { selection.sides[id] = Set(Side.allCases).subtracting(sides) }
            if !editedMeshes.isEmpty || !editedCubes.isEmpty {
                for id in editedMeshes {
                    let mesh = project.editMesh(id)!
                    selection.mesh[id] = mesh.completed(Set(mesh.points.indices).subtracting(mesh.affectedVertices(selection.mesh[id] ?? MeshSelection())))
                }
            } else {
                let chosen = Set(selection.nodes)
                selection.nodes = project.ordered.filter { !chosen.contains($0) && !project.isLocked($0) && project[$0]?.kind != .group }
            }
        }
    }

    // MARK: Pintura

    func setMask(_ mask: PixelMask?) {
        guard let texture = activeTexture else { return }
        maskByTexture[texture.id] = mask?.isEmpty == true ? nil : mask
    }

    private func selectAllPixels() {
        guard let texture = activeTexture else { return }
        maskByTexture[texture.id] = PixelMask(width: texture.width, height: texture.height, filled: true)
    }

    func swapColors() { (color, secondaryColor) = (secondaryColor, color) }

    func pick(_ pixel: Pixel, secondary: Bool = false) {
        guard pixel.w > 0 else { return }
        var pixel = pixel
        if Settings.shared.bool("pick_color_opacity") { brush.opacity = Double(pixel.w) / 255 }
        pixel.w = 255
        if secondary { secondaryColor = pixel } else { color = pixel }
        if let index = palette.firstIndex(of: pixel) { paletteSelection = [index] }
    }

    /// Edita la textura activa con un paso de historial.
    func editTexture(_ name: String, _ body: (inout Texture) -> Void) {
        guard let index = project.textureIndex(selection.texture) else { return }
        document.perform(name, .textures) { project, _ in
            body(&project.textures[index])
            project.textures[index].isSaved = false
        }
        if let texture = activeTexture, let mask = maskByTexture[texture.id], mask.width != texture.width || mask.height != texture.height {
            maskByTexture[texture.id] = nil
        }
    }

    // MARK: Animación

    func play() {
        guard mode == .animate, let animation = document.activeAnimation else { return }
        if isPlaying { stop(); return }
        if document.time >= animation.length - 1e-6, animation.loop != .loop { document.time = 0 }
        isPlaying = true
        playbackStart = (CACurrentMediaTime(), document.time)
        let timer = Timer(timeInterval: 1 / clamp(Settings.shared.double("fps_limit"), 10, 240), repeats: true) { [weak self] _ in self?.advance() }
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }

    func stop() {
        guard isPlaying else { return }
        playbackTimer?.invalidate()
        playbackTimer = nil
        isPlaying = false
        scheduleRefresh()
    }

    private func advance() {
        guard let animation = document.activeAnimation else { stop(); return }
        if !NSApp.isActive, !Settings.shared.bool("background_rendering") { return }
        let before = document.time
        defer { playSounds(animation, from: before, to: document.time) }
        var time = playbackStart.time + (CACurrentMediaTime() - playbackStart.clock) * playbackSpeed
        if !animation.timeUpdate.isEmpty {
            // La expresión decide cuánto avanza el tiempo en cada cuadro.
            let now = CACurrentMediaTime()
            time = Molang.evaluate(animation.timeUpdate, Molang.Context(time: document.time, length: animation.length, delta: (now - playbackStart.clock) * playbackSpeed))
            playbackStart = (now, time)
        }
        let start = playRange?.lowerBound ?? 0, length = playRange?.upperBound ?? (animation.length > 0 ? animation.length : max(animation.lastKeyframeTime, 0.001))
        if time <= length { document.time = max(time, start); return }
        if animation.loop == .loop || loopsPlayback || playRange != nil {
            playbackStart = (CACurrentMediaTime(), start)
            document.time = start
        } else {
            document.time = animation.loop == .hold ? length : 0
            stop()
        }
    }

    private func textureClock() {
        textureTimer?.invalidate()
        textureTimer = nil
        redraw()
        guard playsTextures else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.redraw() }
        RunLoop.main.add(timer, forMode: .common)
        textureTimer = timer
    }

    /// Reproduce los sonidos cuyo keyframe quedó entre los dos tiempos.
    func playSounds(_ animation: Animation, from start: Double, to end: Double) {
        let volume = Settings.shared.double("volume") / 100
        guard volume > 0, end > start || end < start, let effects = animation.animator(Animator.effectsID) else { return }
        for keyframe in effects.keyframes(.sound) {
            let crossed = end > start ? keyframe.time > start - 1e-9 && keyframe.time <= end && !(start > 0 && keyframe.time == start) : keyframe.time <= end
            guard crossed, let sound = NSSound(contentsOfFile: keyframe.points[0].file, byReference: true) else { continue }
            sound.volume = Float(min(1, volume))
            sound.play()
        }
    }

    private func selectAllKeyframes() {
        guard let animation = document.activeAnimation else { return }
        document.select { selection in
            let source = animation.animators.filter { selection.animator == nil || $0.id == selection.animator }
            selection.keyframes = Set(source.flatMap(\.keyframes).map(\.id))
        }
    }

    /// Escribe el valor de un canal en el tiempo actual, creando el keyframe si hace falta.
    func setKeyframe(_ project: inout Project, node id: NodeID, _ channel: Channel, value: V3, creates: Bool = Settings.shared.bool("auto_keyframe")) {
        guard let index = document.animationIndex, let node = project[id] else { return }
        let time = project.animations[index].snap(document.time)
        let animator = project.animations[index].animatorIndex(for: node)
        let epsilon = 0.5 / max(project.animations[index].snapping, 1)
        let value = roundTo(value, 4)
        if let existing = project.animations[index].animators[animator].keyframes.firstIndex(where: { $0.channel == channel && abs($0.time - time) < epsilon }) {
            project.animations[index].animators[animator].keyframes[existing].points = [DataPoint(value)]
        } else if !creates {
            status(tr("No hay keyframe en este instante y la creación automática está apagada", "There is no keyframe here and auto keyframe is off"))
            return
        } else {
            var keyframe = Keyframe(channel: channel, time: time, value: value)
            keyframe.interpolation = Interpolation(rawValue: Settings.shared.string("default_keyframe_interpolation")) ?? .linear
            keyframe.uniform = channel == .scale && value.x == value.y && value.y == value.z && Settings.shared.bool("uniform_keyframe")
            project.animations[index].animators[animator].keyframes.append(keyframe)
        }
        project.animations[index].length = max(project.animations[index].length, time)
        if mirrorAnimating {
            let name = Project.mirroredName(node.name)
            guard name != node.name, let twin = project.nodes.values.first(where: { $0.name == name && $0.kind == node.kind }) else { return }
            var mirrored = value
            for axis in channel == .rotation ? [1, 2] : channel == .position ? [0] : [] { mirrored[axis] *= -1 }
            mirrorAnimating = false
            setKeyframe(&project, node: twin.id, channel, value: mirrored, creates: creates)
            mirrorAnimating = true
        }
    }

    /// Valor actual de un canal, interpolado.
    func channelValue(_ id: NodeID, _ channel: Channel) -> V3 {
        guard let animation = document.activeAnimation, let animator = animation.animator(id) else { return V3(repeating: channel.rest) }
        return animator.sample(channel, time: document.time, loops: animation.loop == .loop,
                               context: Molang.Context(time: document.time, length: animation.length)) ?? V3(repeating: channel.rest)
    }

    // MARK: Cámara

    func animateCamera(to target: Camera) { viewport?.animateCamera(to: target) ?? (camera = target) }

    func setView(_ preset: Camera.Preset) {
        var next = camera
        if preset == .initial { next = initialCamera } else { next.set(preset) }
        animateCamera(to: next)
    }

    /// Encuadra la selección, o todo si no hay nada elegido.
    func focusSelection() {
        var box = AABB()
        for id in editedMeshes {
            let mesh = project.editMesh(id)!, matrix = project.worldMatrix(id)
            for i in mesh.affectedVertices(selection.mesh[id] ?? MeshSelection()) { box.add(matrix.point(mesh.points[i])) }
        }
        if box.isEmpty { box = project.worldBounds(selection.nodes.flatMap(project.subtree)) }
        if box.isEmpty { box = project.worldBounds(project.ordered) }
        guard !box.isEmpty else { return }
        var next = camera
        next.frame(box)
        animateCamera(to: next)
    }
}

extension Palette {
    /// Paleta inicial: DB32, de DawnBringer, muy usada en pixel art.
    static let defaultColors: [Pixel] = [
        "000000", "222034", "45283c", "663931", "8f563b", "df7126", "d9a066", "eec39a", "fbf236", "99e550", "6abe30", "37946e", "4b692f", "524b24",
        "323c39", "3f3f74", "306082", "5b6ee1", "639bff", "5fcde4", "cbdbfc", "ffffff", "9badb7", "847e87", "696a6a", "595652", "76428a", "ac3232",
        "d95763", "d77bba", "8f974a", "8a6f30",
    ].map { Pixel(hex: $0)! }
}
