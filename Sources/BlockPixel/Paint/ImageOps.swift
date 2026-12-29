import AppKit
import simd

/// Ajustes de imagen. Cada uno devuelve la función que se aplica por píxel.
enum ImageOps {
    typealias Filter = (Int, Int, Pixel) -> Pixel

    static let invert: Filter = { _, _, p in Pixel(255 - p.x, 255 - p.y, 255 - p.z, p.w) }

    /// Brillo y contraste en porcentaje; 100 no cambia nada.
    static func brightness(_ brightness: Double, contrast: Double) -> Filter {
        let b = Float(brightness / 100), c = Float(contrast / 100)
        return { _, _, p in
            let f = p.floats
            let rgb = (SIMD3(f.x, f.y, f.z) * b - 0.5) * c + 0.5
            return Pixel(floats: SIMD4(rgb, f.w))
        }
    }

    /// Tono en grados, saturación y luminosidad en porcentaje.
    static func hue(_ hue: Double, saturation: Double, lightness: Double) -> Filter {
        { _, _, p in
            guard p.w > 0 else { return p }
            let hsv = p.hsv
            let saturated = Pixel(h: hsv.h + hue, s: clamp(hsv.s * saturation / 100, 0, 1), v: hsv.v, alpha: p.w)
            let f = saturated.floats, amount = Float((lightness - 100) / 100)
            let rgb = SIMD3(f.x, f.y, f.z)
            return Pixel(floats: SIMD4(amount < 0 ? rgb * (1 + amount) : rgb + (1 - rgb) * amount, f.w))
        }
    }

    static func opacity(_ percent: Double) -> Filter {
        { _, _, p in Pixel(p.x, p.y, p.z, UInt8(clamp((Double(p.w) * percent / 100).rounded(), 0, 255))) }
    }

    /// Curva por puntos (0…1), interpolada sin pasarse de los extremos.
    static func curve(_ points: [V2], channels: Set<Int>) -> Filter {
        let sorted = points.sorted { $0.x < $1.x }
        let table = (0..<256).map { i -> UInt8 in
            let x = Double(i) / 255
            guard let next = sorted.firstIndex(where: { $0.x >= x }) else { return UInt8(clamp((sorted.last?.y ?? x) * 255, 0, 255)) }
            if next == 0 { return UInt8(clamp(sorted[0].y * 255, 0, 255)) }
            let a = sorted[next - 1], b = sorted[next], t = (x - a.x) / max(b.x - a.x, 1e-9)
            // Tangentes monótonas, para que la curva no oscile.
            func slope(_ i: Int) -> Double {
                guard i > 0, i < sorted.count - 1 else { return 0 }
                let left = (sorted[i].y - sorted[i - 1].y) / max(sorted[i].x - sorted[i - 1].x, 1e-9)
                let right = (sorted[i + 1].y - sorted[i].y) / max(sorted[i + 1].x - sorted[i].x, 1e-9)
                return left * right <= 0 ? 0 : 2 * left * right / (left + right)
            }
            let end = (b.y - a.y) / max(b.x - a.x, 1e-9)
            let m0 = (next - 1 == 0 ? end : slope(next - 1)) * (b.x - a.x), m1 = (next == sorted.count - 1 ? end : slope(next)) * (b.x - a.x)
            let t2 = t * t, t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * m0 + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * m1
            return UInt8(clamp((y * 255).rounded(), 0, 255))
        }
        return { _, _, p in
            var result = p
            for c in channels { result[c] = table[Int(p[c])] }
            return result
        }
    }

    /// Color más parecido de la paleta, con distancia perceptual aproximada.
    static func nearest(_ pixel: Pixel, in palette: [Pixel]) -> Pixel {
        var best = pixel, distance = Int.max
        for color in palette {
            let mean = (Int(pixel.x) + Int(color.x)) / 2, r = Int(pixel.x) - Int(color.x), g = Int(pixel.y) - Int(color.y), b = Int(pixel.z) - Int(color.z)
            let d = (((512 + mean) * r * r) >> 8) + 4 * g * g + (((767 - mean) * b * b) >> 8)
            if d < distance { distance = d; best = color }
        }
        return Pixel(best.x, best.y, best.z, pixel.w)
    }

    static func limit(to palette: [Pixel]) -> Filter {
        var cache: [Pixel: Pixel] = [:]
        return { _, _, p in
            if p.w == 0 { return p }
            if let old = cache[p] { return old }
            let result = nearest(p, in: palette)
            cache[p] = result
            return result
        }
    }

    static func replace(_ from: Pixel, with to: Pixel, tolerance: Int) -> Filter {
        { _, _, p in p.w > 0 && Pixel(p.x, p.y, p.z, 255).distance(to: Pixel(from.x, from.y, from.z, 255)) <= tolerance ? Pixel(to.x, to.y, to.z, p.w) : p }
    }

    /// Contorno alrededor de lo visible, como el efecto Outline de Aseprite.
    static func outline(_ image: Bitmap, color: Pixel, inside: Bool, corners: Bool) -> Filter {
        { x, y, p in
            var near = [image[x - 1, y], image[x + 1, y], image[x, y - 1], image[x, y + 1]]
            if corners { near += [image[x - 1, y - 1], image[x + 1, y - 1], image[x - 1, y + 1], image[x + 1, y + 1]] }
            if inside { return p.w > 0 && near.contains { $0.w == 0 } ? color : p }
            return p.w == 0 && near.contains { $0.w > 0 } ? color : p
        }
    }

    /// Mapa de normales a partir del brillo.
    static func normalMap(from image: Bitmap, strength: Double) -> Bitmap {
        var result = Bitmap(width: image.width, height: image.height)
        func height(_ x: Int, _ y: Int) -> Double {
            let p = image[((x % image.width) + image.width) % image.width, ((y % image.height) + image.height) % image.height]
            return (Double(p.x) * 0.3 + Double(p.y) * 0.59 + Double(p.z) * 0.11) / 255
        }
        result.transform { x, y, _ in
            let n = simd_normalize(V3((height(x - 1, y) - height(x + 1, y)) * strength, (height(x, y - 1) - height(x, y + 1)) * strength, 1))
            func byte(_ v: Double) -> UInt8 { UInt8(clamp((v * 0.5 + 0.5) * 255, 0, 255).rounded()) }
            return Pixel(byte(n.x), byte(n.y), byte(n.z), 255)
        }
        return result
    }
}

extension Actions {
    static func registerTexture() {
        func filter(_ id: String, _ make: @escaping (Editor) -> ImageOps.Filter) {
            add(id, "texture", enabled: hasTexture) { editor in editor.editTexture(title(id)) { $0.adjust(mask: editor.mask, make(editor)) } }
        }
        /// Cambia el tamaño o la orientación de todas las capas a la vez.
        func reshape(_ id: String, _ symbol: String, keys: [KeyCombo] = [], _ body: @escaping (Bitmap) -> Bitmap, move: @escaping (Layer, Texture) -> (Int, Int), piece: @escaping (inout PixelBox) -> Void) {
            // Solo al pintar, como en Blockbench: así su atajo no voltea la textura mientras se modela.
            add(id, "texture", symbol, keys: keys, enabled: { inPaint($0) && hasTexture($0) }) { editor in
                // Con algo elegido actúa solo sobre eso.
                if editor.mask != nil { editor.transformPixels(title(id), piece); return }
                editor.editTexture(title(id)) { texture in
                    let old = texture
                    for i in texture.layers.indices where !texture.layers[i].isGroup {
                        (texture.layers[i].x, texture.layers[i].y) = move(old.layers[i], old)
                        texture.layers[i].bitmap = body(old.layers[i].bitmap)
                    }
                    texture.bitmap = body(old.bitmap)
                    if old.width != texture.width { (texture.uvWidth, texture.uvHeight) = (old.uvHeight, old.uvWidth) }
                    texture.composite()
                }
            }
        }
        add("create_texture", "texture", "photo.badge.plus", keys: [KeyCombo("t", [.command, .shift])]) { Prompts.createTexture($0) }
        add("import_texture", "texture", "photo", keys: [KeyCombo("t", .command)]) { FileFlow.importTextures($0) }
        add("save_textures", "texture", "square.and.arrow.down.on.square", title: ("Guardar texturas", "Save textures"), enabled: hasTexture) { TextureFlow.saveAll($0) }
        add("manage_textures", "texture", "folder", title: ("Dónde se guardan las texturas…", "Where textures are saved…"), enabled: hasTexture) { TextureFlow.showManager($0) }
        add("export_texture_copy", "texture", title: ("Guardar una copia de la textura…", "Save a copy of the texture…"), enabled: hasTexture) { TextureFlow.saveCopy($0) }
        add("apply_texture_to_elements", "texture", "paintbrush", enabled: { hasTexture($0) && hasNodes($0) }) { TextureFlow.applyToSelection($0) }
        add("resize_texture", "texture", "arrow.up.left.and.arrow.down.right", enabled: hasTexture) { Prompts.resizeTexture($0) }
        add("crop_texture_to_selection", "texture", "crop", enabled: { $0.mask != nil }) { editor in
            guard let area = editor.mask?.bounds else { return }
            editor.editTexture(title("crop_texture_to_selection")) { texture in
                let scale = texture.uvSize / V2(Double(texture.width), Double(texture.height))
                for i in texture.layers.indices { texture.layers[i].x -= area.x; texture.layers[i].y -= area.y }
                texture.bitmap = texture.bitmap.cropped(to: area)
                (texture.uvWidth, texture.uvHeight) = (Double(area.width) * scale.x, Double(area.height) * scale.y)
                texture.composite()
            }
        }
        reshape("flip_texture_x", "arrow.left.and.right.righttriangle.left.righttriangle.right", keys: [KeyCombo("h", .shift)]) { $0.flipped(horizontal: true) } move: { ($1.width - $0.x - $0.bitmap.width, $0.y) } piece: { ($0.size.x, $0.angle) = (-$0.size.x, -$0.angle) }
        reshape("flip_texture_y", "arrow.up.and.down.righttriangle.up.righttriangle.down", keys: [KeyCombo("v", .shift)]) { $0.flipped(horizontal: false) } move: { ($0.x, $1.height - $0.y - $0.bitmap.height) } piece: { ($0.size.y, $0.angle) = (-$0.size.y, -$0.angle) }
        reshape("rotate_texture_cw", "rotate.right") { $0.rotated(clockwise: true) } move: { ($1.height - $0.y - $0.bitmap.height, $0.x) } piece: { $0.angle += .pi / 2 }
        reshape("rotate_texture_ccw", "rotate.left") { $0.rotated(clockwise: false) } move: { ($0.y, $1.width - $0.x - $0.bitmap.width) } piece: { $0.angle -= .pi / 2 }

        filter("invert_colors") { _ in ImageOps.invert }
        add("adjust_brightness_contrast", "texture", "sun.max", enabled: hasTexture) { Prompts.brightness($0) }
        add("adjust_saturation_hue", "texture", "paintpalette", keys: [KeyCombo("u", .command)], enabled: hasTexture) { Prompts.hue($0) }
        add("adjust_curves", "texture", "point.topleft.down.to.point.bottomright.curvepath", enabled: hasTexture) { Prompts.curves($0) }
        add("adjust_opacity", "texture", "circle.lefthalf.filled", enabled: hasTexture) { Prompts.opacity($0) }
        filter("limit_to_palette") { ImageOps.limit(to: $0.palette) }
        add("replace_color", "texture", title: ("Reemplazar color primario por secundario", "Replace primary color with secondary"), enabled: hasTexture) { editor in
            editor.editTexture(title("replace_color")) { $0.adjust(mask: editor.mask, ImageOps.replace(editor.color, with: editor.secondaryColor, tolerance: editor.tolerance)) }
        }
        for (id, pair, inside) in [("outline_outside", ("Contorno por fuera", "Outline outside"), false), ("outline_inside", ("Contorno por dentro", "Outline inside"), true)] as [(String, (Phrase, Phrase), Bool)] {
            add(id, "texture", title: pair, enabled: hasTexture) { editor in
                editor.editTexture(title(id)) { texture in
                    let target = texture.paintTarget, image = target.bitmap
                    let filter = ImageOps.outline(image, color: editor.color, inside: inside, corners: false)
                    texture.adjust(mask: editor.mask) { x, y, p in filter(x - target.offset.x, y - target.offset.y, p) }
                }
            }
        }
        add("split_rgb_into_layers", "texture", enabled: hasTexture) { editor in
            editor.editTexture(title("split_rgb_into_layers")) { texture in
                let source = texture.bitmap
                texture.enableLayers()
                texture.layers = ["R", "G", "B"].enumerated().map { channel, name in
                    var image = source
                    image.transform { _, _, p in var q = Pixel(0, 0, 0, p.w); q[channel] = p[channel]; return q }
                    var layer = Layer(name: name, bitmap: image)
                    layer.blend = channel == 0 ? .normal : .add
                    return layer
                }
                texture.selectedLayer = texture.layers[0].id
                texture.composite()
            }
        }
        add("clear_unused_texture_space", "texture", enabled: hasTexture) { TextureFlow.clearUnused($0) }
        add("create_material", "texture", "circle.hexagongrid", enabled: { $0.activeTexture?.group.isEmpty == true }) { editor in
            guard let source = editor.activeTexture else { return }
            editor.document.perform(title("create_material"), .textures) { project, _ in
                var group = TextureGroup()
                group.name = (source.name as NSString).deletingPathExtension
                group.isMaterial = true
                group.mer.z = 255
                project.textureGroups.append(group)
                if let index = project.textureIndex(source.id) { project.textures[index].group = group.id }
            }
            editor.viewMode = .material
        }
        add("generate_normal_map", "texture", title: ("Generar mapa de normales", "Generate normal map"), enabled: hasTexture) { editor in
            guard let source = editor.activeTexture else { return }
            editor.document.perform(title("generate_normal_map"), .textures) { project, selection in
                guard let index = project.textureIndex(source.id) else { return }
                if project.textures[index].group.isEmpty {
                    var group = TextureGroup()
                    group.name = (source.name as NSString).deletingPathExtension
                    group.isMaterial = true
                    project.textureGroups.append(group)
                    project.textures[index].group = group.id
                }
                var normal = Texture(name: (source.name as NSString).deletingPathExtension + "_normal.png", bitmap: ImageOps.normalMap(from: source.bitmap, strength: 2))
                normal.pbrChannel = .normal
                (normal.uvWidth, normal.uvHeight, normal.group) = (source.uvWidth, source.uvHeight, project.textures[index].group)
                project.textures.append(normal)
                selection.texture = normal.id
            }
            editor.viewMode = .material
        }
        add("extrude_texture", "texture", "cube.transparent", enabled: hasTexture) { editor in
            guard let id = editor.activeTexture?.id else { return }
            editor.document.perform(title("extrude_texture")) { project, selection in if let group = project.extrudeTexture(id) { selection.nodes = [group] } }
        }
        add("brush_from_selection", "texture", "paintbrush.pointed", keys: [KeyCombo("b", .command)], title: ("Pincel desde la selección", "Brush from selection"), enabled: { $0.mask != nil }) { editor in
            guard var texture = editor.activeTexture, let mask = editor.mask, let piece = texture.extract(mask, erase: false) else { return }
            editor.brush.custom = piece.image
            editor.brush.shape = .custom
            editor.tool = .pencil
            editor.setMask(nil)
        }
        for (id, pair, amount) in [("expand_texture_selection", nil, 1), ("shrink_texture_selection", ("Achicar selección de píxeles", "Shrink pixel selection"), -1)] as [(String, (Phrase, Phrase)?, Int)] {
            add(id, "texture", title: pair, enabled: { $0.mask != nil }) { editor in
                guard var mask = editor.mask else { return }
                mask.expand(amount)
                editor.setMask(mask)
            }
        }
        PixelCommands.register()
        add("swap_colors", "texture", "arrow.left.arrow.right", keys: [KeyCombo("x")], enabled: inPaint) { $0.swapColors() }
        add("brush_bigger", "texture", keys: [KeyCombo("+"), KeyCombo("]")], title: ("Agrandar pincel", "Bigger brush"), enabled: inPaint) { TextureFlow.resizeBrush($0, 1) }
        add("brush_smaller", "texture", keys: [KeyCombo("-"), KeyCombo("[")], title: ("Achicar pincel", "Smaller brush"), enabled: inPaint) { TextureFlow.resizeBrush($0, -1) }
        add("pixel_perfect_drawing", "texture", enabled: inPaint, checked: { $0.brush.pixelPerfect }) { $0.brush.pixelPerfect.toggle() }
        add("mirror_painting", "texture", "square.split.2x1", enabled: inPaint, checked: { $0.mirrorPaint }) { $0.mirrorPaint.toggle() }
        add("symmetry_x", "texture", title: ("Simetría horizontal en la textura", "Horizontal texture symmetry"), enabled: inPaint, checked: { $0.symmetry.horizontal }) { $0.symmetry.horizontal.toggle() }
        add("symmetry_y", "texture", title: ("Simetría vertical en la textura", "Vertical texture symmetry"), enabled: inPaint, checked: { $0.symmetry.vertical }) { $0.symmetry.vertical.toggle() }
        add("image_tiled_view", "texture", enabled: inPaint, checked: { $0.tiled }) { $0.tiled.toggle() }
        add("image_onion_skin_view", "texture", enabled: inPaint, checked: { $0.onionSkin }) { $0.onionSkin.toggle() }

        // Capas
        let layered: (Editor) -> Bool = { $0.activeTexture?.layersEnabled == true }
        add("enable_texture_layers", "layers", "square.3.layers.3d", enabled: { hasTexture($0) && !layered($0) }) { editor in editor.editTexture(title("enable_texture_layers")) { $0.enableLayers() } }
        add("disable_texture_layers", "layers", enabled: layered) { editor in editor.editTexture(title("disable_texture_layers")) { $0.disableLayers() } }
        add("create_empty_layer", "layers", "plus.square.on.square", keys: [KeyCombo("n", .shift)], enabled: hasTexture) { editor in
            editor.editTexture(title("create_empty_layer")) { texture in
                texture.enableLayers()
                let layer = Layer(name: tr("capa", "layer") + " \(texture.layers.count + 1)", bitmap: Bitmap(width: texture.width, height: texture.height))
                texture.layers.insert(layer, at: (texture.activeLayer ?? texture.layers.count - 1) + 1)
                texture.selectedLayer = layer.id
            }
        }
        add("duplicate_layer", "layers", title: ("Duplicar capa", "Duplicate layer"), enabled: layered) { editor in
            editor.editTexture(title("duplicate_layer")) { texture in
                guard let index = texture.activeLayer else { return }
                var copy = texture.layers[index]
                copy.id = newUUID()
                texture.layers.insert(copy, at: index + 1)
                texture.selectedLayer = copy.id
                texture.composite()
            }
        }
        add("merge_layer_down", "layers", "arrow.down.to.line", enabled: { layered($0) && ($0.activeTexture?.activeLayer ?? 0) > 0 }) { editor in
            editor.editTexture(title("merge_layer_down")) { texture in
                guard let index = texture.activeLayer, index > 0, !texture.layers[index - 1].isGroup else { return }
                let top = texture.layers[index], below = texture.layers[index - 1]
                var merged = below.bitmap.canvas(width: texture.width, height: texture.height, offsetX: below.x, offsetY: below.y)
                merged.draw(top.bitmap, atX: top.x, y: top.y, mode: top.blend, opacity: Float(top.opacity / 100))
                texture.layers[index - 1].bitmap = merged
                (texture.layers[index - 1].x, texture.layers[index - 1].y) = (0, 0)
                texture.layers.remove(at: index)
                texture.selectedLayer = texture.layers[index - 1].id
                texture.composite()
            }
        }
    }
}
