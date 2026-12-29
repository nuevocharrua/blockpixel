import AppKit
import simd
import SwiftUI

/// Ajuste de la última operación, como el panel de Blockbench: la operación ya está hecha y sus valores
/// se pueden cambiar mientras no se haga otra cosa.
final class Amendment: ObservableObject {
    let title: String
    let symbol: String
    let fields: [FormField]
    @Published private(set) var values: [String: JSON]
    /// Corrige unos valores al cambiar otros, por ejemplo al pasar de unidades a porcentaje.
    private let adjust: (_ old: [String: JSON], _ new: [String: JSON]) -> [String: JSON]
    private let body: (inout Project, inout Selection, [String: JSON]) -> Void
    private let document: Document
    private var revision: Int
    private var result: Selection
    private(set) var isApplying = false

    init(_ document: Document, title: String, symbol: String, fields: [FormField], values: [String: JSON], adjust: @escaping ([String: JSON], [String: JSON]) -> [String: JSON],
         body: @escaping (inout Project, inout Selection, [String: JSON]) -> Void) {
        (self.document, self.title, self.symbol, self.fields, self.values, self.adjust, self.body) = (document, title, symbol, fields, values, adjust, body)
        (revision, result) = (document.revision, document.selection)
    }

    /// Sigue siendo lo último que se hizo.
    var isCurrent: Bool { document.revision == revision && !document.isEditing && document.selection == result }

    func set(_ id: String, _ value: JSON) {
        guard isCurrent else { return }
        var next = values
        next[id] = value
        next = adjust(values, next)
        values = next
        isApplying = true
        document.amendLast { project, selection in body(&project, &selection, next) }
        (revision, result) = (document.revision, document.selection)
        isApplying = false
    }
}

extension Editor {
    /// Hace la operación en un paso de historial y deja a mano sus opciones.
    func perform(_ title: String, symbol: String, _ fields: [FormField], remember: String? = nil, adjust: @escaping ([String: JSON], [String: JSON]) -> [String: JSON] = { $1 },
                 _ body: @escaping (inout Project, inout Selection, [String: JSON]) -> Void) {
        let values = Dictionary(uniqueKeysWithValues: FormMemory.recall(fields, remember).map { ($0.id, $0.value) }), before = document.revision, original = project
        amendment = nil
        document.perform(title) { project, selection in body(&project, &selection, values) }
        guard document.revision != before else { return }
        announceConversion(from: original)
        amendment = Amendment(document, title: title, symbol: symbol, fields: fields, values: values, adjust: adjust, body: body)
    }

    /// Convierte en malla los cubos con alguna parte elegida, o los de `ids`, y les pasa la selección.
    /// El cubo conserva su identidad y sus vértices, los mismos números que tenían al elegirlos.
    static func meshed(_ project: inout Project, _ selection: inout Selection, _ ids: [NodeID] = []) {
        for id in selection.nodes + ids.filter({ !selection.nodes.contains($0) }) {
            let sides = selection.sides[id] ?? []
            guard project[id]?.cube != nil, !sides.isEmpty || selection.mesh[id]?.isEmpty == false || ids.contains(id) else { continue }
            _ = project.convertToMesh([id])
            selection.sides[id] = nil
            if !sides.isEmpty { selection.mesh[id] = project[id]!.mesh!.selecting(sides: sides) }
        }
    }

    /// Cambia las partes elegidas en un paso de historial.
    func performOnParts(_ name: String, _ ids: [NodeID] = [], _ body: (inout Project, inout Selection) -> Void) {
        let before = project
        document.perform(name) { project, selection in
            Editor.meshed(&project, &selection, ids)
            body(&project, &selection)
        }
        announceConversion(from: before)
    }

    /// Avisa cuando un cubo pasó a ser malla por haber cambiado una parte suya.
    func announceConversion(from before: Project) {
        let names = project.ordered.filter { before[$0]?.cube != nil && project[$0]?.mesh != nil }.compactMap { project[$0]?.name }
        if let first = names.first { status(names.count == 1 ? tr("“\(first)” ahora es una malla", "“\(first)” is now a mesh") : tr("\(names.count) cubos ahora son mallas", "\(names.count) cubes are now meshes")) }
    }

    /// Al cambiar entre vértices, aristas y caras, lo elegido se traduce al modo nuevo.
    func carryParts(from old: MeshMode) {
        guard mode == .edit, old != meshMode, meshMode != .object else { return }
        document.select { selection in
            for id in selection.nodes {
                guard let mesh = project.editMesh(id) else { continue }
                var part = selection.mesh[id] ?? MeshSelection()
                if let sides = selection.sides[id], !sides.isEmpty { part = mesh.selecting(sides: sides) }
                guard !part.isEmpty else { continue }
                let vertices = mesh.affectedVertices(part), completed = mesh.completed(vertices)
                switch meshMode {
                case .vertex: part = MeshSelection(vertices: vertices)
                case .edge: part = MeshSelection(vertices: vertices, edges: part.edges.isEmpty ? completed.edges : part.edges)
                default: part = mesh.selecting(faces: part.faces.isEmpty ? completed.faces : part.faces)
                }
                selection.sides[id] = nil
                if project[id]?.cube != nil, meshMode == .face {
                    selection.sides[id] = Set(Side.allCases.filter { side in part.faces.contains { simd_dot(side.normal, mesh.normal(mesh.faces[$0])) > 0.99 } })
                    selection.mesh[id] = nil
                } else { selection.mesh[id] = part.isEmpty ? nil : part }
            }
        }
    }
}

/// Panel flotante con las opciones de la última operación.
struct AmendmentPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if editor.tool == .knife, editor.mode == .edit, !editor.knife.isEmpty { KnifePanel(editor: editor) }
        else if let item = editor.amendment { Content(item: item) { editor.amendment = nil }.id(ObjectIdentifier(item)) }
    }

    private struct Content: View {
        @ObservedObject var item: Amendment
        let close: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: item.symbol).foregroundStyle(.tint)
                    Text(item.title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 18, height: 18).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(tr("Cerrar", "Close"))
                }
                ForEach(item.fields.filter { $0.isVisible(item.values) }) { field in row(field) }
            }
            .controlSize(.small)
            .padding(10).frame(width: 236)
            .background(Color(red: 0.11, green: 0.1, blue: 0.15).opacity(0.95), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .padding(4)
            .environment(\.colorScheme, .dark).tint(Theme.accent(.edit))
        }

        @ViewBuilder private func row(_ field: FormField) -> some View {
            let value = item.values[field.id] ?? field.value
            switch field.kind {
            case .toggle: Toggle(field.title, isOn: Binding(get: { value.bool ?? false }, set: { item.set(field.id, .bool($0)) })).font(.system(size: 11.5))
            case .number(let low, let high, let step):
                let number = Binding(get: { value.double ?? 0 }, set: { item.set(field.id, .number($0)) })
                Row(field.title, titleWidth: 84) {
                    HStack(spacing: 3) { NumberField(value: number, range: low...high, isLive: true); Stepper("", value: number, in: low...high, step: step).labelsHidden() }
                }
            case .slider(let low, let high):
                Row(field.title, titleWidth: 84) { Slider(value: Binding(get: { value.double ?? 0 }, set: { item.set(field.id, .number($0)) }), in: low...high) }
            case .choice(let options), .segmented(let options):
                RowPicker(field.title, titleWidth: 84, selection: Binding(get: { value.string ?? "" }, set: { item.set(field.id, .string($0)) })) { ForEach(options, id: \.id) { Text($0.title).tag($0.id) } }
            case .text, .vector: EmptyView()
            }
        }
    }
}
