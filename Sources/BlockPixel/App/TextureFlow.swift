import AppKit
import simd
import UniformTypeIdentifiers

/// Acciones sobre la ubicación de las texturas, con las preguntas que hagan falta.
enum TextureFlow {
    private static let folderKey = "blockpixel_texture_folder"

    // MARK: Carpeta del proyecto

    /// Carpeta de texturas del modelo. Por defecto "textures", junto al .bbmodel.
    static func folder(_ editor: Editor, base: URL? = nil) -> URL? {
        let path = editor.project.extra[folderKey]?.string ?? "textures"
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return (base ?? editor.document.folder)?.appendingPathComponent(path, isDirectory: true)
    }

    static func folderName(_ editor: Editor) -> String { editor.project.extra[folderKey]?.string ?? "textures" }

    /// Elige otra carpeta y, si se quiere, lleva todas las texturas ahí.
    static func chooseFolder(_ editor: Editor) {
        guard let url = pickFolder(tr("Usar esta carpeta", "Use This Folder"), start: folder(editor)) else { return }
        let path: String
        if let model = editor.document.folder {
            let relative = BBModel.relativePath(from: model, to: url)
            path = relative.hasPrefix("../../../") ? url.path : relative.isEmpty ? "." : relative
        } else { path = url.path }
        editor.document.perform(tr("Carpeta de texturas", "Textures folder"), .textures) { project, _ in project.extra[folderKey] = .string(path) }
    }

    private static func pickFolder(_ prompt: String, start: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        // Si la carpeta todavía no existe, abre la que la contendría.
        if let start { panel.directoryURL = FileManager.default.fileExists(atPath: start.path) ? start : start.deletingLastPathComponent() }
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Cambiar de lugar

    static func moveToChosenFolder(_ ids: [String], _ editor: Editor) {
        guard let url = pickFolder(tr("Guardar aquí", "Save Here"), start: folder(editor)) else { return }
        relocate(ids, to: url, editor)
    }

    static func moveToProjectFolder(_ ids: [String], _ editor: Editor) {
        guard let url = folder(editor) else {
            FileFlow.alert(tr("Guarda primero el modelo", "Save the model first"), tr("La carpeta de texturas va junto al archivo del modelo.", "The textures folder sits next to the model file."))
            return
        }
        relocate(ids, to: url, editor)
    }

    private static func relocate(_ ids: [String], to folder: URL, _ editor: Editor) {
        relocate(TextureStore.destinations(editor.project.textures.filter { ids.contains($0.id) }, in: folder), editor)
    }

    private static func relocate(_ destinations: [String: URL], _ editor: Editor, confirmed: Bool = false) {
        let conflicts = TextureStore.conflicts(destinations, in: editor.project)
        if !conflicts.isEmpty, !confirmed {
            let alert = NSAlert()
            alert.messageText = conflicts.count == 1 ? tr("“\(conflicts[0].lastPathComponent)” ya existe. ¿Reemplazarlo?", "“\(conflicts[0].lastPathComponent)” already exists. Replace it?")
                : tr("\(conflicts.count) archivos ya existen. ¿Reemplazarlos?", "\(conflicts.count) files already exist. Replace them?")
            alert.informativeText = conflicts.prefix(8).map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
            alert.addButton(withTitle: tr("Reemplazar", "Replace")).hasDestructiveAction = true
            alert.addButton(withTitle: tr("Cancelar", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        var failures: [TextureStore.Failure] = []
        editor.document.perform(tr("Cambiar ubicación de texturas", "Change texture location"), .textures) { project, _ in
            failures = TextureStore.relocate(&project, to: destinations, trashOld: Settings.shared.bool("trash_moved_textures"))
        }
        report(failures)
        if failures.isEmpty { editor.status(tr("Texturas guardadas en su nuevo lugar", "Textures saved to their new place")) }
    }

    /// Elige archivo y nombre para una textura.
    static func saveAs(_ id: String, _ editor: Editor) {
        guard let texture = editor.project.textures.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = TextureStore.fileName(for: texture)
        panel.directoryURL = TextureStore.file(of: texture)?.deletingLastPathComponent() ?? folder(editor).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : editor.document.folder }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        relocate([id: url], editor, confirmed: true)
        editor.document.perform(tr("Renombrar textura", "Rename texture"), .textures) { project, _ in
            if let index = project.textureIndex(id) { project.textures[index].name = url.lastPathComponent }
        }
    }

    static func saveCopy(_ editor: Editor) {
        guard let texture = editor.activeTexture else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = TextureStore.fileName(for: texture)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try texture.bitmap.pngData.write(to: url, options: .atomic) } catch { FileFlow.alert(tr("No se pudo guardar", "Could not save"), error.localizedDescription) }
    }

    static func embed(_ ids: [String], _ editor: Editor) {
        editor.document.perform(tr("Guardar dentro del modelo", "Store inside the model"), .textures) { project, _ in TextureStore.embed(&project, ids: Set(ids)) }
    }

    static func reveal(_ id: String, _ editor: Editor) {
        guard let texture = editor.project.textures.first(where: { $0.id == id }), let url = TextureStore.file(of: texture) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func reload(_ id: String, _ editor: Editor) {
        editor.document.perform(tl("action.refresh_texture"), .textures) { project, _ in TextureStore.reload(&project, id: id) }
    }

    static func saveAll(_ editor: Editor) {
        var failures: [TextureStore.Failure] = []
        editor.document.update(.textures) { project, _ in failures = TextureStore.save(&project) }
        report(failures)
        let inside = editor.project.textures.filter { TextureStore.status(of: $0) == .embedded }.count
        if failures.isEmpty {
            editor.status(inside == 0 ? tr("Texturas guardadas", "Textures saved")
                : tr("\(inside) dentro del modelo: se guardan con él", "\(inside) inside the model: they are saved with it"))
        }
    }

    private static func report(_ failures: [TextureStore.Failure]) {
        guard !failures.isEmpty else { return }
        FileFlow.alert(tr("Algunas texturas no se guardaron", "Some textures were not saved"), failures.map { "\($0.texture): \($0.reason)" }.joined(separator: "\n"))
    }

    /// Al guardar el modelo, las texturas nuevas van a la carpeta si así está elegido en Ajustes. No pregunta nada.
    static func prepareForSaving(_ editor: Editor, folder base: URL) {
        guard Settings.shared.string("new_texture_location") == "folder", let target = folder(editor, base: base) else { return }
        let fresh = editor.project.textures.filter { TextureStore.status(of: $0) == .embedded && $0.extra["blockpixel_keep_embedded"] == nil }
        guard !fresh.isEmpty else { return }
        let destinations = TextureStore.destinations(fresh, in: target)
        // Un archivo ajeno con el mismo nombre no se pisa: esa textura queda dentro del modelo.
        let taken = Set(TextureStore.conflicts(destinations, in: editor.project))
        editor.document.update(.textures) { project, _ in _ = TextureStore.relocate(&project, to: destinations.filter { !taken.contains($0.value) }, trashOld: false) }
    }

    // MARK: Archivos editados fuera

    nonisolated(unsafe) private static var dates: [String: Date] = [:]

    /// Al volver a la aplicación, recarga las imágenes que cambiaron en el disco.
    static func checkExternalChanges(_ editor: Editor) {
        guard Settings.shared.bool("reload_changed_textures"), !editor.document.isEditing else { return }
        for texture in editor.project.textures {
            guard let url = TextureStore.file(of: texture), let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
            let key = texture.id, known = dates[key]
            dates[key] = date
            guard let known, date > known, texture.isSaved, let data = try? Data(contentsOf: url), let bitmap = Bitmap(data: data),
                  bitmap.width != texture.width || bitmap.height != texture.height || bitmap.pixels != texture.bitmap.pixels else { continue }
            reload(texture.id, editor)
            editor.status(tr("“\(texture.name)” se actualizó desde su archivo", "“\(texture.name)” was updated from its file"))
        }
    }

    // MARK: Contenido

    static func applyToSelection(_ editor: Editor, blankOnly: Bool = false) {
        guard let id = editor.activeTexture?.id else { return }
        let reference = TextureRef.id(id)
        editor.document.perform(Actions.title("apply_texture_to_elements")) { project, selection in
            for node in editor.document.selectedElements {
                let part = selection.mesh[node]
                project.edit(node) { node in
                    if node.cube != nil { for i in 0..<6 where node.cube!.faces[i].texture != .none && (!blankOnly || node.cube!.faces[i].texture == .unset) { node.cube!.faces[i].texture = reference } }
                    if node.mesh != nil {
                        let chosen = editor.meshMode == .object ? nil : part.map { $0.withFaces(node.mesh!).faces }.flatMap { $0.isEmpty ? nil : $0 }
                        for i in node.mesh!.faces.indices where chosen?.contains(i) ?? true { node.mesh!.faces[i].texture = reference }
                    }
                    node.spline?.texture = reference
                    node.billboard?.face.texture = reference
                }
            }
        }
    }

    /// Borra los píxeles que ninguna cara usa.
    static func clearUnused(_ editor: Editor) {
        guard let texture = editor.activeTexture else { return }
        var used = PixelMask(width: texture.width, height: texture.height)
        let size = V2(Double(texture.width), Double(texture.frameHeight))
        for id in editor.project.ordered {
            guard let node = editor.project[id], node.kind.isPaintable else { continue }
            for (key, vertices) in SceneCache.build(node, editor.project).parts where key.texture == texture.id {
                for i in stride(from: 0, to: vertices.count - 2, by: 3) {
                    let p = (0..<3).map { vertices[i + $0].uv * size }, sign = cross2(p[0], p[1], p[2]) < 0 ? -1.0 : 1.0
                    let low = simd_min(simd_min(p[0], p[1]), p[2]).rounded(.down), high = simd_max(simd_max(p[0], p[1]), p[2]).rounded(.up)
                    for y in Int(max(0, low.y))..<max(Int(max(0, low.y)), Int(min(size.y, high.y))) {
                        for x in Int(max(0, low.x))..<max(Int(max(0, low.x)), Int(min(size.x, high.x))) {
                            let q = V2(Double(x) + 0.5, Double(y) + 0.5)
                            let inside = (0..<3).allSatisfy { k in
                                let a = p[k], b = p[(k + 1) % 3]
                                return cross2(a, b, q) * sign >= -0.75 * (b - a).length
                            }
                            if inside { for frame in 0..<texture.frameCount { used[x, y + frame * texture.frameHeight] = true } }
                        }
                    }
                }
            }
        }
        editor.editTexture(Actions.title("clear_unused_texture_space")) { $0.adjust { x, y, p in used[x, y] ? p : .clear } }
    }

    static func resizeBrush(_ editor: Editor, _ delta: Int) {
        func next(_ size: Int) -> Int { clamp(size + delta * max(1, size / 10), 1, 256) }
        if editor.tool == .eraser { editor.eraserSize = next(editor.eraserSize) } else { editor.brush.size = next(editor.brush.size) }
        editor.redraw()
    }

    static func showManager(_ editor: Editor) { TextureManager.show(editor) }
}
