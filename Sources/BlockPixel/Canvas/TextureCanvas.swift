import AppKit
import Combine
import MetalKit
import simd

enum UVMode: String, CaseIterable {
    case vertex, edge, face, island

    var title: String { [tr("Vértices", "Vertices"), tr("Aristas", "Edges"), tr("Caras", "Faces"), tr("Islas", "Islands")][UVMode.allCases.firstIndex(of: self)!] }
    var symbol: String { ["smallcircle.filled.circle", "line.diagonal", "square.fill", "square.on.square"][UVMode.allCases.firstIndex(of: self)!] }
}

extension Editor {
    /// Caras que se ven en el editor UV: las de los elementos elegidos que usan la textura activa.
    var uvFaces: [UVFaceID] {
        let scope = Settings.shared.string("display_uv"), nodes = scope == "all_elements" ? project.ordered : document.selectedElements
        return nodes.flatMap { id -> [UVFaceID] in
            guard let node = project[id], node.spline == nil else { return [] }
            func shows(_ reference: TextureRef) -> Bool { reference == .unset || reference.id == selection.texture }
            if let mesh = node.mesh {
                let part = selection.mesh[id]
                let limited = scope == "selected_faces" || (mode == .edit && meshMode == .face && part?.faces.isEmpty == false)
                return mesh.faces.indices.filter { mesh.faces[$0].count > 2 && shows(mesh.faces[$0].texture) && (!limited || part?.faces.contains($0) == true) }.map { UVFaceID(node: id, face: $0) }
            }
            if let cube = node.cube { return Side.allCases.filter { shows(cube[$0].texture) }.map { UVFaceID(node: id, face: $0.rawValue) } }
            if let billboard = node.billboard, shows(billboard.face.texture) { return [UVFaceID(node: id, face: 0)] }
            return []
        }
    }

    /// Esquinas de una cara en orden de contorno, con su UV.
    func uvContour(_ face: UVFaceID, in project: Project? = nil) -> [(id: UVCornerID, uv: V2)] {
        guard let node = (project ?? self.project)[face.node] else { return [] }
        if let mesh = node.mesh, mesh.faces.indices.contains(face.face) {
            return (0..<mesh.faces[face.face].count).map { (UVCornerID(node: face.node, face: face.face, corner: $0), mesh.faces[face.face].uv($0)) }
        }
        guard let corners = node.cube?.faces[face.face].corners ?? node.billboard?.face.corners else { return [] }
        return UVSheet.contour.map { (UVCornerID(node: face.node, face: face.face, corner: $0), corners[$0]) }
    }

    /// Caras con alguna esquina elegida, o todas las visibles si no hay selección.
    var uvTargetFaces: Set<UVFaceID> {
        let visible = uvFaces, chosen = Set(uvSelection.map(\.faceID))
        let result = visible.filter(chosen.contains)
        return Set(result.isEmpty ? visible : result)
    }

    /// Unidades UV por píxel de la textura activa.
    var uvPerPixel: V2 {
        guard let texture = activeTexture else { return V2(1, 1) }
        return texture.uvSize / V2(Double(texture.width), Double(texture.frameHeight))
    }
}

/// Editor 2D: pinta directo sobre la textura y edita las UV.
final class TextureCanvas: MTKView, MTKViewDelegate {
    private let editor: Editor
    private let renderer: Renderer
    private var subscription: AnyCancellable?

    private(set) var zoom = 4.0
    private var origin = CGPoint(x: 40, y: 40)
    private var shownTexture: String?
    private var hasFitted = false
    private var cursor: V2?
    private var antsPhase = 0.0
    private var antsTimer: Timer?
    private var spaceDown = false

    private enum Drag {
        case pan
        case paint(PaintSession)
        case box(CGPoint)
        case uv(UVDrag)
        case pixels(PixelDrag)
    }

    /// Escalar o girar los píxeles elegidos desde una manija.
    private struct PixelDrag {
        /// Lado de la manija (−1, 0 o 1 en cada eje); nil gira.
        var side: V2?
        var start: V2
        var piece: FloatingPixels
    }

    private struct UVDrag {
        enum Kind { case move, scale(V2), rotate }
        var kind: Kind
        var start: V2
        var project: Project
        var corners: Set<UVCornerID>
        var bounds: UVRect
    }

    private var drag: Drag?
    private var press = CGPoint.zero
    private var moved = false
    private let selectionBox = CAShapeLayer()
    let measure = MeasureLabel()
    /// Puntos ya marcados del lazo por puntos, y cómo se combina con la selección que había.
    private(set) var lassoPoints: [PixelPoint] = []
    private var lassoOperation = PixelMask.Operation.replace
    /// Píxel y color bajo el puntero.
    private let info = NSTextField(labelWithString: "")

    init(editor: Editor, renderer: Renderer) {
        self.editor = editor
        self.renderer = renderer
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = Renderer.colorFormat
        depthStencilPixelFormat = Renderer.depthFormat
        sampleCount = renderer.sampleCount
        clearColor = MTLClearColor(red: 0.085, green: 0.08, blue: 0.115, alpha: 1)
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
        wantsLayer = true
        selectionBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        selectionBox.strokeColor = NSColor.controlAccentColor.cgColor
        selectionBox.isHidden = true
        layer?.addSublayer(selectionBox)
        info.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        info.textColor = NSColor.white.withAlphaComponent(0.62)
        info.translatesAutoresizingMaskIntoConstraints = false
        addSubview(info)
        addSubview(measure)
        NSLayoutConstraint.activate([info.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), info.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
        subscription = editor.onRedraw.sink { [weak self] in self?.refresh() }
        editor.canvas = self
        setAccessibilityLabel(tr("Textura", "Texture"))
        setAccessibilityIdentifier("canvas")
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refresh() {
        needsDisplay = true
        if editor.selection.texture != shownTexture { shownTexture = editor.selection.texture; lassoPoints = []; fit() }
        if !lassoPoints.isEmpty, editor.mode != .paint || editor.tool != .select || editor.selectionShape != .polygon { lassoPoints = [] }
        // Las hormigas solo se animan mientras hay algo seleccionado y la vista está a la vista.
        let animates = editor.mode == .paint && editor.mask != nil && !isHidden
        if animates, antsTimer == nil {
            let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
                self?.antsPhase += 1
                self?.needsDisplay = true
            }
            RunLoop.main.add(timer, forMode: .common)
            antsTimer = timer
        } else if !animates { antsTimer?.invalidate(); antsTimer = nil }
    }

    // MARK: Coordenadas

    private var textureSize: V2 {
        editor.activeTexture.map { V2(Double($0.width), Double($0.height)) } ?? V2(editor.project.textureWidth, editor.project.textureHeight)
    }

    private func pixel(_ point: CGPoint) -> V2 { V2(Double(point.x - origin.x), Double(point.y - origin.y)) / zoom }
    private func view(_ pixel: V2) -> CGPoint { CGPoint(x: origin.x + pixel.x * zoom, y: origin.y + pixel.y * zoom) }

    /// Parte de la textura que se está viendo.
    var visiblePixels: PixelRect {
        guard bounds.width > 1, !isHiddenOrHasHiddenAncestor else { return PixelRect(x: 0, y: 0, width: Int(textureSize.x), height: Int(textureSize.y)) }
        let low = pixel(.zero), high = pixel(CGPoint(x: bounds.width, y: bounds.height))
        return PixelRect(from: PixelPoint(Int(low.x.rounded(.down)), Int(low.y.rounded(.down))), to: PixelPoint(Int(high.x.rounded(.down)), Int(high.y.rounded(.down))))
            .intersection(PixelRect(x: 0, y: 0, width: Int(textureSize.x), height: Int(textureSize.y)))
    }

    func fit() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let size = textureSize
        zoom = max(0.05, min(Double(bounds.width) / size.x, Double(bounds.height) / size.y) * 0.9)
        // Un zoom entero mantiene los píxeles parejos.
        if zoom > 1 { zoom = zoom.rounded(.down) }
        origin = CGPoint(x: (bounds.width - size.x * zoom) / 2, y: (bounds.height - size.y * zoom) / 2)
        hasFitted = true
        needsDisplay = true
    }

    private func zoom(by factor: Double, at point: CGPoint) {
        let anchor = pixel(point)
        zoom = clamp(zoom * factor, 0.05, 256)
        origin = CGPoint(x: point.x - anchor.x * zoom, y: point.y - anchor.y * zoom)
        needsDisplay = true
    }

    // MARK: Dibujo

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { if !hasFitted { DispatchQueue.main.async { [weak self] in self?.fit() } } }

    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let commands = renderer.queue.makeCommandBuffer() else { return }
        var input = Renderer.CanvasInput(texture: editor.activeTexture, size: textureSize, zoom: zoom, origin: origin)
        input.tiled = editor.tiled && editor.mode == .paint
        if !Settings.shared.bool("uv_checkerboard") { input.checkers = (Pixel(hex: "#30333c")!, Pixel(hex: "#30333c")!) }
        input.overlay = overlay()
        if let texture = editor.activeTexture, texture.frameCount > 1 {
            let height = texture.frameHeight, frame = editor.textureFrame
            input.frameRect = PixelRect(x: 0, y: frame * height, width: texture.width, height: height)
            if editor.onionSkin { input.onion = [(-Double(height), 0.35), (Double(height), 0.2)].filter { frame * height + Int($0.0) >= 0 && frame * height + Int($0.0) < texture.height } }
        }
        renderer.draw(input, pass: pass, commands: commands, viewSize: bounds.size, pixelScale: Double(drawableSize.width / max(bounds.width, 1)))
        commands.present(drawable)
        commands.commit()
    }

    private func overlay() -> Overlay.Layer {
        var layer = Overlay.Layer()
        let size = textureSize, settings = Settings.shared
        func line(_ a: V2, _ b: V2, _ color: Pixel, width: Double = 1) { layer.line(V3(a.x, a.y, 0), V3(b.x, b.y, 0), color, width: width) }
        func grid(_ step: Double, _ color: Pixel) {
            for x in stride(from: step, to: size.x, by: step) { line(V2(x, 0), V2(x, size.y), color) }
            for y in stride(from: step, to: size.y, by: step) { line(V2(0, y), V2(size.x, y), color) }
        }
        if settings.bool(editor.mode == .paint ? "painting_grid" : "pixel_grid"), zoom >= 8, size.x * size.y <= 1_048_576 { grid(1, Pixel(255, 255, 255, zoom >= 16 ? 34 : 18)) }
        let block = settings.double("image_editor_grid_size")
        if block > 1, block * zoom >= 12 { grid(block, Pixel(255, 255, 255, 48)) }
        for (a, b) in [(V2(0, 0), V2(size.x, 0)), (V2(size.x, 0), size), (size, V2(0, size.y)), (V2(0, size.y), V2(0, 0))] { line(a, b, Pixel(255, 255, 255, 130)) }
        if let texture = editor.activeTexture, texture.frameCount > 1 {
            for i in 1..<texture.frameCount { line(V2(0, Double(i * texture.frameHeight)), V2(size.x, Double(i * texture.frameHeight)), Palette.accent, width: 1.5) }
            let y = Double(editor.textureFrame * texture.frameHeight), h = Double(texture.frameHeight)
            for (a, b) in [(V2(0, y), V2(size.x, y)), (V2(0, y + h), V2(size.x, y + h))] { line(a, b, Palette.highlight, width: 2) }
        }

        if editor.mode == .edit { drawUV(&layer) } else {
            for face in editor.uvFaces {
                let points = editor.uvContour(face).map { $0.uv / editor.uvPerPixel }
                for i in points.indices { line(points[i], points[(i + 1) % points.count], Pixel(255, 255, 255, 60)) }
            }
            let symmetry = editor.symmetry
            if symmetry.horizontal { let x = Double(symmetry.axisX ?? Int(size.x)) / 2; line(V2(x, -8 / zoom), V2(x, size.y + 8 / zoom), Palette.axisX, width: 1.5) }
            if symmetry.vertical { let y = Double(symmetry.axisY ?? Int(size.y)) / 2; line(V2(-8 / zoom, y), V2(size.x + 8 / zoom, y), Palette.axisY, width: 1.5) }
            drawAnts(&layer)
            drawPixelBox(&layer)
            drawLasso(&layer)
            drawLayerFrame(&layer)
            drawBrush(&layer)
        }
        return layer
    }

    private func drawAnts(_ layer: inout Overlay.Layer) {
        guard let mask = editor.mask else { return }
        let dash = 4 / zoom, phase = antsPhase.truncatingRemainder(dividingBy: 2) * dash
        for (a, b) in mask.outline {
            let start = V2(Double(a.x), Double(a.y)), end = V2(Double(b.x), Double(b.y)), length = (end - start).length, direction = (end - start) / length
            layer.line(V3(start.x, start.y, 0), V3(end.x, end.y, 0), .black, width: 1.4)
            var t = -phase
            while t < length {
                let p = start + direction * max(0, t), q = start + direction * min(length, t + dash)
                if t + dash > 0 { layer.line(V3(p.x, p.y, 0), V3(q.x, q.y, 0), .white, width: 1.4) }
                t += dash * 2
            }
        }
    }

    // MARK: Pieza elegida

    /// Manijas de lo elegido, en puntos de la vista: ocho para escalar y una para girar.
    private func pixelHandles() -> [(position: CGPoint, side: V2?)] {
        guard editor.mode == .paint, editor.tool == .select, editor.selectionOperation == .replace, lassoPoints.isEmpty, let box = editor.pixelBox else { return [] }
        let half = V2(abs(box.size.x), abs(box.size.y)) / 2, gap = 9 / zoom
        func place(_ side: V2, _ gap: Double) -> CGPoint {
            let p = view(box.center + (side * (half + V2(repeating: gap))).rotated(box.angle))
            // Con todo elegido las manijas caerían fuera del lienzo: se quedan en el borde.
            return CGPoint(x: clamp(Double(p.x), 7, max(7, Double(bounds.width) - 7)), y: clamp(Double(p.y), 7, max(7, Double(bounds.height) - 7)))
        }
        let sides = [V2(-1, -1), V2(0, -1), V2(1, -1), V2(1, 0), V2(1, 1), V2(0, 1), V2(-1, 1), V2(-1, 0)]
        return sides.map { (place($0, gap), $0) } + [(place(V2(0, -1), gap * 3.2), nil)]
    }

    private func drawPixelBox(_ layer: inout Overlay.Layer) {
        let handles = pixelHandles()
        guard !handles.isEmpty, let box = editor.pixelBox else { return }
        layer.polyline(box.corners.map { V3($0.x, $0.y, 0) }, Palette.highlight.alpha(150), closed: true)
        for handle in handles { let p = pixel(handle.position); layer.point(V3(p.x, p.y, 0), Palette.highlight, size: 8, round: handle.side == nil) }
    }

    private func pixelHandle(at point: CGPoint) -> (position: CGPoint, side: V2?)? {
        pixelHandles().filter { hypot($0.position.x - point.x, $0.position.y - point.y) < 9 }.min { hypot($0.position.x - point.x, $0.position.y - point.y) < hypot($1.position.x - point.x, $1.position.y - point.y) }
    }

    private func transform(_ state: PixelDrag, to p: V2, _ flags: NSEvent.ModifierFlags, near point: CGPoint) {
        var piece = state.piece
        let box = state.piece.box, delta = (p - state.start).rotated(-box.angle)
        if let side = state.side {
            // Tamaño en su propio eje; ⇧ mantiene la proporción y ⌥ estira desde el centro.
            let center = flags.contains(.option), old = V2(abs(box.size.x), abs(box.size.y))
            var size = old + side * delta * (center ? 2 : 1)
            if flags.contains(.shift) {
                let factor = side.x != 0 && side.y != 0 ? max(size.x / old.x, size.y / old.y) : side.x != 0 ? size.x / old.x : size.y / old.y
                size = old * factor
            }
            // Pasarse del lado opuesto la espeja, y nunca queda sin píxeles.
            size = V2(abs(size.x) < 1 ? 1 : size.x.rounded(), abs(size.y) < 1 ? 1 : size.y.rounded())
            piece.box.size = V2(size.x * (box.size.x < 0 ? -1 : 1), size.y * (box.size.y < 0 ? -1 : 1))
            if !center { piece.box.center = box.center + (side * (size - old) / 2).rotated(box.angle) }
            measure.show([.init(value: "\(Int(abs(size.x))) × \(Int(abs(size.y)))")], near: point)
        } else {
            let a = state.start - box.center, b = p - box.center
            var turn = degrees(atan2(b.y, b.x) - atan2(a.y, a.x))
            var angle = degrees(box.angle) + turn
            angle = flags.contains(.shift) ? (angle / 15).rounded() * 15 : angle.rounded()
            turn = angle - degrees(box.angle)
            turn -= (turn / 360).rounded() * 360
            piece.box.angle = radians(angle)
            measure.show([.init(value: Measurement.signed(turn, 1) + "°")], near: point)
        }
        editor.placePixels(piece)
    }

    // MARK: Lazo por puntos

    private func drawLasso(_ layer: inout Overlay.Layer) {
        guard !lassoPoints.isEmpty else { return }
        let marked = lassoPoints.map { V3(Double($0.x) + 0.5, Double($0.y) + 0.5, 0) }
        var points = marked
        if let cursor { points.append(V3(cursor.x.rounded(.down) + 0.5, cursor.y.rounded(.down) + 0.5, 0)) }
        layer.polyline(points, .black, width: 3)
        layer.polyline(points, .white, width: 1.4)
        for (i, p) in marked.enumerated() { layer.point(p, i == 0 ? Palette.highlight : .white, size: i == 0 ? 9 : 6, round: true) }
    }

    /// Marca un punto; en el primero, o con doble clic, cierra.
    private func markLasso(_ pixel: PixelPoint, _ point: CGPoint, _ event: NSEvent) {
        if let first = lassoPoints.first {
            let start = view(V2(Double(first.x) + 0.5, Double(first.y) + 0.5))
            if lassoPoints.count > 2, hypot(start.x - point.x, start.y - point.y) < 9 || first == pixel { finishLasso(); return }
        } else {
            let flags = event.modifierFlags
            lassoOperation = flags.contains(.shift) ? .add : flags.contains(.command) ? .subtract : editor.selectionOperation
        }
        if lassoPoints.last != pixel { lassoPoints.append(pixel) }
        if event.clickCount >= 2, lassoPoints.count > 2 { finishLasso(); return }
        editor.status(tr("Clic agrega puntos; Intro o el primer punto cierra", "Click adds points; Return or the first point closes it"))
        needsDisplay = true
    }

    func finishLasso() {
        let points = lassoPoints
        lassoPoints = []
        needsDisplay = true
        guard points.count > 2, let texture = editor.activeTexture else { return }
        editor.combine(.polygon(points, width: texture.width, height: texture.height), with: editor.mask, lassoOperation, texture: texture.id)
    }

    /// Teclas del lazo a medio hacer. Devuelve si la usó.
    func handleLassoKey(_ event: NSEvent) -> Bool {
        guard !lassoPoints.isEmpty else { return false }
        switch KeyCombo(event: event)?.key {
        case "return": finishLasso()
        case "escape": lassoPoints = []; needsDisplay = true
        case "backspace", "delete": lassoPoints.removeLast(); needsDisplay = true
        default: return false
        }
        return true
    }

    /// Marco de la capa activa cuando no coincide con la textura.
    private func drawLayerFrame(_ layer: inout Overlay.Layer) {
        guard let texture = editor.activeTexture, let index = texture.activeLayer else { return }
        let f = texture.layers[index].frame
        guard f != texture.bitmap.bounds else { return }
        let c = [V3(Double(f.x), Double(f.y), 0), V3(Double(f.maxX), Double(f.y), 0), V3(Double(f.maxX), Double(f.maxY), 0), V3(Double(f.x), Double(f.maxY), 0)]
        layer.polyline(c, Palette.outline, width: 1.2, closed: true)
    }

    private func drawBrush(_ layer: inout Overlay.Layer) {
        guard let cursor, Settings.shared.bool("brush_cursor_2d"), drag == nil || isPainting else { return }
        if let source = editor.cloneSource, editor.tool == .clone {
            let p = V3(Double(source.x) + 0.5, Double(source.y) + 0.5, 0), r = 6 / zoom
            layer.line(p - V3(r, 0, 0), p + V3(r, 0, 0), Palette.highlight, width: 2)
            layer.line(p - V3(0, r, 0), p + V3(0, r, 0), Palette.highlight, width: 2)
        }
        let base = PixelPoint(Int(cursor.x.rounded(.down)), Int(cursor.y.rounded(.down)))
        var mask: Set<PixelPoint> = [base]
        if editor.tool.isBrush { mask = Set(editor.effectiveBrush().stamp.map { PixelPoint(base.x + $0.offset.x, base.y + $0.offset.y) }) }
        // Contorno exacto de los píxeles que se van a pintar.
        guard mask.count < 20000 else { return }
        for p in mask {
            let x = Double(p.x), y = Double(p.y)
            for (other, a, b) in [(PixelPoint(p.x - 1, p.y), V3(x, y, 0), V3(x, y + 1, 0)), (PixelPoint(p.x + 1, p.y), V3(x + 1, y, 0), V3(x + 1, y + 1, 0)),
                                  (PixelPoint(p.x, p.y - 1), V3(x, y, 0), V3(x + 1, y, 0)), (PixelPoint(p.x, p.y + 1), V3(x, y + 1, 0), V3(x + 1, y + 1, 0))] where !mask.contains(other) {
                layer.line(a, b, .black.alpha(150), width: 3)
                layer.line(a, b, .white, width: 1.2)
            }
        }
    }

    private func drawUV(_ layer: inout Overlay.Layer) {
        let scale = editor.uvPerPixel, chosen = editor.uvSelection, faces = editor.uvFaces
        func point(_ uv: V2) -> V3 { let p = uv / scale; return V3(p.x, p.y, 0) }
        let stretch = editor.showsStretch ? UVTools.stretch(editor.project, Set(faces)) : [:]
        for face in faces {
            let contour = editor.uvContour(face), points = contour.map { point($0.uv) }
            guard points.count > 2 else { continue }
            let full = contour.allSatisfy { chosen.contains($0.id) }
            var fill = full ? Palette.outline.alpha(80) : Palette.accent.alpha(34)
            if let value = stretch[face] { let t = clamp(value, 0, 1); fill = Pixel(h: 220 - 220 * t, s: 0.85, v: 0.95, alpha: 150) }
            layer.triangle(points[0], points[1], points[2], fill)
            if points.count == 4 { layer.triangle(points[0], points[2], points[3], fill) }
        }
        for face in faces {
            let contour = editor.uvContour(face)
            for i in contour.indices {
                let a = contour[i], b = contour[(i + 1) % contour.count], selected = chosen.contains(a.id) && chosen.contains(b.id)
                layer.line(point(a.uv), point(b.uv), selected ? Palette.outline : Pixel(225, 232, 245, 210), width: selected ? 2.2 : 1.2)
            }
            if editor.uvMode == .vertex { for corner in contour { layer.point(point(corner.uv), chosen.contains(corner.id) ? Palette.outline : Palette.vertex, size: chosen.contains(corner.id) ? 8 : 6) } }
        }
        guard let box = uvBounds() else { return }
        // Caja con manijas: esquinas y lados escalan, el círculo gira.
        let handles = uvHandles(box)
        let low = box.low / scale, high = box.high / scale
        layer.polyline([V3(low.x, low.y, 0), V3(high.x, low.y, 0), V3(high.x, high.y, 0), V3(low.x, high.y, 0)], Palette.highlight.alpha(170), closed: true)
        for handle in handles { layer.point(V3(handle.position.x, handle.position.y, 0), Palette.highlight, size: 8, round: handle.anchor == nil) }
    }

    /// Caja de lo seleccionado, si tiene sentido transformarla.
    private func uvBounds() -> UVRect? {
        guard editor.uvSelection.count > 1 else { return nil }
        let corners = editor.uvFaces.flatMap { editor.uvContour($0) }.filter { editor.uvSelection.contains($0.id) }
        let box = UVRect(corners.map(\.uv))
        return box.isEmpty || box.size.x + box.size.y < 1e-6 ? nil : box
    }

    private func uvHandles(_ box: UVRect) -> [(position: V2, anchor: V2?)] {
        let scale = editor.uvPerPixel, low = box.low / scale, high = box.high / scale, middle = (low + high) / 2, gap = 9 / zoom
        var result: [(position: V2, anchor: V2?)] = []
        for (dx, dy) in [(-1.0, -1.0), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)] {
            let p = V2(dx < 0 ? low.x - gap : dx > 0 ? high.x + gap : middle.x, dy < 0 ? low.y - gap : dy > 0 ? high.y + gap : middle.y)
            result.append((p, V2(dx, dy)))
        }
        result.append((V2(middle.x, low.y - gap * 3), nil))
        return result
    }

    private var isPainting: Bool { if case .paint = drag { return true } else { return false } }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = pixel(convert(event.locationInWindow, from: nil))
        cursor = p
        if let texture = editor.activeTexture, editor.mode == .paint {
            let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
            updateCursor(convert(event.locationInWindow, from: nil), PixelPoint(x, y), event.modifierFlags)
            info.stringValue = texture.bitmap.bounds.contains(x, y) ? "\(x), \(y)   \(texture.bitmap[x, y].w == 0 ? tr("transparente", "transparent") : texture.bitmap[x, y].hex)" : ""
        } else if editor.mode == .edit {
            let uv = p * editor.uvPerPixel
            info.stringValue = "U \(JSON.format(roundTo(uv.x, 1)))   V \(JSON.format(roundTo(uv.y, 1)))"
        }
        needsDisplay = true
    }

    /// El puntero avisa qué va a pasar: agarrar lo elegido, estirarlo o elegir otra cosa.
    private func updateCursor(_ point: CGPoint, _ pixel: PixelPoint, _ flags: NSEvent.ModifierFlags) {
        guard editor.tool == .select, !spaceDown, let texture = editor.activeTexture else { return }
        if let handle = pixelHandle(at: point) { (handle.side == nil ? NSCursor.pointingHand : handle.side!.y == 0 ? .resizeLeftRight : handle.side!.x == 0 ? .resizeUpDown : .crosshair).set() }
        else if PaintSession.grabs(editor, texture.id, pixel, flags) { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
    }

    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set(); cursor = nil; info.stringValue = ""; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { press(event, button: 0) }
    override func rightMouseDown(with event: NSEvent) { press(event, button: 1) }
    override func otherMouseDown(with event: NSEvent) { press(event, button: 2) }
    override func mouseDragged(with event: NSEvent) { dragTo(event) }
    override func rightMouseDragged(with event: NSEvent) { dragTo(event) }
    override func otherMouseDragged(with event: NSEvent) { dragTo(event) }
    override func mouseUp(with event: NSEvent) { release(event) }
    override func rightMouseUp(with event: NSEvent) { release(event) }
    override func otherMouseUp(with event: NSEvent) { release(event) }

    private func press(_ event: NSEvent, button: Int) {
        window?.makeFirstResponder(self)
        guard drag == nil else { return }
        let point = convert(event.locationInWindow, from: nil), p = pixel(point), flags = event.modifierFlags
        (press, moved) = (point, false)
        if button == 2 || (button == 0 && (spaceDown || (editor.mode == .paint && editor.tool == .pan))) { drag = .pan; return }
        if editor.mode == .paint {
            guard let texture = editor.activeTexture else { return }
            let start = PixelPoint(Int(p.x.rounded(.down)), Int(p.y.rounded(.down)))
            if editor.tool == .select {
                if button == 1 { NSMenu.popUpContextMenu(Menus.pixels(editor), with: event, for: self); return }
                if let handle = pixelHandle(at: point) {
                    editor.document.begin(handle.side == nil ? tr("Girar selección", "Rotate selection") : tr("Escalar selección", "Scale selection"))
                    if let piece = editor.liftPixels(texture.id) { drag = .pixels(PixelDrag(side: handle.side, start: p, piece: piece)) } else { editor.document.cancel() }
                    return
                }
                if editor.selectionShape == .polygon, !lassoPoints.isEmpty || !PaintSession.grabs(editor, texture.id, start, flags) { markLasso(start, point, event); return }
            }
            if let session = PaintSession(editor: editor, texture: texture.id, at: start, secondary: button == 1, flags: flags, onCanvas: true) { session.exact = p; drag = .paint(session) }
            return
        }
        guard editor.mode == .edit, button == 0 else {
            if button == 1 { NSMenu.popUpContextMenu(Menus.menu(["uv_unwrap", "uv_pack", "uv_pack_texture", "-", "uv_average_scale", "uv_align_auto", "uv_straighten", "uv_stitch", "uv_split", "-", "uv_rotate_left", "uv_rotate_right", "uv_mirror_x", "uv_mirror_y", "-", "uv_snap", "uv_maximize"]), with: event, for: self) }
            return
        }
        let uv = p * editor.uvPerPixel
        if let box = uvBounds() {
            for handle in uvHandles(box) {
                let q = view(handle.position)
                guard hypot(q.x - point.x, q.y - point.y) < 9 else { continue }
                beginUV(handle.anchor.map { .scale($0) } ?? .rotate, uv, box)
                return
            }
        }
        let extending = flags.contains(.shift) || flags.contains(.command)
        if let hit = pick(point) {
            if extending { if hit.isSubset(of: editor.uvSelection) { editor.uvSelection.subtract(hit) } else { editor.uvSelection.formUnion(hit) } }
            else if !hit.isSubset(of: editor.uvSelection) { editor.uvSelection = hit }
            if !editor.uvSelection.isEmpty { beginUV(.move, uv, uvBounds() ?? UVRect()) }
        } else { drag = .box(point) }
    }

    private func beginUV(_ kind: UVDrag.Kind, _ start: V2, _ box: UVRect) {
        editor.document.begin(tr("Editar UV", "Edit UV"))
        drag = .uv(UVDrag(kind: kind, start: start, project: editor.project, corners: editor.uvSelection, bounds: box))
    }

    private func dragTo(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), p = pixel(point)
        if hypot(point.x - press.x, point.y - press.y) > 2 { moved = true }
        cursor = p
        switch drag {
        case .pan:
            origin.x += event.deltaX
            origin.y += event.deltaY
            needsDisplay = true
        case .paint(let session):
            session.exact = p
            session.move(to: PixelPoint(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))), pressure: event.subtype == .tabletPoint ? Double(event.pressure) : 1, flags: event.modifierFlags)
            if !session.measure.isEmpty { measure.show(session.measure, near: point) }
        case .pixels(let state): if moved { transform(state, to: p, event.modifierFlags, near: point) }
        case .box(let start):
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionBox.isHidden = false
            selectionBox.path = CGPath(rect: CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(start.x - point.x), height: abs(start.y - point.y)), transform: nil)
            CATransaction.commit()
        case .uv(let state): if moved { transform(state, to: p * editor.uvPerPixel, event.modifierFlags) }
        case nil: break
        }
    }

    private func release(_ event: NSEvent) {
        measure.hide()
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .paint(let session):
            session.end()
            if editor.document.isEditing { session.changesPixels ? editor.document.commit() : editor.document.cancel() }
        case .box(let start):
            selectionBox.isHidden = true
            selectBox(start, point, extending: event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command))
        case .uv, .pixels: moved ? editor.document.commit() : editor.document.cancel()
        default: break
        }
        drag = nil
        needsDisplay = true
    }

    private func transform(_ state: UVDrag, to uv: V2, _ flags: NSEvent.ModifierFlags) {
        let scale = editor.uvPerPixel, free = flags.contains(.command)
        func snap(_ value: V2) -> V2 { free ? value : (value / scale).rounded(.toNearestOrAwayFromZero) * scale }
        let body: (V2) -> V2, parts: [Measurement.Part]
        switch state.kind {
        case .move:
            var delta = snap(uv - state.start)
            if flags.contains(.shift) { if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 } }
            body = { $0 + delta }
            parts = [.init(label: "U", value: Measurement.signed(delta.x), axis: 0), .init(label: "V", value: Measurement.signed(delta.y), axis: 1)].filter { $0.value != "0" }
        case .scale(let side):
            let box = state.bounds, center = flags.contains(.option), delta = uv - state.start
            var pivot = box.center, factor = V2(1, 1)
            for axis in 0..<2 where side[axis] != 0 && box.size[axis] > 1e-9 {
                let edge = side[axis] > 0 ? box.high : box.low
                if !center { pivot[axis] = side[axis] > 0 ? box.low[axis] : box.high[axis] }
                var target = edge
                target[axis] += delta[axis]
                factor[axis] = (snap(target)[axis] - pivot[axis]) / (edge[axis] - pivot[axis])
            }
            if flags.contains(.shift), side.x != 0, side.y != 0 { factor = V2(repeating: abs(factor.x - 1) > abs(factor.y - 1) ? factor.x : factor.y) }
            body = { pivot + ($0 - pivot) * factor }
            // Interesa el tamaño que queda, en unidades UV.
            let size = box.size * V2(abs(factor.x), abs(factor.y))
            parts = [.init(label: "U", value: JSON.format(roundTo(size.x, 3)), axis: 0), .init(label: "V", value: JSON.format(roundTo(size.y, 3)), axis: 1)]
        case .rotate:
            let center = state.bounds.center, a = state.start - center, b = uv - center
            var angle = degrees(atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)))
            let step = free ? 1.0 : flags.contains(.shift) ? 45 : 15
            angle = (angle / step).rounded() * step
            body = { center + ($0 - center).rotated(radians(angle)) }
            parts = [.init(value: Measurement.signed(angle, 2) + "°")]
        }
        editor.document.update([.nodes, .textures]) { [editor] project, _ in
            project = state.project
            project.mapUV(state.corners, body)
            // La imagen acompaña a las caras que se mueven.
            if editor.movesTextureWithUV, let id = editor.selection.texture {
                let nodes = Array(Set(state.corners.map(\.node)))
                TextureTemplate.move(from: state.project, to: &project, texture: id, faces: Set(state.corners.map(\.faceID)), nodes: nodes)
            }
        }
        // La medida acompaña al borde superior derecho de lo que se mueve.
        if let box = uvBounds() { measure.show(parts.isEmpty ? [.init(value: "0")] : parts, near: view(V2(box.high.x, box.low.y) / scale)) }
    }

    // MARK: Detección

    /// Esquinas bajo el puntero, según el modo de selección.
    private func pick(_ point: CGPoint) -> Set<UVCornerID>? {
        let faces = editor.uvFaces, scale = editor.uvPerPixel
        func screen(_ uv: V2) -> CGPoint { view(uv / scale) }
        if editor.uvMode == .vertex || editor.uvMode == .edge {
            var best: (Set<UVCornerID>, Double)?
            for face in faces {
                let contour = editor.uvContour(face)
                for i in contour.indices {
                    let a = contour[i], b = contour[(i + 1) % contour.count]
                    let distance = editor.uvMode == .vertex ? Double(hypot(screen(a.uv).x - point.x, screen(a.uv).y - point.y)) : Gizmo.distance(point, screen(a.uv), screen(b.uv))
                    if distance < best?.1 ?? 9 { best = (editor.uvMode == .vertex ? [a.id] : [a.id, b.id], distance) }
                }
            }
            return best.map { editor.welded($0.0) }
        }
        // De las caras superpuestas gana la que ya está elegida, para poder arrastrarla.
        let hits = faces.filter { Gizmo.contains(editor.uvContour($0).map { screen($0.uv) }, point) }
        guard let face = hits.first(where: { face in editor.uvContour(face).allSatisfy { editor.uvSelection.contains($0.id) } }) ?? hits.last else { return nil }
        if editor.uvMode == .island, let island = UVTools.islands(editor.project, Set(faces)).first(where: { $0.faces.contains(face) }) {
            return Set(island.faces.flatMap { editor.uvContour($0).map(\.id) })
        }
        return Set(editor.uvContour(face).map(\.id))
    }

    private func selectBox(_ a: CGPoint, _ b: CGPoint, extending: Bool) {
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)), scale = editor.uvPerPixel
        var found = Set<UVCornerID>()
        if moved {
            for face in editor.uvFaces {
                let contour = editor.uvContour(face), inside = contour.filter { rect.contains(view($0.uv / scale)) }
                if editor.uvMode == .vertex || editor.uvMode == .edge { found.formUnion(inside.map(\.id)) } else if inside.count == contour.count { found.formUnion(contour.map(\.id)) }
            }
            if editor.uvMode == .island {
                let touched = Set(found.map(\.faceID))
                for island in UVTools.islands(editor.project, Set(editor.uvFaces)) where !touched.isDisjoint(with: island.faces) { found.formUnion(island.faces.flatMap { editor.uvContour($0).map(\.id) }) }
            }
        }
        editor.uvSelection = extending ? editor.uvSelection.union(found) : found
    }

    // MARK: Navegación y teclado

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), speed = Settings.shared.double("editor_2d_zoom_speed") / 100
        let isTrackpad = event.hasPreciseScrollingDeltas && (event.phase != [] || event.momentumPhase != [])
        if isTrackpad, !event.modifierFlags.contains(.command) {
            origin.x += event.scrollingDeltaX
            origin.y += event.scrollingDeltaY
            needsDisplay = true
        } else {
            let steps = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) / 20 : Double(event.scrollingDeltaY)
            zoom(by: pow(1.2, clamp(steps, -4, 4) * speed), at: point)
        }
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil)) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, editor.mode != .animate { spaceDown = true; NSCursor.openHand.set(); return }
        if event.keyCode == 53 {
            if handleLassoKey(event) { return }
            if case .uv = drag { editor.document.cancel(); drag = nil } else if case .pixels = drag { editor.document.cancel(); measure.hide(); drag = nil } else if editor.mode == .paint { editor.setMask(nil) } else { editor.uvSelection = [] }
            return
        }
        if !Actions.handle(event, editor) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) { if event.keyCode == 49 { spaceDown = false; NSCursor.arrow.set() } else { super.keyUp(with: event) } }
}

extension Editor {
    /// Agrega las esquinas de otras caras que comparten el mismo vértice y la misma UV, para moverlas juntas.
    func welded(_ corners: Set<UVCornerID>) -> Set<UVCornerID> {
        var result = corners
        for corner in corners {
            guard let mesh = project[corner.node]?.mesh, mesh.faces.indices.contains(corner.face) else { continue }
            let face = mesh.faces[corner.face], vertex = face.vertex(corner.corner), uv = face.uv(corner.corner)
            for (i, other) in mesh.faces.enumerated() {
                if let c = other.corner(of: vertex), (other.uv(c) - uv).length < 1e-4 { result.insert(UVCornerID(node: corner.node, face: i, corner: c)) }
            }
        }
        return result
    }
}

extension Project {
    /// Aplica una función a las UV de las esquinas dadas, respetando lo que cada elemento puede representar.
    mutating func mapUV(_ corners: Set<UVCornerID>, _ body: (V2) -> V2) {
        var sheet = UVSheet(self, Set(corners.map(\.faceID)))
        for face in sheet.faces {
            for (k, index) in face.corners.enumerated() {
                let corner = face.shape == .polygon ? k : UVSheet.contour[k]
                if corners.contains(UVCornerID(node: face.id.node, face: face.id.face, corner: corner)) { sheet.uv[index] = body(sheet.uv[index]) }
            }
        }
        sheet.write(to: &self)
    }
}
