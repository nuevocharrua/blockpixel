import AppKit
import UniformTypeIdentifiers

/// Abrir, guardar, exportar y respaldar.
enum FileFlow {
    static let imageTypes = ["png", "tga", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp"]

    // MARK: Abrir

    static func openPanel(_ editor: Editor?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "bbmodel") ?? .json, .json]
        guard panel.runModal() == .OK else { return }
        open(panel.urls, in: editor)
    }

    /// Abre cada archivo según su tipo. Las imágenes y los OBJ entran en el modelo actual.
    static func open(_ urls: [URL], in editor: Editor?) {
        let images = urls.filter { imageTypes.contains($0.pathExtension.lowercased()) }
        if !images.isEmpty, let editor { addTextures(images, editor) }
        for url in urls {
            switch url.pathExtension.lowercased() {
            case "bbmodel", "json": openModel(url)
            case "obj": if let editor { importModel(url, editor) }
            case let type where PaletteFile.extensions.contains(type) && !imageTypes.contains(type):
                if let editor { PalettePanel.load(url, editor) }
            default: break
            }
        }
    }

    static func openModel(_ url: URL) {
        if let window = AppDelegate.shared.windows.first(where: { $0.editor.document.url?.standardizedFileURL == url.standardizedFileURL }) {
            window.window?.makeKeyAndOrderFront(nil)
            return
        }
        do {
            let project = try BBModel.load(Data(contentsOf: url), folder: url.deletingLastPathComponent())
            Recents.add(url)
            AppDelegate.shared.open(Document(project: project, url: url))
        } catch {
            alert(tr("No se pudo abrir “\(url.lastPathComponent)”", "Could not open “\(url.lastPathComponent)”"), error.localizedDescription)
        }
    }

    static func importPanel(_ editor: Editor) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["bbmodel", "obj"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importModel(url, editor)
    }

    /// Agrega el contenido de otro modelo al actual.
    static func importModel(_ url: URL, _ editor: Editor) {
        do {
            if url.pathExtension.lowercased() == "obj" {
                let result = try OBJImport.load(url, uvSize: V2(editor.project.textureWidth, editor.project.textureHeight))
                editor.document.perform(tr("Importar OBJ", "Import OBJ"), [.nodes, .textures]) { project, selection in
                    project.textures += result.textures
                    for node in result.nodes { project.add(node) }
                    selection.nodes = result.nodes.map(\.id)
                }
            } else {
                let other = try BBModel.load(Data(contentsOf: url), folder: url.deletingLastPathComponent())
                editor.document.perform(tr("Importar modelo", "Import model"), .all) { project, selection in
                    let used = Set(project.textures.map(\.id))
                    project.textures += other.textures.filter { !used.contains($0.id) }
                    project.textureGroups += other.textureGroups
                    selection.nodes = other.root.compactMap { id in project.insert(copying: other.subtree(id).compactMap { other[$0] }, parent: nil) }
                }
            }
            editor.focusSelection()
        } catch { alert(tr("No se pudo importar", "Could not import"), error.localizedDescription) }
    }

    static func importTextures(_ editor: Editor) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        addTextures(panel.urls, editor)
    }

    /// Carga imágenes enlazadas a su archivo original.
    static func addTextures(_ urls: [URL], _ editor: Editor) {
        let loaded = urls.compactMap { url -> Texture? in
            guard let data = try? Data(contentsOf: url), let bitmap = Bitmap(data: data) else { return nil }
            var texture = Texture(name: url.lastPathComponent, bitmap: bitmap)
            // Una tira vertical de cuadros iguales es una textura animada.
            if Settings.shared.bool("detect_flipbook_textures"), bitmap.height > bitmap.width, bitmap.height % bitmap.width == 0 { texture.uvHeight = texture.uvWidth }
            if url.pathExtension.lowercased() == "png" {
                texture.path = url.path
                texture.isInternal = false
                texture.isSaved = true
            }
            return texture
        }
        guard !loaded.isEmpty else { alert(tr("No se pudo leer la imagen", "Could not read the image"), ""); return }
        editor.document.perform(Actions.title("import_texture"), .textures) { project, selection in
            project.textures += loaded
            selection.texture = loaded.last?.id
        }
    }

    static func addReference(_ editor: Editor) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url), let bitmap = Bitmap(data: data) else { return }
        editor.document.perform(Actions.title("add_reference_image")) { project, _ in
            var item = ReferenceImage()
            item.name = url.lastPathComponent
            item.source = bitmap.dataURL
            let scale = 400 / Double(max(bitmap.width, bitmap.height))
            item.size = V2(Double(bitmap.width) * scale, Double(bitmap.height) * scale)
            item.opacity = 0.6
            item.layer = "background"
            project.references.append(item)
        }
    }

    // MARK: Guardar

    private static func options(folder: URL?) -> BBModel.SaveOptions {
        let settings = Settings.shared, indents = ["tabs": "\t", "spaces_4": "    ", "spaces_2": "  "]
        return BBModel.SaveOptions(embedTextures: settings.bool("embed_textures"), indent: settings.bool("minify_bbmodel") ? nil : indents[settings.string("json_indentation")],
                                   folder: ["relative", "both"].contains(settings.string("export_asset_paths")) ? folder : nil)
    }

    @discardableResult
    static func save(_ editor: Editor) -> Bool {
        guard let url = editor.document.url else { return saveAs(editor) }
        return write(editor, to: url)
    }

    @discardableResult
    static func saveAs(_ editor: Editor) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "bbmodel") ?? .json]
        panel.nameFieldStringValue = editor.document.title + ".bbmodel"
        panel.directoryURL = editor.document.folder ?? Recents.lastFolder
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(editor, to: url)
    }

    static func saveIncremental(_ editor: Editor) {
        guard let url = editor.document.url else { saveAs(editor); return }
        let name = url.deletingPathExtension().lastPathComponent
        let digits = name.reversed().prefix { $0.isNumber }.count
        let stem = String(name.dropLast(digits)), width = max(1, digits)
        var number = (Int(name.suffix(digits)) ?? 1) + 1
        func candidate() -> URL {
            url.deletingLastPathComponent().appendingPathComponent(stem + (digits == 0 ? "_" : "") + String(format: "%0\(width)d", number) + ".bbmodel")
        }
        while FileManager.default.fileExists(atPath: candidate().path) { number += 1 }
        _ = write(editor, to: candidate())
    }

    private static func write(_ editor: Editor, to url: URL) -> Bool {
        let document = editor.document, folder = url.deletingLastPathComponent()
        TextureFlow.prepareForSaving(editor, folder: folder)
        var failures: [TextureStore.Failure] = []
        document.update(.textures) { project, _ in
            failures = TextureStore.save(&project)
            project.name = url.deletingPathExtension().lastPathComponent
        }
        do {
            var data = BBModel.save(document.project, options: options(folder: folder))
            if Settings.shared.bool("final_newline") { data.append(0x0A) }
            try data.write(to: url, options: .atomic)
        } catch {
            alert(tr("No se pudo guardar", "Could not save"), error.localizedDescription)
            return false
        }
        let before = document.url
        document.url = url
        document.markSaved()
        ExportMemory.shared.rename(from: ExportMemory.key(before, document), to: ExportMemory.key(url, document))
        Recents.add(url)
        Backups.discardRecovery(document)
        if failures.isEmpty { editor.status(tr("Guardado en \(url.lastPathComponent)", "Saved to \(url.lastPathComponent)")) } else {
            alert(tr("El modelo se guardó, pero algunas texturas no", "The model was saved, but some textures were not"),
                  failures.map { "\($0.texture): \($0.reason)" }.joined(separator: "\n"))
        }
        return true
    }

    /// Pregunta por los cambios sin guardar. Devuelve true si se puede cerrar.
    static func confirmClose(_ editor: Editor) -> Bool {
        guard editor.document.isModified else { return true }
        let alert = NSAlert()
        alert.messageText = tr("¿Guardar los cambios de “\(editor.document.title)”?", "Save changes to “\(editor.document.title)”?")
        alert.informativeText = tr("Si no los guardas se pierden.", "Your changes will be lost if you don’t save them.")
        alert.addButton(withTitle: tr("Guardar", "Save"))
        alert.addButton(withTitle: tr("Cancelar", "Cancel"))
        alert.addButton(withTitle: tr("No guardar", "Don’t Save")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(editor)
        case .alertThirdButtonReturn: Backups.discardRecovery(editor.document); return true
        default: return false
        }
    }

    // MARK: Exportar

    static func lastExport(_ editor: Editor) -> ExportMemory.Entry? { ExportMemory.shared.entry(for: editor.document) }

    static func export(_ editor: Editor) { ExportSheet.show(editor) }

    /// Repite la última exportación sin mostrar nada.
    static func exportAgain(_ editor: Editor) {
        guard let entry = lastExport(editor), let format = Exporters.format(entry.format) else { export(editor); return }
        let options = ExportMemory.shared.options(entry.format, editor.project)
        do { try write(format, options, to: URL(fileURLWithPath: entry.path), editor) } catch { alert(tr("No se pudo exportar", "Could not export"), error.localizedDescription) }
    }

    /// Archivos que se van a pisar y que no salieron de una exportación anterior de este modelo.
    static func unexpectedFiles(_ result: ExportResult, at url: URL, _ editor: Editor) -> [URL] {
        let known = Set(lastExport(editor)?.written ?? [])
        return ([url] + result.extras.map { url.deletingLastPathComponent().appendingPathComponent($0.name) })
            .filter { FileManager.default.fileExists(atPath: $0.path) && !known.contains($0.path) }
    }

    static func write(_ format: ExportFormat, _ options: JSONObject, to url: URL, _ editor: Editor) throws {
        let result = try format.export(editor.project, options, url.deletingPathExtension().lastPathComponent)
        try write(result, format, options, to: url, editor)
    }

    static func write(_ result: ExportResult, _ format: ExportFormat, _ options: JSONObject, to url: URL, _ editor: Editor) throws {
        let folder = url.deletingLastPathComponent()
        var written = [url.path]
        for file in result.extras {
            let target = folder.appendingPathComponent(file.name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: target, options: .atomic)
            written.append(target.path)
        }
        try result.main.write(to: url, options: .atomic)
        ExportMemory.shared.remember(format: format.id, options: options, path: url.path, written: written, document: editor.document)
        editor.document.update(.file) { project, _ in project.exportOptions[format.id] = options }
        editor.status(tr("Exportado: \(url.lastPathComponent)", "Exported: \(url.lastPathComponent)"))
    }

    // MARK: Imágenes

    static func screenshot(_ editor: Editor) {
        guard let viewport = editor.viewport else { return }
        var input = viewport.scene(size: viewport.bounds.size)
        input.overlay = Overlay()
        input.tints = [:]
        input.references = []
        input.transparentBackground = true
        let scale = 2.0
        guard let image = viewport.renderer.image(input, width: Int(viewport.bounds.width * scale), height: Int(viewport.bounds.height * scale), pixelScale: scale) else { return }
        let result = image.contentBounds.map(image.cropped) ?? image
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = editor.document.title + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try result.pngData.write(to: url, options: .atomic) } catch { alert(tr("No se pudo guardar", "Could not save"), error.localizedDescription) }
    }

    /// Graba una vuelta de la animación, o un giro completo del modelo si no hay animación.
    static func recordGIF(_ editor: Editor) {
        guard let viewport = editor.viewport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = editor.document.title + ".gif"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let animation = editor.mode == .animate ? editor.document.activeAnimation : nil
        let fps = 20.0, duration = animation.map { max($0.length, 0.1) } ?? 4, count = Int(duration * fps)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { return }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var input = viewport.scene(size: viewport.bounds.size)
        input.overlay = Overlay()
        input.tints = [:]
        let height = 480, width = Int(480 * viewport.bounds.width / max(viewport.bounds.height, 1))
        for frame in 0..<count {
            let time = Double(frame) / fps
            if let animation { input.pose = editor.project.pose(animation: animation, time: time) } else { input.camera.yaw = editor.camera.yaw + 360 * Double(frame) / Double(count) }
            guard let image = viewport.renderer.image(input, width: width, height: height)?.cgImage else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary)
        }
        editor.status(CGImageDestinationFinalize(destination) ? tr("GIF guardado", "GIF saved") : tr("No se pudo guardar el GIF", "Could not save the GIF"))
    }

    // MARK: Animaciones

    static func importAnimations(_ editor: Editor) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["bbmodel", "json"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let json = try JSON.parse(Data(contentsOf: url)), version = json["meta"]?["format_version"]?.string ?? BBModel.formatVersion
            let list = (json["animations"]?.array ?? []).map { BBModel.animation($0, version: version, project: editor.project) }
            guard !list.isEmpty else { alert(tr("El archivo no tiene animaciones", "The file has no animations"), ""); return }
            editor.document.perform(Actions.title("load_animation_file"), .animation) { project, selection in
                project.animations += list.map { var item = $0; item.id = newUUID(); return item }
                selection.animation = project.animations.last?.id
            }
        } catch { alert(tr("No se pudo abrir", "Could not open"), error.localizedDescription) }
    }

    static func exportAnimations(_ editor: Editor) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = editor.document.title + ".animation.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let json: JSON = ["meta": ["format_version": .string(BBModel.formatVersion)], "animations": .array(editor.project.animations.map(BBModel.animation))]
        do { try json.data(indent: "\t").write(to: url, options: .atomic) } catch { alert(tr("No se pudo guardar", "Could not save"), error.localizedDescription) }
    }

    static func showBackups() {
        try? FileManager.default.createDirectory(at: AppFolders.backups, withIntermediateDirectories: true)
        NSWorkspace.shared.open(AppFolders.backups)
    }

    static func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

/// Recuerda, por modelo, el último formato, sus opciones, el destino y los archivos que escribió.
final class ExportMemory {
    nonisolated(unsafe) static let shared = ExportMemory(folder: AppFolders.support)

    struct Entry {
        var format: String
        var path: String
        /// Archivos que ya escribimos ahí: se pueden pisar sin volver a preguntar.
        var written: [String]
    }

    private let url: URL
    private var entries: [String: Entry] = [:]
    private var defaults: [String: JSONObject] = [:]
    private(set) var lastFormat = "gltf"

    init(folder: URL) {
        url = folder.appendingPathComponent("exports.json")
        guard let data = try? Data(contentsOf: url), let json = try? JSON.parse(data) else { return }
        lastFormat = json["last_format"]?.string ?? lastFormat
        for (key, value) in json["options"]?.object?.pairs ?? [] { defaults[key] = value.object }
        for (key, value) in json["models"]?.object?.pairs ?? [] {
            guard let format = value["format"]?.string, let path = value["path"]?.string else { continue }
            entries[key] = Entry(format: format, path: path, written: value["written"]?.strings ?? [])
        }
    }

    static func key(_ url: URL?, _ document: Document) -> String { url?.standardizedFileURL.path ?? "untitled-\(ObjectIdentifier(document).hashValue)" }

    func entry(for document: Document) -> Entry? { entries[ExportMemory.key(document.url, document)] }

    /// Opciones para un formato: las del modelo, si no las últimas usadas, si no las de fábrica.
    func options(_ id: String, _ project: Project) -> JSONObject {
        var result = project.exportOptions[id] ?? defaults[id] ?? JSONObject()
        for option in Exporters.format(id)?.options ?? [] where result[option.id] == nil { result[option.id] = option.fallback }
        return result
    }

    func remember(format: String, options: JSONObject, path: String, written: [String], document: Document) {
        let key = ExportMemory.key(document.url, document)
        let known = Set(entries[key]?.written ?? []).union(written)
        entries[key] = Entry(format: format, path: path, written: known.sorted())
        defaults[format] = options
        lastFormat = format
        save()
    }

    func rename(from old: String, to new: String) {
        guard old != new, let entry = entries[old] else { return }
        if entries[new] == nil { entries[new] = entry }
        if old.hasPrefix("untitled-") { entries[old] = nil }
        save()
    }

    private func save() {
        var models = JSONObject(), options = JSONObject()
        for key in entries.keys.sorted() where !key.hasPrefix("untitled-") {
            models[key] = ["format": .string(entries[key]!.format), "path": .string(entries[key]!.path), "written": JSON(entries[key]!.written)]
        }
        for key in defaults.keys.sorted() { options[key] = .object(defaults[key]!) }
        let json: JSON = ["last_format": .string(lastFormat), "options": .object(options), "models": .object(models)]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? json.data(indent: "\t").write(to: url, options: .atomic)
    }
}

enum Recents {
    private static var file: URL { AppFolders.support.appendingPathComponent("recent.json") }

    static var urls: [URL] {
        guard let data = try? Data(contentsOf: file), let list = try? JSON.parse(data).strings else { return [] }
        return list.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var lastFolder: URL? { urls.first?.deletingLastPathComponent() }

    static func add(_ url: URL) {
        let limit = Settings.shared.int("recent_projects")
        let list = ([url] + urls.filter { $0.standardizedFileURL != url.standardizedFileURL }).prefix(limit)
        write(list.map(\.path))
        if ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    static func clear() { write([]) }

    private static func write(_ paths: [String]) {
        try? FileManager.default.createDirectory(at: AppFolders.support, withIntermediateDirectories: true)
        try? JSON(paths).data(indent: "\t").write(to: file, options: .atomic)
    }
}

/// Copias periódicas y recuperación si la aplicación se cierra mal.
enum Backups {
    private static var recovery: URL { AppFolders.support.appendingPathComponent("recovery", isDirectory: true) }
    nonisolated(unsafe) private static var saved: [ObjectIdentifier: (file: URL, revision: Int)] = [:]
    nonisolated(unsafe) private static var lastBackup = Date()

    /// Se llama cada pocos segundos desde un temporizador.
    static func tick(_ editors: [Editor]) {
        let interval = Settings.shared.double("recovery_save_interval")
        guard interval > 0 else { return }
        for editor in editors where editor.document.isModified && !editor.document.isEditing {
            let document = editor.document, id = ObjectIdentifier(document)
            guard saved[id]?.revision != document.revision else { continue }
            let file = saved[id]?.file ?? recovery.appendingPathComponent("\(newUUID()).bbmodel")
            try? FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            if (try? BBModel.save(document.project, options: .init(isBackup: true)).write(to: file, options: .atomic)) != nil { saved[id] = (file, document.revision) }
        }
        let minutes = Settings.shared.double("backup_interval")
        guard minutes > 0, Date().timeIntervalSince(lastBackup) > minutes * 60 else { return }
        lastBackup = Date()
        backup(editors.filter(\.document.isModified))
    }

    private static func backup(_ editors: [Editor]) {
        let manager = FileManager.default, formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH.mm"
        try? manager.createDirectory(at: AppFolders.backups, withIntermediateDirectories: true)
        for editor in editors {
            let name = editor.document.title.replacingOccurrences(of: "/", with: "_") + "_" + formatter.string(from: Date()) + ".bbmodel"
            try? BBModel.save(editor.document.project, options: .init(isBackup: true)).write(to: AppFolders.backups.appendingPathComponent(name), options: .atomic)
        }
        // Solo caducan las copias que escribió BlockPixel en su propia carpeta.
        let limit = Date().addingTimeInterval(-Settings.shared.double("backup_retain") * 86400)
        for file in (try? manager.contentsOfDirectory(at: AppFolders.backups, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where file.pathExtension == "bbmodel" {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < limit { try? manager.removeItem(at: file) }
        }
    }

    static func discardRecovery(_ document: Document) {
        if let entry = saved.removeValue(forKey: ObjectIdentifier(document)) { try? FileManager.default.removeItem(at: entry.file) }
    }

    /// Modelos que quedaron de una sesión que no terminó bien.
    static func recoverable() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "bbmodel" }
    }
}
