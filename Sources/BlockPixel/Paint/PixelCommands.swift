import AppKit
import simd

/// Órdenes que solo tienen sentido sobre la textura: lo elegido, el texto y el desplazamiento con repetición.
enum PixelCommands {
    static func register() {
        func picked(_ editor: Editor) -> Bool { editor.mode == .paint && editor.mask != nil }
        func add(_ id: String, _ symbol: String, keys: [KeyCombo] = [], _ title: (Phrase, Phrase), enabled: @escaping (Editor) -> Bool = { $0.mode == .paint && $0.activeTexture != nil }, run: @escaping (Editor) -> Void) {
            Actions.add(id, "texture", symbol, keys: keys, title: title, enabled: enabled, run: run)
        }
        add("fill_pixels", "square.fill", keys: [KeyCombo("backspace", .option)], ("Rellenar la selección con el color", "Fill selection with color"), enabled: picked) { fill($0) }
        add("stroke_pixels", "square", ("Dibujar el borde de la selección", "Stroke selection"), enabled: picked) { stroke($0) }
        add("select_painted_pixels", "person.and.background.dotted", ("Seleccionar lo que tiene color", "Select what has color")) { selectPainted($0) }
        add("drop_pixels", "checkmark", keys: [KeyCombo("return")], ("Soltar la selección en su lugar", "Drop selection in place"), enabled: picked) { $0.setMask(nil) }
        add("insert_pixel_text", "textformat", keys: [KeyCombo("t", .option)], ("Insertar texto…", "Insert text…")) { insertText($0) }
        add("wrap_texture_half", "arrow.triangle.2.circlepath", ("Correr media textura para ver la unión", "Offset by half to check the seam")) { wrapHalf($0) }
        let arrows: [(String, String, V2, (Phrase, Phrase))] = [
            ("left", "arrow.left", V2(-1, 0), ("Correr lo elegido a la izquierda", "Nudge selection left")), ("right", "arrow.right", V2(1, 0), ("Correr lo elegido a la derecha", "Nudge selection right")),
            ("up", "arrow.up", V2(0, -1), ("Correr lo elegido hacia arriba", "Nudge selection up")), ("down", "arrow.down", V2(0, 1), ("Correr lo elegido hacia abajo", "Nudge selection down")),
        ]
        for (key, symbol, direction, title) in arrows {
            add("nudge_pixels_\(key)", symbol, keys: [KeyCombo(key), KeyCombo(key, .shift)], title, enabled: picked) { editor in
                let step = NSEvent.modifierFlags.contains(.shift) ? 8.0 : 1.0
                editor.transformPixels(tr("Mover selección", "Move selection")) { $0.center += direction * step }
            }
        }
        for (shape, keys) in [(SelectionShape.rectangle, []), (.ellipse, [KeyCombo("m", .shift)]), (.lasso, [KeyCombo("q")]), (.polygon, [KeyCombo("q", .shift)]), (.wand, [KeyCombo("w")]), (.color, [])] {
            Actions.addSelectionShape(shape, keys)
        }
    }

    /// Copia lo elegido y lo deja al lado, si entra, listo para acomodarlo.
    static func duplicate(_ editor: Editor) {
        guard let texture = editor.activeTexture, editor.mask != nil else { return }
        editor.document.begin(Actions.title("duplicate"))
        guard var piece = editor.liftPixels(texture.id, leavesCopy: true) else { editor.document.cancel(); return }
        let area = piece.box.area, steps = [V2(Double(area.width), 0), V2(0, Double(area.height)), V2(-Double(area.width), 0), V2(0, -Double(area.height))]
        let fits = steps.first { step in
            let x = area.x + Int(step.x), y = area.y + Int(step.y)
            return x >= 0 && y >= 0 && x + area.width <= texture.width && y + area.height <= texture.height
        }
        piece.box.center += fits ?? V2(1, 1)
        editor.placePixels(piece)
        editor.document.commit()
        editor.tool = .select
    }

    static func fill(_ editor: Editor) {
        guard let mask = editor.mask else { return }
        let color = editor.color, brush = editor.brush
        editor.editTexture(Actions.title("fill_pixels")) { $0.adjust(mask: mask) { _, _, pixel in BlendMode.normal.blend(pixel, color, opacity: Float(brush.opacity)) } }
    }

    /// Pinta el borde por dentro de lo elegido, con el grosor del pincel.
    static func stroke(_ editor: Editor) {
        guard let mask = editor.mask else { return }
        var inside = mask
        inside.expand(-max(1, min(64, editor.brush.size)), edges: true)
        let color = editor.color
        editor.editTexture(Actions.title("stroke_pixels")) { $0.adjust(mask: mask) { x, y, pixel in inside[x, y] ? pixel : color } }
    }

    static func selectPainted(_ editor: Editor) {
        guard let texture = editor.activeTexture else { return }
        let target = texture.paintTarget
        var mask = PixelMask(width: texture.width, height: texture.height)
        for y in 0..<texture.height { for x in 0..<texture.width where target.bitmap[x - target.offset.x, y - target.offset.y].w > 0 { mask[x, y] = true } }
        guard !mask.isEmpty else { editor.status(tr("No hay nada pintado", "There is nothing painted")); return }
        editor.setMask(mask)
        editor.tool = .select
    }

    /// Corre la imagen media textura y lo que sale por un lado entra por el otro: deja la unión del mosaico en el centro.
    static func wrapHalf(_ editor: Editor) {
        editor.editTexture(Actions.title("wrap_texture_half")) { texture in
            texture.makeRoom()
            let target = texture.paintTarget, w = texture.width, h = texture.height
            texture.adjust { x, y, pixel in
                guard x >= 0, y >= 0, x < w, y < h else { return pixel }
                return target.bitmap[(x + w / 2) % w - target.offset.x, (y + h / 2) % h - target.offset.y]
            }
        }
    }

    static func insertText(_ editor: Editor) {
        guard let texture = editor.activeTexture else { return }
        let fonts = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }, color = editor.color
        let seen = editor.canvas?.visiblePixels ?? .init(x: 0, y: 0, width: 0, height: 0), center = PixelBox(seen.isEmpty ? PixelRect(x: 0, y: 0, width: texture.width, height: texture.height) : seen).center
        // Geneva se lee bien en píxeles enteros desde 9, y sus múltiplos quedan parejos.
        let size: Double = texture.height <= 64 ? 9 : texture.height <= 256 ? 12 : 24
        let before = editor.document.pixels
        editor.tool = .select
        Prompts.pixelText(editor, fonts: fonts, size: size) { project, values in
            editor.document.pixels = before
            guard let index = project.textureIndex(texture.id),
                  let image = render(values["text"]?.string ?? "", font: values["font"]?.string ?? "", size: values["size"]?.double ?? size, smooth: values["smooth"]?.bool ?? false, color: color) else { return }
            if project.textures[index].layersEnabled {
                let layer = Layer(name: tr("texto", "text"), bitmap: Bitmap(width: texture.width, height: texture.height))
                project.textures[index].layers.append(layer)
                project.textures[index].selectedLayer = layer.id
            }
            project.textures[index].makeRoom()
            var piece = FloatingPixels(project.textures[index], image: image, box: PixelBox(center: center, size: V2(Double(image.width), Double(image.height))).aligned)
            piece.place(in: &project.textures[index])
            project.textures[index].isSaved = false
            editor.document.pixels.floating = piece
            editor.maskByTexture[texture.id] = piece.mask
        }
    }

    /// Texto en píxeles enteros, o con bordes suaves.
    static func render(_ text: String, font name: String, size: Double, smooth: Bool, color: Pixel) -> Bitmap? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let font = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .medium)
        // En árabe, hindi o tailandés las letras se unen: ahí el texto va entero. En el resto, letra por letra y sin que se toquen.
        let joins = text.unicodeScalars.contains { (0x590..<0x1E00).contains($0.value) && !(0x1100..<0x1200).contains($0.value) }
        guard !smooth, !joins else { return raster(text, font, smooth: smooth, color).flatMap { image in image.contentBounds.map(image.cropped) } }
        var glyphs: [(image: Bitmap, x: Int)] = [], pen = 0, edge = Int.min / 2, height = 1
        for character in text {
            let letter = String(character), advance = max(1, Int(NSAttributedString(string: letter, attributes: [.font: font]).size().width.rounded()))
            if let image = raster(letter, font, smooth: false, color), let area = image.contentBounds {
                // Una columna libre entre letra y letra, como mínimo.
                pen = max(pen, edge + 2 - (area.x - margin))
                glyphs.append((image, pen))
                edge = pen + area.maxX - 1 - margin
                height = max(height, image.height)
            }
            pen += advance
        }
        guard !glyphs.isEmpty else { return nil }
        var result = Bitmap(width: min(8192, glyphs.map { $0.x + $0.image.width }.max()!), height: height)
        for glyph in glyphs { result.draw(glyph.image, atX: glyph.x, y: height - glyph.image.height) }
        return result.contentBounds.map(result.cropped)
    }

    private static let margin = 4

    /// Dibuja un texto con margen alrededor; todos los de una misma letra comparten la línea de base.
    private static func raster(_ text: String, _ font: NSFont, smooth: Bool, _ color: Pixel) -> Bitmap? {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white]), bounds = string.size()
        let width = min(8192, Int(bounds.width.rounded(.up)) + margin * 2), height = min(4096, Int(bounds.height.rounded(.up)) + margin * 2)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setShouldAntialias(smooth)
        context.setAllowsFontSmoothing(false)
        context.setShouldSubpixelPositionFonts(smooth)
        context.setShouldSubpixelQuantizeFonts(smooth)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(at: CGPoint(x: margin, y: margin))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var image = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let level = data[y * context.bytesPerRow + x], alpha = smooth ? UInt8(Int(level) * Int(color.w) / 255) : level >= 128 ? color.w : 0
                if alpha > 0 { image[x, y] = Pixel(color.x, color.y, color.z, alpha) }
            }
        }
        return image
    }
}

extension Actions {
    /// Elegir una forma de selección también pasa a esa herramienta.
    static func addSelectionShape(_ shape: SelectionShape, _ keys: [KeyCombo]) {
        let id = "pixel_selection_\(shape.rawValue)"
        append(Action(id: id, category: "tools", title: { tr("Seleccionar: ", "Select: ") + shape.title }, symbol: shape.symbol, enabled: { $0.mode == .paint },
                      checked: { $0.tool == .select && $0.selectionShape == shape }, run: { $0.selectionShape = shape; $0.tool = .select }), keys: keys)
    }
}
