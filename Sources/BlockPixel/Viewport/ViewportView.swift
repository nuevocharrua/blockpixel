import AppKit
import Combine
import MetalKit
import simd

/// Visor 3D. Dibuja solo cuando algo cambia y traduce el mouse y el teclado con las reglas de Godot.
final class ViewportView: MTKView, MTKViewDelegate {
    let editor: Editor
    let renderer: Renderer
    var camera: Camera { didSet { if camera != oldValue { cameraChanged() } } }
    private let hint = NSTextField(labelWithString: "")
    let measure = MeasureLabel()
    private(set) lazy var axes = AxisWidget(viewport: self)
    private let header = ViewportHeader.State()
    /// Vértice, arista o cara bajo el puntero, resaltado antes de hacer clic.
    var hoveredPart: (id: NodeID, part: MeshPart)?
    var hoveredCage: NodeID?
    private var subscription: AnyCancellable?

    enum Drag {
        case knife(KnifePath.Target), loop(LoopTarget), operation(OperationDrag, wasChosen: Bool)
        case orbit, pan, zoom, look
        case transform(TransformSession)
        case box(CGPoint)
        case paint
        case weight
    }

    var drag: Drag?
    private var pressPoint = CGPoint.zero
    var dragged = false
    private var highlighted: Gizmo.Handle?
    private let selectionBox = CAShapeLayer()

    private var pressedKeys = Set<String>()
    private var flyTimer: Timer?
    private var lastTick = 0.0
    private var transition: (from: Camera, to: Camera, start: Double)?
    private var transitionTimer: Timer?

    private var paintSessions: [String: PaintSession] = [:]
    private var lastFace: [Bool: FaceID] = [:]
    private var lastPaintPoint = CGPoint.zero
    private var paintsSecondary = false
    private var cursor: Hit?

    var knifeHover: KnifeHover?
    var loopHover: LoopTarget?
    private var snapStart: V3?

    struct FaceID: Equatable {
        var node: NodeID
        var face: Int
    }

    struct Hit {
        var node: NodeID
        var geometry: NodeGeometry.Hit
        var world: V3
    }

    init(editor: Editor, renderer: Renderer) {
        self.editor = editor
        self.renderer = renderer
        camera = editor.initialCamera
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = Renderer.colorFormat
        depthStencilPixelFormat = Renderer.depthFormat
        sampleCount = renderer.sampleCount
        clearColor = MTLClearColor(red: 0.13, green: 0.125, blue: 0.18, alpha: 1)
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
        selectionBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        selectionBox.strokeColor = NSColor.controlAccentColor.cgColor
        selectionBox.isHidden = true
        wantsLayer = true
        layer?.addSublayer(selectionBox)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = NSColor.white.withAlphaComponent(0.62)
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hint)
        NSLayoutConstraint.activate([hint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
        let bar = ViewportHeader.host(editor, header, self)
        for view in [bar, axes, measure] as [NSView] { addSubview(view) }
        bar.translatesAutoresizingMaskIntoConstraints = false
        axes.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.topAnchor.constraint(equalTo: topAnchor),
                                     axes.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), axes.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                                     axes.widthAnchor.constraint(equalToConstant: 92), axes.heightAnchor.constraint(equalToConstant: 92)])
        header.title = camera.title
        subscription = editor.onRedraw.sink { [weak self] in self?.needsDisplay = true; self?.updateHint(); self?.updateMeasure() }
        registerForDraggedTypes([.fileURL])
        setAccessibilityLabel(tr("Vista 3D", "3D view"))
        setAccessibilityIdentifier("viewport")
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func cameraChanged() {
        needsDisplay = true
        axes.needsDisplay = true
        let title = camera.title
        if header.title != title { header.title = title }
        updateMeasure()
    }

    /// Coloca la medida al lado de lo que se está moviendo.
    private func updateMeasure() {
        guard let item = editor.measurement, editor.viewport === self, let point = camera.screen(item.anchor, in: bounds.size) else { measure.hide(); return }
        measure.show(item.parts, near: point)
    }

    /// Teclas que cambian lo que hace la herramienta, a la vista.
    private func updateHint() {
        guard Settings.shared.bool("status_bar_modifier_keys") else { hint.stringValue = ""; return }
        let text: String
        switch editor.tool {
        case .move, .pivot: text = tr("⇧ fino   ⌘ más fino   ⇧⌘ mínimo", "⇧ fine   ⌘ finer   ⇧⌘ finest")
        case .resize, .stretch: text = tr("⌥ ambos lados   ⇧ fino   ⌘ más fino", "⌥ both sides   ⇧ fine   ⌘ finer")
        case .rotate: text = tr("⇧ pasos de 22,5°   ⌘ pasos de 1°", "⇧ 22.5° steps   ⌘ 1° steps")
        case .knife: text = editor.knife.isEmpty ? tr("Clic marca puntos   arrastrar corta de una pasada   ⌥ mitad   ⇧ fino", "Click marks points   drag cuts in one stroke   ⌥ middle   ⇧ fine")
            : tr("Intro corta   ⌫ quita el último punto   Esc cancela   ⌥ mitad   ⇧ fino", "Return cuts   ⌫ removes last point   Esc cancels   ⌥ middle   ⇧ fine")
        case .loopCut: text = tr("Clic corta por la línea amarilla   arrastrar la desliza   ⌥ mitad   ⇧ fino", "Click cuts along the yellow line   drag slides it   ⌥ middle   ⇧ fine")
        case .extrude: text = tr("Arrastra una parte para extruirla   Intro usa lo elegido   ⇧ fino", "Drag a part to extrude it   Return uses the selection   ⇧ fine")
        case .inset: text = tr("Arrastra una cara para insertar otra adentro   Intro usa lo elegido   ⇧ fino", "Drag a face to inset it   Return uses the selection   ⇧ fine")
        case .seam: text = tr("⌥ clic marca todo el bucle", "⌥ click marks the whole loop")
        case .weight: text = tr("⌥ resta peso", "⌥ subtracts weight")
        case .pencil, .eraser: text = tr("⇧ recta desde el último punto   ⌥ tomar color   Tab cambia entre modelo y textura", "⇧ line from last point   ⌥ pick color   Tab switches model / texture")
        case .shape, .gradient: text = tr("⇧ proporcional   ⌘ desde el centro", "⇧ constrain   ⌘ from center")
        case .select: text = tr("⇧ suma   ⌘ resta   arrastrar lo elegido lo mueve", "⇧ adds   ⌘ subtracts   drag the selection to move it")
        case .clone: text = tr("⌥ clic elige el origen", "⌥ click picks the source")
        default: text = ""
        }
        if hint.stringValue != text { hint.stringValue = text }
    }

    // MARK: Dibujo

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let commands = renderer.queue.makeCommandBuffer() else { return }
        let input = scene(size: bounds.size)
        renderer.draw(input, pass: pass, commands: commands, size: drawableSize, pixelScale: Double(drawableSize.width / max(bounds.width, 1)))
        commands.present(drawable)
        commands.commit()
    }

    func scene(size: CGSize) -> RenderInput {
        let settings = Settings.shared, project = editor.project
        var input = RenderInput(project: project, camera: camera)
        input.viewMode = editor.tool == .weight && editor.mode == .edit ? .weights : editor.viewMode
        input.pose = editor.pose
        input.frames = editor.textureFrames()
        input.shading = settings.bool("shading")
        input.brightness = settings.double("brightness") / 50
        input.toneMapping = ["none", "linear", "reinhard", "cineon", "aces_filmic", "agx", "neutral"].firstIndex(of: settings.string("tone_mapping")) ?? 0
        input.doubleSided = settings.string("render_sides") == "double"
        input.dotsBackFaces = seesBackFaces
        input.checkerboard = settings.bool("preview_checkerboard")
        input.activeBone = editor.selection.nodes.last { project[$0]?.kind == .armatureBone }
        if let hovered = editor.hovered, editor.mode != .paint, settings.bool("highlight_cubes") { input.tints[hovered] = Pixel(255, 255, 255, 26) }
        input.references = project.references
        input.overlay = overlay(size: size, pose: input.pose)
        return input
    }

    private func overlay(size: CGSize, pose: Pose?) -> Overlay {
        var overlay = Overlay()
        let settings = Settings.shared, project = editor.project, camera = camera, height = Double(size.height)
        overlay.grid(settings, cell: 16 / settings.double("edit_size"), fromBelow: camera.eye.y < 0)
        let world = project.worldMatrices(pose: pose), selected = Set(editor.selection.nodes.flatMap(project.subtree))
        let editing = Set(editor.editedMeshes + editor.editedSplines)
        let showsOutlines = editor.mode != .paint || settings.bool("outlines_in_paint_mode")
        let through = settings.bool("seethrough_outline")

        for id in project.ordered {
            guard let node = project[id], var matrix = world[id], project.isVisible(id) else { continue }
            if node.kind == .billboard { matrix = SceneCache.billboardMatrix(node, world: matrix, camera: camera) }
            let isSelected = selected.contains(id)
            if editor.mode != .paint {
                overlay.symbol(node, matrix: matrix, unit: camera.worldSize(perPointAt: matrix.translation, viewHeight: height), selected: isSelected, project: project)
            }
            let outlined = editor.viewMode == .wireframe || settings.bool("constant_outlines") || (isSelected && showsOutlines && !editing.contains(id))
            if outlined, let geometry = renderer.scene.geometry(id) ?? (node.kind.isPaintable ? SceneCache.build(node, project) : nil) {
                let color = isSelected ? (editor.mode == .paint ? Pixel(255, 255, 255, 70) : Palette.outline) : Pixel(200, 208, 220, 150)
                for (a, b) in geometry.edges {
                    if through || editor.viewMode == .wireframe { overlay.front.line(matrix.point(a), matrix.point(b), color, width: isSelected ? 1.8 : 1) }
                    else { overlay.depth.line(matrix.point(a), matrix.point(b), color, width: isSelected ? 2 : 1) }
                }
            }
        }
        for id in editor.editedMeshes { drawMesh(id, world[id]!, &overlay) }
        for id in editor.editedCubes { for side in editor.selection.sides[id] ?? [] { drawSide(id, side, world[id]!, Palette.outline, &overlay) } }
        // La jaula del elemento bajo el puntero muestra qué se puede elegir, antes de seleccionarlo.
        if drag == nil, let id = hoveredCage, !editing.contains(id), let matrix = world[id] { drawMesh(id, matrix, &overlay) }
        if drag == nil, let hoveredPart, let matrix = world[hoveredPart.id] { drawHovered(hoveredPart, matrix, &overlay) }
        if let origin = editor.measurement?.origin, let anchor = editor.measurement?.anchor, (anchor - origin).length > 1e-6 {
            overlay.front.line(origin, anchor, Pixel(255, 255, 255, 130), width: 1.4)
            overlay.front.point(origin, Pixel(255, 255, 255, 180), size: 5)
        }
        for id in editor.editedSplines { drawSpline(id, world[id]!, &overlay) }
        if editor.mode == .animate, settings.bool("motion_trails") { drawMotionTrail(&overlay) }
        if editor.mode == .animate, editor.animationOnion, !editor.isPlaying { drawOnion(&overlay) }
        if editor.mode == .edit, let id = editor.selection.active, let node = project[id], node.kind != .boundingBox, let matrix = world[id] {
            overlay.pivot(matrix, radius: camera.worldSize(perPointAt: matrix.translation, viewHeight: height) * settings.double("origin_size"))
        }
        if case .box = drag {} else if let gizmo = editor.currentGizmo() {
            var active = highlighted
            if case .transform(let session) = drag { active = session.handle }
            gizmo.draw(&overlay, camera: camera, viewHeight: height, highlighted: active)
        }
        if editor.mode == .paint, let cursor, drag == nil || isPainting { drawCursor(cursor, world, &overlay) }
        drawKnife(&overlay)
        drawLoop(&overlay)
        drawOperation(&overlay)
        if let snapStart { overlay.front.point(snapStart, Palette.highlight, size: 11) }
        return overlay
    }

    private var isPainting: Bool { if case .paint = drag { return true } else { return false } }

    private func drawMesh(_ id: NodeID, _ matrix: M4, _ overlay: inout Overlay) {
        guard let mesh = editor.project.editMesh(id) else { return }
        let part = editor.selection.mesh[id] ?? MeshSelection(), chosen = mesh.affectedVertices(part)
        let world = mesh.points.map(matrix.point), completed = mesh.completed(chosen)
        var seen = Set<Edge>()
        for face in mesh.faces {
            for edge in face.edges where seen.insert(edge).inserted {
                let selected = editor.meshMode == .edge ? part.edges.contains(edge) : completed.edges.contains(edge)
                let seam = mesh.seams[edge]
                let color = selected ? Palette.outline : seam == .divide ? Palette.seam : seam == .join ? Palette.join : Pixel(20, 24, 32, 230)
                if selected {
                    // Borde oscuro y línea clara: se distingue sobre cualquier textura. Lo de atrás se insinúa.
                    overlay.depth.line(world[edge.a], world[edge.b], Pixel(18, 14, 28, 235), width: 7)
                    overlay.depth.line(world[edge.a], world[edge.b], color, width: 4)
                    overlay.front.line(world[edge.a], world[edge.b], color.alpha(110), width: 2)
                } else { overlay.depth.line(world[edge.a], world[edge.b], color, width: seam == nil ? 1.5 : 2.5) }
            }
        }
        for i in editor.meshMode == .face ? part.faces : completed.faces where mesh.faces.indices.contains(i) && mesh.faces[i].count >= 3 {
            let face = mesh.faces[i], normal = matrix.normalMatrix.direction(mesh.normal(face)).normalizedOrZero
            fillFace(face.vertices.map { world[$0] }, normal, Palette.outline, &overlay)
        }
        if editor.meshMode == .vertex {
            for i in mesh.points.indices {
                if chosen.contains(i) { overlay.front.point(world[i], Palette.outline, size: 12) } else { overlay.depth.point(world[i], Palette.vertex, size: 8) }
            }
        } else if editor.meshMode == .face {
            for (i, face) in mesh.faces.enumerated() where face.count >= 3 {
                overlay.depth.point(matrix.point(mesh.center(face)), part.faces.contains(i) ? .white : Pixel(20, 24, 32, 230), size: part.faces.contains(i) ? 7 : 4, round: false)
            }
        }
    }

    /// Relleno de una cara elegida, apenas separado de la superficie para que no parpadee de lejos.
    private func fillFace(_ corners: [V3], _ normal: V3, _ color: Pixel, _ overlay: inout Overlay, alpha: UInt8 = 150) {
        let middle = corners.reduce(V3.zero, +) / Double(max(1, corners.count)), lift = camera.worldSize(perPointAt: middle, viewHeight: Double(bounds.height)) * 0.4
        let p = corners.map { $0 + normal * max(0.01, lift) }
        overlay.depth.triangle(p[0], p[1], p[2], color.alpha(alpha))
        if p.count == 4 { overlay.depth.triangle(p[0], p[2], p[3], color.alpha(alpha)) }
    }

    private func drawSide(_ id: NodeID, _ side: Side, _ matrix: M4, _ color: Pixel, _ overlay: inout Overlay, isHover: Bool = false) {
        guard let node = editor.project[id], let cube = node.cube else { return }
        let (a, b) = cube.inflated, axis = side.axis, u = (axis + 1) % 3, v = (axis + 2) % 3
        let corners = [(false, false), (true, false), (true, true), (false, true)].map { first, second -> V3 in
            var p = side.normal[axis] > 0 ? b : a
            p[u] = first ? b[u] : a[u]
            p[v] = second ? b[v] : a[v]
            return matrix.point(p - node.origin)
        }
        fillFace(corners, matrix.normalMatrix.direction(side.normal).normalizedOrZero, color, &overlay, alpha: isHover ? 50 : 150)
        if !isHover { overlay.front.polyline(corners, Pixel(18, 14, 28, 235), width: 7, closed: true) }
        overlay.front.polyline(corners, color, width: isHover ? 2.5 : 4, closed: true)
        if !isHover { overlay.front.point(corners.reduce(.zero, +) / 4, .white, size: 7, round: false) }
    }

    private func drawHovered(_ item: (id: NodeID, part: MeshPart), _ matrix: M4, _ overlay: inout Overlay) {
        let color = Palette.highlight
        if case .side(let side) = item.part { drawSide(item.id, side, matrix, color, &overlay, isHover: true); return }
        guard let mesh = editor.project.editMesh(item.id) else { return }
        switch item.part {
        case .vertex(let i) where mesh.points.indices.contains(i): overlay.front.point(matrix.point(mesh.points[i]), color, size: 13)
        case .edge(let edge) where edge.b < mesh.points.count: overlay.front.line(matrix.point(mesh.points[edge.a]), matrix.point(mesh.points[edge.b]), color, width: 3.5)
        case .face(let i) where mesh.faces.indices.contains(i) && mesh.faces[i].count > 2:
            fillFace(mesh.faces[i].vertices.map { matrix.point(mesh.points[$0]) }, matrix.normalMatrix.direction(mesh.normal(mesh.faces[i])).normalizedOrZero, color, &overlay, alpha: 50)
            for edge in mesh.faces[i].edges { overlay.front.line(matrix.point(mesh.points[edge.a]), matrix.point(mesh.points[edge.b]), color, width: 2.5) }
        default: break
        }
    }

    private func drawSpline(_ id: NodeID, _ matrix: M4, _ overlay: inout Overlay) {
        guard let spline = editor.project[id]?.spline else { return }
        let chosen = editor.selection.spline[id] ?? []
        overlay.front.polyline(spline.path().points.map(matrix.point), Palette.accent, width: 2)
        for (i, handle) in spline.handles.enumerated() {
            let points = (0..<3).map { matrix.point(handle[$0]) }
            overlay.front.line(points[0], points[1], Pixel(255, 255, 255, 150), width: 1.2)
            overlay.front.line(points[1], points[2], Pixel(255, 255, 255, 150), width: 1.2)
            for part in 0..<3 {
                let selected = chosen.contains(SplinePointID(handle: i, part: part))
                overlay.front.point(points[part], selected ? Palette.outline : part == 1 ? Palette.vertex : Palette.accent, size: part == 1 ? 9 : 7, round: part != 1)
            }
        }
    }

    private func drawMotionTrail(_ overlay: inout Overlay) {
        guard let animation = editor.document.activeAnimation, let id = editor.selection.nodes.last, animation.length > 0,
              animation.animator(id)?.keyframes.isEmpty == false, let node = editor.project[id] else { return }
        let steps = min(96, max(2, Int(animation.length * 24)))
        let tip = node.bone.map { V3(0, $0.length, 0) } ?? .zero
        let points = (0...steps).map { step -> V3 in
            let time = animation.length * Double(step) / Double(steps)
            return (editor.project.worldMatrices(pose: editor.project.pose(animation: animation, time: time))[id] ?? .identity).point(tip)
        }
        guard points.contains(where: { ($0 - points[0]).length > 0.01 }) else { return }
        overlay.front.polyline(points, Palette.accent.alpha(200), width: 1.6)
        for point in points { overlay.front.point(point, Palette.accent, size: 3) }
    }

    /// Siluetas de los cuadros vecinos: azul lo que pasó, naranja lo que viene.
    private func drawOnion(_ overlay: inout Overlay) {
        guard let animation = editor.document.activeAnimation else { return }
        for step in [-2, -1, 1, 2] {
            let time = editor.document.time + Double(step) * max(2 / animation.snapping, animation.length / 16)
            guard time >= 0, time <= animation.length else { continue }
            let world = editor.project.worldMatrices(pose: editor.project.pose(animation: animation, time: time))
            let color = (step < 0 ? Palette.accent : Palette.outline).alpha(abs(step) == 1 ? 130 : 60)
            for id in renderer.scene.order { if let matrix = world[id], let geometry = renderer.scene.geometry(id) { for (a, b) in geometry.edges { overlay.depth.line(matrix.point(a), matrix.point(b), color) } } }
        }
    }

    /// Contorno del pincel sobre la superficie, alineado con los píxeles.
    private func drawCursor(_ hit: Hit, _ world: [NodeID: M4], _ overlay: inout Overlay) {
        guard Settings.shared.bool("brush_cursor_3d"), let id = hit.geometry.texture, let texture = editor.project.textures.first(where: { $0.id == id }),
              let map = surfaceMap(hit), let node = editor.project[hit.node], var matrix = world[hit.node] else { return }
        if node.kind == .billboard { matrix = SceneCache.billboardMatrix(node, world: matrix, camera: camera) }
        let size = V2(Double(texture.width), Double(texture.frameHeight)), pixel = (hit.geometry.uv * size).rounded(.down)
        let brush = editor.effectiveBrush(), n = editor.tool.isBrush ? Double(max(1, brush.size)) : 1
        let low = pixel - V2(repeating: (n / 2).rounded(.down)), high = low + V2(n, n)
        let lift = hit.geometry.normal * 0.02
        func point(_ p: V2) -> V3 { matrix.point(map(p / size) + lift) }
        if brush.shape == .circle, n > 2, editor.tool.isBrush {
            overlay.front.polyline((0..<32).map { i in
                let angle = Double(i) / 32 * 2 * .pi
                return point((low + high) / 2 + V2(cos(angle), sin(angle)) * n / 2)
            }, .white, width: 1.5, closed: true)
        } else {
            overlay.front.polyline([low, V2(high.x, low.y), high, V2(low.x, high.y)].map(point), .white, width: 1.5, closed: true)
        }
    }

    /// Función de UV a posición local dentro del triángulo tocado.
    private func surfaceMap(_ hit: Hit) -> ((V2) -> V3)? {
        guard let geometry = renderer.scene.geometry(hit.node) else { return nil }
        for (key, vertices) in geometry.parts where key.texture == hit.geometry.texture {
            for i in stride(from: 0, to: vertices.count - 2, by: 3) where Int(vertices[i].face) == hit.geometry.face {
                let a = vertices[i], b = vertices[i + 1], c = vertices[i + 2]
                let e1 = b.uv - a.uv, e2 = c.uv - a.uv, det = e1.x * e2.y - e1.y * e2.x
                guard abs(det) > 1e-12 else { continue }
                let pa = a.position, pb = b.position - a.position, pc = c.position - a.position, origin = a.uv
                let map: (V2) -> V3 = { uv in
                    let d = uv - origin
                    return pa + pb * ((d.x * e2.y - d.y * e2.x) / det) + pc * ((e1.x * d.y - e1.y * d.x) / det)
                }
                let d = hit.geometry.uv - origin, s = (d.x * e2.y - d.y * e2.x) / det, t = (e1.x * d.y - e1.y * d.x) / det
                if s >= -1e-6, t >= -1e-6, s + t <= 1 + 1e-6 { return map }
            }
        }
        return nil
    }

    // MARK: Detección

    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    /// Al editar, las caras vistas desde atrás se dibujan punteadas y se pueden elegir.
    private var seesBackFaces: Bool { editor.mode == .edit && Settings.shared.bool("back_faces") }

    func pick(_ point: CGPoint, painting: Bool = false, solidOnly: Bool = false) -> Hit? {
        pick(camera.ray(at: point, in: bounds.size), painting: painting, solidOnly: solidOnly)
    }

    /// Con `solidOnly` las caras punteadas no cuentan: se ve a través de ellas.
    func pick(_ ray: Ray, painting: Bool = false, solidOnly: Bool = false) -> Hit? {
        let project = editor.project, world = project.worldMatrices(pose: editor.pose)
        renderer.scene.update(project)
        let takesBack = Settings.shared.string("render_sides") == "double" || (seesBackFaces && !painting && !solidOnly)
        // Una textura puede pedir verse de los dos lados por su cuenta.
        let doubled = Set(project.textures.filter { $0.sides == .double }.map(\.id))
        let throughTransparent = Settings.shared.bool("paint_through_transparency")
        var best: Hit?, nearest = Double.infinity
        for id in renderer.scene.order {
            guard let node = project[id], var matrix = world[id], let geometry = renderer.scene.geometry(id), !(painting && project.isLocked(id)) else { continue }
            if node.kind == .billboard { matrix = SceneCache.billboardMatrix(node, world: matrix, camera: camera) }
            let local = ray.transformed(by: matrix.inverse)
            let anySide = takesBack || node.kind == .billboard
            let hit = geometry.hit(local, frontOnly: !anySide && doubled.isEmpty) { candidate in
                if candidate.isBack, !anySide, !(candidate.texture.map(doubled.contains) ?? false) { return false }
                guard painting, throughTransparent, editor.tool != .pencil, let texture = project.textures.first(where: { $0.id == candidate.texture }) else { return true }
                return texture.bitmap[Int(candidate.uv.x * Double(texture.width)), Int(candidate.uv.y * Double(texture.frameHeight))].w > 0
            }
            guard let hit else { continue }
            let position = matrix.point(local.at(hit.distance)), distance = simd_dot(position - ray.origin, ray.direction)
            if distance < nearest { nearest = distance; best = Hit(node: id, geometry: hit, world: position) }
        }
        return best
    }

    /// Elemento sin superficie más cercano al puntero: localizadores, huesos, cajas y objetos nulos.
    private func pickSymbol(_ point: CGPoint) -> NodeID? {
        let project = editor.project, world = project.worldMatrices(pose: editor.pose)
        var best: (NodeID, Double)?
        for id in project.ordered {
            guard let node = project[id], let matrix = world[id], !node.kind.isPaintable, node.kind != .group, node.kind != .armature, project.isVisible(id) else { continue }
            var segments: [(V3, V3)] = [(matrix.translation, matrix.translation)]
            if let bone = node.bone {
                let tail = node.children.compactMap { project[$0] }.first { $0.bone?.connected == true }?.origin ?? V3(0, bone.length, 0)
                segments = [(matrix.translation, matrix.point(tail))]
            }
            if let box = node.box {
                let c = (0..<8).map { matrix.point(V3($0 & 1 == 0 ? box.from.x : box.to.x, $0 & 2 == 0 ? box.from.y : box.to.y, $0 & 4 == 0 ? box.from.z : box.to.z)) }
                segments = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)].map { (c[$0.0], c[$0.1]) }
            }
            for (a, b) in segments {
                guard let p = camera.screen(a, in: bounds.size), let q = camera.screen(b, in: bounds.size) else { continue }
                let distance = Gizmo.distance(point, p, q)
                if distance < best?.1 ?? 10 { best = (id, distance) }
            }
        }
        return best?.0
    }

    func isVisible(_ position: V3) -> Bool {
        guard editor.viewMode != .wireframe, let screen = camera.screen(position, in: bounds.size), let hit = pick(screen, solidOnly: true) else { return true }
        return (hit.world - camera.eye).length > (position - camera.eye).length * 0.995 - 0.05
    }

    enum MeshPart: Equatable { case vertex(Int), edge(Edge), face(Int), side(Side) }

    /// Mallas donde se puede elegir una parte: las que se editan y la que está bajo el puntero.
    /// Así un solo clic alcanza aunque la malla no estuviera seleccionada.
    func hasParts(_ id: NodeID) -> Bool { editor.project[id]?.mesh != nil || editor.project[id]?.cube != nil }

    func partSources(_ point: CGPoint) -> [NodeID] {
        var result = editor.editedMeshes
        if let node = pick(point)?.node, !result.contains(node), hasParts(node), !editor.project.isLocked(node) { result.append(node) }
        if result.isEmpty { result = renderer.scene.order.filter { hasParts($0) && !editor.project.isLocked($0) && editor.project.isVisible($0) } }
        return result
    }

    /// Parte bajo el puntero, también en elementos sin seleccionar.
    func pickAnyPart(_ point: CGPoint) -> (id: NodeID, part: MeshPart)? {
        if editor.meshMode == .face {
            guard let hit = pick(point), let node = editor.project[hit.node], !editor.project.isLocked(hit.node) else { return nil }
            if node.mesh != nil { return (hit.node, .face(hit.geometry.face)) }
            return node.cube != nil ? Side(rawValue: hit.geometry.face).map { (hit.node, .side($0)) } : nil
        }
        return pickPart(point, among: partSources(point)) ?? nearestPart(point)
    }

    /// Sin nada justo debajo, el vértice o la arista más cercanos de la cara tocada: no hace falta apuntar fino.
    func nearestPart(_ point: CGPoint, mode: MeshMode? = nil) -> (id: NodeID, part: MeshPart)? {
        guard let hit = pick(point), hasParts(hit.node), !editor.project.isLocked(hit.node), let mesh = editor.project.editMesh(hit.node) else { return nil }
        let matrix = editor.project.worldMatrix(hit.node), isCube = editor.project[hit.node]?.cube != nil
        let index = isCube ? Side(rawValue: hit.geometry.face).flatMap { mesh.selecting(sides: [$0]).faces.first } : hit.geometry.face
        guard let index, mesh.faces.indices.contains(index) else { return nil }
        func screen(_ i: Int) -> CGPoint { camera.screen(matrix.point(mesh.points[i]), in: bounds.size) ?? CGPoint(x: CGFloat.infinity, y: .infinity) }
        let face = mesh.faces[index]
        if (mode ?? editor.meshMode) == .vertex { return face.vertices.min { hypot(screen($0).x - point.x, screen($0).y - point.y) < hypot(screen($1).x - point.x, screen($1).y - point.y) }.map { (hit.node, .vertex($0)) } }
        return face.edges.min { Gizmo.distance(point, screen($0.a), screen($0.b)) < Gizmo.distance(point, screen($1.a), screen($1.b)) }.map { (hit.node, .edge($0)) }
    }

    func pickPart(_ point: CGPoint, mode: MeshMode? = nil, among sources: [NodeID]? = nil, tolerance: Double? = nil) -> (id: NodeID, part: MeshPart)? {
        let tolerance = tolerance ?? Settings.shared.double("selection_tolerance") + 2, ray = camera.ray(at: point, in: bounds.size)
        var candidates: [(NodeID, MeshPart, V3, Double)] = []
        for id in sources ?? editor.editedMeshes {
            let mesh = editor.project.editMesh(id)!, matrix = editor.project.worldMatrix(id), world = mesh.points.map(matrix.point)
            let screen = world.map { camera.screen($0, in: bounds.size) }
            switch mode ?? editor.meshMode {
            case .vertex:
                for i in world.indices {
                    guard let p = screen[i] else { continue }
                    let distance = Double(hypot(p.x - point.x, p.y - point.y))
                    if distance < tolerance { candidates.append((id, .vertex(i), world[i], distance)) }
                }
            case .edge:
                for edge in mesh.edgeFaces.keys {
                    guard let a = screen[edge.a], let b = screen[edge.b] else { continue }
                    let distance = Gizmo.distance(point, a, b)
                    guard distance < tolerance else { continue }
                    // Se mira si está a la vista el punto de la arista más cercano al puntero, no su mitad.
                    let start = world[edge.a], along = world[edge.b] - start
                    candidates.append((id, .edge(edge), start + along * clamp(ray.closestParameter(onLine: start, axis: along) ?? 0.5, 0.03, 0.97), distance))
                }
            default: break
            }
        }
        if (mode ?? editor.meshMode) == .face {
            guard let hit = pick(point), editor.editedMeshes.contains(hit.node) else { return nil }
            return (hit.node, .face(hit.geometry.face))
        }
        let sorted = candidates.sorted { $0.3 < $1.3 }
        // Lo que queda detrás del modelo no se elige: no se vería qué quedó seleccionado.
        return sorted.prefix(24).first { isVisible($0.2) }.map { ($0.0, $0.1) }
    }

    // MARK: Navegación

    /// Qué movimiento de cámara corresponde a un botón, según el estilo elegido.
    private func navigation(button: Int, flags: NSEvent.ModifierFlags) -> Drag? {
        let shift = flags.contains(.shift), option = flags.contains(.option), command = flags.contains(.command) || flags.contains(.control)
        if button == 0, option, Settings.shared.bool("emulate_middle_button") { return shift ? .pan : command ? .zoom : .orbit }
        switch Settings.shared.string("navigation_style") {
        case "blockbench": return button == 1 ? .pan : button == 2 ? .orbit : nil
        case "blender": return button == 2 ? (shift ? .pan : command ? .zoom : .orbit) : nil
        case "maya":
            guard option else { return nil }
            return button == 0 ? .orbit : button == 2 ? .pan : .zoom
        default: return button == 2 ? (shift ? .pan : command ? .zoom : .orbit) : button == 1 ? .look : nil
        }
    }

    private func navigate(_ movement: Drag, dx: Double, dy: Double) {
        let settings = Settings.shared, speed = settings.double("viewport_rotate_speed") / 100 * 0.4
        let vertical = settings.bool("invert_orbit_y") ? -dy : dy
        switch movement {
        case .orbit: camera.orbit(dx: dx * speed, dy: vertical * speed)
        case .look: camera.look(dx: dx * speed * 0.6, dy: vertical * speed * 0.6)
        case .pan: camera.pan(dx: dx, dy: dy, viewHeight: Double(bounds.height))
        case .zoom: camera.zoom(exp(dy * 0.008 * settings.double("viewport_zoom_speed") / 100), limit: settings.double("maximum_zoom_distance"))
        default: break
        }
    }

    func animateCamera(to target: Camera) {
        transition = (camera, target, CACurrentMediaTime())
        transitionTimer?.invalidate()
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] timer in
            guard let self, let transition else { timer.invalidate(); return }
            let t = min(1, (CACurrentMediaTime() - transition.start) / 0.18)
            camera = Camera.interpolate(transition.from, transition.to, t)
            if t >= 1 { self.transition = nil; timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
    }

    override func scrollWheel(with event: NSEvent) {
        let settings = Settings.shared, point = location(event)
        if case .look = drag {
            let factor = event.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1
            settings.set("freelook_speed", .number((settings.double("freelook_speed") * factor).rounded()))
            editor.status(tr("Velocidad: \(settings.int("freelook_speed")) %", "Speed: \(settings.int("freelook_speed")) %"))
            return
        }
        let limit = settings.double("maximum_zoom_distance"), speed = settings.double("viewport_zoom_speed") / 100
        let ray = camera.ray(at: point, in: bounds.size)
        guard event.hasPreciseScrollingDeltas, event.phase != [] || event.momentumPhase != [] else {
            // Rueda de mouse: un paso por muesca, hacia el puntero.
            let steps = event.scrollingDeltaY == 0 ? 0 : event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) / 10 : Double(event.scrollingDeltaY)
            camera.zoom(pow(0.9, clamp(steps, -5, 5) * speed), toward: ray, limit: limit)
            return
        }
        let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
        let action = event.modifierFlags.contains(.command) ? "zoom" : event.modifierFlags.contains(.shift) ? "pan" : settings.string("trackpad_scroll")
        switch action {
        case "pan": camera.pan(dx: dx, dy: dy, viewHeight: Double(bounds.height))
        case "zoom": camera.zoom(exp(-dy * 0.008 * speed), toward: ray, limit: limit)
        default: navigate(.orbit, dx: dx, dy: dy)
        }
    }

    override func magnify(with event: NSEvent) {
        camera.zoom(1 / max(0.2, 1 + Double(event.magnification)), toward: camera.ray(at: location(event), in: bounds.size),
                           limit: Settings.shared.double("maximum_zoom_distance"))
    }

    // MARK: Vuelo libre

    private func startFlying() {
        lastTick = CACurrentMediaTime()
        flyTimer?.invalidate()
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in self?.fly() }
        RunLoop.main.add(timer, forMode: .common)
        flyTimer = timer
    }

    private func fly() {
        let now = CACurrentMediaTime(), elapsed = min(0.05, now - lastTick)
        lastTick = now
        var direction = V3.zero
        for (key, vector) in [("w", V3(0, 0, 1)), ("s", V3(0, 0, -1)), ("a", V3(-1, 0, 0)), ("d", V3(1, 0, 0)), ("e", V3(0, 1, 0)), ("q", V3(0, -1, 0))]
        where pressedKeys.contains(key) { direction += vector }
        guard direction != .zero else { return }
        var speed = Settings.shared.double("freelook_speed") * 0.6
        if NSEvent.modifierFlags.contains(.shift) { speed *= 3 }
        if NSEvent.modifierFlags.contains(.option) { speed /= 3 }
        camera.fly(simd_normalize(direction) * speed * elapsed)
    }

    /// Devuelve true si la tecla era para volar.
    func handleFlyKey(_ event: NSEvent, down: Bool) -> Bool {
        guard case .look = drag, let key = event.charactersIgnoringModifiers?.lowercased(), ["w", "a", "s", "d", "q", "e"].contains(key) else { return false }
        if down { pressedKeys.insert(key); dragged = true } else { pressedKeys.remove(key) }
        return true
    }

    override func keyUp(with event: NSEvent) { if !handleFlyKey(event, down: false) { super.keyUp(with: event) } }

    override func keyDown(with event: NSEvent) {
        if handleFlyKey(event, down: true) { return }
        if handleToolKey(event) { return }
        if event.keyCode == 53 { cancelInteraction(); return }
        if !Actions.handle(event, editor) { super.keyDown(with: event) }
    }

    override func resetCursorRects() {
        if editor.mode == .edit, [.knife, .loopCut, .seam, .vertexSnap].contains(editor.tool) { addCursorRect(bounds, cursor: .crosshair) }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        editor.hovered = nil
        (hoveredPart, hoveredCage, knifeHover, loopHover) = (nil, nil, nil, nil)
        if drag == nil { editor.measurement = nil }
        cursor = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        if editor.mode == .paint {
            cursor = pick(point, painting: true)
            needsDisplay = true
            return
        }
        if editor.mode == .edit, editor.tool == .knife || editor.tool == .loopCut {
            (editor.hovered, hoveredPart) = (nil, nil)
            if editor.tool == .knife { hoverKnife(point, event.modifierFlags) } else { hoverLoop(point, event.modifierFlags) }
            return
        }
        let handle = editor.currentGizmo()?.hit(point, camera: camera, size: bounds.size)
        if handle != highlighted { highlighted = handle; needsDisplay = true }
        let picksParts = editor.mode == .edit && editor.meshMode != .object
        editor.hovered = handle == nil && !picksParts ? pick(point)?.node : nil
        // En mallas enormes buscar la arista más cercana en cada movimiento costaría demasiado.
        let isHuge = partSources(point).contains { (editor.project[$0]?.mesh?.points.count ?? 0) > 6000 }
        let part = handle == nil && picksParts && !isHuge && editor.tool != .weight ? pickAnyPart(point) : nil
        let cage = picksParts && !isHuge ? pick(point).map(\.node).flatMap { hasParts($0) && !editor.project.isLocked($0) ? $0 : nil } ?? part?.id : nil
        if part?.id != hoveredPart?.id || part?.part != hoveredPart?.part || cage != hoveredCage { (hoveredPart, hoveredCage) = (part, cage); needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) { press(event, button: 0) }
    override func rightMouseDown(with event: NSEvent) { press(event, button: 1) }
    override func otherMouseDown(with event: NSEvent) { press(event, button: event.buttonNumber) }
    override func mouseDragged(with event: NSEvent) { dragTo(event) }
    override func rightMouseDragged(with event: NSEvent) { dragTo(event) }
    override func otherMouseDragged(with event: NSEvent) { dragTo(event) }
    override func mouseUp(with event: NSEvent) { release(event, button: 0) }
    override func rightMouseUp(with event: NSEvent) { release(event, button: 1) }
    override func otherMouseUp(with event: NSEvent) { release(event, button: event.buttonNumber) }

    private func press(_ event: NSEvent, button: Int) {
        window?.makeFirstResponder(self)
        guard drag == nil else { return }
        if editor.viewport !== self { editor.viewport = self; editor.redraw() }
        let point = location(event), flags = event.modifierFlags, isStylus = event.subtype == .tabletPoint || !Settings.shared.bool("paint_with_stylus_only")
        (pressPoint, dragged) = (point, false)

        // Con el botón derecho sobre el modelo se pinta; fuera de él se navega.
        if editor.mode == .paint, button < 2, isStylus, !(button == 0 && navigation(button: 0, flags: flags) != nil), let hit = pick(point, painting: true),
           hit.geometry.texture != nil, editor.tool != .pan {
            beginPainting(hit, point, secondary: button == 1, flags: flags)
            return
        }
        if let movement = navigation(button: button, flags: flags) {
            drag = movement
            if case .look = movement { startFlying() }
            return
        }
        guard button == 0 else { return }
        if editor.mode == .edit {
            switch editor.tool {
            case .knife: drag = .knife(knifeTarget(point, flags)); return
            case .loopCut:
                guard let target = loopTarget(point, flags) else { break }
                drag = .loop(target)
                hoverLoop(point, flags, locked: target)
                return
            case .extrude, .inset: if beginOperation(point, event) { return }
            case .seam: applySeam(point, flags); return
            case .vertexSnap: snapVertex(point); return
            case .weight:
                editor.document.begin(editor.tool.title)
                drag = .weight
                paintWeights(point, flags)
                return
            default: break
            }
        }
        if let gizmo = editor.currentGizmo(), let handle = gizmo.hit(point, camera: camera, size: bounds.size) {
            drag = .transform(TransformSession(editor: editor, gizmo: gizmo, handle: handle, point: point, camera: camera, size: bounds.size))
            return
        }
        let blockbench = Settings.shared.string("navigation_style") == "blockbench"
        drag = blockbench && !flags.contains(.command) && pick(point) == nil ? .orbit : .box(point)
    }

    private func dragTo(_ event: NSEvent) {
        let point = location(event), dx = Double(event.deltaX), dy = Double(event.deltaY)
        if hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 3 { dragged = true }
        switch drag {
        case .knife: hoverKnife(point, event.modifierFlags)
        case .loop(let target): if dragged { hoverLoop(point, event.modifierFlags, locked: target) }
        case .operation(let session, _): if dragged { session.update(to: point, flags: event.modifierFlags, camera: camera, size: bounds.size) }
        case .transform(let session): session.update(to: point, flags: event.modifierFlags, camera: camera, size: bounds.size)
        case .box(let start):
            guard dragged else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionBox.isHidden = false
            selectionBox.path = CGPath(rect: CGRect(x: min(start.x, point.x), y: bounds.height - max(start.y, point.y),
                                                    width: abs(start.x - point.x), height: abs(start.y - point.y)), transform: nil)
            CATransaction.commit()
        case .paint: paint(to: point, event)
        case .weight: paintWeights(point, event.modifierFlags)
        case .some(let movement): navigate(movement, dx: dx, dy: dy)
        case nil: break
        }
    }

    private func release(_ event: NSEvent, button: Int) {
        let point = location(event), finished = drag
        drag = nil
        switch finished {
        case .knife(let start):
            if dragged { dragKnife(from: start, to: knifeTarget(point, event.modifierFlags)) } else { clickKnife(start) }
            knifeHover = nil
            editor.measurement = nil
        case .loop(let target):
            let chosen = dragged ? loopTarget(point, event.modifierFlags, locked: target) ?? target : target
            loopHover = nil
            editor.measurement = nil
            Prompts.loopCut(editor, at: chosen)
        case .operation(let session, let wasChosen):
            if dragged { session.finish() } else {
                session.cancel()
                if wasChosen { click(point, event) }
            }
        case .transform(let session):
            if dragged { session.finish() } else {
                // Sin arrastrar, el clic es para lo que hay debajo de la manija.
                session.cancel()
                if pickAnyPart(point) != nil || pick(point) != nil { click(point, event) }
            }
        case .box(let start):
            selectionBox.isHidden = true
            if dragged { selectBox(start, point, event.modifierFlags) } else { click(point, event) }
        case .paint:
            for session in paintSessions.values { session.end() }
            let changed = paintSessions.values.contains(where: \.changesPixels)
            paintSessions = [:]
            lastFace = [:]
            if editor.document.isEditing { changed ? editor.document.commit() : editor.document.cancel() }
        case .weight: editor.document.commit()
        case .look:
            flyTimer?.invalidate()
            pressedKeys = []
            if !dragged { showMenu(event, point) }
        case .pan where button == 1 && !dragged: showMenu(event, point)
        default: break
        }
        needsDisplay = true
    }

    /// Abandona lo que esté en curso, como al apretar Escape.
    func cancelInteraction() {
        hoveredPart = nil
        editor.measurement = nil
        if case .transform(let session) = drag { session.cancel() }
        if case .operation(let session, _) = drag { session.cancel() }
        if case .paint = drag { paintSessions.values.forEach { $0.end() }; editor.document.cancel() }
        if case .weight = drag { editor.document.cancel() }
        drag = nil
        paintSessions = [:]
        (knifeHover, loopHover) = (nil, nil)
        snapStart = nil
        selectionBox.isHidden = true
        flyTimer?.invalidate()
        needsDisplay = true
    }

    private func showMenu(_ event: NSEvent, _ point: CGPoint) {
        if let id = pick(point)?.node ?? pickSymbol(point), !editor.selection.nodes.contains(id), editor.mode != .paint { editor.select(id) }
        NSMenu.popUpContextMenu(Menus.context(editor), with: event, for: self)
    }

    // MARK: Selección

    func click(_ point: CGPoint, _ event: NSEvent) {
        let extending = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        if !editor.editedSplines.isEmpty, clickSpline(point, extending) { return }
        let editsParts = editor.mode == .edit && editor.meshMode != .object
        if editsParts, let (id, part) = pickAnyPart(point) {
            let loop = event.modifierFlags.contains(.option)
            hoveredPart = nil
            editor.document.select { selection in
                if extending { if !selection.nodes.contains(id) { selection.nodes.append(id) } } else if !selection.nodes.contains(id) { selection.nodes = [id]; selection.spline = [:] }
                if case .side(let side) = part {
                    if !extending { selection.sides = [:]; selection.mesh = [:] }
                    selection.sides[id, default: []].formSymmetricDifference([side])
                    return
                }
                guard let mesh = editor.project.editMesh(id) else { return }
                var current = selection.mesh[id] ?? MeshSelection()
                if !extending { selection.mesh = [:]; selection.sides = [:]; current = MeshSelection() }
                switch part {
                case .side: break
                case .vertex(let i):
                    if extending, current.vertices.contains(i) { current.vertices.remove(i) } else { current.vertices.insert(i) }
                    current = MeshSelection(vertices: current.vertices)
                case .edge(let edge):
                    let group = loop ? mesh.edgeLoop(edge) : [edge]
                    if extending, current.edges.contains(edge) { current.edges.subtract(group) } else { current.edges.formUnion(group) }
                    current = MeshSelection(vertices: Set(current.edges.flatMap { [$0.a, $0.b] }), edges: current.edges)
                case .face(let i):
                    let group = loop ? Set(mesh.loop(from: mesh.faces[i].edges[0]).faces) : [i]
                    current = mesh.selecting(faces: extending && current.faces.contains(i) ? current.faces.subtracting(group) : current.faces.union(group))
                }
                selection.mesh[id] = current
            }
            if case .side = part {
                // El lado elegido queda marcado también en el editor UV.
                editor.uvSelection = Set((editor.selection.sides[id] ?? []).flatMap { editor.uvContour(UVFaceID(node: id, face: $0.rawValue)).map(\.id) })
            }
            return
        }
        let hit = pickSymbol(point) ?? pick(point)?.node
        if let hit, editor.project.isLocked(hit) { return }
        var target = hit
        if editor.mode == .animate, let id = hit {
            // Al animar se elige el grupo o hueso que mueve al elemento.
            var current: NodeID? = id
            while let next = current, editor.project[next]?.kind.canAnimate != true { current = editor.project[next]?.parent }
            target = current ?? hit
        }
        if event.clickCount == 2, let id = hit, editor.meshMode == .object {
            if Settings.shared.bool("double_click_switch_tools") { editor.swapTools(); return }
            target = editor.project[id]?.parent ?? hit
        }
        if target == nil, extending || !Settings.shared.bool("canvas_unselect") { return }
        // En los modos de partes, el primer clic en el vacío suelta las partes y el segundo, el elemento.
        if target == nil, editsParts, editor.selection.mesh.values.contains(where: { !$0.isEmpty }) || editor.selection.sides.values.contains(where: { !$0.isEmpty }) {
            editor.document.select { $0.mesh = [:]; $0.sides = [:] }
            return
        }
        editor.select(target, extending: extending)
    }

    private func clickSpline(_ point: CGPoint, _ extending: Bool) -> Bool {
        var best: (NodeID, SplinePointID, Double)?
        for id in editor.editedSplines {
            let matrix = editor.project.worldMatrix(id)
            for (i, handle) in editor.project[id]!.spline!.handles.enumerated() {
                for part in 0..<3 {
                    guard let p = camera.screen(matrix.point(handle[part]), in: bounds.size) else { continue }
                    let distance = Double(hypot(p.x - point.x, p.y - point.y))
                    if distance < best?.2 ?? 11 { best = (id, SplinePointID(handle: i, part: part), distance) }
                }
            }
        }
        guard let (id, target, _) = best else { return false }
        editor.document.select { selection in
            if !extending { selection.spline = [:] }
            if extending, selection.spline[id]?.contains(target) == true { selection.spline[id]!.remove(target) } else { selection.spline[id, default: []].insert(target) }
        }
        return true
    }

    private func selectBox(_ a: CGPoint, _ b: CGPoint, _ flags: NSEvent.ModifierFlags) {
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let extending = flags.contains(.shift) || flags.contains(.command), project = editor.project
        func inside(_ p: V3) -> Bool { camera.screen(p, in: bounds.size).map(rect.contains) ?? false }
        editor.document.select { selection in
            if editor.mode == .edit, editor.meshMode != .object {
                // Sin nada seleccionado, el recuadro busca partes en todo lo que está a la vista.
                let chosen = selection.nodes.filter { hasParts($0) || project[$0]?.spline != nil }
                let targets = chosen.isEmpty ? renderer.scene.order.filter { (hasParts($0) || project[$0]?.spline != nil) && !project.isLocked($0) && project.isVisible($0) } : chosen
                defer { if chosen.isEmpty { selection.nodes = targets.filter { selection.mesh[$0]?.isEmpty == false || selection.sides[$0]?.isEmpty == false || selection.spline[$0]?.isEmpty == false } } }
                for id in targets where editor.meshMode == .face && project[id]?.cube != nil {
                    let mesh = project.editMesh(id)!, matrix = project.worldMatrix(id)
                    let found = Side.allCases.filter { side in mesh.selecting(sides: [side]).faces.contains { let center = matrix.point(mesh.center(mesh.faces[$0])); return inside(center) && isVisible(center) } }
                    selection.sides[id] = Set(found).union(extending ? selection.sides[id] ?? [] : [])
                }
                for id in targets where project[id]?.mesh != nil || (editor.meshMode != .face && project[id]?.cube != nil) {
                    let mesh = project.editMesh(id)!, matrix = project.worldMatrix(id)
                    let found = Set(mesh.points.indices.filter { inside(matrix.point(mesh.points[$0])) && (editor.viewMode == .wireframe || isVisible(matrix.point(mesh.points[$0]))) })
                    var result = mesh.completed(found.union(extending ? mesh.affectedVertices(selection.mesh[id] ?? MeshSelection()) : []))
                    if editor.meshMode == .face {
                        let faces = Set(mesh.faces.indices.filter { mesh.faces[$0].count > 2 && inside(matrix.point(mesh.center(mesh.faces[$0]))) && isVisible(matrix.point(mesh.center(mesh.faces[$0]))) })
                        result = mesh.selecting(faces: faces.union(extending ? selection.mesh[id]?.faces ?? [] : []))
                    }
                    selection.mesh[id] = result
                }
                for id in targets where project[id]?.spline != nil {
                    let matrix = project.worldMatrix(id)
                    let found = project[id]!.spline!.handles.enumerated().flatMap { i, handle in (0..<3).filter { inside(matrix.point(handle[$0])) }.map { SplinePointID(handle: i, part: $0) } }
                    selection.spline[id] = Set(found).union(extending ? selection.spline[id] ?? [] : [])
                }
                return
            }
            let world = project.worldMatrices(pose: editor.pose)
            let found = project.ordered.filter { id in
                guard let node = project[id], let matrix = world[id], node.kind != .group, node.kind != .armature, project.isVisible(id), !project.isLocked(id) else { return false }
                if node.localPoints.contains(where: { inside(matrix.point($0)) }) { return true }
                // Una caja chica dentro de una cara grande también la elige.
                return (renderer.scene.geometry(id)?.edges ?? []).contains { edge in
                    guard let p = camera.screen(matrix.point(edge.0), in: bounds.size), let q = camera.screen(matrix.point(edge.1), in: bounds.size) else { return false }
                    return ViewportView.crosses(rect, p, q)
                }
            }
            selection.nodes = extending ? selection.nodes + found.filter { !selection.nodes.contains($0) } : found
        }
    }

    private static func crosses(_ rect: CGRect, _ a: CGPoint, _ b: CGPoint) -> Bool {
        var t0 = 0.0, t1 = 1.0
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        for (p, q) in [(-dx, Double(a.x - rect.minX)), (dx, Double(rect.maxX - a.x)), (-dy, Double(a.y - rect.minY)), (dy, Double(rect.maxY - a.y))] {
            if p == 0 { if q < 0 { return false }; continue }
            if p < 0 { t0 = max(t0, q / p) } else { t1 = min(t1, q / p) }
            if t0 > t1 { return false }
        }
        return true
    }

    // MARK: Pintar sobre el modelo

    private func beginPainting(_ hit: Hit, _ point: CGPoint, secondary: Bool, flags: NSEvent.ModifierFlags) {
        drag = .paint
        paintsSecondary = secondary
        lastPaintPoint = point
        cursor = hit
        if editor.selection.texture != hit.geometry.texture { editor.document.select { $0.texture = hit.geometry.texture } }
        apply(hit, mirrored: false, pressure: 1, flags: flags)
        if editor.mirrorPaint { paintMirrored(point, pressure: 1, flags: flags) }
    }

    private func paint(to point: CGPoint, _ event: NSEvent) {
        // Muestrea el recorrido para que un movimiento rápido no salte caras.
        let distance = hypot(point.x - lastPaintPoint.x, point.y - lastPaintPoint.y), steps = max(1, Int(distance / 4))
        let start = lastPaintPoint, pressure = event.subtype == .tabletPoint ? Double(event.pressure) : 1
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), sample = CGPoint(x: start.x + (point.x - start.x) * t, y: start.y + (point.y - start.y) * t)
            if let hit = pick(sample, painting: true) {
                cursor = hit
                apply(hit, mirrored: false, pressure: pressure, flags: event.modifierFlags)
            } else { lastFace[false] = nil }
            if editor.mirrorPaint { paintMirrored(sample, pressure: pressure, flags: event.modifierFlags) }
        }
        lastPaintPoint = point
    }

    /// Lanza el mismo rayo espejado en X: pinta la parte simétrica aunque use otra zona de la textura.
    private func paintMirrored(_ point: CGPoint, pressure: Double, flags: NSEvent.ModifierFlags) {
        var ray = camera.ray(at: point, in: bounds.size)
        ray.origin.x *= -1
        ray.direction.x *= -1
        if let hit = pick(ray, painting: true) { apply(hit, mirrored: true, pressure: pressure, flags: flags) } else { lastFace[true] = nil }
    }

    private func apply(_ hit: Hit, mirrored: Bool, pressure: Double, flags: NSEvent.ModifierFlags) {
        guard let id = hit.geometry.texture, let texture = editor.project.textures.first(where: { $0.id == id }) else { return }
        let size = V2(Double(texture.width), Double(texture.frameHeight)), frame = editor.textureFrames()[id]?.current ?? 0
        let uv = hit.geometry.uv * size
        let pixel = PixelPoint(Int(clamp(uv.x, 0, size.x - 1)), Int(clamp(uv.y, 0, size.y - 1)) + frame * texture.frameHeight)
        let face = FaceID(node: hit.node, face: hit.geometry.face), key = "\(id)\(mirrored)"
        if let session = paintSessions[key] {
            if lastFace[mirrored] != face {
                session.lift()
                session.clip.contains = region(hit, texture, frame)
            }
            session.move(to: pixel, pressure: pressure, flags: flags)
        } else {
            let clip = PaintClip()
            clip.contains = region(hit, texture, frame)
            paintSessions[key] = PaintSession(editor: editor, texture: id, at: pixel, secondary: paintsSecondary, flags: flags, clip: clip)
        }
        lastFace[mirrored] = face
    }

    /// Píxeles que pertenecen a la cara tocada, o a todo el elemento al rellenarlo.
    private func region(_ hit: Hit, _ texture: Texture, _ frame: Int) -> ((Int, Int) -> Bool)? {
        let fillsFace = editor.tool == .fill && (editor.fillMode == .face || editor.fillMode == .element)
        guard fillsFace || Settings.shared.bool("paint_side_restrict"), let geometry = renderer.scene.geometry(hit.node) else { return nil }
        let wholeElement = editor.tool == .fill && editor.fillMode == .element
        let size = V2(Double(texture.width), Double(texture.frameHeight)), offset = frame * texture.frameHeight
        var triangles: [(V2, V2, V2)] = []
        for (key, vertices) in geometry.parts where key.texture == texture.id {
            for i in stride(from: 0, to: vertices.count - 2, by: 3) where wholeElement || Int(vertices[i].face) == hit.geometry.face {
                triangles.append((vertices[i].uv * size, vertices[i + 1].uv * size, vertices[i + 2].uv * size))
            }
        }
        return { x, y in
            let p = V2(Double(x) + 0.5, Double(y - offset) + 0.5)
            return triangles.contains { a, b, c in
                let area = cross2(a, b, c), sign = area < 0 ? -1.0 : 1.0
                // Medio píxel de margen: los bordes en diagonal también se pintan.
                func inside(_ u: V2, _ v: V2) -> Bool { cross2(u, v, p) * sign >= -0.5 * max(abs(v.x - u.x), abs(v.y - u.y)) - 1e-6 }
                return inside(a, b) && inside(b, c) && inside(c, a)
            }
        }
    }

    // MARK: Herramientas de malla

    private func applySeam(_ point: CGPoint, _ flags: NSEvent.ModifierFlags) {
        guard let (id, part) = pickPart(point, mode: .edge, among: partSources(point)), case .edge(let edge) = part else { return }
        let edges = flags.contains(.option) ? editor.project.editMesh(id)!.edgeLoop(edge) : [edge]
        let kind = editor.seamKind, current = editor.project.editMesh(id)!.seams[edge]
        editor.performOnParts(editor.tool.title, [id]) { project, _ in
            project.edit(id) { node in for item in edges { node.mesh!.seams[item] = current == kind ? nil : kind } }
        }
    }

    private func snapVertex(_ point: CGPoint) {
        var best: (V3, Double)?
        let project = editor.project
        for id in project.ordered {
            guard let node = project[id], node.kind.isPaintable, project.isVisible(id) else { continue }
            let matrix = project.worldMatrix(id)
            for local in node.localPoints {
                let world = matrix.point(local)
                guard let p = camera.screen(world, in: bounds.size) else { continue }
                let distance = Double(hypot(p.x - point.x, p.y - point.y))
                if distance < best?.1 ?? 14, isVisible(world) { best = (world, distance) }
            }
        }
        guard let target = best?.0 else { return }
        guard let start = snapStart else {
            snapStart = target
            editor.status(tr("Ahora haz clic en el vértice de destino", "Now click the target vertex"))
            needsDisplay = true
            return
        }
        snapStart = nil
        let nodes = editor.gizmoNodes
        editor.document.perform(editor.tool.title) { project, _ in project.translate(nodes, by: target - start) }
    }

    private func paintWeights(_ point: CGPoint, _ flags: NSEvent.ModifierFlags) {
        guard let bone = editor.selection.nodes.last(where: { editor.project[$0]?.kind == .armatureBone }), let armature = editor.project.armature(of: bone) else {
            editor.status(tr("Selecciona un hueso para pintar sus pesos", "Select a bone to paint its weights"))
            return
        }
        let project = editor.project, radius = editor.weightSize
        let subtracts = editor.weightSubtracts != flags.contains(.option)
        var changes: [String: Double] = [:]
        for id in project.subtree(armature) {
            guard let mesh = project[id]?.mesh else { continue }
            let matrix = project.worldMatrix(id)
            for i in mesh.points.indices {
                let world = matrix.point(mesh.points[i])
                guard let p = camera.screen(world, in: bounds.size) else { continue }
                let distance = Double(hypot(p.x - point.x, p.y - point.y))
                guard distance < radius, editor.weightXray || isVisible(world) else { continue }
                let key = Bone.weightKey(mesh: id, vertex: mesh.keys[i]), old = project[bone]!.bone!.weights[key] ?? 0
                changes[key] = clamp(old + (subtracts ? -1 : 1) * editor.weightStrength * 0.2 * (1 - distance / radius), 0, 1)
            }
        }
        guard !changes.isEmpty else { return }
        editor.document.update { project, _ in
            project.edit(bone) { node in for (key, value) in changes { node.bone!.weights[key] = value < 0.004 ? nil : roundTo(value, 4) } }
        }
    }

    // MARK: Archivos arrastrados

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return false }
        FileFlow.open(urls, in: editor)
        return true
    }
}
