import SwiftUI
import simd

extension Pixel {
    var color: Color { Color(.sRGB, red: Double(x) / 255, green: Double(y) / 255, blue: Double(z) / 255, opacity: Double(w) / 255) }
}

/// Número que también se cambia arrastrando la etiqueta, como en el inspector de Godot.
struct ScrubField: View {
    let editor: Editor
    let label: String
    var tint: Color = .secondary
    let value: Double
    var step = 0.1
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    /// Recibe el valor nuevo; se llama dentro de una edición con historial.
    let set: (inout Project, inout Selection, Double) -> Void
    /// Estado al empezar a arrastrar. Cada paso parte de ahí, así se puede pasar por cero y volver.
    @State private var start: (value: Double, project: Project, selection: Selection, set: (inout Project, inout Selection, Double) -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10.5, weight: .bold)).foregroundStyle(tint).fixedSize().frame(minWidth: 10, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { gesture in
                        if start == nil { start = (value, editor.project, editor.selection, set); editor.document.begin(tr("Cambiar valor", "Change value")) }
                        guard let start else { return }
                        let fine = NSEvent.modifierFlags.contains(.shift) ? 0.1 : 1.0
                        let next = clamp(roundTo((start.value + (Double(gesture.translation.width) / 4).rounded() * step * fine), 4), range.lowerBound, range.upperBound)
                        editor.document.update([.nodes, .selection]) { project, selection in
                            (project, selection) = (start.project, start.selection)
                            start.set(&project, &selection, next)
                        }
                    }
                    .onEnded { _ in
                        editor.document.commit()
                        if let start { editor.announceConversion(from: start.project) }
                        start = nil
                    })
            NumberField(value: Binding(get: { value }, set: { new in
                let before = editor.project
                editor.document.perform(tr("Cambiar valor", "Change value")) { project, selection in set(&project, &selection, new) }
                editor.announceConversion(from: before)
            }), range: range, isPlain: true)
                .font(.system(size: 11.5)).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 7).frame(height: 24)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Tres valores X, Y, Z. El cambio se aplica como diferencia a toda la selección.
struct VectorRow: View {
    let editor: Editor
    let title: String
    let value: V3
    var step = 1.0
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    /// De qué son los valores, cuando no son del elemento entero.
    var owner: (title: String, symbol: String)?
    /// Ejes que no se pueden cambiar.
    var locked: Set<Int> = []
    let apply: (inout Project, inout Selection, Int, Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let owner { Label(owner.title, systemImage: owner.symbol).labelStyle(.titleAndIcon).imageScale(.small).foregroundStyle(Theme.accent).lineLimit(1) }
            }
            .font(.system(size: 11))
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { axis in
                    ScrubField(editor: editor, label: ["X", "Y", "Z"][axis], tint: Palette.axis(axis).color, value: value[axis], step: step, range: range) { project, selection, new in apply(&project, &selection, axis, new) }
                        .disabled(locked.contains(axis)).opacity(locked.contains(axis) ? 0.45 : 1)
                }
            }
        }
    }
}

/// Grupo plegable dentro de una tarjeta.
struct Section<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var isOpen = true

    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { content }
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// Fila con el nombre a la izquierda y el control ocupando el resto, siempre alineada con las demás.
struct Row<Content: View>: View {
    let title: String
    var titleWidth: CGFloat = 104
    @ViewBuilder let content: Content

    init(_ title: String, titleWidth: CGFloat = 104, @ViewBuilder content: () -> Content) { (self.title, self.titleWidth, self.content) = (title, titleWidth, content()) }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.85).frame(width: titleWidth, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct RowPicker<Value: Hashable, Content: View>: View {
    let title: String
    let titleWidth: CGFloat
    @Binding var selection: Value
    @ViewBuilder let content: Content

    init(_ title: String, titleWidth: CGFloat = 104, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        (self.title, self.titleWidth, self.content) = (title, titleWidth, content())
        _selection = selection
    }

    var body: some View { Row(title, titleWidth: titleWidth) { Picker(title, selection: $selection) { content }.labelsHidden().fillsWidth() } }
}

extension View {
    /// Hace que una lista desplegable ocupe todo el ancho de su fila.
    @ViewBuilder func fillsWidth() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible).frame(maxWidth: .infinity) } else { frame(maxWidth: .infinity, alignment: .leading) }
    }
}

/// Propiedades del elemento activo.
struct ElementInspector: View {
    @ObservedObject var editor: Editor

    private func edit(_ name: String = tr("Cambiar propiedad", "Change property"), _ body: @escaping (inout Node) -> Void) {
        editor.document.perform(name) { project, selection in for id in selection.nodes { project.edit(id, body) } }
    }

    var body: some View {
        if let node = editor.activeNode {
            Section(editor.selection.nodes.count > 1 ? tr("\(editor.selection.nodes.count) elementos", "\(editor.selection.nodes.count) elements") : node.kind.title) {
                HStack {
                    TextField("", text: Binding(get: { node.name }, set: { name in if !name.isEmpty, name != node.name { edit(Actions.title("rename")) { $0.name = name } } })).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(MarkerColor.all.indices, id: \.self) { i in
                            Button { edit(tr("Color", "Color")) { $0.color = i } } label: { Label(tl("cube.color.\(MarkerColor.all[i].id)"), systemImage: "circle.fill").foregroundStyle(MarkerColor.all[i].standard.color) }
                        }
                    } label: { Circle().fill(MarkerColor[node.color].standard.color).frame(width: 14, height: 14).padding(4).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(tr("Color en la lista", "Color in the list")).accessibilityLabel(tr("Color", "Color"))
                }
                if editor.mode == .animate { animationFields(node) } else { transformFields(node) }
            }
            if editor.mode == .edit {
                details(node)
                if let cube = node.cube, !cube.boxUV { Section(tr("Caras", "Faces")) { CubeFaceEditor(editor: editor, node: node, cube: cube) } }
            }
        } else {
            ReferencePanel(editor: editor)
        }
    }

    // MARK: Transformación

    @ViewBuilder private func transformFields(_ node: Node) -> some View {
        let targets = editor.document.topSelection
        if let part = editor.partValues {
            let owner = (editor.meshMode.title + (part.count > 1 ? " · \(part.count)" : ""), editor.meshMode.symbol)
            VectorRow(editor: editor, title: tr("Posición", "Position"), value: part.center, owner: owner) { project, selection, axis, value in
                editor.placeParts(&project, &selection, part, axis: axis, at: value)
            }
            VectorRow(editor: editor, title: tr("Tamaño", "Size"), value: part.size, range: 0...1_000_000, owner: owner, locked: Set((0..<3).filter { part.size[$0] < 1e-6 })) { project, selection, axis, value in
                editor.resizeParts(&project, &selection, part, axis: axis, to: value)
            }
            .help(tr("Escribe 0 en un eje para alinear en él todo lo elegido", "Type 0 on an axis to line up everything selected on it"))
        } else if let cube = node.cube {
            // Con el ajuste activo se mide desde el pivote y no desde el centro de la rejilla.
            let shown = Settings.shared.bool("local_position_values") ? cube.from - node.origin : cube.from
            VectorRow(editor: editor, title: tr("Posición", "Position"), value: shown) { project, _, axis, value in
                for id in targets { project.shift(id, by: V3.unit(axis) * (value - shown[axis])) }
            }
            VectorRow(editor: editor, title: tr("Tamaño", "Size"), value: cube.size) { project, _, axis, value in
                for id in targets { project.resize(id, axis: axis, by: value - cube.size[axis], side: 1, allowNegative: Settings.shared.bool("negative_size")) }
            }
        } else if let box = node.box {
            VectorRow(editor: editor, title: tr("Posición", "Position"), value: box.from) { project, _, axis, value in for id in targets { project.shift(id, by: V3.unit(axis) * (value - box.from[axis])) } }
            VectorRow(editor: editor, title: tr("Tamaño", "Size"), value: box.to - box.from) { project, _, axis, value in
                for id in targets { project.resize(id, axis: axis, by: value - (box.to - box.from)[axis], side: 1, allowNegative: false) }
            }
        } else if node.kind != .armature {
            VectorRow(editor: editor, title: tr("Posición", "Position"), value: node.origin) { project, _, axis, value in for id in targets { project.shift(id, by: V3.unit(axis) * (value - node.origin[axis])) } }
            if let mesh = node.mesh {
                let size = roundTo(mesh.bounds.size, 6)
                VectorRow(editor: editor, title: tr("Tamaño", "Size"), value: size, range: 0...1_000_000, locked: Set((0..<3).filter { size[$0] < 1e-6 })) { project, _, axis, value in
                    for id in targets { project.stretchMesh(id, axis: axis, by: value - size[axis]) }
                }
            }
        }
        if [.cube, .group, .mesh, .spline].contains(node.kind) {
            VectorRow(editor: editor, title: tr("Pivote", "Pivot"), value: node.origin) { project, _, axis, value in
                for id in targets { if var origin = project[id]?.origin { origin[axis] += value - node.origin[axis]; project.setOrigin(id, to: origin) } }
            }
        }
        if [.cube, .group, .mesh, .spline, .locator, .armatureBone].contains(node.kind) {
            VectorRow(editor: editor, title: tr("Rotación", "Rotation"), value: node.rotation, step: 2.5) { project, _, axis, value in
                for id in targets { project.edit(id) { $0.rotation[axis] = roundTo(trimDegrees($0.rotation[axis] + value - node.rotation[axis]), 4) } }
            }
        }
    }

    @ViewBuilder private func animationFields(_ node: Node) -> some View {
        if node.kind.canAnimate, editor.document.activeAnimation != nil {
            let channels: [Channel] = node.kind == .nullObject ? [.position] : [.rotation, .position, .scale]
            ForEach(channels, id: \.self) { channel in
                let value = editor.channelValue(node.id, channel)
                VectorRow(editor: editor, title: channel.title, value: value, step: channel == .rotation ? 2.5 : channel == .scale ? 0.05 : 0.25) { project, _, axis, new in
                    var next = value
                    next[axis] = new
                    editor.setKeyframe(&project, node: node.id, channel, value: next)
                }
            }
        } else {
            Text(tr("Elige un grupo o hueso, y una animación, para crear keyframes.", "Pick a group or bone, and an animation, to create keyframes.")).font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: Detalles por tipo

    @ViewBuilder private func details(_ node: Node) -> some View {
        if let cube = node.cube {
            Section(tr("Ajustes del cubo", "Cube settings")) {
                ScrubField(editor: editor, label: tr("Inflar", "Inflate"), value: cube.inflate, step: 0.05) { project, _, value in
                    for id in editor.selection.nodes { project.edit(id) { $0.cube?.inflate = value } }
                }
                VectorRow(editor: editor, title: tr("Estirar", "Stretch"), value: cube.stretch, step: 0.05, range: 0...1000) { project, _, axis, value in
                    for id in editor.selection.nodes { project.edit(id) { $0.cube?.stretch[axis] = value } }
                }
                RowPicker(tr("Mapeo UV", "UV mapping"), selection: bind(cube.boxUV) { node, value in
                    guard node.cube != nil else { return }
                    node.cube!.boxUV = value
                    node.cube!.applyBoxUV()
                }) { Text(tr("Por cara", "Per face")).tag(false); Text("Box UV").tag(true) }
                if cube.boxUV {
                    HStack {
                        ForEach(0..<2, id: \.self) { axis in
                            ScrubField(editor: editor, label: ["U", "V"][axis], value: cube.uvOffset[axis], step: 1) { project, _, value in
                                for id in editor.selection.nodes { project.edit(id) { guard $0.cube?.boxUV == true else { return }; $0.cube!.uvOffset[axis] = value; $0.cube!.applyBoxUV() } }
                            }
                        }
                    }
                    Toggle(tl("switches.mirror"), isOn: bind(cube.mirrorUV) { $0.cube?.mirrorUV = $1; $0.cube?.applyBoxUV() })
                } else {
                    RowPicker(tr("UV automática", "Auto UV"), selection: bind(cube.autoUV) { $0.cube?.autoUV = $1 }) {
                        Text(tr("Apagada", "Off")).tag(0); Text(tr("Según tamaño", "By size")).tag(1); Text(tr("Según posición", "By position")).tag(2)
                    }
                }
                Toggle(tl("switches.shade"), isOn: bind(cube.shade) { $0.cube?.shade = $1 })
                order(cube.renderOrder) { $0.cube?.renderOrder = $1 }
            }
        } else if let mesh = node.mesh {
            Section(tr("Ajustes de la malla", "Mesh settings")) {
                Text(tr("\(mesh.points.count) vértices · \(mesh.faces.count) caras", "\(mesh.points.count) vertices · \(mesh.faces.count) faces")).font(.caption).foregroundStyle(.secondary)
                Toggle(tr("Sombreado suave", "Smooth shading"), isOn: bind(mesh.smooth) { $0.mesh?.smooth = $1 })
                order(mesh.renderOrder) { $0.mesh?.renderOrder = $1 }
                if editor.proportional {
                    Row(tr("Alcance proporcional", "Proportional range")) { NumberField(value: $editor.proportionalRange, range: 0.1...1024).frame(width: 70) }
                    RowPicker(tr("Caída", "Falloff"), selection: $editor.proportionalFalloff) {
                        ForEach(Mesh.Falloff.allCases, id: \.self) { Text([tr("Lineal", "Linear"), tr("Suave", "Smooth"), tr("Esfera", "Sphere"), tr("Constante", "Constant")][Mesh.Falloff.allCases.firstIndex(of: $0)!]).tag($0) }
                    }
                }
                if editor.tool == .seam {
                    RowPicker(tr("Costura", "Seam"), selection: $editor.seamKind) { Text(tr("Cortar", "Cut")).tag(Seam?.some(.divide)); Text(tr("Unir", "Join")).tag(Seam?.some(.join)); Text(tr("Quitar", "Clear")).tag(Seam?.none) }
                }
            }
        } else if let spline = node.spline {
            Section("Spline") {
                ForEach([(tr("Lados", "Sides"), Double(spline.radialResolution), 3.0...64.0, 0), (tr("Divisiones", "Segments"), Double(spline.tubularResolution), 1.0...128.0, 1), (tr("Radio", "Radius"), spline.radiusMultiplier, 0.0...256.0, 2)], id: \.3) { item in
                    ScrubField(editor: editor, label: item.0, value: item.1, step: item.3 == 2 ? 0.1 : 1, range: item.2) { project, _, value in
                        for id in editor.selection.nodes { project.edit(id) { node in
                            if item.3 == 0 { node.spline?.radialResolution = Int(value) } else if item.3 == 1 { node.spline?.tubularResolution = Int(value) } else { node.spline?.radiusMultiplier = value }
                        } }
                    }
                }
                if let point = editor.selection.spline[node.id]?.first, spline.handles.indices.contains(point.handle) {
                    let handle = spline.handles[point.handle], chosen = Set(editor.selection.spline[node.id]!.map(\.handle))
                    ScrubField(editor: editor, label: tr("Inclinación", "Tilt"), value: handle.tilt, step: 5) { project, _, value in project.edit(node.id) { for i in chosen { $0.spline!.handles[i].tilt = value } } }
                    ScrubField(editor: editor, label: tr("Grosor", "Thickness"), value: handle.size, step: 0.1, range: 0...1000) { project, _, value in project.edit(node.id) { for i in chosen { $0.spline!.handles[i].size = value } } }
                }
                Toggle(tr("Cerrada", "Cyclic"), isOn: bind(spline.cyclic) { $0.spline?.cyclic = $1 })
                Toggle(tr("Mostrar como tubo", "Show as tube"), isOn: bind(spline.drawsMesh) { $0.spline?.drawsMesh = $1 })
                Toggle(tr("Sombreado suave", "Smooth shading"), isOn: bind(spline.smooth) { $0.spline?.smooth = $1 })
                RowPicker("UV", selection: bind(spline.uvMode) { $0.spline?.uvMode = $1 }) { ForEach(Spline.UVMode.allCases, id: \.self) { Text(tl("action.spline_uv_mode.\($0.rawValue)")).tag($0) } }
            }
        } else if let billboard = node.billboard {
            Section("Billboard") {
                HStack { ForEach(0..<2, id: \.self) { axis in
                    ScrubField(editor: editor, label: [tr("Ancho", "Width"), tr("Alto", "Height")][axis], value: billboard.size[axis], step: 1, range: 0...4096) { project, _, value in for id in editor.selection.nodes { project.edit(id) { $0.billboard?.size[axis] = value } } }
                } }
                RowPicker(tl("billboard.facing_mode"), selection: bind(billboard.facing) { $0.billboard?.facing = $1 }) { ForEach(Billboard.Facing.allCases, id: \.self) { Text(tl("billboard.facing_mode.\($0.rawValue)")).tag($0) } }
            }
        } else if let bone = node.bone {
            Section(tr("Hueso", "Bone")) {
                ScrubField(editor: editor, label: tr("Largo", "Length"), value: bone.length, step: 0.5, range: 0.01...4096) { project, _, value in for id in editor.selection.nodes { project.edit(id) { $0.bone?.length = value } } }
                ScrubField(editor: editor, label: tr("Ancho", "Width"), value: bone.width, step: 0.25, range: 0.01...4096) { project, _, value in for id in editor.selection.nodes { project.edit(id) { $0.bone?.width = value } } }
                Toggle(tl("armature_bone.connected"), isOn: bind(bone.connected) { $0.bone?.connected = $1 })
                Text(tr("\(bone.weights.count) vértices con peso", "\(bone.weights.count) weighted vertices")).font(.caption).foregroundStyle(.secondary)
                if editor.tool == .weight {
                    Row(tr("Tamaño del pincel", "Brush size")) { Slider(value: $editor.weightSize, in: 8...200) }
                    Row(tr("Fuerza", "Strength")) { Slider(value: $editor.weightStrength, in: 0.05...1) }
                    Toggle(tr("Restar (⌥)", "Subtract (⌥)"), isOn: $editor.weightSubtracts)
                }
            }
        } else if let ik = node.ik {
            Section(tr("Cinemática inversa", "Inverse kinematics")) {
                let candidates = editor.project.ordered.compactMap { editor.project[$0] }
                nodePicker(tr("Objetivo", "Target"), ik.target, candidates.filter { [.locator, .group, .armatureBone].contains($0.kind) }) { $0.ik?.target = $1 }
                nodePicker(tr("Inicio de la cadena", "Chain root"), ik.source, candidates.filter { [.group, .armatureBone].contains($0.kind) }) { $0.ik?.source = $1 }
                nodePicker(tr("Polo", "Pole"), ik.pole, candidates.filter { [.locator, .nullObject].contains($0.kind) && $0.id != node.id }) { $0.ik?.pole = $1 }
                Toggle(tr("Mantener rotación del objetivo", "Lock target rotation"), isOn: bind(ik.lockTargetRotation) { $0.ik?.lockTargetRotation = $1 })
                Text(tr("Al animar, mueve este objeto y la cadena lo sigue.", "When animating, move this object and the chain follows it.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func nodePicker(_ title: String, _ value: String, _ nodes: [Node], _ set: @escaping (inout Node, String) -> Void) -> some View {
        RowPicker(title, selection: bind(value, set)) { Text(tr("Ninguno", "None")).tag(""); ForEach(nodes, id: \.id) { Text($0.name).tag($0.id) } }
    }

    private func order(_ value: RenderOrder, _ set: @escaping (inout Node, RenderOrder) -> Void) -> some View {
        RowPicker(tl("action.element_render_order"), selection: bind(value, set)) { ForEach(RenderOrder.allCases, id: \.self) { Text(tl("action.element_render_order.\($0.rawValue)")).tag($0) } }
    }

    private func bind<T>(_ value: T, _ set: @escaping (inout Node, T) -> Void) -> Binding<T> { Binding(get: { value }, set: { new in edit { set(&$0, new) } }) }
}

/// Imágenes de referencia: posición, tamaño y transparencia. Se ve cuando no hay nada seleccionado.
struct ReferencePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        ForEach(Array(editor.project.references.enumerated()), id: \.element.id) { i, item in
            Section(item.name) {
                HStack {
                    Toggle(tr("Visible", "Visible"), isOn: Binding(get: { item.visible }, set: { new in change { $0.references[i].visible = new } }))
                    Spacer()
                    Button(role: .destructive) { change { $0.references.remove(at: i) } } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(tr("Quitar", "Remove"))
                }
                HStack { ForEach(0..<2, id: \.self) { axis in ScrubField(editor: editor, label: ["X", "Y"][axis], value: item.position[axis], step: 4) { project, _, value in project.references[i].position[axis] = value } } }
                HStack { ForEach(0..<2, id: \.self) { axis in
                    ScrubField(editor: editor, label: [tr("Ancho", "Width"), tr("Alto", "Height")][axis], value: item.size[axis], step: 8, range: 1...20000) { project, _, value in
                        // Mantiene la proporción, salvo con ⌥.
                        let factor = value / max(project.references[i].size[axis], 1e-6)
                        if NSEvent.modifierFlags.contains(.option) { project.references[i].size[axis] = value } else { project.references[i].size *= factor }
                    }
                } }
                ScrubField(editor: editor, label: tr("Rotación", "Rotation"), value: item.rotation, step: 1) { project, _, value in project.references[i].rotation = value }
                ScrubField(editor: editor, label: tr("Opacidad", "Opacity"), value: item.opacity, step: 0.02, range: 0...1) { project, _, value in project.references[i].opacity = value }
                RowPicker(tr("Lugar", "Placement"), selection: Binding(get: { item.layer == "background" ? "background" : "float" }, set: { new in change { $0.references[i].layer = new } })) {
                    Text(tr("Detrás del modelo", "Behind the model")).tag("background"); Text(tr("Encima", "In front")).tag("float")
                }
            }
        }
    }

    private func change(_ body: @escaping (inout Project) -> Void) { editor.document.perform(tr("Imagen de referencia", "Reference image")) { project, _ in body(&project) } }
}
