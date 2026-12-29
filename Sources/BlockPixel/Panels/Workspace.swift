import AppKit
import SwiftUI

// MARK: - Piezas

/// Botón de icono; encendido toma el color del modo.
struct IconToggle: View {
    let symbol: String
    let help: String
    let isOn: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .medium)).frame(width: 26, height: 24)
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(isHovered ? 0.1 : 0)), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.85)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }.help(help).accessibilityLabel(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct ActionButton: View {
    @ObservedObject var editor: Editor
    let id: String

    var body: some View {
        let action = Actions.byID[id], enabled = action?.enabled(editor) ?? false
        IconToggle(symbol: action?.symbol ?? "circle", help: Actions.hint(id), isOn: action?.checked?(editor) ?? false) { Actions.run(id, editor) }
            .disabled(!enabled).opacity(enabled ? 1 : 0.35)
    }
}

/// Grupo de opciones excluyentes dentro de un mismo fondo.
struct OptionStrip<Value: Hashable>: View {
    let options: [(value: Value, symbol: String, title: String, help: String)]
    var showsTitles = false
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    HStack(spacing: 4) {
                        Image(systemName: option.symbol).font(.system(size: 11.5, weight: .medium))
                        if showsTitles { Text(option.title).font(.system(size: 11.5, weight: .medium)).fixedSize() }
                    }
                    .padding(.horizontal, showsTitles ? 8 : 0).frame(minWidth: 26).frame(height: 22)
                    .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.8)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(option.help).accessibilityLabel(option.title).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2).background(Theme.well, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Número con barra: se arrastra para cambiarlo y con un clic se escribe.
struct SliderField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Mayor que 1 da más recorrido a los valores chicos.
    var curve = 1.0
    var isInteger = false
    var width: CGFloat = 104
    var label: (Double) -> String = { JSON.format(roundTo($0, 2)) }
    @State private var start: Double?
    @State private var isTyping = false

    private var fraction: Double { pow(clamp((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0, 1), 1 / curve) }
    private func value(at fraction: Double) -> Double {
        let raw = range.lowerBound + pow(clamp(fraction, 0, 1), curve) * (range.upperBound - range.lowerBound)
        return isInteger ? raw.rounded() : raw
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.well)
            if isTyping {
                HStack(spacing: 4) {
                    Text(title).foregroundStyle(.secondary)
                    NumberField(value: $value, range: range, digits: isInteger ? 0 : 3, takesFocus: true, isPlain: true) { isTyping = false }
                }
                .padding(.horizontal, 7)
            } else {
                Rectangle().fill(.tint).opacity(0.32).frame(width: width * fraction)
                HStack { Text(title).foregroundStyle(.secondary); Spacer(minLength: 2); Text(label(value)).monospacedDigit() }.padding(.horizontal, 7)
            }
        }
        .font(.system(size: 11.5)).lineLimit(1)
        .frame(width: width, height: 24).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
            if start == nil { start = fraction }
            value = value(at: start! + drag.translation.width / width)
        }.onEnded { _ in start = nil })
        .onPress { isTyping = true }
        .help(tr("Arrastra para cambiarlo, o haz clic para escribirlo", "Drag to change it, or click to type"))
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(label(value))
        .accessibilityAdjustableAction { value = value(at: fraction + ($0 == .increment ? 0.05 : -0.05)) }
    }
}

/// Lista desplegable compacta para la barra contextual.
struct CompactPicker<Value: Hashable>: View {
    let title: String
    var symbol: String?
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { ForEach(options, id: \.value) { Text($0.title).tag($0.value) } }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
                Text(options.first { $0.value == selection }?.title ?? "")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5)).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).frame(height: 24)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(title).accessibilityLabel(title)
    }
}

private struct BarDivider: View { var body: some View { Rectangle().fill(Theme.line).frame(width: 1, height: 18).padding(.horizontal, 3) } }

// MARK: - Barra de título

struct ModePicker: View {
    @ObservedObject var editor: Editor

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Mode.allCases, id: \.self) { mode in
                let isOn = editor.mode == mode
                Button { editor.document.mode = mode } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isOn ? mode.filledSymbol : mode.symbol).font(.system(size: 11.5, weight: .semibold))
                        Text(mode.title).font(.system(size: 12, weight: isOn ? .semibold : .medium))
                    }
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(isOn ? AnyShapeStyle(Theme.accent(mode)) : AnyShapeStyle(.clear), in: Capsule())
                    .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.75)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).help(Actions.hint("mode_\(mode.rawValue)")).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .fixedSize().disabled(editor.isPrompting)
        .accessibilityElement(children: .contain).accessibilityLabel(tr("Modo", "Mode"))
    }
}

extension Mode { var filledSymbol: String { self == .edit ? "cube.fill" : self == .paint ? "paintbrush.pointed.fill" : "play.rectangle.fill" } }

// MARK: - Riel de herramientas

extension Tool {
    static func groups(_ mode: Mode) -> [[Tool]] {
        switch mode {
        case .edit: return [[.move, .resize, .rotate, .pivot, .stretch], [.extrude, .inset, .loopCut, .knife], [.vertexSnap, .seam, .weight]]
        case .paint: return [[.pencil, .eraser, .spray, .blur, .clone], [.fill, .gradient, .shape, .picker], [.select, .moveLayer, .pan]]
        case .animate: return [[.rotate, .move, .resize]]
        }
    }
}

struct ToolRail: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(Tool.groups(editor.mode).enumerated()), id: \.offset) { i, group in
                if i > 0 { Rectangle().fill(Theme.line).frame(width: 22, height: 1).padding(.vertical, 4) }
                ForEach(group, id: \.self) { tool in RailButton(tool: tool, isOn: editor.tool == tool, isReady: editor.mode != .edit || tool.works(with: editor.meshMode)) { editor.use(tool) } }
            }
            Spacer(minLength: 0)
            if editor.mode == .paint { ColorSwatches(editor: editor, size: 22).padding(.bottom, 4) }
        }
        .padding(.vertical, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Theme.accent(editor.mode))
    }

    private struct RailButton: View {
        let tool: Tool
        let isOn: Bool
        /// Apagada cuando no trabaja con lo que se está eligiendo; al tocarla explica qué hace falta.
        let isReady: Bool
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                Image(systemName: tool.symbol).font(.system(size: 15, weight: .medium)).frame(width: 34, height: 32)
                    .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(isHovered && isReady ? 0.1 : 0)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(isReady ? 0.8 : 0.25)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { isHovered = $0 }.help(isReady ? Actions.hint(tool.rawValue) : "\(tool.title): \(tool.requirement)").accessibilityLabel(tool.title).accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}

/// Color primario y secundario; un clic los intercambia.
struct ColorSwatches: View {
    @ObservedObject var editor: Editor
    var size: CGFloat = 26

    var body: some View {
        let offset = size * 0.45
        ZStack(alignment: .topLeading) {
            swatch(editor.secondaryColor).offset(x: offset, y: offset)
            swatch(editor.color)
        }
        .frame(width: size + offset, height: size + offset, alignment: .topLeading)
        .contentShape(Rectangle()).onPress { editor.swapColors() }.help(Actions.hint("swap_colors"))
        .accessibilityElement().accessibilityLabel(Actions.title("swap_colors")).accessibilityAddTraits(.isButton)
    }

    private func swatch(_ color: Pixel) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.color).frame(width: size, height: size)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.panel, lineWidth: 1.5))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.25), lineWidth: 0.5))
    }
}

// MARK: - Barra contextual

/// Opciones de lo que se está usando, siempre en el mismo lugar.
struct ContextBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                options(titles: true)
                options(titles: false)
                ScrollView(.horizontal, showsIndicators: false) { options(titles: false) }
            }
            Spacer(minLength: 4)
            layoutControls
        }
        .padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Theme.accent(editor.mode))
    }

    @ViewBuilder private func options(titles: Bool) -> some View {
        HStack(spacing: 6) {
            switch editor.mode {
            case .edit: editOptions(titles)
            case .paint: paintOptions(titles)
            case .animate:
                axes
                BarDivider()
                ForEach([("add_keyframe_rotation", tr("Rotación", "Rotation")), ("add_keyframe_position", tr("Posición", "Position")), ("add_keyframe_scale", tr("Escala", "Scale"))], id: \.0) { id, title in
                    Button { Actions.run(id, editor) } label: { HStack(spacing: 5) { Image(systemName: "diamond.fill").font(.system(size: 8)).foregroundStyle(.tint); Text(title) } }
                        .buttonStyle(BarButtonStyle()).help(Actions.hint(id)).disabled(!(Actions.byID[id]?.enabled(editor) ?? false))
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var layoutControls: some View {
        if editor.mode == .paint {
            OptionStrip(options: PaintLayout.allCases.map { ($0, $0.symbol, $0.title, tr("Pintar en: ", "Paint on: ") + $0.title) }, selection: $editor.paintLayout)
        } else {
            CompactPicker(title: tl("action.split_screen"), symbol: editor.splitView.symbol, selection: $editor.splitView, options: SplitView.allCases.map { ($0, $0.shortTitle) })
            if editor.mode == .edit { ActionButton(editor: editor, id: "toggle_uv_editor") }
        }
    }

    // MARK: Edición

    @ViewBuilder private func editOptions(_ titles: Bool) -> some View {
        OptionStrip(options: MeshMode.allCases.map { ($0, $0.symbol, $0.title, Actions.hint("selection_mode_\($0.rawValue)")) }, showsTitles: titles, selection: $editor.meshMode)
        axes
        CompactPicker(title: tr("Paso de la rejilla", "Grid step"), symbol: "grid", selection: Binding(get: { Settings.shared.double("edit_size") }, set: { Settings.shared.set("edit_size", .number($0)); editor.objectWillChange.send() }),
                      options: gridSteps.map { ($0, JSON.format(roundTo(16 / $0, 4))) })
        BarDivider()
        ActionButton(editor: editor, id: "mirror_modeling")
        ActionButton(editor: editor, id: "proportional_editing")
        if editor.tool == .loopCut {
            SliderField(title: tr("Cortes", "Cuts"), value: Binding(get: { Double(editor.loopCuts) }, set: { editor.loopCuts = max(1, Int($0)) }), range: 1...16, isInteger: true, width: 92)
        }
        if editor.proportional { SliderField(title: tr("Alcance", "Range"), value: $editor.proportionalRange, range: 0.5...64, curve: 2, width: 100) }
        if !editor.editedMeshes.isEmpty || !editor.editedCubes.isEmpty {
            BarDivider()
            ForEach(["extrude_mesh_selection", "inset_mesh_selection", "loop_cut", "create_face", "merge_vertices", "dissolve_edges"], id: \.self) { ActionButton(editor: editor, id: $0) }
        }
    }

    private var gridSteps: [Double] {
        let current = Settings.shared.double("edit_size"), base: [Double] = [1, 2, 4, 8, 16, 32, 64, 128]
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    private var axes: some View {
        CompactPicker(title: tr("Ejes del manipulador", "Gizmo axes"), symbol: "move.3d", selection: $editor.space, options: TransformSpace.allCases.map { ($0, $0.title) })
    }

    // MARK: Pintura

    private var opacityLabel: (Double) -> String {
        Settings.shared.string("opacity_range") == "255" ? { "\(Int(($0 * 255).rounded()))" } : { "\(Int(($0 * 100).rounded())) %" }
    }

    private var size: some View {
        let value = editor.tool == .eraser ? $editor.eraserSize : $editor.brush.size
        return SliderField(title: tr("Tamaño", "Size"), value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = max(1, Int($0)) }), range: 1...256, curve: 2.6, isInteger: true)
    }

    private var tolerance: some View {
        SliderField(title: tr("Tolerancia", "Tolerance"), value: Binding(get: { Double(editor.tolerance) }, set: { editor.tolerance = Int($0) }), range: 0...255, isInteger: true, width: 112)
    }

    private var inks: some View {
        Group {
            CompactPicker(title: tr("Tinta", "Ink"), symbol: "drop.fill", selection: $editor.brush.ink, options: Ink.allCases.filter { $0 != .erase }.map { ($0, $0.title) })
            CompactPicker(title: tr("Mezcla", "Blend"), symbol: "square.2.layers.3d", selection: $editor.brush.blend, options: BlendMode.allCases.filter { $0 != .alphaMask && $0 != .setOpacity }.map { ($0, tl("action.blend_mode.\($0.rawValue)")) })
        }
    }

    @ViewBuilder private func paintOptions(_ titles: Bool) -> some View {
        if titles { Text(editor.tool.title).font(.system(size: 12, weight: .semibold)).padding(.leading, 3) }
        switch editor.tool {
        case .pencil, .eraser, .spray, .blur, .clone:
            size
            SliderField(title: tr("Opacidad", "Opacity"), value: $editor.brush.opacity, range: 0...1, label: opacityLabel)
            SliderField(title: tr("Suavidad", "Softness"), value: $editor.brush.softness, range: 0...1, width: 96) { "\(Int(($0 * 100).rounded()))" }
            OptionStrip(options: [(Brush.Shape.square, "square.fill", tr("Cuadrado", "Square"), tr("Punta cuadrada", "Square tip")), (.circle, "circle.fill", tr("Redondo", "Round"), tr("Punta redonda", "Round tip"))]
                + (editor.brush.custom != nil ? [(.custom, "photo", tr("Propio", "Custom"), tr("Pincel propio", "Custom brush"))] : []), selection: $editor.brush.shape)
            if editor.brush.shape == .custom { IconToggle(symbol: "paintpalette", help: tr("Teñir con el color", "Tint with color"), isOn: editor.brush.tintsCustom) { editor.brush.tintsCustom.toggle() } }
            if editor.tool != .eraser { inks }
            IconToggle(symbol: "scribble", help: "Pixel perfect", isOn: editor.brush.pixelPerfect) { editor.brush.pixelPerfect.toggle() }
        case .fill:
            CompactPicker(title: tr("Rellenar", "Fill"), symbol: Tool.fill.symbol, selection: $editor.fillMode, options: FillMode.allCases.map { ($0, $0.title) })
            tolerance
            SliderField(title: tr("Opacidad", "Opacity"), value: $editor.brush.opacity, range: 0...1, label: opacityLabel)
            inks
        case .shape:
            CompactPicker(title: tr("Figura", "Shape"), symbol: "square.on.circle", selection: $editor.shapeKind, options: ShapeKind.allCases.map { ($0, $0.title) })
            size
            SliderField(title: tr("Opacidad", "Opacity"), value: $editor.brush.opacity, range: 0...1, label: opacityLabel)
            inks
        case .gradient:
            CompactPicker(title: tr("Degradado", "Gradient"), selection: $editor.gradientKind, options: [(.linear, tr("Lineal", "Linear")), (.radial, tr("Radial", "Radial"))])
            IconToggle(symbol: "checkerboard.rectangle", help: tr("Tramado de píxeles", "Dithering"), isOn: editor.gradientDither) { editor.gradientDither.toggle() }
            SliderField(title: tr("Opacidad", "Opacity"), value: $editor.brush.opacity, range: 0...1, label: opacityLabel)
            inks
        case .select:
            OptionStrip(options: SelectionShape.allCases.map { ($0, $0.symbol, $0.title, $0.title) }, selection: $editor.selectionShape)
            CompactPicker(title: tr("Operación", "Operation"), selection: $editor.selectionOperation,
                          options: zip(PixelMask.Operation.allCases, [tr("Nueva", "New"), tr("Sumar", "Add to it"), tr("Restar", "Subtract"), tr("Cruzar", "Intersect")]).map { ($0, $1) })
            if editor.selectionShape == .wand || editor.selectionShape == .color { tolerance }
            ActionButton(editor: editor, id: "crop_texture_to_selection")
            ActionButton(editor: editor, id: "brush_from_selection")
        default: EmptyView()
        }
        BarDivider()
        IconToggle(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", help: tr("Espejar en el modelo", "Mirror on the model"), isOn: editor.mirrorPaint) { editor.mirrorPaint.toggle() }
        IconToggle(symbol: "square.split.2x1", help: tr("Simetría horizontal en la textura", "Horizontal texture symmetry"), isOn: editor.symmetry.horizontal) { editor.symmetry.horizontal.toggle() }
        IconToggle(symbol: "square.split.1x2", help: tr("Simetría vertical en la textura", "Vertical texture symmetry"), isOn: editor.symmetry.vertical) { editor.symmetry.vertical.toggle() }
    }
}

// MARK: - Panel de textura

/// Textura activa: elegirla, crear otra, dónde se guarda y sus propiedades.
struct TextureHeader: View {
    @ObservedObject var editor: Editor
    @State private var showsProperties = false

    var body: some View {
        HStack(spacing: 8) {
            if let texture = editor.activeTexture {
                TextureThumbnail(texture: texture, size: 30)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { name(texture, showsSize: true); buttons(texture) }
                    HStack(spacing: 4) { name(texture, showsSize: false); overflow(texture) }
                }
            } else {
                Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 30, height: 30).background(Theme.well, in: RoundedRectangle(cornerRadius: 5))
                Text(tr("Sin textura", "No texture")).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Button(tr("Importar", "Import")) { Actions.run("import_texture", editor) }.controlSize(.small)
                Button(tr("Crear", "Create")) { Actions.run("create_texture", editor) }.controlSize(.small).buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 9).frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Theme.accent(editor.mode))
    }

    /// El ancho ideal es fijo: un nombre largo se corta en lugar de esconder los botones.
    private func name(_ texture: Texture, showsSize: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            chooser(texture, showsSize: showsSize)
            TextureLocationLabel(editor: editor, texture: texture)
        }
        .frame(minWidth: 40, idealWidth: showsSize ? 170 : 90, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func buttons(_ texture: Texture) -> some View {
        Menu { ForEach(["create_texture", "import_texture", "create_material"], id: \.self) { item($0) } } label: { Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(tr("Agregar textura", "Add texture")).accessibilityLabel(tr("Agregar textura", "Add texture"))
        ActionButton(editor: editor, id: "apply_texture_to_elements")
        ActionButton(editor: editor, id: "save_textures")
        IconToggle(symbol: "slider.horizontal.3", help: tr("Propiedades de la textura", "Texture properties"), isOn: showsProperties) { showsProperties.toggle() }
            .popover(isPresented: $showsProperties, arrowEdge: .bottom) { properties(texture) }
    }

    /// Con poco ancho, los botones pasan a un menú.
    private func overflow(_ texture: Texture) -> some View {
        Menu {
            ForEach(["create_texture", "import_texture", "create_material"], id: \.self) { item($0) }
            Divider()
            item("save_textures")
            MenuItem(tr("Propiedades…", "Properties…"), "slider.horizontal.3") { showsProperties = true }
            Divider()
            TextureActions(editor: editor, texture: texture)
        } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("Opciones de la textura", "Texture options"))
        .popover(isPresented: $showsProperties, arrowEdge: .bottom) { properties(texture) }
    }

    private func properties(_ texture: Texture) -> some View { TextureProperties(editor: editor, texture: texture).padding(14).frame(width: 300).tint(Theme.accent(editor.mode)) }

    private func item(_ id: String) -> some View {
        MenuItem(id, in: editor)
    }

    private func chooser(_ texture: Texture, showsSize: Bool) -> some View {
        Menu {
            Picker(tr("Textura", "Texture"), selection: Binding(get: { texture.id }, set: { id in editor.document.select { $0.texture = id } })) {
                ForEach(editor.project.textures, id: \.id) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            Divider()
            TextureActions(editor: editor, texture: texture)
        } label: {
            HStack(spacing: 4) {
                Text(texture.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                if showsSize { Text("\(texture.width) × \(texture.frameHeight)\(texture.frameCount > 1 ? " · \(texture.frameCount)" : "")").font(.caption).foregroundStyle(.secondary).fixedSize() }
            }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("Elegir textura", "Choose texture"))
    }
}

/// Dónde se guarda una textura, siempre a la vista; un clic lo cambia.
struct TextureLocationLabel: View {
    @ObservedObject var editor: Editor
    let texture: Texture

    var body: some View {
        let status = TextureStore.status(of: texture)
        Menu { TextureLocationMenu(editor: editor, ids: [texture.id]) } label: {
            HStack(spacing: 3) {
                Image(systemName: status == .embedded ? "shippingbox" : "doc")
                Text(TextureStore.displayPath(of: texture, modelFolder: editor.document.folder)).lineLimit(1).truncationMode(.middle)
                if status == .modified { Circle().fill(.orange).frame(width: 6, height: 6).help(status.title) }
                if status == .missing { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(status.title) }
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(tr("Dónde se guarda. Clic para cambiarlo.", "Where it is saved. Click to change it."))
    }
}

/// Órdenes sobre una textura, para menús.
struct TextureActions: View {
    let editor: Editor
    let texture: Texture

    var body: some View {
        MenuItem(Actions.title("apply_texture_to_elements"), "paintbrush") { editor.document.select { $0.texture = texture.id }; Actions.run("apply_texture_to_elements", editor) }
        MenuItem(tr("Duplicar", "Duplicate"), "plus.square.on.square") {
            editor.document.perform(tr("Duplicar textura", "Duplicate texture"), .textures) { project, selection in
                var copy = Texture(name: texture.name.replacingOccurrences(of: ".png", with: "_2.png"), bitmap: texture.bitmap)
                (copy.layers, copy.layersEnabled, copy.selectedLayer) = (texture.layers, texture.layersEnabled, texture.selectedLayer)
                (copy.uvWidth, copy.uvHeight) = (texture.uvWidth, texture.uvHeight)
                project.textures.append(copy)
                selection.texture = copy.id
            }
        }
        MenuItem("resize_texture", in: editor)
        MenuItem("manage_textures", in: editor)
        Divider()
        MenuItem(tr("Quitar del modelo", "Remove from model"), "trash", role: .destructive) {
            editor.document.perform(tr("Quitar textura", "Remove texture"), [.textures, .nodes]) { project, selection in project.removeTexture(texture.id); selection.texture = project.textures.first?.id }
        }
    }
}

/// Herramientas UV, pegadas al lienzo donde actúan.
struct UVBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(true)
            content(false)
            ScrollView(.horizontal, showsIndicators: false) { content(false) }
        }
        .padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tint(Theme.accent(editor.mode))
    }

    private func content(_ isWide: Bool) -> some View {
        HStack(spacing: 5) {
            OptionStrip(options: UVMode.allCases.map { ($0, $0.symbol, $0.title, tr("Seleccionar ", "Select ") + $0.title.lowercased()) }, selection: $editor.uvMode)
            menu(tr("Desplegar", "Unwrap"), ["unwrap"])
            Button(tr("Acomodar", "Pack")) { Actions.run("uv_pack", editor) }.buttonStyle(BarButtonStyle()).help(Actions.hint("uv_pack"))
            if isWide { ForEach(["uv_rotate_left", "uv_rotate_right", "uv_mirror_x", "uv_mirror_y", "uv_snap"], id: \.self) { ActionButton(editor: editor, id: $0) } }
            IconToggle(symbol: "circle.lefthalf.filled", help: tr("Mostrar estiramiento", "Show stretch"), isOn: editor.showsStretch) { editor.showsStretch.toggle() }
            Menu { ForEach(["uv", "uv_align"], id: \.self) { category in items(category); if category == "uv" { Divider() } } } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(tr("Más herramientas UV", "More UV tools")).accessibilityLabel(tr("Más herramientas UV", "More UV tools"))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func menu(_ title: String, _ categories: [String]) -> some View {
        Menu { ForEach(categories, id: \.self) { items($0) } } label: {
            HStack(spacing: 4) { Text(title); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary) }
                .font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 8).frame(height: 24).background(Theme.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func items(_ category: String) -> some View {
        ForEach(Actions.all.filter { $0.category == category }, id: \.id) { MenuItem($0.id, in: editor) }
    }
}

/// Lo que solo tiene sentido sobre la textura: el portapapeles, acomodar lo elegido y cómo se ve el lienzo.
/// El resto de las herramientas son las mismas del modelo y están en el riel.
struct PixelBar: View {
    @ObservedObject var editor: Editor

    private static let clipboard = ["cut", "copy", "paste", "duplicate"], place = ["flip_texture_x", "flip_texture_y", "rotate_texture_ccw", "rotate_texture_cw"], draw = ["fill_pixels", "stroke_pixels", "insert_pixel_text"]

    var body: some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                content([PixelBar.clipboard, PixelBar.place, PixelBar.draw])
                content([PixelBar.clipboard, PixelBar.place])
                content([PixelBar.clipboard])
            }
            Spacer(minLength: 2)
            IconToggle(symbol: "squareshape.split.3x3", help: Actions.title("painting_grid"), isOn: Settings.shared.bool("painting_grid")) { Settings.shared.toggle("painting_grid") }
            IconToggle(symbol: "square.grid.3x3.square", help: tr("Vista en mosaico", "Tiled view"), isOn: editor.tiled) { editor.tiled.toggle() }
            if (editor.activeTexture?.frameCount ?? 1) > 1 { IconToggle(symbol: "square.stack.3d.down.right", help: tr("Papel cebolla", "Onion skin"), isOn: editor.onionSkin) { editor.onionSkin.toggle() } }
        }
        .padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Theme.accent(editor.mode))
    }

    private func content(_ groups: [[String]]) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(groups.enumerated()), id: \.offset) { i, group in
                if i > 0 { BarDivider() }
                ForEach(group, id: \.self) { ActionButton(editor: editor, id: $0) }
            }
            Menu { more(hidden: [PixelBar.place, PixelBar.draw].filter { !groups.contains($0) }) } label: { Image(systemName: "ellipsis.circle").frame(width: 26, height: 24).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(tr("Más herramientas de la textura", "More texture tools")).accessibilityLabel(tr("Más herramientas de la textura", "More texture tools"))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Lo que no entra en la barra aparece primero en el menú.
    @ViewBuilder private func more(hidden: [[String]]) -> some View {
        ForEach(hidden, id: \.self) { items($0) }
        items(["select_all", "unselect_all", "invert_selection", "select_painted_pixels", "expand_texture_selection", "shrink_texture_selection"])
        items(["brush_from_selection", "crop_texture_to_selection", "resize_texture", "wrap_texture_half"])
        items(["outline_outside", "outline_inside", "replace_color", "limit_to_palette"])
        items(["adjust_brightness_contrast", "adjust_saturation_hue", "adjust_curves", "adjust_opacity", "invert_colors"])
        MenuItem("zoom_canvas_fit", in: editor)
    }

    @ViewBuilder private func items(_ ids: [String]) -> some View {
        ForEach(ids, id: \.self) { MenuItem($0, in: editor) }
        Divider()
    }
}

struct BarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11.5, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 8).frame(height: 24)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
    }
}

/// Tira de miniaturas; solo aparece cuando hay más de una textura.
struct TextureShelf: View {
    @ObservedObject var editor: Editor

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(editor.project.textures, id: \.id) { texture in
                    let isActive = editor.selection.texture == texture.id, status = TextureStore.status(of: texture)
                    VStack(spacing: 3) {
                        TextureThumbnail(texture: texture, size: 40)
                            .overlay(alignment: .topTrailing) { if status == .modified || status == .missing { Circle().fill(status == .modified ? .orange : .red).frame(width: 7, height: 7).offset(x: 2, y: -2) } }
                        Text(texture.name.replacingOccurrences(of: ".png", with: "")).font(.system(size: 10)).lineLimit(1).truncationMode(.middle).foregroundStyle(isActive ? .primary : .secondary)
                    }
                    .frame(width: 58, height: 62)
                    .background(isActive ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                    .onPress { editor.document.select { $0.texture = texture.id } }
                    .contextMenu { TextureActions(editor: editor, texture: texture); Divider(); TextureLocationMenu(editor: editor, ids: [texture.id]) }
                    .help("\(texture.name) · \(texture.width) × \(texture.frameHeight)\n\(TextureStore.displayPath(of: texture, modelFolder: editor.document.folder))")
                    .accessibilityElement().accessibilityLabel(texture.name).accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Theme.accent(editor.mode))
    }
}

/// Todo lo de la textura en un mismo lugar: cuál es, sus herramientas y el lienzo.
final class TextureDock: NSView {
    private let editor: Editor
    private let tools: NSView, pixels: NSView, shelf: NSView
    private var toolsHeight: NSLayoutConstraint!, shelfHeight: NSLayoutConstraint!

    init(editor: Editor, canvas: TextureCanvas) {
        self.editor = editor
        let header = EditorWindow.host(TextureHeader(editor: editor))
        tools = EditorWindow.host(UVBar(editor: editor))
        pixels = EditorWindow.host(PixelBar(editor: editor))
        shelf = EditorWindow.host(TextureShelf(editor: editor))
        super.init(frame: .zero)
        for view in [header, tools, pixels, canvas, shelf] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor)])
        }
        toolsHeight = tools.heightAnchor.constraint(equalToConstant: 34)
        shelfHeight = shelf.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor), header.heightAnchor.constraint(equalToConstant: 44), tools.topAnchor.constraint(equalTo: header.bottomAnchor), toolsHeight,
            pixels.topAnchor.constraint(equalTo: tools.topAnchor), pixels.bottomAnchor.constraint(equalTo: tools.bottomAnchor), canvas.topAnchor.constraint(equalTo: tools.bottomAnchor), shelf.topAnchor.constraint(equalTo: canvas.bottomAnchor), shelfHeight, shelf.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        update()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Muestra solo las franjas que hacen falta; el resto es para el lienzo.
    func update() {
        // Al editar, las herramientas UV; al pintar, las de píxeles.
        let paints = editor.mode == .paint, showsTools = editor.mode == .edit || (paints && editor.activeTexture != nil), showsShelf = editor.project.textures.count > 1
        tools.isHidden = paints || !showsTools
        pixels.isHidden = !paints || !showsTools
        shelf.isHidden = !showsShelf
        toolsHeight.constant = showsTools ? 34 : 0
        shelfHeight.constant = showsShelf ? 74 : 0
    }
}

// MARK: - Columna derecha

/// Tarjeta de la columna, con el mismo fondo que las demás zonas.
private struct Card: ViewModifier {
    func body(content: Content) -> some View { content.background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)) }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Dos tarjetas apiladas. La de abajo mide lo que ocupa su contenido y la de arriba usa el resto;
/// arrastrar la separación fija otra proporción.
struct SideColumn<Top: View, Bottom: View>: View {
    var showsBottom = true
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @State private var content: CGFloat = 200
    @State private var chosen: CGFloat?
    @State private var start: CGFloat?

    var body: some View {
        GeometryReader { area in
            let limit = area.size.height - Theme.gap, automatic = min(content, limit * 0.64)
            let height = showsBottom ? clamp(chosen.map { min($0, max(content, 80)) } ?? automatic, 60, max(60, limit - 110)) : 0
            VStack(spacing: 0) {
                top.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(Card())
                if showsBottom {
                    Color.clear.frame(height: Theme.gap).contentShape(Rectangle())
                        .onHover { $0 ? NSCursor.resizeUpDown.push() : NSCursor.pop() }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in if start == nil { start = height }; chosen = max(60, start! - drag.translation.height) }.onEnded { _ in start = nil })
                        .onTapGesture(count: 2) { chosen = nil }
                    SlimScroll { VStack(spacing: 0) { bottom }.background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: $0.size.height) }) }
                        .frame(height: height).frame(maxWidth: .infinity).modifier(Card())
                }
            }
            .onPreferenceChange(HeightKey.self) { content = $0 }
        }
    }
}

struct RightColumn: View {
    @ObservedObject var editor: Editor

    var body: some View {
        Group {
            switch editor.mode {
            case .edit:
                SideColumn(showsBottom: editor.activeNode != nil || !editor.project.references.isEmpty || !editor.project.collections.isEmpty) { ElementsPanel(editor: editor) } bottom: {
                    ElementInspector(editor: editor)
                    CollectionPanel(editor: editor)
                }
            case .paint: PaintColumn(editor: editor)
            case .animate:
                SideColumn(showsBottom: editor.activeNode != nil || editor.document.activeAnimation != nil) { ElementsPanel(editor: editor) } bottom: {
                    KeyframePanel(editor: editor)
                    if editor.activeNode != nil { ElementInspector(editor: editor) }
                    AnimationProperties(editor: editor)
                }
            }
        }
        .tint(Theme.accent(editor.mode))
    }
}

/// Color, paleta, capas y elementos. La lista de elementos usa el alto que sobra; cerrada, lo aprovecha la paleta.
private struct PaintColumn: View {
    @ObservedObject var editor: Editor
    @State private var showsElements = Settings.shared["paint_shows_elements"].bool ?? true

    var body: some View {
        GeometryReader { area in
            VStack(spacing: Theme.gap) {
                if editor.paintLayout == .model { TextureHeader(editor: editor).frame(height: 44).modifier(Card()) }
                VStack(spacing: 0) {
                    ColorPanel(editor: editor)
                    PalettePanel(editor: editor, maxHeight: showsElements ? max(90, area.size.height * 0.34) : nil)
                }
                .modifier(Card())
                LayerPanel(editor: editor).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true).modifier(Card())
                ElementsPanel(editor: editor, isOpen: Binding(get: { showsElements }, set: { showsElements = $0; Settings.shared.set("paint_shows_elements", .bool($0)) }))
                    .frame(maxHeight: showsElements ? .infinity : 32).modifier(Card())
            }
        }
    }
}

struct ElementsPanel: View {
    @ObservedObject var editor: Editor
    /// Con un valor, el título abre y cierra la lista.
    var isOpen: Binding<Bool>?
    @State private var filter = ""
    @State private var isFiltering = false
    @FocusState private var focused: Bool

    private static let kinds = ["add_cube", "add_mesh", "add_group", "add_spline", "add_billboard", "-", "add_armature", "add_armature_bone", "-", "add_locator", "add_null_object", "add_bounding_box"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let isOpen {
                    Image(systemName: isOpen.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 10).padding(.leading, 8)
                }
                PanelHeader(tr("Elementos", "Elements"), symbol: "list.bullet.indent") {
                    if isOpen?.wrappedValue ?? true {
                        if !editor.project.nodes.isEmpty {
                            Text(editor.selection.nodes.isEmpty ? "\(editor.project.nodes.count)" : "\(editor.selection.nodes.count) / \(editor.project.nodes.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            IconToggle(symbol: "magnifyingglass", help: tr("Filtrar elementos", "Filter elements"), isOn: isFiltering) { isFiltering.toggle(); filter = ""; focused = isFiltering }
                        }
                        if editor.mode == .edit { addMenu }
                    }
                }
                .contentShape(Rectangle()).onPress { isOpen?.wrappedValue.toggle() }
            }
            if isOpen?.wrappedValue ?? true {
                if isFiltering {
                    TextField(tr("Filtrar por nombre", "Filter by name"), text: $filter).textFieldStyle(.roundedBorder).controlSize(.small).focused($focused).padding(.horizontal, 8).padding(.bottom, 6)
                        .onExitCommand { isFiltering = false; filter = "" }
                }
                if editor.project.nodes.isEmpty, editor.mode == .edit { empty } else { OutlinerView(editor: editor, filter: filter) }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var addMenu: some View {
        Menu {
            ForEach(Array(ElementsPanel.kinds.enumerated()), id: \.offset) { _, id in
                if id == "-" { Divider() } else {
                    MenuItem(id, in: editor)
                }
            }
        } label: { Image(systemName: "plus").font(.system(size: 12.5, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(tr("Agregar", "Add")).accessibilityLabel(tr("Agregar", "Add"))
    }

    /// En un modelo vacío, la lista ofrece por dónde empezar.
    private var empty: some View {
        VStack(spacing: 7) {
            ForEach(["add_cube", "add_mesh", "add_armature", "import_project"], id: \.self) { id in
                Button { Actions.run(id, editor) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: Actions.byID[id]?.symbol ?? "plus").frame(width: 18).foregroundStyle(.tint)
                        Text(Actions.title(id))
                        Spacer()
                        if let combo = Shortcuts.shared[id].first { Text(combo.display).font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 10).frame(height: 32).background(Theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.top, 2)
    }
}

// MARK: - Avisos

/// Mensaje breve abajo del visor; se va solo.
struct ToastView: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if !editor.statusText.isEmpty {
            Text(editor.statusText).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center)
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(Color(red: 0.09, green: 0.08, blue: 0.13).opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12))).padding(4)
        }
    }
}
