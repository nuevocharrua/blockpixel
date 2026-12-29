import AppKit
import simd
import SwiftUI

/// Corte en preparación: se ve entero antes de aplicarlo y se puede retroceder punto por punto.
struct KnifePath {
    struct Target {
        /// Elemento y lugar que toca; nil si el puntero está fuera del modelo.
        var id: NodeID?
        var point: Mesh.KnifePoint?
        var world: V3
        /// A qué se ajustó, para mostrarlo junto al puntero.
        var label = ""
    }

    typealias Cuts = [NodeID: [Mesh.KnifeCut]]

    var targets: [Target] = []
    /// Lo que corta cada tramo: uno menos que los puntos.
    var stretches: [Cuts] = []
    /// Revisión del documento en la que valen los puntos.
    var revision = 0

    var isEmpty: Bool { targets.isEmpty }
    var cuts: Cuts { stretches.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) } }

    mutating func removeLast() {
        _ = targets.popLast()
        _ = stretches.popLast()
    }
}

extension Editor {
    /// Aplica el corte en preparación.
    func finishKnife() {
        let path = knife
        guard !path.isEmpty else { return }
        knife = KnifePath()
        if path.revision == document.revision, !path.stretches.isEmpty { cut(path.cuts) }
        redraw()
    }

    /// Corta en un solo paso de historial y deja elegidas las aristas nuevas.
    func cut(_ cuts: KnifePath.Cuts) {
        let useful = cuts.filter { id, list in
            guard var mesh = project.editMesh(id) else { return false }
            return !mesh.knife(list).isEmpty
        }
        guard !useful.isEmpty else {
            status(tr("Ese trazo no divide ninguna cara: tiene que cruzarla", "That line doesn't split any face: it has to cross one"))
            return
        }
        let before = project
        document.perform(Tool.knife.title) { project, selection in
            selection.sides = [:]
            selection.mesh = [:]
            for (id, list) in useful {
                if project[id]?.cube != nil { _ = project.convertToMesh([id]) }
                if !selection.nodes.contains(id) { selection.nodes = selection.nodes.filter { useful[$0] != nil } + [id] }
                project.edit(id) { selection.mesh[id] = $0.mesh!.knife(list) }
            }
        }
        announceConversion(from: before)
    }
}

/// Lo que se puede hacer con el corte en curso, a la vista mientras se marca.
struct KnifePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: Tool.knife.symbol).foregroundStyle(.tint)
                Text(editor.knife.stretches.isEmpty ? tr("Marca el siguiente punto", "Mark the next point") : tr("Corte listo para aplicar", "Cut ready to apply")).font(.system(size: 12, weight: .semibold))
            }
            HStack(spacing: 6) {
                button(tr("Cortar", "Cut"), "↩") { editor.finishKnife() }.disabled(editor.knife.stretches.isEmpty)
                button(tr("Quitar punto", "Remove point"), "⌫") { editor.knife.removeLast(); editor.redraw() }
                button(tr("Cancelar", "Cancel"), "esc") { editor.knife = KnifePath(); editor.redraw() }
            }
        }
        .padding(10).fixedSize()
        .background(Color(red: 0.11, green: 0.1, blue: 0.15).opacity(0.95), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .padding(4)
        .environment(\.colorScheme, .dark).tint(Theme.accent(.edit))
    }

    private func button(_ title: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 5) { Text(title); Text(key).foregroundStyle(.secondary) } }.controlSize(.small)
    }
}
