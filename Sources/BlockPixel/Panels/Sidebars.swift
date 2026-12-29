import SwiftUI
import UniformTypeIdentifiers

// MARK: - Texturas

struct TextureProperties: View {
    @ObservedObject var editor: Editor
    let texture: Texture
    private func bind<T>(_ value: T, _ set: @escaping (inout Texture, T) -> Void) -> Binding<T> {
        Binding(get: { value }, set: { new in
            editor.document.perform(tr("Propiedades de la textura", "Texture properties"), [.textures, .nodes]) { project, _ in if let i = project.textureIndex(texture.id) { set(&project.textures[i], new) } }
        })
    }

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                Row(tr("Nombre", "Name")) { TextField("", text: bind(texture.name) { if !$1.isEmpty { $0.name = $1 } }).textFieldStyle(.roundedBorder) }
                Row(tr("Tamaño UV", "UV size")) {
                    HStack { NumberField(value: bind(texture.uvWidth) { $0.uvWidth = max(1, $1) }, range: 1...16384); NumberField(value: bind(texture.uvHeight) { $0.uvHeight = max(1, $1) }, range: 1...16384) }
                }
                RowPicker(tr("Dibujo", "Render mode"), selection: bind(texture.renderMode) { $0.renderMode = $1 }) {
                    ForEach(Texture.RenderMode.allCases, id: \.self) { Text([tr("Normal", "Default"), tr("Emisiva", "Emissive"), tr("Aditiva", "Additive"), tr("Por capas", "Layered")][Texture.RenderMode.allCases.firstIndex(of: $0)!]).tag($0) }
                }
                RowPicker(tr("Lados", "Sides"), selection: bind(texture.sides) { $0.sides = $1 }) { ForEach(Texture.Sides.allCases, id: \.self) { Text(tl("settings.render_sides.\($0.rawValue)")).tag($0) } }
                RowPicker(tr("Fuera del borde", "Outside the edge"), selection: bind(texture.wrap) { $0.wrap = $1 }) {
                    ForEach(Texture.Wrap.allCases, id: \.self) { Text([tr("Nada", "Nothing"), tr("Repetir", "Repeat"), tr("Extender", "Clamp")][Texture.Wrap.allCases.firstIndex(of: $0)!]).tag($0) }
                }
                RowPicker(tr("Canal PBR", "PBR channel"), selection: bind(texture.pbrChannel) { $0.pbrChannel = $1 }) {
                    ForEach(Texture.PBRChannel.allCases, id: \.self) { Text([tr("Color", "Color"), tr("Normales", "Normals"), tr("Altura", "Height"), "MER"][Texture.PBRChannel.allCases.firstIndex(of: $0)!]).tag($0) }
                }
                if !editor.project.textureGroups.isEmpty {
                    RowPicker(tr("Material", "Material"), selection: bind(texture.group) { $0.group = $1 }) { Text(tr("Ninguno", "None")).tag(""); ForEach(editor.project.textureGroups, id: \.id) { Text($0.name).tag($0.id) } }
                }
                if let i = editor.project.textureGroups.firstIndex(where: { $0.id == texture.group && $0.isMaterial }) { MaterialFields(editor: editor, index: i) }
                if texture.frameCount > 1 {
                    Row(tr("Cuadros por segundo", "Frames per second")) { NumberField(value: bind(texture.fps) { $0.fps = max(0.1, $1) }, range: 0.1...120).frame(width: 60) }
                    RowPicker(tr("Orden", "Order"), selection: bind(texture.frameOrder) { $0.frameOrder = $1 }) {
                        ForEach(Texture.FrameOrder.allCases, id: \.self) { Text([tr("Adelante", "Forward"), tr("Atrás", "Backward"), tr("Ida y vuelta", "Ping-pong"), tr("Propio", "Custom")][Texture.FrameOrder.allCases.firstIndex(of: $0)!]).tag($0) }
                    }
                    if texture.frameOrder == .custom { TextField("0 1 2 1", text: bind(texture.customFrames) { $0.customFrames = $1 }).textFieldStyle(.roundedBorder) }
                    Toggle(tr("Fundir entre cuadros", "Blend frames"), isOn: bind(texture.frameInterpolate) { $0.frameInterpolate = $1 })
                    Stepper(tr("Cuadro \(editor.textureFrame + 1) de \(texture.frameCount)", "Frame \(editor.textureFrame + 1) of \(texture.frameCount)"), value: $editor.textureFrame, in: 0...(texture.frameCount - 1))
                }
            }
            .controlSize(.small)
        }
    }
}

/// Valores del material cuando no tiene mapas propios.
private struct MaterialFields: View {
    let editor: Editor
    let index: Int

    var body: some View {
        let group = editor.project.textureGroups[index]
        ForEach(0..<3, id: \.self) { i in
            Row([tr("Metal", "Metalness"), tr("Emisión", "Emissive"), tr("Rugosidad", "Roughness")][i]) {
                Slider(value: Binding(get: { group.mer[i] }, set: { value in
                    if !editor.document.isEditing { editor.document.begin(tr("Material", "Material")) }
                    editor.document.update(.textures) { project, _ in project.textureGroups[index].mer[i] = value.rounded() }
                }), in: 0...255) { editing in if !editing { editor.document.commit() } }
            }
        }
    }
}

struct LayerPanel: View {
    @ObservedObject var editor: Editor

    private func edit(_ name: String, _ body: @escaping (inout Texture) -> Void) { editor.editTexture(name, body) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelHeader(tr("Capas", "Layers"), symbol: "square.3.layers.3d") { ForEach(["create_empty_layer", "merge_layer_down", "enable_texture_layers"], id: \.self) { ActionButton(editor: editor, id: $0) } }
                .padding(.horizontal, -10)
            if let texture = editor.activeTexture, texture.layersEnabled {
                SlimScroll { VStack(spacing: 1) { ForEach(texture.layers.reversed(), id: \.id) { layer in row(layer, texture) } } }.frame(height: min(176, CGFloat(texture.layers.count) * 29))
                if let index = texture.activeLayer {
                    let layer = texture.layers[index]
                    HStack {
                        Text(tr("Opacidad", "Opacity")).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                        Slider(value: Binding(get: { layer.opacity }, set: { value in
                            if !editor.document.isEditing { editor.document.begin(tr("Opacidad de capa", "Layer opacity")) }
                            editor.document.update(.textures) { project, _ in if let i = project.textureIndex(texture.id) { project.textures[i].layers[index].opacity = value.rounded(); project.textures[i].composite() } }
                        }), in: 0...100) { editing in if !editing { editor.document.commit() } }
                        Text("\(Int(layer.opacity))").font(.caption).monospacedDigit().frame(width: 26)
                    }
                    RowPicker(tr("Mezcla", "Blend"), titleWidth: 60, selection: Binding(get: { layer.blend }, set: { new in edit(tr("Mezcla de capa", "Layer blend")) { $0.layers[index].blend = new; $0.composite() } })) {
                        ForEach(BlendMode.allCases, id: \.self) { Text(tl("action.blend_mode.\($0.rawValue)")).tag($0) }
                    }
                }
            }
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.bottom, editor.activeTexture?.layersEnabled == true ? 10 : 0)
    }

    private func row(_ layer: Layer, _ texture: Texture) -> some View {
        let isActive = texture.activeLayer.map { texture.layers[$0].id } == layer.id
        return HStack {
            Button { edit(tr("Mostrar capa", "Toggle layer")) { t in if let i = t.layers.firstIndex(where: { $0.id == layer.id }) { t.layers[i].visible.toggle(); t.composite() } } } label: { Image(systemName: layer.visible ? "eye" : "eye.slash") }.buttonStyle(.plain)
            Image(systemName: layer.isGroup ? "folder" : "square").foregroundStyle(.secondary)
            Text(layer.name).lineLimit(1)
            Spacer()
        }
        .padding(.leading, layer.parent.isEmpty ? 0 : 14).padding(5)
        .background(isActive ? Theme.accent(.paint).opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onPress { editor.document.update(.textures) { project, _ in if let i = project.textureIndex(texture.id) { project.textures[i].selectedLayer = layer.id } } }
        .contextMenu {
            MenuItem(tr("Subir", "Move up"), "arrow.up") { move(layer, 1) }
            MenuItem(tr("Bajar", "Move down"), "arrow.down") { move(layer, -1) }
            MenuItem("duplicate_layer", in: editor)
            MenuItem("merge_layer_down", in: editor)
            Divider()
            MenuItem(tr("Borrar capa", "Delete layer"), "trash", role: .destructive) { edit(tr("Borrar capa", "Delete layer")) { t in if t.layers.count > 1 { t.layers.removeAll { $0.id == layer.id }; t.composite() } } }
        }
        .draggable(layer.id)
        .dropDestination(for: String.self) { ids, _ in
            edit(tr("Ordenar capas", "Reorder layers")) { t in
                guard let from = t.layers.firstIndex(where: { $0.id == ids.first }), let to = t.layers.firstIndex(where: { $0.id == layer.id }), from != to else { return }
                t.layers.insert(t.layers.remove(at: from), at: to)
                t.composite()
            }
            return true
        }
    }

    private func move(_ layer: Layer, _ delta: Int) {
        edit(tr("Ordenar capas", "Reorder layers")) { t in
            guard let i = t.layers.firstIndex(where: { $0.id == layer.id }), t.layers.indices.contains(i + delta) else { return }
            t.layers.swapAt(i, i + delta)
            t.composite()
        }
    }
}

struct CollectionPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if !editor.project.collections.isEmpty {
            Section(tr("Colecciones", "Collections")) {
                ForEach(editor.project.collections, id: \.id) { item in
                    HStack {
                        Image(systemName: "square.stack.3d.up")
                        Text(item.name)
                        Spacer()
                        Text("\(item.children.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onPress { editor.document.select { $0.nodes = item.children.filter { editor.project[$0] != nil } } }
                    .contextMenu {
                        MenuItem(tr("Usar la selección actual", "Set to current selection"), "checkmark.square") { editor.document.perform(tr("Cambiar colección", "Change collection")) { project, selection in if let i = project.collections.firstIndex(where: { $0.id == item.id }) { project.collections[i].children = selection.nodes } } }
                        MenuItem(tr("Borrar colección", "Delete collection"), "trash", role: .destructive) { editor.document.perform(tr("Borrar colección", "Delete collection")) { project, _ in project.collections.removeAll { $0.id == item.id } } }
                    }
                }
            }
        }
    }
}

// MARK: - UV

/// Lista de caras del cubo para elegirlas, rotarlas u ocultarlas.
struct CubeFaceEditor: View {
    @ObservedObject var editor: Editor
    let node: Node
    let cube: Cube

    var body: some View {
        ForEach(Side.allCases, id: \.self) { side in
            let face = cube[side], ids = Set(editor.uvContour(UVFaceID(node: node.id, face: side.rawValue)).map(\.id)), chosen = !ids.isEmpty && ids.isSubset(of: editor.uvSelection)
            HStack(spacing: 6) {
                Button { editor.uvSelection = NSEvent.modifierFlags.contains(.shift) ? editor.uvSelection.symmetricDifference(ids) : ids } label: {
                    Text(side.title).frame(width: 52, alignment: .leading).foregroundStyle(chosen ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
                Text("\(JSON.format(roundTo(face.uv.x, 2))), \(JSON.format(roundTo(face.uv.y, 2)))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button { set(side) { $0.rotation = ($0.rotation + 90) % 360 } } label: { Text("\(face.rotation)°").font(.caption).monospacedDigit() }.buttonStyle(.borderless).help(tr("Girar la textura", "Rotate texture"))
                Button { set(side) { $0.texture = $0.texture == .none ? editor.selection.texture.map(TextureRef.id) ?? .unset : .none } } label: { Image(systemName: face.texture == .none ? "eye.slash" : "eye") }.buttonStyle(.borderless)
            }
        }
    }

    private func set(_ side: Side, _ body: @escaping (inout CubeFace) -> Void) {
        editor.document.perform(tr("Cambiar cara", "Change face")) { project, selection in for id in selection.nodes { project.edit(id) { if $0.cube != nil { body(&$0.cube![side]) } } } }
    }
}

// MARK: - Color y pincel

struct ColorPanel: View {
    @ObservedObject var editor: Editor
    @State private var hue = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let hsv = editor.color.hsv
            if Settings.shared.string("color_picker_style") == "wheel" { ColorWheel(hue: $hue, saturation: hsv.s, value: hsv.v, set: set) } else {
                SaturationBox(hue: hue, saturation: hsv.s, value: hsv.v) { set(hue, $0, $1) }
                HueBar(hue: hue) { hue = $0; set($0, editor.color.hsv.s, editor.color.hsv.v) }
            }
            HStack(spacing: 8) {
                ColorSwatches(editor: editor, size: 24)
                HexField(color: $editor.color)
                IconToggle(symbol: "eyedropper", help: tl("action.pick_screen_color"), isOn: false) {
                    NSColorSampler().show { sampled in if let c = sampled?.usingColorSpace(.sRGB) { editor.pick(Pixel(UInt8(c.redComponent * 255), UInt8(c.greenComponent * 255), UInt8(c.blueComponent * 255), 255)) } }
                }
            }
        }
        .padding(10)
        .onAppear { hue = editor.color.hsv.h }
        .onChange(of: editor.color) { _, new in let next = new.hsv; if next.s > 0.01, next.v > 0.01 { hue = next.h } }
    }

    private func set(_ h: Double, _ s: Double, _ v: Double) { editor.color = Pixel(h: h, s: s, v: v) }
}

private struct HexField: View {
    @Binding var color: Pixel
    @State private var text = ""

    var body: some View {
        TextField("#", text: $text).textFieldStyle(.roundedBorder).monospaced()
            .onAppear { text = color.hex }
            .onChange(of: color) { _, new in text = new.hex }
            .onSubmit { if let new = Pixel(hex: text) { color = new } else { text = color.hex } }
    }
}

private struct SaturationBox: View {
    let hue: Double, saturation: Double, value: Double
    let set: (Double, Double) -> Void

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color(hue: hue / 360, saturation: 1, brightness: 1))
                LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                Circle().stroke(.white, lineWidth: 2).shadow(radius: 1).frame(width: 12, height: 12).offset(x: saturation * area.size.width - 6, y: (1 - value) * area.size.height - 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .gesture(DragGesture(minimumDistance: 0).onChanged { set(clamp($0.location.x / area.size.width, 0, 1), 1 - clamp($0.location.y / area.size.height, 0, 1)) })
        }
        .frame(height: 132)
    }
}

private struct HueBar: View {
    let hue: Double
    let set: (Double) -> Void

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                LinearGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }, startPoint: .leading, endPoint: .trailing).clipShape(Capsule())
                Circle().stroke(.white, lineWidth: 2).shadow(radius: 1).frame(width: 14, height: 14).offset(x: hue / 360 * area.size.width - 7)
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { set(clamp($0.location.x / area.size.width, 0, 0.9999) * 360) })
        }
        .frame(height: 14).padding(.horizontal, 1)
    }
}

private struct ColorWheel: View {
    @Binding var hue: Double
    let saturation: Double, value: Double
    let set: (Double, Double, Double) -> Void

    var body: some View {
        GeometryReader { area in
            let r = min(area.size.width, area.size.height) / 2, center = CGPoint(x: area.size.width / 2, y: area.size.height / 2)
            ZStack {
                Circle().fill(AngularGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: r))
                Circle().fill(.black.opacity(1 - value))
                Circle().stroke(.white, lineWidth: 2).frame(width: 12, height: 12).offset(x: cos(radians(hue)) * saturation * r, y: sin(radians(hue)) * saturation * r)
            }
            .frame(width: r * 2, height: r * 2).position(center)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let d = V2(drag.location.x - center.x, drag.location.y - center.y)
                hue = (degrees(atan2(d.y, d.x)) + 360).truncatingRemainder(dividingBy: 360)
                set(hue, min(1, d.length / r), max(value, 0.02))
            })
        }
        .frame(height: 170)
        Slider(value: Binding(get: { value }, set: { set(hue, saturation, $0) }), in: 0...1) { Text(tr("Brillo", "Value")) }
    }
}

/// Paleta en el orden del archivo, con los colores pegados para verla de un vistazo.
struct PalettePanel: View {
    @ObservedObject var editor: Editor
    /// Alto máximo de la rejilla; nil para usar todo el lugar.
    var maxHeight: CGFloat?
    @State private var width: CGFloat = 250

    /// Pocos colores se ven más grandes; muchos, en más columnas.
    private var columns: Int { let widest = max(6, Int(width / 21)); return editor.palette.count <= widest * 3 ? clamp(Int((Double(editor.palette.count) / 3).rounded(.up)), 8, widest) : widest }
    private var cell: CGFloat { width / CGFloat(columns) }
    private var content: CGFloat { CGFloat((editor.palette.count + columns - 1) / columns) * cell + 10 }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            PanelHeader(tr("Paleta", "Palette"), symbol: "swatchpalette") {
                Text("\(editor.palette.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                IconToggle(symbol: "plus", help: tl("action.add_to_palette"), isOn: false) { if !editor.palette.contains(editor.color) { editor.palette.append(editor.color) } }
                Menu { menu } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("Opciones de la paleta", "Palette options"))
            }
            if editor.brush.ink == .shading { Text(tr("Elige la rampa con ⇧ o ⌘ clic, de oscuro a claro.", "Pick the ramp with ⇧ or ⌘ click, dark to light.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6) }
            SlimScroll {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
                    ForEach(Array(editor.palette.enumerated()), id: \.offset) { i, color in swatch(i, color) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).padding(.horizontal, 10).padding(.bottom, 10)
                .background(GeometryReader { area in Color.clear.onAppear { width = max(60, area.size.width - 20) }.onChange(of: area.size.width) { _, new in width = max(60, new - 20) } })
            }
            .frame(height: maxHeight.map { min($0, content) }).frame(maxHeight: maxHeight == nil ? .infinity : nil)
        }
    }

    private func swatch(_ i: Int, _ color: Pixel) -> some View {
        let isChosen = editor.paletteSelection.contains(i), isCurrent = color == editor.color
        return Rectangle().fill(color.color).frame(height: cell)
            .overlay { if isChosen || isCurrent { Rectangle().strokeBorder(.white, lineWidth: 2).overlay(Rectangle().strokeBorder(.black.opacity(0.6), lineWidth: 0.75)) } }
            .help(color.hex).accessibilityLabel(color.hex).accessibilityAddTraits(.isButton)
            .onPress {
                if NSEvent.modifierFlags.contains(.command) { editor.paletteSelection.formSymmetricDifference([i]) }
                else if NSEvent.modifierFlags.contains(.shift), let start = editor.paletteSelection.min() { editor.paletteSelection = Set(min(start, i)...max(start, i)) }
                else { editor.paletteSelection = [i]; editor.color = color }
            }
            .contextMenu {
                MenuItem(tr("Usar como secundario", "Use as secondary"), "square.righthalf.filled") { editor.secondaryColor = color }
                MenuItem(tr("Cambiar por el color actual", "Replace with current color"), "arrow.left.arrow.right") { editor.palette[i] = editor.color }
                MenuItem(tr("Quitar", "Remove"), "trash", role: .destructive) { editor.palette.remove(at: i); editor.paletteSelection = [] }
            }
    }

    @ViewBuilder private var menu: some View {
        MenuItem(tl("action.import_palette") + "…", "square.and.arrow.down") { PalettePanel.importFile(editor) }
        MenuItem(tl("action.export_palette") + "…", "square.and.arrow.up") { FilePrompt.save(PaletteFile.save(editor.palette, name: editor.document.title, fileExtension: "gpl"), name: "palette.gpl") }
        Divider()
        MenuItem(tr("Crear desde la textura", "Create from texture"), "photo") { if let texture = editor.activeTexture { editor.palette = ImageOps.generatePalette(from: texture.bitmap, mask: editor.mask); editor.paletteSelection = [] } }.disabled(editor.activeTexture == nil)
        MenuItem(tl("action.sort_palette"), "arrow.up.arrow.down") { editor.palette.sort { let a = $0.hsv, b = $1.hsv; return (Int(a.h / 30), a.v) < (Int(b.h / 30), b.v) } }
        MenuItem(tr("Paleta inicial (DB32)", "Default palette (DB32)"), "arrow.counterclockwise") { editor.palette = Palette.defaultColors }
    }

    static func importFile(_ editor: Editor) {
        let panel = NSOpenPanel(), replaces = NSButton(checkboxWithTitle: tl("message.import_palette.replace_palette"), target: nil, action: nil)
        panel.allowedContentTypes = PaletteFile.extensions.compactMap { UTType(filenameExtension: $0) }
        replaces.state = .on
        let accessory = NSStackView(views: [replaces])
        accessory.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url, editor, replaces: replaces.state == .on)
    }

    static func load(_ url: URL, _ editor: Editor, replaces: Bool = true) {
        let colors = (try? Data(contentsOf: url)).map { PaletteFile.load($0, fileExtension: url.pathExtension) } ?? []
        guard !colors.isEmpty else { FileFlow.alert(tr("No se encontraron colores en el archivo", "No colors were found in the file"), url.lastPathComponent); return }
        editor.palette = PaletteFile.distinct((replaces ? [] : editor.palette) + colors)
        editor.paletteSelection = []
        editor.status(tr("\(colors.count) colores cargados", "\(colors.count) colors loaded"))
    }
}
