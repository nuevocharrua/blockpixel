import Foundation

/// Dónde vive cada textura y cómo cambiarla de lugar.
///
/// Guardar el modelo nunca pregunta por las texturas: las que están en un archivo se
/// escriben ahí y las demás van dentro del .bbmodel. La ubicación se cambia cuando
/// se quiera, de a una o todas juntas.
enum TextureStore {
    enum Status: Equatable {
        /// Solo dentro del .bbmodel.
        case embedded
        case saved
        /// Hay cambios sin escribir en su archivo.
        case modified
        /// El archivo ya no está; los píxeles siguen en el proyecto.
        case missing

        var title: String {
            switch self {
            case .embedded: return tr("Dentro del modelo", "Inside the model")
            case .saved: return tr("Guardada en su archivo", "Saved to its file")
            case .modified: return tr("Cambios sin guardar", "Unsaved changes")
            case .missing: return tr("Falta el archivo", "File missing")
            }
        }
    }

    struct Failure {
        let texture: String
        let reason: String
    }

    static func file(of texture: Texture) -> URL? {
        !texture.isInternal && texture.path.hasPrefix("/") ? URL(fileURLWithPath: texture.path) : nil
    }

    static func status(of texture: Texture) -> Status {
        guard let url = file(of: texture) else { return .embedded }
        if !FileManager.default.fileExists(atPath: url.path) { return .missing }
        return texture.isSaved ? .saved : .modified
    }

    /// Ruta corta para mostrar: relativa al modelo si está cerca, o con ~ si no.
    static func displayPath(of texture: Texture, modelFolder: URL?) -> String {
        guard let url = file(of: texture) else { return Status.embedded.title }
        if let modelFolder {
            let relative = BBModel.relativePath(from: modelFolder, to: url)
            if !relative.hasPrefix("../../") { return relative }
        }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    /// Nombre de archivo válido, terminado en .png.
    static func fileName(for texture: Texture) -> String {
        var name = texture.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)).joined(separator: "_")
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.lowercased().hasSuffix(".png") { name = String(name.dropLast(4)) }
        return (name.isEmpty ? "texture" : name) + ".png"
    }

    /// Destino de cada textura en `folder`, sin que dos compartan archivo.
    static func destinations(_ textures: [Texture], in folder: URL) -> [String: URL] {
        var used = Set<String>(), result: [String: URL] = [:]
        for texture in textures {
            let name = fileName(for: texture)
            var candidate = name, number = 2
            while !used.insert(candidate.lowercased()).inserted {
                candidate = "\(name.dropLast(4))_\(number).png"
                number += 1
            }
            result[texture.id] = folder.appendingPathComponent(candidate)
        }
        return result
    }

    /// Archivos que ya existen y pertenecen a otra cosa. Hay que confirmar antes de pisarlos.
    static func conflicts(_ destinations: [String: URL], in project: Project) -> [URL] {
        destinations.compactMap { id, url in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let current = project.textures.first { $0.id == id }.flatMap(file)
            return current?.standardizedFileURL == url.standardizedFileURL ? nil : url
        }.sorted { $0.path < $1.path }
    }

    /// Escribe en sus archivos las texturas con cambios (o todas, con `force`).
    static func save(_ project: inout Project, ids: Set<String>? = nil, force: Bool = false) -> [Failure] {
        var failures: [Failure] = []
        for i in project.textures.indices {
            let texture = project.textures[i]
            if let ids, !ids.contains(texture.id) { continue }
            // Si el archivo falta no se recrea solo: la ruta puede ser de otra computadora.
            guard let url = file(of: texture), force || status(of: texture) == .modified else { continue }
            do {
                try write(texture.bitmap, to: url)
                project.textures[i].isSaved = true
            } catch {
                failures.append(Failure(texture: texture.name, reason: error.localizedDescription))
            }
        }
        return failures
    }

    /// Cambia el archivo de las texturas y las escribe en el lugar nuevo.
    /// Con `trashOld` el archivo anterior va a la Papelera, solo si el nuevo se escribió bien.
    static func relocate(_ project: inout Project, to destinations: [String: URL], trashOld: Bool) -> [Failure] {
        var failures: [Failure] = []
        for i in project.textures.indices {
            let texture = project.textures[i]
            guard let url = destinations[texture.id]?.standardizedFileURL else { continue }
            let old = file(of: texture)?.standardizedFileURL
            do {
                try write(texture.bitmap, to: url)
            } catch {
                failures.append(Failure(texture: texture.name, reason: error.localizedDescription))
                continue
            }
            project.textures[i].path = url.path
            project.textures[i].relativePath = ""
            project.textures[i].isInternal = false
            project.textures[i].isSaved = true
            // Otra textura puede seguir usando el archivo anterior.
            let stillUsed = project.textures.contains { file(of: $0)?.standardizedFileURL == old }
            if trashOld, let old, old != url, !stillUsed, FileManager.default.fileExists(atPath: old.path) {
                do { try FileManager.default.trashItem(at: old, resultingItemURL: nil) } catch {
                    failures.append(Failure(texture: texture.name, reason: tr("se guardó en el lugar nuevo, pero no se pudo quitar el archivo anterior",
                                                                              "saved to the new place, but the old file could not be removed")))
                }
            }
        }
        return failures
    }

    /// Pasa las texturas adentro del modelo. No borra los archivos que tenían.
    static func embed(_ project: inout Project, ids: Set<String>) {
        for i in project.textures.indices where ids.contains(project.textures[i].id) {
            project.textures[i].isInternal = true
            project.textures[i].path = ""
            project.textures[i].relativePath = ""
            project.textures[i].isSaved = false
        }
    }

    /// Vuelve a leer la textura de su archivo, por ejemplo si se editó en otra aplicación.
    @discardableResult
    static func reload(_ project: inout Project, id: String) -> Bool {
        guard let i = project.textureIndex(id), let url = file(of: project.textures[i]),
              let data = try? Data(contentsOf: url), let bitmap = Bitmap(data: data) else { return false }
        var texture = project.textures[i]
        let scale = V2(Double(bitmap.width) / Double(texture.width), Double(bitmap.height) / Double(texture.height))
        if scale != V2(1, 1), texture.uvSize == V2(Double(texture.width), Double(texture.height)) {
            texture.uvWidth = Double(bitmap.width)
            texture.uvHeight = Double(bitmap.height)
        }
        texture.layersEnabled = false
        texture.layers = []
        texture.bitmap = bitmap
        texture.isSaved = true
        project.textures[i] = texture
        return true
    }

    private static func write(_ bitmap: Bitmap, to url: URL) throws {
        guard let data = bitmap.encoded() else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
