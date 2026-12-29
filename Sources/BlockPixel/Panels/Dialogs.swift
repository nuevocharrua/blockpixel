import AppKit
import simd
import SwiftUI

/// Muestra una vista SwiftUI como hoja de la ventana, o como panel al costado del visor.
final class SheetPresenter {
    /// `content` recibe la función que cierra la hoja.
    static func show<Content: View>(_ editor: Editor, @ViewBuilder _ content: (_ close: @escaping () -> Void) -> Content) {
        guard let parent = editor.window else { return }
        var sheet: NSWindow?
        let view = content { if let sheet { parent.endSheet(sheet); sheet.orderOut(nil) } }
        sheet = NSWindow(contentViewController: NSHostingController(rootView: view))
        sheet!.styleMask = [.titled]
        parent.beginSheet(sheet!)
    }

    /// Para lo que se previsualiza en el modelo: no lo tapa ni lo oscurece, y se puede seguir girando la vista.
    static func showBeside<Content: View>(_ editor: Editor, @ViewBuilder _ content: (_ close: @escaping () -> Void) -> Content) {
        guard let parent = editor.window, let area = parent.contentView else { return }
        let shield = Shield(editor)
        var panel: PromptPanel?
        let view = content { [weak editor] in
            shield.removeFromSuperview()
            editor?.isPrompting = false
            if let panel { parent.removeChildWindow(panel); panel.orderOut(nil) }
            parent.makeKey()
        }
        panel = PromptPanel(contentViewController: NSHostingController(rootView: view))
        guard let panel else { return }
        panel.styleMask = [.titled, .fullSizeContentView]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        shield.frame = area.bounds
        shield.autoresizingMask = [.width, .height]
        area.addSubview(shield)
        editor.isPrompting = true
        func frame(_ view: NSView?) -> NSRect? { view.flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0.convert($0.bounds, to: nil) } }
        let model = frame(editor.viewport), canvas = editor.mode == .paint ? frame(editor.canvas) : nil, viewport = model ?? canvas ?? .zero
        func place() {
            let right = parent.frame.maxX - panel.frame.width - 14, top = parent.frame.minY + viewport.maxY - 80
            // Al pintar lo que cambia es la textura: el panel se pone encima del modelo, lo más lejos posible de ella.
            let left = canvas != nil && model != nil ? min(viewport.minX + 14, canvas!.minX - panel.frame.width - 14) : viewport.maxX + 14
            panel.setFrameTopLeftPoint(NSPoint(x: max(parent.frame.minX + 14, min(right, parent.frame.minX + left)), y: max(top, parent.frame.minY + panel.frame.height + 14)))
        }
        // Su tamaño definitivo se conoce recién después de mostrarse.
        panel.layoutIfNeeded()
        place()
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        place()
        DispatchQueue.main.async(execute: place)
    }

    /// Diálogo abierto sobre una ventana, sea hoja o panel.
    static func current(_ window: NSWindow?) -> NSWindow? { window?.attachedSheet ?? window?.childWindows?.first { $0 is PromptPanel } }

    final class PromptPanel: NSPanel {
        override var canBecomeKey: Bool { true }

        /// Al cambiar de alto crece hacia abajo: el título queda donde estaba.
        override func setFrame(_ rect: NSRect, display flag: Bool) {
            var rect = rect
            if rect.origin == frame.origin, rect.height != frame.height { rect.origin.y = frame.maxY - rect.height }
            super.setFrame(rect, display: flag)
        }
    }

    /// Mientras hay un panel abierto, la ventana solo admite mover la cámara.
    private final class Shield: NSView {
        private weak var editor: Editor?

        init(_ editor: Editor) { self.editor = editor; super.init(frame: .zero) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { self }
        override func mouseDown(with event: NSEvent) { SheetPresenter.current(window)?.makeKey() }
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) { editor?.viewport?.otherMouseDown(with: event) }
        override func otherMouseDragged(with event: NSEvent) { editor?.viewport?.otherMouseDragged(with: event) }
        override func otherMouseUp(with event: NSEvent) { editor?.viewport?.otherMouseUp(with: event) }
        override func scrollWheel(with event: NSEvent) { editor?.viewport?.scrollWheel(with: event) }
        override func magnify(with event: NSEvent) { editor?.viewport?.magnify(with: event) }
    }
}

struct FormField: Identifiable {
    enum Kind {
        case toggle
        case number(min: Double, max: Double, step: Double)
        case slider(min: Double, max: Double)
        case text
        case choice([(id: String, title: String)])
        /// Opciones cortas, todas a la vista.
        case segmented([(id: String, title: String)])
        /// Varios números juntos, con un candado que mantiene la proporción y valores rápidos.
        case vector(labels: [String], min: Double, max: Double, presets: [Double])
    }

    let id: String
    let title: String
    let kind: Kind
    var value: JSON
    /// Aclaración debajo del campo.
    var detail: ([String: JSON]) -> String = { _ in "" }
    var placeholder = ""
    var isVisible: ([String: JSON]) -> Bool = { _ in true }

    var isVector: Bool { if case .vector = kind { return true } else { return false } }
}

struct FieldRow: View {
    let field: FormField
    @Binding var value: JSON
    var isFocused = false

    private var number: Binding<Double> { Binding(get: { value.double ?? 0 }, set: { value = .number($0) }) }
    private var text: Binding<String> { Binding(get: { value.string ?? "" }, set: { value = .string($0) }) }

    var body: some View {
        switch field.kind {
        case .toggle:
            Toggle(field.title, isOn: Binding(get: { value.bool ?? false }, set: { value = .bool($0) }))
        case .number(let low, let high, let step):
            LabeledContent(field.title) {
                HStack(spacing: 4) {
                    NumberField(value: number, range: low...high, isLive: true, takesFocus: isFocused).frame(width: 84)
                    Stepper("", value: number, in: low...high, step: step).labelsHidden()
                }
            }
        case .slider(let low, let high):
            LabeledContent(field.title) {
                HStack {
                    Slider(value: number, in: low...high).frame(minWidth: 160)
                    NumberField(value: number, range: low...high, isLive: true).frame(width: 58)
                }
            }
        case .text: TextField(field.title, text: text, prompt: field.placeholder.isEmpty ? nil : Text(field.placeholder))
        case .choice(let options): Picker(field.title, selection: text) { ForEach(options, id: \.id) { Text($0.title).tag($0.id) } }
        case .segmented(let options): Picker(field.title, selection: text) { ForEach(options, id: \.id) { Text($0.title).tag($0.id) } }.pickerStyle(.segmented)
        case .vector(let labels, let low, let high, let presets): VectorField(title: field.title, labels: labels, range: low...high, presets: presets, value: $value, takesFocus: isFocused)
        }
    }
}

/// Números relacionados, como ancho, alto y fondo.
struct VectorField: View {
    let title: String
    let labels: [String]
    let range: ClosedRange<Double>
    let presets: [Double]
    @Binding var value: JSON
    var takesFocus = false
    @State private var linked: Bool?

    private var values: [Double] { value.doubles ?? Array(repeating: 1, count: labels.count) }
    /// Empieza unido si todos los valores son iguales.
    private var isLinked: Bool { linked ?? (Set(values).count == 1) }

    private func set(_ index: Int, _ new: Double) {
        var next = values
        let old = next[index]
        if isLinked { next = next.map { old == 0 || $0 == old ? new : clamp(roundTo($0 * new / old, 4), range.lowerBound, range.upperBound) } }
        next[index] = new
        if linked == nil { linked = isLinked }
        value = JSON(next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 8)
                ForEach(labels.indices, id: \.self) { i in
                    HStack(spacing: 3) {
                        Text(labels[i]).font(.caption.bold()).foregroundStyle(labels.count == 3 ? Palette.axis(i).color : .secondary)
                        NumberField(value: Binding(get: { values[i] }, set: { set(i, $0) }), range: range, isLive: true, takesFocus: takesFocus && i == 0).frame(width: 56)
                    }
                }
                Button { linked = !isLinked } label: { Image(systemName: isLinked ? "lock.fill" : "lock.open").frame(width: 16) }
                    .buttonStyle(.borderless).foregroundStyle(isLinked ? Theme.accent : .secondary)
                    .help(tr("Mantener la proporción", "Keep proportions")).accessibilityLabel(tr("Mantener la proporción", "Keep proportions"))
            }
            if !presets.isEmpty {
                HStack(spacing: 5) {
                    Spacer()
                    ForEach(presets, id: \.self) { preset in
                        let isOn = values.allSatisfy { $0 == preset }
                        Button(JSON.format(preset)) { value = JSON(Array(repeating: preset, count: labels.count)) }
                            .buttonStyle(ChipStyle(isOn: isOn))
                    }
                }
            }
        }
    }
}

/// Campo numérico que acepta operaciones, como 16/3 o 2*4.
/// El número que se está escribiendo y todavía no se aplicó.
enum FieldEditing {
    private(set) nonisolated(unsafe) static var current: (id: UUID, apply: () -> Void)?

    static func begin(_ id: UUID, _ apply: @escaping () -> Void) { current = (id, apply) }
    static func discard(_ id: UUID) { if current?.id == id { current = nil } }
    /// Aplica lo escrito a lo que estaba elegido en ese momento.
    static func finish(_ id: UUID? = nil) {
        guard let editing = current, id == nil || editing.id == id else { return }
        current = nil
        editing.apply()
    }
}

/// Ventana del modelo. Antes de repartir un clic aplica el número a medio escribir: si no, al elegir otra
/// arista el valor le caería a la nueva.
final class ModelWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type), FieldEditing.current != nil {
            let editor = firstResponder as? NSTextView
            if editor.map({ $0.convert($0.bounds, to: nil).contains(event.locationInWindow) }) != true { FieldEditing.finish() }
        }
        super.sendEvent(event)
    }
}

struct NumberField: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    var digits = 4
    /// Aplica mientras se escribe; así Intro acepta el diálogo con lo que se ve.
    var isLive = false
    var takesFocus = false
    /// Sin borde propio, para usarlo dentro de otra caja.
    var isPlain = false
    /// Al terminar de escribir, haya cambiado o no.
    var onEnd: () -> Void = {}
    @State private var text = ""
    @State private var id = UUID()
    @FocusState private var focused: Bool

    var body: some View {
        Group { if isPlain { TextField("", text: $text).textFieldStyle(.plain) } else { TextField("", text: $text).textFieldStyle(.roundedBorder) } }
            .monospacedDigit().labelsHidden()
            .focused($focused)
            .onAppear {
                text = JSON.format(roundTo(value, digits))
                if takesFocus { DispatchQueue.main.async { focused = true } }
            }
            .onChange(of: value) { _, new in if !focused || parsed != new { FieldEditing.discard(id); text = JSON.format(roundTo(new, digits)) } }
            .onChange(of: text) { _, new in
                if isLive, focused, let parsed, parsed != value { value = parsed }
                if !isLive, focused, new != JSON.format(roundTo(value, digits)) { FieldEditing.begin(id) { commit() } } else { FieldEditing.discard(id) }
            }
            .onChange(of: focused) { _, now in
                guard !now else { return }
                if isLive { commit() } else { FieldEditing.finish(id); text = JSON.format(roundTo(value, digits)) }
                onEnd()
            }
            .onSubmit {
                FieldEditing.discard(id)
                commit()
                onEnd()
                // Intro devuelve el teclado al modelo: deshacer y las herramientas responden enseguida.
                if !isLive { focused = false }
            }
            .onDisappear { FieldEditing.discard(id) }
    }

    /// Valor escrito; nil si está vacío o a medio escribir.
    private var parsed: Double? {
        let clean = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let last = clean.last, last.isNumber || last == ")" else { return nil }
        let result = Molang.evaluate(clean, Molang.Context())
        return result.isFinite ? clamp(result, range.lowerBound, range.upperBound) : nil
    }

    private func commit() {
        // Se ve redondeado: pasar por el campo sin escribir no debe redondear también el valor.
        if let parsed, text != JSON.format(roundTo(value, digits)), abs(parsed - value) > 1e-9 { value = parsed }
        text = JSON.format(roundTo(value, digits))
    }
}

/// Últimos valores aceptados en los diálogos que conviene repetir.
enum FormMemory {
    private static var url: URL { AppFolders.support.appendingPathComponent("forms.json") }
    private static var all: JSON { (try? Data(contentsOf: url)).flatMap { try? JSON.parse($0) } ?? .object(JSONObject()) }

    static func values(_ id: String) -> [String: JSON] {
        Dictionary(uniqueKeysWithValues: (all[id]?.object?.pairs ?? []).map { ($0.key, $0.value) })
    }

    static func save(_ id: String, _ values: [String: JSON]) {
        var object = all.object ?? JSONObject(), entry = JSONObject()
        for key in values.keys.sorted() { entry[key] = values[key] }
        object[id] = .object(entry)
        try? FileManager.default.createDirectory(at: AppFolders.support, withIntermediateDirectories: true)
        try? JSON.object(object).data(indent: "\t").write(to: url, options: .atomic)
    }

    /// Campos con lo que se usó la última vez.
    static func recall(_ fields: [FormField], _ id: String?) -> [FormField] {
        guard let id else { return fields }
        let saved = values(id)
        return fields.map { field in
            guard let value = saved[field.id] else { return field }
            var field = field
            switch field.kind {
            case .choice(let options), .segmented(let options): if options.contains(where: { $0.id == value.string }) { field.value = value }
            case .vector(let labels, _, _, _): if value.doubles?.count == labels.count { field.value = value }
            case .number, .slider: if value.double != nil { field.value = value }
            case .toggle: if value.bool != nil { field.value = value }
            case .text: break
            }
            return field
        }
    }
}

/// Formulario con Intro para aceptar, Escape para cancelar y vista previa opcional.
struct FormView: View {
    let title: String
    var message = ""
    var symbol = "slider.horizontal.3"
    let fields: [FormField]
    let confirm: String
    let onChange: ([String: JSON]) -> Void
    let onConfirm: ([String: JSON]) -> Void
    let onCancel: () -> Void
    @State private var values: [String: JSON]

    init(title: String, message: String = "", symbol: String = "slider.horizontal.3", fields: [FormField], confirm: String, onChange: @escaping ([String: JSON]) -> Void,
         onConfirm: @escaping ([String: JSON]) -> Void, onCancel: @escaping () -> Void) {
        (self.title, self.message, self.symbol, self.fields, self.confirm) = (title, message, symbol, fields, confirm)
        (self.onChange, self.onConfirm, self.onCancel) = (onChange, onConfirm, onCancel)
        _values = State(initialValue: Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.value) }))
    }

    /// El primer campo de números recibe el teclado: se puede escribir y aceptar sin tocar el mouse.
    private var focusedField: String? { fields.contains { $0.isVector } ? fields.first { $0.isVector }?.id : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SheetIcon(symbol: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.semibold))
                    if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .padding([.horizontal, .top], 20)
            Form {
                ForEach(fields.filter { $0.isVisible(values) }) { field in
                    VStack(alignment: .leading, spacing: 4) {
                        FieldRow(field: field, value: Binding(get: { values[field.id] ?? .null }, set: { values[field.id] = $0; onChange(values) }), isFocused: field.id == focusedField)
                        let detail = field.detail(values)
                        if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(fields.count < 12)
            HStack {
                Spacer()
                Button(tr("Cancelar", "Cancel"), action: onCancel).keyboardShortcut(.cancelAction)
                Button(confirm) { onConfirm(values) }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Theme.accent)
    }
}

/// Diálogos de las acciones que necesitan datos.
enum Prompts {
    /// Con `remember`, el diálogo abre con los últimos valores aceptados.
    static func form(_ editor: Editor, _ title: String, message: String = "", symbol: String = "slider.horizontal.3", _ fields: [FormField], confirm: String = tr("Aplicar", "Apply"),
                     remember: String? = nil, preview: Change? = nil, _ body: @escaping (inout Project, inout Selection, [String: JSON]) -> Void) {
        let document = editor.document, start = document.project, selection = document.selection, fields = FormMemory.recall(fields, remember)
        func apply(_ values: [String: JSON]) {
            document.update((preview ?? .all).union(.selection)) { project, chosen in
                (project, chosen) = (start, selection)
                body(&project, &chosen, values)
            }
        }
        let initial = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.value) })
        document.begin(title)
        if preview != nil { apply(initial) }
        func sheet(_ close: @escaping () -> Void) -> FormView {
            FormView(title: title, message: message, symbol: symbol, fields: fields, confirm: confirm, onChange: { if preview != nil { apply($0) } },
                     onConfirm: { values in
                         apply(values)
                         document.commit()
                         if let remember { FormMemory.save(remember, values) }
                         close()
                     }, onCancel: { document.cancel(); close() })
        }
        if preview == nil { SheetPresenter.show(editor, sheet) } else { SheetPresenter.showBeside(editor, sheet) }
    }

    /// Pregunta sin tocar el modelo.
    static func ask(_ editor: Editor, _ title: String, message: String = "", symbol: String = "slider.horizontal.3", _ fields: [FormField], confirm: String,
                    remember: String? = nil, onCancel: @escaping () -> Void = {}, _ body: @escaping ([String: JSON]) -> Void) {
        let fields = FormMemory.recall(fields, remember)
        SheetPresenter.show(editor) { close in
            FormView(title: title, message: message, symbol: symbol, fields: fields, confirm: confirm, onChange: { _ in },
                     onConfirm: { values in
                         if let remember { FormMemory.save(remember, values) }
                         close()
                         body(values)
                     }, onCancel: { close(); onCancel() })
        }
    }

    // MARK: Modelo

    static func rename(_ editor: Editor) {
        guard let node = editor.activeNode else { return }
        form(editor, Actions.title("rename"), [FormField(id: "name", title: tr("Nombre", "Name"), kind: .text, value: .string(node.name))]) { project, selection, values in
            let name = (values["name"]?.string ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            for id in selection.nodes { project.edit(id) { $0.name = name } }
        }
    }

    static func findReplace(_ editor: Editor) {
        form(editor, Actions.title("find_replace"), message: tr("Cambia los nombres de los elementos seleccionados, o de todos.", "Changes the names of the selected elements, or of all of them."), [
            FormField(id: "find", title: tr("Buscar", "Find"), kind: .text, value: ""),
            FormField(id: "replace", title: tr("Reemplazar por", "Replace with"), kind: .text, value: ""),
            FormField(id: "regex", title: tr("Expresión regular", "Regular expression"), kind: .toggle, value: false),
        ]) { project, selection, values in
            let find = values["find"]?.string ?? "", replacement = values["replace"]?.string ?? ""
            guard !find.isEmpty else { return }
            for id in selection.nodes.isEmpty ? project.ordered : selection.nodes {
                project.edit(id) { $0.name = $0.name.replacingOccurrences(of: find, with: replacement, options: values["regex"]?.bool == true ? .regularExpression : []) }
            }
        }
    }

    static func addMesh(_ editor: Editor) {
        func has(_ kinds: [ShapeOptions.Kind]) -> ([String: JSON]) -> Bool { { values in kinds.contains { $0.rawValue == values["shape"]?.string } } }
        let round: [ShapeOptions.Kind] = [.circle, .cylinder, .tube, .cone, .sphere, .icosphere, .torus]
        let parent = ModelCommands.insertionParent(editor)
        func options(_ values: [String: JSON]) -> ShapeOptions {
            ShapeOptions(kind: values["shape"]?.string.flatMap(ShapeOptions.Kind.init) ?? .cuboid, diameter: values["diameter"]?.double ?? 16, height: values["height"]?.double ?? 8,
                         sides: values["sides"]?.int ?? 12, minorDiameter: values["minor"]?.double ?? 4, minorSides: values["minor_sides"]?.int ?? 8,
                         bevel: values["bevel"]?.double ?? 2, alignEdges: values["align"]?.bool ?? true)
        }
        form(editor, Actions.title("add_mesh").replacingOccurrences(of: "…", with: ""), symbol: "diamond.fill", [
            FormField(id: "shape", title: tl("dialog.add_primitive.shape"), kind: .choice(ShapeOptions.Kind.allCases.map { ($0.rawValue, $0.title) }), value: .string("cube")),
            FormField(id: "diameter", title: tl("dialog.add_primitive.diameter"), kind: .number(min: 0.01, max: 4096, step: 1), value: 16),
            FormField(id: "height", title: tl("dialog.add_primitive.height"), kind: .number(min: 0.01, max: 4096, step: 1), value: 8,
                      isVisible: has([.cuboid, .beveledCuboid, .pyramid, .cylinder, .tube, .cone])),
            FormField(id: "sides", title: tl("dialog.add_primitive.sides"), kind: .number(min: 3, max: 128, step: 1), value: 12, isVisible: has(round)),
            FormField(id: "minor", title: tl("dialog.add_primitive.minor_diameter"), kind: .number(min: 0.01, max: 4096, step: 1), value: 4, isVisible: has([.tube, .torus])),
            FormField(id: "minor_sides", title: tl("dialog.add_primitive.minor_sides"), kind: .number(min: 3, max: 64, step: 1), value: 8, isVisible: has([.torus])),
            FormField(id: "bevel", title: tr("Bisel", "Bevel"), kind: .number(min: 0.01, max: 1024, step: 0.5), value: 2, isVisible: has([.beveledCuboid])),
            FormField(id: "align", title: tr("Alinear lados a los ejes", "Align sides to the axes"), kind: .toggle, value: true, isVisible: has(round)),
        ], confirm: tr("Agregar", "Add"), remember: "add_mesh", preview: .nodes) { project, selection, values in
            let shape = options(values), texture = selection.texture.map(TextureRef.id) ?? .unset
            var node = Node(.mesh, name: project.uniqueName(shape.kind.rawValue, kind: .mesh)), mesh = Mesh.shape(shape)
            for i in mesh.faces.indices { mesh.faces[i].texture = texture }
            node.mesh = mesh
            node.origin = parent.flatMap { project[$0] }.flatMap { $0.kind == .group ? $0.origin : nil } ?? .zero
            project.add(node, parent: parent)
            selection.nodes = [node.id]
        }
    }

    static func scale(_ editor: Editor) {
        let ids = editor.selection.nodes.isEmpty ? editor.project.root : editor.document.topSelection
        form(editor, Actions.title("scale"), [
            FormField(id: "factor", title: tr("Factor", "Factor"), kind: .number(min: 0.001, max: 1000, step: 0.1), value: 1),
            FormField(id: "center", title: tr("Escalar desde", "Scale from"), kind: .choice([("origin", tr("Centro de la rejilla", "Grid center")), ("selection", tr("Centro de la selección", "Selection center"))]), value: "origin"),
            FormField(id: "x", title: "X", kind: .toggle, value: true), FormField(id: "y", title: "Y", kind: .toggle, value: true),
            FormField(id: "z", title: "Z", kind: .toggle, value: true),
        ], preview: .nodes) { project, _, values in
            let factor = values["factor"]?.double ?? 1
            var scale = V3(1, 1, 1)
            for (i, axis) in ["x", "y", "z"].enumerated() where values[axis]?.bool == true { scale[i] = factor }
            let box = project.worldBounds(ids.flatMap(project.subtree))
            project.scale(ids, by: scale, pivot: values["center"]?.string == "selection" ? V3(box.center.x, box.low.y, box.center.z) : .zero)
        }
    }

    /// Aplica una operación a las partes elegidas de cada malla, convirtiendo antes los cubos.
    private static func editParts(_ project: inout Project, _ selection: inout Selection, _ body: (inout Mesh, MeshSelection, NodeID) -> MeshSelection) {
        Editor.meshed(&project, &selection)
        for id in selection.nodes {
            guard project[id]?.mesh != nil, let part = selection.mesh[id], !part.isEmpty else { continue }
            project.edit(id) { selection.mesh[id] = body(&$0.mesh!, part, id) }
        }
    }

    static func title(_ id: String) -> String { Actions.title(id).replacingOccurrences(of: "…", with: "") }

    static func extrude(_ editor: Editor, individual: Bool = false, distance: Double? = nil) {
        let directions = [("outwards", tl("edit.extrude_mesh_selection.direction.outwards")), ("average", tl("edit.extrude_mesh_selection.direction.average"))] + ["x+", "x-", "y+", "y-", "z+", "z-"].map { ($0, $0.uppercased()) }
        let usesFaces = editor.meshMode != .edge
        editor.perform(title(individual ? "extrude_individual" : "extrude_mesh_selection"), symbol: "arrow.up.to.line", [
            FormField(id: "extend", title: tr("Distancia", "Distance"), kind: .number(min: -4096, max: 4096, step: editor.moveStep([])), value: .number(distance ?? editor.moveStep([]))),
            FormField(id: "direction", title: tr("Dirección", "Direction"), kind: .choice(directions.map { (id: $0.0, title: $0.1) }), value: "outwards"),
            FormField(id: "even", title: tr("Grosor parejo en las esquinas", "Even thickness at corners"), kind: .toggle, value: true, isVisible: { usesFaces && !individual && $0["direction"]?.string == "outwards" }),
        ], extrudeBody(editor, individual: individual))
    }

    /// Lo que hace extruir con unos valores; también lo usa el arrastre para mostrar el resultado.
    static func extrudeBody(_ editor: Editor, individual: Bool = false) -> (inout Project, inout Selection, [String: JSON]) -> Void {
        let usesFaces = editor.meshMode != .edge, before = editor.project
        // Lo que ya ocupa cada pieza en la textura no cambia mientras se ajusta la distancia.
        var known: Mesh.UVAreas?
        return { project, selection, values in
            let areas = known ?? before.uvAreas
            known = areas
            let mode = values["direction"]?.string ?? "outwards", textures = project.textures
            editParts(&project, &selection) { mesh, part, id in
                let old = Set(mesh.faces.map(\.key))
                defer { mesh.fillEmptyWalls(textures, areas) { !old.contains($0.key) } }
                let part = usesFaces ? part.withFaces(mesh) : MeshSelection(vertices: part.vertices, edges: part.edges.isEmpty ? mesh.completed(part.vertices).edges : part.edges)
                var toward: V3?
                if mode == "average" {
                    let normals = part.faces.isEmpty ? mesh.faces.filter { $0.count > 2 && $0.vertices.contains(where: part.vertices.contains) } : part.faces.map { mesh.faces[$0] }
                    // Como en Blockbench, el promedio no se normaliza: con dos caras a 90° cada una avanza la mitad.
                    if !normals.isEmpty { toward = normals.reduce(V3.zero) { $0 + mesh.normal($1) } / Double(normals.count) }
                    if toward.map({ $0.length < 1e-6 }) == true { toward = nil }
                } else if let axis = ["x": 0, "y": 1, "z": 2][mode.prefix(1)] { toward = V3.unit(axis) * (mode.hasSuffix("-") ? -1 : 1) }
                return mesh.extrude(part, distance: values["extend"]?.double ?? 1, individual: individual, toward: toward, even: values["even"]?.bool ?? true)
            }
        }
    }

    static func inset(_ editor: Editor, amount: Double? = nil) {
        editor.perform(title("inset_mesh_selection"), symbol: "square.inset.filled", [
            FormField(id: "amount", title: tr("Margen", "Margin"), kind: .number(min: 0.001, max: 4096, step: editor.moveStep([])), value: .number(amount ?? editor.moveStep([]))),
            FormField(id: "individual", title: tr("Cada cara por separado", "Each face on its own"), kind: .toggle, value: false),
        ], insetBody())
    }

    static func insetBody() -> (inout Project, inout Selection, [String: JSON]) -> Void {
        { project, selection, values in
            editParts(&project, &selection) { mesh, part, _ in mesh.inset(part.withFaces(mesh).faces, amount: values["amount"]?.double ?? 1, individual: values["individual"]?.bool ?? false) }
        }
    }

    static func solidify(_ editor: Editor) {
        editor.perform(title("solidify_mesh_selection"), symbol: "square.3.layers.3d", [FormField(id: "thickness", title: tr("Grosor", "Thickness"), kind: .number(min: -256, max: 256, step: 0.5), value: 1)]) { project, selection, values in
            editParts(&project, &selection) { mesh, part, _ in mesh.solidify(part.withFaces(mesh).faces, thickness: values["thickness"]?.double ?? 1) }
        }
    }

    /// Aristas por las que puede pasar el corte: la elegida, o las dos direcciones de la cara elegida.
    private static func cutEdges(_ mesh: Mesh, _ part: MeshSelection) -> [Edge] {
        if part.faces.isEmpty {
            if let edge = part.edges.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }).first ?? mesh.completed(part.vertices).edges.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }).first { return [edge] }
        }
        guard let face = part.withFaces(mesh).faces.sorted().first ?? mesh.faces.indices.first(where: { mesh.faces[$0].count > 2 && mesh.faces[$0].vertices.contains(where: part.vertices.contains) }) else { return [] }
        return Array(mesh.faces[face].edges.prefix(mesh.faces[face].count == 3 ? 3 : 2))
    }

    /// Con `target` corta por donde se marcó en el visor; si no, por lo elegido.
    static func loopCut(_ editor: Editor, at target: ViewportView.LoopTarget? = nil) {
        // El largo de la arista de partida sirve para pasar de unidades a proporción.
        var project = editor.project, selection = editor.selection
        func aim(_ selection: inout Selection) {
            guard let target else { return }
            selection = Selection(nodes: [target.id], mesh: [target.id: MeshSelection(vertices: [target.edge.a, target.edge.b], edges: [target.edge])], texture: selection.texture, animation: selection.animation)
        }
        aim(&selection)
        Editor.meshed(&project, &selection)
        guard let id = selection.nodes.first(where: { selection.mesh[$0]?.isEmpty == false }), let mesh = project[id]?.mesh, let part = selection.mesh[id] else { return }
        let edges = cutEdges(mesh, part)
        guard !edges.isEmpty else { return }
        let lengths = edges.map { roundTo((mesh.points[$0.a] - mesh.points[$0.b]).length, 6) }
        editor.perform(title("loop_cut"), symbol: "square.split.2x1", [
            FormField(id: "cuts", title: tl("edit.loop_cut.cuts"), kind: .number(min: 1, max: 64, step: 1), value: .number(Double(target == nil ? 1 : editor.loopCuts))),
            FormField(id: "direction", title: tr("Dirección", "Direction"), kind: .choice(edges.indices.map { (id: "\($0)", title: "\($0 + 1)") }), value: "0", isVisible: { _ in edges.count > 1 }),
            FormField(id: "offset", title: tr("Posición", "Position"), kind: .number(min: 0, max: 4096, step: editor.moveStep([])), value: .number(roundTo(lengths[0] * (target?.place ?? 0.5), 6)), isVisible: { ($0["cuts"]?.int ?? 1) == 1 }),
            FormField(id: "unit", title: tr("Medir en", "Measure in"), kind: .choice([("size", tr("Unidades", "Units")), ("percent", tr("Porcentaje", "Percent"))]), value: "size", isVisible: { ($0["cuts"]?.int ?? 1) == 1 }),
            FormField(id: "spacing", title: tr("Espaciado", "Spacing"), kind: .choice([("proportional", tr("Proporcional", "Proportional")), ("even_start", tr("Parejo desde el inicio", "Even from start")), ("even_end", tr("Parejo desde el final", "Even from end"))]),
                      value: "proportional", isVisible: { ($0["cuts"]?.int ?? 1) == 1 }),
        ], adjust: { old, new in
            var new = new
            let length = lengths[Int(new["direction"]?.string ?? "0") ?? 0], percent = new["unit"]?.string == "percent"
            if old["direction"]?.string != new["direction"]?.string { new["offset"] = .number(percent ? 50 : length / 2) }
            else if old["unit"]?.string != new["unit"]?.string, let value = old["offset"]?.double { new["offset"] = .number(roundTo(percent ? value / length * 100 : value * length / 100, 4)) }
            return new
        }) { project, selection, values in
            aim(&selection)
            let choice = Int(values["direction"]?.string ?? "0") ?? 0, value = values["offset"]?.double ?? 0
            let distance = values["unit"]?.string == "percent" ? value / 100 * lengths[choice] : value
            editParts(&project, &selection) { mesh, part, _ in
                let options = cutEdges(mesh, part)
                guard !options.isEmpty else { return part }
                return mesh.loopCut(options[choice % options.count], cuts: max(1, values["cuts"]?.int ?? 1), offset: distance / max(lengths[choice], 1e-9),
                                    spacing: Mesh.CutSpacing(rawValue: values["spacing"]?.string ?? "") ?? .proportional, distance: distance)
            }
        }
    }

    static func animationSpeed(_ editor: Editor) {
        guard let index = editor.document.animationIndex else { return }
        form(editor, Actions.title("change_animation_speed"), [FormField(id: "speed", title: tr("Velocidad (%)", "Speed (%)"), kind: .number(min: 1, max: 10000, step: 10), value: 100)],
             preview: .animation) { project, _, values in
            let factor = 100 / max(1, values["speed"]?.double ?? 100)
            project.animations[index].length = roundTo(project.animations[index].length * factor, 4)
            for a in project.animations[index].animators.indices {
                for k in project.animations[index].animators[a].keyframes.indices {
                    project.animations[index].animators[a].keyframes[k].time = roundTo(project.animations[index].animators[a].keyframes[k].time * factor, 4)
                    project.animations[index].animators[a].keyframes[k].leftTime *= factor
                    project.animations[index].animators[a].keyframes[k].rightTime *= factor
                }
            }
            for m in project.animations[index].markers.indices { project.animations[index].markers[m].time *= factor }
        }
    }

    // MARK: Textura

    private static func adjust(_ editor: Editor, _ id: String, _ fields: [FormField], _ make: @escaping ([String: JSON]) -> ImageOps.Filter) {
        let texture = editor.selection.texture, mask = editor.mask
        form(editor, Actions.title(id), fields, preview: .textures) { project, _, values in
            guard let index = project.textureIndex(texture) else { return }
            project.textures[index].adjust(mask: mask, make(values))
        }
    }

    private static func slider(_ id: String, _ title: String, _ low: Double, _ high: Double, _ value: Double) -> FormField {
        FormField(id: id, title: title, kind: .slider(min: low, max: high), value: .number(value))
    }

    static func brightness(_ editor: Editor) {
        adjust(editor, "adjust_brightness_contrast", [slider("b", tr("Brillo", "Brightness"), 0, 200, 100), slider("c", tr("Contraste", "Contrast"), 0, 200, 100)]) {
            ImageOps.brightness($0["b"]?.double ?? 100, contrast: $0["c"]?.double ?? 100)
        }
    }

    static func hue(_ editor: Editor) {
        adjust(editor, "adjust_saturation_hue", [slider("h", tr("Tono", "Hue"), -180, 180, 0), slider("s", tr("Saturación", "Saturation"), 0, 200, 100),
                                                 slider("l", tr("Luminosidad", "Lightness"), 0, 200, 100)]) {
            ImageOps.hue($0["h"]?.double ?? 0, saturation: $0["s"]?.double ?? 100, lightness: $0["l"]?.double ?? 100)
        }
    }

    static func opacity(_ editor: Editor) {
        adjust(editor, "adjust_opacity", [slider("o", tr("Opacidad", "Opacity"), 0, 200, 100)]) { ImageOps.opacity($0["o"]?.double ?? 100) }
    }

    static func pixelText(_ editor: Editor, fonts: [String], size: Double, draw: @escaping (inout Project, [String: JSON]) -> Void) {
        form(editor, Actions.title("insert_pixel_text").replacingOccurrences(of: "…", with: ""), [
            FormField(id: "text", title: tr("Texto", "Text"), kind: .text, value: "ABC"),
            FormField(id: "font", title: tr("Letra", "Font"), kind: .choice([("", tr("Del sistema", "System"))] + fonts.map { ($0, $0) }), value: .string(fonts.contains("Geneva") ? "Geneva" : "")),
            FormField(id: "size", title: tr("Tamaño", "Size"), kind: .number(min: 4, max: 512, step: 1), value: .number(size)),
            FormField(id: "smooth", title: tr("Bordes suaves", "Smooth edges"), kind: .toggle, value: false),
        ], confirm: tr("Insertar", "Insert"), preview: .textures) { project, _, values in draw(&project, values) }
    }

    static func curves(_ editor: Editor) {
        adjust(editor, "adjust_curves", [
            FormField(id: "channel", title: tr("Canal", "Channel"), kind: .choice([("rgb", "RGB"), ("r", "R"), ("g", "G"), ("b", "B"), ("a", "A")]), value: "rgb"),
            slider("p0", tr("Negros", "Blacks"), 0, 100, 0), slider("p1", tr("Sombras", "Shadows"), 0, 100, 25), slider("p2", tr("Medios", "Midtones"), 0, 100, 50),
            slider("p3", tr("Luces", "Highlights"), 0, 100, 75), slider("p4", tr("Blancos", "Whites"), 0, 100, 100),
        ]) { values in
            let points = (0..<5).map { V2(Double($0) / 4, (values["p\($0)"]?.double ?? Double($0) * 25) / 100) }
            return ImageOps.curve(points, channels: ["r": [0], "g": [1], "b": [2], "a": [3]][values["channel"]?.string ?? "rgb"] ?? [0, 1, 2])
        }
    }

    static func resizeTexture(_ editor: Editor) {
        guard let texture = editor.activeTexture else { return }
        form(editor, Actions.title("resize_texture"), [
            FormField(id: "w", title: tr("Ancho", "Width"), kind: .number(min: 1, max: 16384, step: 16), value: JSON(texture.width)),
            FormField(id: "h", title: tr("Alto", "Height"), kind: .number(min: 1, max: 16384, step: 16), value: JSON(texture.height)),
            FormField(id: "mode", title: tr("Contenido", "Content"), kind: .choice([("canvas", tr("Mantener tamaño", "Keep size")), ("scale", tr("Escalar píxeles", "Scale pixels"))]), value: "canvas"),
            FormField(id: "anchor", title: tr("Anclar al centro", "Anchor to center"), kind: .toggle, value: false, isVisible: { $0["mode"]?.string == "canvas" }),
            FormField(id: "uv", title: tr("Ajustar las UV para que nada se mueva", "Adjust UVs so nothing moves"), kind: .toggle, value: true),
        ], confirm: tr("Cambiar", "Resize"), preview: .textures) { project, _, values in
            guard let index = project.textureIndex(texture.id) else { return }
            let w = max(1, values["w"]?.int ?? texture.width), h = max(1, values["h"]?.int ?? texture.height), scales = values["mode"]?.string == "scale"
            let center = values["anchor"]?.bool == true && !scales, dx = center ? (w - texture.width) / 2 : 0, dy = center ? (h - texture.height) / 2 : 0
            var result = texture
            if scales {
                for i in result.layers.indices where !result.layers[i].isGroup {
                    let layer = texture.layers[i]
                    result.layers[i].bitmap = layer.bitmap.scaled(width: max(1, layer.bitmap.width * w / texture.width), height: max(1, layer.bitmap.height * h / texture.height))
                    (result.layers[i].x, result.layers[i].y) = (layer.x * w / texture.width, layer.y * h / texture.height)
                }
                result.bitmap = texture.bitmap.scaled(width: w, height: h)
            } else {
                for i in result.layers.indices { result.layers[i].x += dx; result.layers[i].y += dy }
                result.bitmap = texture.bitmap.canvas(width: w, height: h, offsetX: dx, offsetY: dy)
                // El área UV crece con el lienzo, a la misma densidad.
                let density = texture.uvSize / V2(Double(texture.width), Double(texture.height))
                if values["uv"]?.bool == true {
                    (result.uvWidth, result.uvHeight) = (Double(w) * density.x, Double(h) * density.y)
                    if dx != 0 || dy != 0 { project.shiftUV(texture: texture.id, by: V2(Double(dx), Double(dy)) * density) }
                }
            }
            result.composite()
            result.isSaved = false
            project.textures[index] = result
        }
    }

    static func createTexture(_ editor: Editor) {
        let hasModel = !editor.project.nodes.isEmpty, usesPlace = editor.document.url != nil
        let natural = Int(editor.project.textureWidth) * editor.project.pixelDensity
        let common = [("16", "16"), ("32", "32"), ("64", "64"), ("128", "128"), ("256", "256"), ("512", "512"), ("custom", tr("Otro…", "Other…"))]
        form(editor, Actions.title("create_texture"), [
            FormField(id: "name", title: tr("Nombre", "Name"), kind: .text, value: .string(tr("textura", "texture"))),
            FormField(id: "kind", title: tr("Tipo", "Type"), kind: .choice([("blank", tr("Vacía", "Blank"))] + (hasModel ? [("template", tr("Plantilla del modelo", "Template from model"))] : [])),
                      value: hasModel ? "template" : "blank"),
            FormField(id: "size", title: tr("Tamaño", "Size"), kind: .choice(common), value: .string(common.contains { $0.0 == "\(natural)" } && natural > 16 ? "\(natural)" : "64"), isVisible: { $0["kind"]?.string == "blank" }),
            FormField(id: "w", title: tr("Ancho", "Width"), kind: .number(min: 1, max: 16384, step: 1), value: 64, isVisible: { $0["kind"]?.string == "blank" && $0["size"]?.string == "custom" }),
            FormField(id: "h", title: tr("Alto", "Height"), kind: .number(min: 1, max: 16384, step: 1), value: 64, isVisible: { $0["kind"]?.string == "blank" && $0["size"]?.string == "custom" }),
            FormField(id: "density", title: tr("Píxeles por unidad", "Pixels per unit"), kind: .choice([("1", "1  ·  16×"), ("2", "2  ·  32×"), ("4", "4  ·  64×"), ("8", "8  ·  128×")]), value: .string("\(editor.project.pixelDensity)"), isVisible: { $0["kind"]?.string == "template" }),
            FormField(id: "margin", title: tr("Separación", "Padding"), kind: .number(min: 0, max: 16, step: 1), value: 1, isVisible: { $0["kind"]?.string == "template" }),
            FormField(id: "power", title: tr("Tamaño potencia de dos", "Power-of-two size"), kind: .toggle, value: true, isVisible: { $0["kind"]?.string == "template" }),
            FormField(id: "fill", title: tr("Fondo", "Background"), kind: .choice([("plain", tr("Liso, claro", "Plain, light")), ("color", tr("Color primario", "Primary color")), ("clear", tr("Transparente", "Transparent"))]), value: "plain",
                      isVisible: { $0["kind"]?.string == "blank" }),
            FormField(id: "place", title: tr("Guardar", "Store"), kind: .choice([("embedded", tr("Dentro del modelo", "Inside the model")), ("folder", tr("En la carpeta “\(TextureFlow.folderName(editor))”", "In the “\(TextureFlow.folderName(editor))” folder"))]),
                      value: .string(usesPlace ? Settings.shared.string("new_texture_location") : "embedded"), isVisible: { _ in usesPlace }),
        ], confirm: tr("Crear", "Create")) { project, selection, values in
            let name = (values["name"]?.string ?? "").isEmpty ? "texture" : values["name"]!.string!
            var texture: Texture
            if values["kind"]?.string == "template" {
                texture = TextureTemplate.make(&project, nodes: selection.nodes.isEmpty ? project.ordered : selection.nodes.flatMap(project.subtree),
                                               density: values["density"]?.string.flatMap(Double.init) ?? 1, margin: values["margin"]?.int ?? 1, powerOfTwo: values["power"]?.bool ?? true)
            } else {
                let side = values["size"]?.string.flatMap(Int.init)
                texture = Texture(name: name, bitmap: Bitmap(width: side ?? values["w"]?.int ?? 64, height: side ?? values["h"]?.int ?? 64, fill: ["color": editor.color, "clear": .clear][values["fill"]?.string ?? ""] ?? Texture.plainColor))
            }
            texture.name = name.lowercased().hasSuffix(".png") ? name : name + ".png"
            if values["place"]?.string == "embedded" { texture.extra["blockpixel_keep_embedded"] = true }
            project.textures.append(texture)
            selection.texture = texture.id
            if values["kind"]?.string == "blank", project.textures.count == 1 {
                // La primera textura se aplica sola a lo que todavía no tiene.
                for id in project.ordered { project.edit(id) { $0.fillUnsetTexture(.id(texture.id)) } }
            }
            if values["place"]?.string == "folder", let folder = TextureFlow.folder(editor) {
                let destinations = TextureStore.destinations([texture], in: folder)
                if TextureStore.conflicts(destinations, in: project).isEmpty { _ = TextureStore.relocate(&project, to: destinations, trashOld: false) }
            }
        }
    }
}

extension Node {
    mutating func fillUnsetTexture(_ reference: TextureRef) {
        if cube != nil { for i in 0..<6 where cube!.faces[i].texture == .unset { cube!.faces[i].texture = reference } }
        if mesh != nil { for i in mesh!.faces.indices where mesh!.faces[i].texture == .unset { mesh!.faces[i].texture = reference } }
        if spline?.texture == .unset { spline!.texture = reference }
        if billboard?.face.texture == .unset { billboard!.face.texture = reference }
    }
}

extension Project {
    /// Desplaza las UV de todo lo que usa una textura.
    mutating func shiftUV(texture id: String, by delta: V2) {
        for node in ordered {
            edit(node) { node in
                if node.cube != nil {
                    if node.cube!.boxUV, node.cube!.faces.contains(where: { $0.texture == .id(id) }) { node.cube!.uvOffset += delta; node.cube!.applyBoxUV() }
                    else { for i in 0..<6 where node.cube!.faces[i].texture == .id(id) { node.cube!.faces[i].uv += V4(delta.x, delta.y, delta.x, delta.y) } }
                }
                if node.mesh != nil { for i in node.mesh!.faces.indices where node.mesh!.faces[i].texture == .id(id) { node.mesh!.faces[i].uv = node.mesh!.faces[i].uv.map { $0 + delta } } }
                if node.billboard?.face.texture == .id(id) { node.billboard!.face.uv += V4(delta.x, delta.y, delta.x, delta.y) }
            }
        }
    }
}

// MARK: - Exportar

/// Exportación en dos pasos. La segunda vez basta con Intro e Intro: recuerda formato, opciones, nombre y carpeta.
struct ExportSheet: View {
    let editor: Editor
    let close: () -> Void
    @State private var step = 1
    @State private var formatID: String
    @State private var options: JSONObject
    @State private var name: String
    @State private var folder: URL
    @State private var conflicts: [URL] = []
    @State private var pending: ExportResult?
    @State private var error = ""

    static func show(_ editor: Editor) { SheetPresenter.show(editor) { ExportSheet(editor: editor, close: $0) } }

    init(editor: Editor, close: @escaping () -> Void) {
        (self.editor, self.close) = (editor, close)
        let memory = ExportMemory.shared, entry = memory.entry(for: editor.document)
        let id = entry?.format ?? (Exporters.format(memory.lastFormat) == nil ? "gltf" : memory.lastFormat)
        let previous = entry.map { URL(fileURLWithPath: $0.path) }
        _formatID = State(initialValue: id)
        _options = State(initialValue: memory.options(id, editor.project))
        _name = State(initialValue: previous?.deletingPathExtension().lastPathComponent ?? editor.document.title)
        _folder = State(initialValue: previous?.deletingLastPathComponent() ?? editor.document.folder ?? Recents.lastFolder ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0])
    }

    private var format: ExportFormat { Exporters.format(formatID) ?? Exporters.all[0] }
    private var target: URL { folder.appendingPathComponent(name.isEmpty ? "model" : name).appendingPathExtension(format.fileExtension(options)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(step == 1 ? tr("Exportar", "Export") : tr("Guardar exportación", "Save export")).font(.headline)
                Spacer()
                Text(tr("Paso \(step) de 2", "Step \(step) of 2")).foregroundStyle(.secondary).font(.callout)
            }
            .padding([.horizontal, .top], 20)
            Form { if step == 1 { optionRows } else { destinationRows } }.formStyle(.grouped)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout).padding(.horizontal, 20) }
            HStack {
                if step == 2 { Button(tr("Atrás", "Back")) { step = 1; conflicts = []; pending = nil } }
                Spacer()
                Button(tr("Cancelar", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(step == 1 ? tr("Continuar", "Continue") : conflicts.isEmpty ? tr("Exportar", "Export") : tr("Reemplazar", "Replace"), action: advance)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name.contains("/"))
            }
            .padding(20)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var optionRows: some View {
        Picker(tr("Formato", "Format"), selection: $formatID) { ForEach(Exporters.all, id: \.id) { Text($0.title).tag($0.id) } }
            .onChange(of: formatID) { _, new in options = ExportMemory.shared.options(new, editor.project) }
        ForEach(format.options.filter { $0.isVisible(editor.project) }, id: \.id) { option in
            FieldRow(field: FormField(id: option.id, title: option.title, kind: kind(option), value: option.fallback),
                     value: Binding(get: { options[option.id] ?? option.fallback }, set: { options[option.id] = $0 }))
        }
    }

    @ViewBuilder private var destinationRows: some View {
        TextField(tr("Nombre", "Name"), text: $name).onChange(of: name) { _, _ in conflicts = [] }
        LabeledContent(tr("Carpeta", "Folder")) {
            HStack {
                Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button(tr("Cambiar…", "Change…"), action: chooseFolder)
            }
        }
        LabeledContent(tr("Archivo", "File")) { Text(target.lastPathComponent).foregroundStyle(.secondary) }
        if !conflicts.isEmpty {
            Label(conflicts.count == 1 ? tr("“\(conflicts[0].lastPathComponent)” ya existe. Se pregunta solo esta vez.", "“\(conflicts[0].lastPathComponent)” already exists. You are only asked this once.")
                : tr("\(conflicts.count) archivos ya existen. Se pregunta solo esta vez.", "\(conflicts.count) files already exist. You are only asked this once."),
                systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    private func kind(_ option: ExportOption) -> FormField.Kind {
        switch option.kind {
        case .toggle: return .toggle
        case .number(let low, let high): return .number(min: low, max: high, step: 1)
        case .choice(let list): return .choice(list)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { folder = url; conflicts = [] }
    }

    private func advance() {
        error = ""
        if step == 1 { step = 2; return }
        do {
            let result = try pending ?? format.export(editor.project, options, target.deletingPathExtension().lastPathComponent)
            if conflicts.isEmpty {
                let found = FileFlow.unexpectedFiles(result, at: target, editor)
                if !found.isEmpty { conflicts = found; pending = nil; return }
            }
            try FileFlow.write(result, format, options, to: target, editor)
            close()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Ubicación de texturas

/// Lista de todas las texturas con su lugar, para cambiarlo de a una o en grupo.
struct TextureManager: View {
    @ObservedObject var editor: Editor
    let close: () -> Void
    @State private var chosen = Set<String>()

    static func show(_ editor: Editor) { SheetPresenter.show(editor) { TextureManager(editor: editor, close: $0) } }

    private var ids: [String] { editor.project.textures.map(\.id).filter { chosen.isEmpty || chosen.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Dónde se guardan las texturas", "Where textures are saved")).font(.headline)
            Table(editor.project.textures.map(Row.init), selection: $chosen) {
                TableColumn(tr("Textura", "Texture")) { row in
                    HStack { TextureThumbnail(texture: row.texture, size: 22); Text(row.texture.name) }
                }
                .width(min: 130, ideal: 170)
                TableColumn(tr("Ubicación", "Location")) { Text(TextureStore.displayPath(of: $0.texture, modelFolder: editor.document.folder)).truncationMode(.middle).help($0.texture.path) }
                TableColumn(tr("Estado", "Status")) { StatusLabel(status: TextureStore.status(of: $0.texture)) }.width(min: 120, ideal: 150)
            }
            .contextMenu(forSelectionType: String.self) { items in TextureLocationMenu(editor: editor, ids: items.isEmpty ? ids : Array(items)) }
            .frame(minHeight: 200)
            HStack {
                Button(tr("Mover a una carpeta…", "Move to a folder…")) { TextureFlow.moveToChosenFolder(ids, editor) }
                Button(tr("Guardar dentro del modelo", "Store inside the model")) { TextureFlow.embed(ids, editor) }
                Spacer()
                Text(chosen.isEmpty ? tr("Se aplica a todas", "Applies to all") : tr("\(chosen.count) elegidas", "\(chosen.count) selected")).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Label(tr("Carpeta del proyecto: \(TextureFlow.folderName(editor))", "Project folder: \(TextureFlow.folderName(editor))"), systemImage: "folder")
                Button(tr("Cambiar…", "Change…")) { TextureFlow.chooseFolder(editor) }
                Button(tr("Mover aquí", "Move here")) { TextureFlow.moveToProjectFolder(ids, editor) }.disabled(editor.document.folder == nil)
                Spacer()
                Button(tr("Listo", "Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 400)
    }

    private struct Row: Identifiable {
        let texture: Texture
        var id: String { texture.id }
    }
}

struct StatusLabel: View {
    let status: TextureStore.Status

    var body: some View {
        Label(status.title, systemImage: ["shippingbox", "checkmark.circle", "pencil.circle", "questionmark.folder"][index])
            .foregroundStyle([Color.secondary, .green, .orange, .red][index])
            .lineLimit(1)
    }

    private var index: Int { status == .embedded ? 0 : status == .saved ? 1 : status == .modified ? 2 : 3 }
}

/// Opciones de ubicación, iguales en el panel, el gestor y el menú contextual.
struct TextureLocationMenu: View {
    let editor: Editor
    let ids: [String]

    var body: some View {
        if ids.count == 1 { MenuItem(tr("Guardar como…", "Save as…"), "square.and.arrow.down.on.square") { TextureFlow.saveAs(ids[0], editor) } }
        MenuItem(tr("Mover a una carpeta…", "Move to a folder…"), "folder") { TextureFlow.moveToChosenFolder(ids, editor) }
        MenuItem(tr("Mover a la carpeta “\(TextureFlow.folderName(editor))”", "Move to the “\(TextureFlow.folderName(editor))” folder"), "folder.badge.gearshape") { TextureFlow.moveToProjectFolder(ids, editor) }
            .disabled(editor.document.folder == nil)
        MenuItem(tr("Guardar dentro del modelo", "Store inside the model"), "shippingbox") { TextureFlow.embed(ids, editor) }
        if ids.count == 1, let texture = editor.project.textures.first(where: { $0.id == ids[0] }), TextureStore.file(of: texture) != nil {
            Divider()
            MenuItem(tr("Mostrar en Finder", "Show in Finder"), "magnifyingglass") { TextureFlow.reveal(ids[0], editor) }
            MenuItem(tr("Recargar desde el archivo", "Reload from file"), "arrow.clockwise") { TextureFlow.reload(ids[0], editor) }
        }
    }
}

/// Miniatura que solo se rehace cuando cambian los píxeles.
struct TextureThumbnail: View {
    let texture: Texture
    var size: CGFloat = 32
    nonisolated(unsafe) private static var cache: [String: (stamps: [UInt64], image: NSImage)] = [:]

    private var image: NSImage {
        if let old = TextureThumbnail.cache[texture.id], old.stamps == texture.bitmap.stamps { return old.image }
        let side = 64, scale = min(1, Double(side) / Double(max(texture.width, texture.height)))
        let small = scale < 1 ? texture.bitmap.scaled(width: max(1, Int(Double(texture.width) * scale)), height: max(1, Int(Double(texture.height) * scale))) : texture.bitmap
        let image = small.cgImage.map { NSImage(cgImage: $0, size: .zero) } ?? NSImage()
        TextureThumbnail.cache[texture.id] = (texture.bitmap.stamps, image)
        return image
    }

    var body: some View {
        Image(nsImage: image).resizable().interpolation(.none).aspectRatio(contentMode: .fit).frame(width: size, height: size)
            .background(Color.black.opacity(0.25)).clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - Buscar acción e historial

struct CommandPalette: View {
    let editor: Editor
    let close: () -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    static func show(_ editor: Editor) { SheetPresenter.show(editor) { CommandPalette(editor: editor, close: $0) } }

    private var results: [Action] {
        let words = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split(separator: " ")
        return Actions.all.filter { action in
            guard action.enabled(editor) else { return false }
            let text = (action.title() + " " + action.id).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        let list = results
        VStack(spacing: 0) {
            TextField(tr("Buscar acción…", "Find action…"), text: $query).textFieldStyle(.plain).font(.title3).padding(14).focused($focused)
                .onChange(of: query) { _, _ in index = 0 }
                .onSubmit { if list.indices.contains(index) { run(list[index]) } }
                .onKeyPress(.downArrow) { index = min(index + 1, list.count - 1); return .handled }
                .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, action in
                            HStack {
                                Image(systemName: action.symbol ?? "circle.fill").opacity(action.symbol == nil ? 0 : 1).frame(width: 22).foregroundStyle(.secondary)
                                Text(action.title())
                                Spacer()
                                Text(Shortcuts.shared[action.id].first?.display ?? "").foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(i == index ? Color.accentColor.opacity(0.3) : .clear)
                            .contentShape(Rectangle())
                            .onPress { run(action) }
                            .id(i)
                        }
                    }
                }
                .onChange(of: index) { _, new in proxy.scrollTo(new) }
            }
        }
        .frame(width: 480, height: 360)
        .onAppear { focused = true }
        .onExitCommand(perform: close)
    }

    private func run(_ action: Action) {
        close()
        // La acción puede abrir otra hoja: espera a que esta termine de cerrarse.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { action.run(editor) }
    }
}

struct HistoryWindow: View {
    @ObservedObject var editor: Editor
    let close: () -> Void

    static func show(_ editor: Editor) { SheetPresenter.show(editor) { HistoryWindow(editor: editor, close: $0) } }

    var body: some View {
        let document = editor.document, undo = document.undoSteps, redo = Array(document.redoSteps.reversed())
        VStack(alignment: .leading) {
            Text(Actions.title("edit_history")).font(.headline)
            List {
                row(tr("Estado inicial", "Initial state"), nil, current: undo.isEmpty) { while document.canUndo { document.undo() } }
                ForEach(undo.indices, id: \.self) { i in row(undo[i].name, undo[i].date, current: i == undo.count - 1) { while document.undoSteps.count > i + 1 { document.undo() } } }
                ForEach(redo.indices, id: \.self) { i in row(redo[i].name, redo[i].date, current: false) { for _ in 0...i { document.redo() } }.foregroundStyle(.secondary) }
            }
            HStack { Spacer(); Button(tr("Listo", "Done"), action: close).keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 380, height: 440)
    }

    private func row(_ name: String, _ date: Date?, current: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: current ? "arrowtriangle.right.fill" : "circle").imageScale(.small)
                Text(name)
                Spacer()
                if let date { Text(date, style: .time).foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
