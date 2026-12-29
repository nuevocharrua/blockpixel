import AppKit
import simd

/// Zona de la textura donde se permite pintar. Cambia al pasar de una cara a otra.
final class PaintClip {
    var contains: ((Int, Int) -> Bool)?
}

/// Un gesto de pintura sobre una textura, venga del modelo 3D o del editor 2D.
final class PaintSession {
    private let editor: Editor
    let textureID: String
    private let tool: Tool
    private let secondary: Bool
    let clip: PaintClip
    private var stroke: Stroke
    private let start: PixelPoint
    private var current: PixelPoint
    private let original: Texture
    private var sprayTimer: Timer?
    private var touched = Set<PixelPoint>()
    private var lasso: [PixelPoint] = []
    /// Lo elegido, si el gesto empezó adentro: se mueve en vez de elegir otra cosa.
    private var floating: FloatingPixels?
    /// Medida del gesto, para mostrarla junto al puntero.
    private(set) var measure: [Measurement.Part] = []
    private let showsStatus: Bool
    private let startMask: PixelMask?
    private(set) var changesPixels = true
    /// Posición con decimales, para ajustar el recuadro al borde de píxel más cercano.
    private var exactStart: V2?
    var exact: V2? { didSet { if exactStart == nil { exactStart = exact } } }

    /// Último punto pintado en cada textura, para unir con una recta usando Mayúsculas.
    nonisolated(unsafe) static var lastPoints: [String: PixelPoint] = [:]

    init?(editor: Editor, texture id: String, at point: PixelPoint, secondary: Bool, flags: NSEvent.ModifierFlags, clip: PaintClip = PaintClip(), onCanvas: Bool = false) {
        guard let texture = editor.project.textures.first(where: { $0.id == id }) else { return nil }
        self.editor = editor
        self.clip = clip
        self.secondary = secondary
        showsStatus = !onCanvas
        textureID = id
        (start, current) = (point, point)
        original = texture
        // Con Opción se toma color desde cualquier pincel, como en Aseprite.
        let picks = secondary && Settings.shared.string("right_click_paint") == "picker"
        tool = (flags.contains(.option) && (editor.tool.isBrush || editor.tool == .fill || editor.tool == .shape) && editor.tool != .clone) || picks ? .picker : editor.tool
        startMask = editor.maskByTexture[id]
        let brush = editor.effectiveBrush(secondary: secondary)
        stroke = Stroke(texture: texture, brush: brush, symmetry: editor.symmetry, wraps: editor.tiled, mask: startMask,
                        accumulates: !Settings.shared.bool("limit_brush_opacity_per_stroke"), clip: { [clip] in clip.contains?($0, $1) ?? true })

        switch tool {
        case .picker:
            changesPixels = false
            pick(point)
        case .select:
            changesPixels = false
            if PaintSession.grabs(editor, id, point, flags) {
                begin(tr("Mover selección", "Move selection"))
                floating = editor.liftPixels(id, leavesCopy: flags.contains(.option))
            } else {
                lasso = [point]
                select(flags)
            }
        case .moveLayer:
            begin(tool.title)
        case .clone:
            if flags.contains(.option) || flags.contains(.command) || editor.cloneSource == nil {
                editor.cloneSource = point
                editor.status(tr("Origen de copia: \(point.x), \(point.y)", "Copy source: \(point.x), \(point.y)"))
                changesPixels = false
            } else {
                begin(tool.title)
                clone(from: point, to: point)
            }
        case .fill:
            begin(tool.title)
            fill()
        case .gradient, .shape:
            begin(tool.title)
            move(to: point, flags: flags)
        case .spray:
            begin(tool.title)
            let timer = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in self?.sprayDrops() }
            RunLoop.main.add(timer, forMode: .common)
            sprayTimer = timer
            sprayDrops()
        case .blur:
            begin(tool.title)
            blur(point, point)
        case .pan:
            changesPixels = false
        default:
            begin(tool.title)
            if flags.contains(.shift), let last = PaintSession.lastPoints[id] { apply { _ = self.stroke.move(to: last, in: &$0) } }
            apply { _ = self.stroke.move(to: point, in: &$0) }
        }
    }

    /// Con la herramienta de selección, apretar dentro de lo elegido lo agarra.
    static func grabs(_ editor: Editor, _ texture: String, _ point: PixelPoint, _ flags: NSEvent.ModifierFlags) -> Bool {
        Settings.shared.bool("move_with_selection_tool") && editor.selectionOperation == .replace && flags.isDisjoint(with: [.shift, .command]) && editor.maskByTexture[texture]?[point.x, point.y] == true
    }

    private func begin(_ name: String) { if !editor.document.isEditing { editor.document.begin(name) } }

    private func apply(_ body: @escaping (inout Texture) -> Void) {
        guard let index = editor.project.textureIndex(textureID) else { return }
        editor.document.update(.textures) { project, _ in
            body(&project.textures[index])
            project.textures[index].isSaved = false
        }
    }

    /// Corta el trazo sin terminarlo: el próximo punto no se une con el anterior.
    func lift() {
        guard tool == .pencil || tool == .eraser, let texture = editor.project.textures.first(where: { $0.id == textureID }) else { return }
        stroke = Stroke(texture: texture, brush: stroke.brush, symmetry: stroke.symmetry, wraps: stroke.wraps, mask: stroke.mask,
                        accumulates: stroke.accumulates, clip: stroke.clip)
    }

    func move(to point: PixelPoint, pressure: Double = 1, flags: NSEvent.ModifierFlags) {
        let previous = current
        current = point
        switch tool {
        case .pencil, .eraser:
            let usesOpacity = Settings.shared.string("brush_opacity_modifier") == "pressure", usesSize = Settings.shared.string("brush_size_modifier") == "pressure"
            apply { _ = self.stroke.move(to: point, in: &$0, pressure: usesOpacity ? pressure : 1, sizeScale: usesSize ? pressure : 1) }
        case .picker: pick(point)
        case .blur: if point != previous { blur(previous, point) }
        case .clone: if changesPixels { clone(from: previous, to: point) }
        case .shape:
            let points = shape(flags)
            apply { _ = self.stroke.fill(points, in: &$0) }
        case .gradient: gradient(flags)
        case .select:
            if floating != nil { drag(point) } else {
                if lasso.last != point { lasso.append(point) }
                select(flags)
            }
        case .moveLayer:
            let delta = PixelPoint(point.x - start.x, point.y - start.y)
            apply { [original] texture in
                texture = original
                if let layer = texture.activeLayer {
                    texture.layers[layer].x += delta.x
                    texture.layers[layer].y += delta.y
                    texture.composite()
                } else {
                    let source = original.bitmap
                    texture.bitmap = Bitmap(width: source.width, height: source.height)
                    texture.bitmap.draw(source, atX: delta.x, y: delta.y)
                }
            }
        case .fill, .spray, .pan: break
        default: break
        }
    }

    func end() {
        sprayTimer?.invalidate()
        if tool == .pencil || tool == .eraser { PaintSession.lastPoints[textureID] = current }
        if tool == .picker, Settings.shared.bool("color_picker_tool_switch"), editor.tool == .picker { editor.tool = .pencil }
        if tool == .select, start == current, editor.selectionOperation == .replace {
            if [.wand, .color].contains(editor.selectionShape) {
                // Un clic sin mover, aunque sea adentro, elige de nuevo por color.
                if floating != nil, !changesPixels { floating = nil; editor.document.cancel(); select([]) }
            } else if floating == nil, editor.selectionShape == .rectangle || editor.selectionShape == .ellipse || lasso.count < 3 {
                // Un clic sin arrastrar quita la selección. Un lazo que se cierra donde empezó no es un clic.
                editor.maskByTexture[textureID] = nil
            }
        }
        // Pintar fuera de lo elegido no deja marca: se explica por qué, y no queda un paso vacío en el historial.
        if changesPixels, ![.select, .moveLayer].contains(tool), let startMask, !startMask.isEmpty, !startMask[start.x, start.y],
           let now = editor.project.textures.first(where: { $0.id == textureID }), now.paintTarget.bitmap.isSame(as: original.paintTarget.bitmap) {
            changesPixels = false
            editor.status(tr("Solo se pinta dentro de la selección; ⇧⌘A la quita", "Painting stays inside the selection; ⇧⌘A clears it"))
        }
    }

    // MARK: Herramientas

    private func pick(_ point: PixelPoint) {
        guard let texture = editor.project.textures.first(where: { $0.id == textureID }) else { return }
        let source = texture.paintTarget
        let pixel = Settings.shared.bool("pick_combined_color") || texture.activeLayer == nil
            ? texture.bitmap[point.x, point.y] : source.bitmap[point.x - source.offset.x, point.y - source.offset.y]
        editor.pick(pixel.w == 0 ? texture.bitmap[point.x, point.y] : pixel, secondary: secondary && editor.tool == .picker)
    }

    private func fill() {
        let source = original.paintTarget
        var points: [PixelPoint] = []
        switch editor.fillMode {
        case .connected, .color:
            // Se rellena en coordenadas de la textura aunque la capa esté desplazada.
            let image = source.offset == .zero && source.bitmap.width == original.width && source.bitmap.height == original.height
                ? source.bitmap : source.bitmap.canvas(width: original.width, height: original.height, offsetX: source.offset.x, offsetY: source.offset.y)
            let mask = Raster.flood(image, from: start, tolerance: editor.tolerance, contiguous: editor.fillMode == .connected)
            if let area = mask.bounds { for y in area.y..<area.maxY { for x in area.x..<area.maxX where mask[x, y] { points.append(PixelPoint(x, y)) } } }
        case .face, .element:
            for y in 0..<original.height { for x in 0..<original.width { points.append(PixelPoint(x, y)) } }
        }
        apply { _ = self.stroke.fill(points, in: &$0) }
    }

    private func shape(_ flags: NSEvent.ModifierFlags) -> [PixelPoint] {
        var end = current, begin = start
        if flags.contains(.shift) {
            if editor.shapeKind == .line { end = Raster.snapped(start, current) } else {
                let side = max(abs(current.x - start.x), abs(current.y - start.y))
                end = PixelPoint(start.x + (current.x < start.x ? -side : side), start.y + (current.y < start.y ? -side : side))
            }
        }
        if flags.contains(.command) { begin = PixelPoint(2 * start.x - end.x, 2 * start.y - end.y) }
        let rect = PixelRect(from: begin, to: end), thickness = max(1, editor.brush.size)
        switch editor.shapeKind {
        case .line:
            let stamp = stroke.brush.stamp
            return Raster.line(begin, end).flatMap { p in stamp.map { PixelPoint(p.x + $0.offset.x, p.y + $0.offset.y) } }
        case .rectangle: return Raster.rectangle(rect, filled: false, thickness: thickness)
        case .filledRectangle: return Raster.rectangle(rect, filled: true)
        case .ellipse: return Raster.ellipse(rect, filled: false, thickness: thickness)
        case .filledEllipse: return Raster.ellipse(rect, filled: true)
        }
    }

    private func gradient(_ flags: NSEvent.ModifierFlags) {
        let end = flags.contains(.shift) ? Raster.snapped(start, current) : current
        let colors = secondary ? (editor.secondaryColor, editor.color) : (editor.color, editor.secondaryColor)
        let gradient = Gradient(kind: editor.gradientKind, from: colors.0, to: colors.1, dithered: editor.gradientDither)
        let brush = stroke.brush, clip = clip.contains, start = start
        apply { [original, startMask] texture in
            texture = original
            texture.adjust(mask: startMask) { x, y, pixel in
                guard clip?(x, y) ?? true else { return pixel }
                if brush.ink == .lockAlpha, pixel.w == 0 { return pixel }
                var result = brush.blend.blend(pixel, gradient.color(at: PixelPoint(x, y), start, end), opacity: Float(brush.opacity))
                if brush.ink == .lockAlpha { result.w = pixel.w }
                return result
            }
        }
    }

    private func sprayDrops() {
        let radius = Double(max(2, editor.brush.size * 2)), count = max(1, editor.brush.size / 2)
        let points = (0..<count).map { _ -> PixelPoint in
            let angle = Double.random(in: 0..<(2 * .pi)), distance = radius * Double.random(in: 0...1).squareRoot()
            return PixelPoint(current.x + Int((cos(angle) * distance).rounded()), current.y + Int((sin(angle) * distance).rounded()))
        }
        apply { _ = self.stroke.fill(points, in: &$0, reset: false) }
    }

    private func area(_ a: PixelPoint, _ b: PixelPoint) -> [PixelPoint] {
        let stamp = stroke.brush.stamp
        var seen = Set<PixelPoint>()
        return Raster.line(a, b).flatMap { p in stamp.map { PixelPoint(p.x + $0.offset.x, p.y + $0.offset.y) } }.filter {
            seen.insert($0).inserted && startMask?[$0.x, $0.y] ?? true && clip.contains?($0.x, $0.y) ?? true
        }
    }

    private func blur(_ a: PixelPoint, _ b: PixelPoint) {
        let points = area(a, b), strength = Float(editor.brush.opacity) * 0.6
        apply { texture in
            texture.editTarget { bitmap, offset in
                let source = bitmap
                for p in points {
                    let x = p.x - offset.x, y = p.y - offset.y
                    guard source.bounds.contains(x, y) else { continue }
                    // Pondera por alfa para no ensuciar con el color de los píxeles transparentes.
                    var sum = SIMD4<Float>.zero, weight: Float = 0, count: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 where source.bounds.contains(x + dx, y + dy) {
                            let c = source[x + dx, y + dy].floats
                            sum += SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, 0)
                            weight += c.w
                            count += 1
                        }
                    }
                    guard weight > 0 else { continue }
                    let average = SIMD4(sum.x / weight, sum.y / weight, sum.z / weight, weight / count), old = source[x, y].floats
                    let from = old.w == 0 ? SIMD4(average.x, average.y, average.z, 0) : old
                    bitmap[x, y] = Pixel(floats: from + (average - from) * strength)
                }
            }
        }
    }

    private func clone(from a: PixelPoint, to b: PixelPoint) {
        guard let source = editor.cloneSource else { return }
        let shift = PixelPoint(source.x - start.x, source.y - start.y), base = original.paintTarget
        let points = area(a, b).filter { touched.insert($0).inserted }, opacity = Float(editor.brush.opacity)
        apply { texture in
            texture.editTarget { bitmap, offset in
                for p in points {
                    let pixel = base.bitmap[p.x + shift.x - offset.x, p.y + shift.y - offset.y]
                    bitmap[p.x - offset.x, p.y - offset.y] = BlendMode.normal.blend(bitmap[p.x - offset.x, p.y - offset.y], pixel, opacity: opacity)
                }
            }
        }
    }

    // MARK: Selección

    private func select(_ flags: NSEvent.ModifierFlags) {
        let w = original.width, h = original.height
        let mask: PixelMask
        switch editor.selectionShape {
        case .rectangle:
            var rect = PixelRect(from: start, to: current)
            if Settings.shared.bool("nearest_rectangle_select"), let a = exactStart, let b = exact {
                let low = simd_min(a, b).rounded(.toNearestOrAwayFromZero), high = simd_max(a, b).rounded(.toNearestOrAwayFromZero)
                rect = PixelRect(x: Int(low.x), y: Int(low.y), width: Int(high.x - low.x), height: Int(high.y - low.y))
            }
            mask = .rectangle(rect, width: w, height: h)
        case .ellipse: mask = .ellipse(PixelRect(from: start, to: current), width: w, height: h)
        case .lasso, .polygon: mask = .polygon(lasso, width: w, height: h)
        case .wand, .color:
            mask = Raster.flood(original.bitmap, from: current, tolerance: editor.tolerance, contiguous: editor.selectionShape == .wand)
        }
        let operation: PixelMask.Operation = flags.contains(.shift) ? .add : flags.contains(.command) ? .subtract : editor.selectionOperation
        let size = mask.bounds
        editor.combine(mask, with: startMask, operation, texture: textureID)
        guard let size, ![.wand, .color].contains(editor.selectionShape) else { return }
        measure = [.init(value: "\(size.width) × \(size.height)")]
        if showsStatus { editor.status("\(size.width) × \(size.height)") }
    }

    private func drag(_ point: PixelPoint) {
        guard var piece = floating, changesPixels || point != start else { return }
        changesPixels = true
        let delta = V2(Double(point.x - start.x), Double(point.y - start.y))
        piece.box.center += delta
        editor.placePixels(piece)
        measure = Measurement.offset(V3(delta.x, delta.y, 0))
    }
}
