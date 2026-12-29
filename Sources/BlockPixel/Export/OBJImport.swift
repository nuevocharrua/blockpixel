import Foundation
import simd

/// Lee un OBJ con su .mtl. Cada objeto o grupo del archivo queda como una malla.
enum OBJImport {
    struct Model {
        var nodes: [Node] = []
        var textures: [Texture] = []
    }

    struct ReadError: LocalizedError {
        let line: Int
        var errorDescription: String? { tr("El archivo OBJ no es válido en la línea \(line)", "The OBJ file is not valid at line \(line)") }
    }

    /// `scale` son las unidades del modelo por metro; `uvSize`, el tamaño UV de las caras sin textura.
    static func load(_ url: URL, scale: Double = Settings.shared.double("model_export_scale"), uvSize: V2 = V2(16, 16)) throws -> Model {
        let folder = url.deletingLastPathComponent()
        var model = Model()
        var points: [V3] = [], uvs: [V2] = [], normals: [V3] = []
        /// Textura de cada material, por índice en `model.textures`.
        var materials: [String: Int] = [:]
        var texture: Texture?
        var node: Node?
        /// Vértices del archivo que ya están en la malla actual.
        var known: [Int: Int] = [:]

        func finish() {
            if let node, node.mesh?.faces.isEmpty == false { model.nodes.append(node) }
            node = nil
            known = [:]
        }

        for (number, line) in lines(try Data(contentsOf: url)) {
            let (command, rest) = split(line)
            let fields = rest.split(whereSeparator: \.isWhitespace)
            func vector(_ count: Int) throws -> [Double] {
                let values = fields.prefix(count).compactMap { Double($0) }
                guard values.count == count, values.allSatisfy(\.isFinite) else { throw ReadError(line: number) }
                return values
            }
            switch command {
            case "v": let v = try vector(3); points.append(V3(v[0], v[1], v[2]) * scale)
            case "vt": let v = try vector(min(2, max(1, fields.count))); uvs.append(V2(v[0], v.count > 1 ? v[1] : 0))
            case "vn": let v = try vector(3); normals.append(V3(v[0], v[1], v[2]))
            case "o", "g":
                finish()
                node = Node(.mesh, name: rest.isEmpty ? "mesh" : rest)
            case "mtllib":
                // El estándar admite varios archivos en la línea, pero también hay nombres con espacios.
                for name in [rest] + fields.map(String.init) { readMaterials(folder.appendingPathComponent(path(name)), &model, &materials) }
            case "usemtl": texture = materials[rest].map { model.textures[$0] }
            case "f":
                var corners: [(vertex: Int, uv: V2, normal: V3?)] = []
                if node == nil { node = Node(.mesh, name: url.deletingPathExtension().lastPathComponent) }
                for field in fields {
                    let parts = field.split(separator: "/", omittingEmptySubsequences: false).map { Int($0) }
                    /// Los índices negativos cuentan desde el último elemento leído.
                    func index(_ part: Int, _ count: Int) -> Int? {
                        guard part < parts.count, let value = parts[part] else { return nil }
                        let index = value < 0 ? count + value : value - 1
                        return (0..<count).contains(index) ? index : nil
                    }
                    guard let point = index(0, points.count) else { throw ReadError(line: number) }
                    let vertex = known[point] ?? node!.mesh!.addVertex(points[point])
                    known[point] = vertex
                    // Un vértice repetido en la misma cara marca un triángulo escrito como cuadrilátero.
                    if corners.contains(where: { $0.vertex == vertex }) { continue }
                    let size = texture?.uvSize ?? uvSize, uv = index(1, uvs.count).map { V2(uvs[$0].x, 1 - uvs[$0].y) * size } ?? .zero
                    corners.append((vertex, uv, index(2, normals.count).map { normals[$0] }))
                }
                add(corners, texture, to: &node!.mesh!)
            default: break
            }
        }
        finish()
        let used = Set(model.nodes.flatMap { $0.mesh?.faces.compactMap(\.texture.id) ?? [] })
        model.textures.removeAll { !used.contains($0.id) }
        return model
    }

    private static func add(_ corners: [(vertex: Int, uv: V2, normal: V3?)], _ texture: Texture?, to mesh: inout Mesh) {
        guard corners.count >= 3 else { return }
        var corners = corners
        let given = corners.compactMap(\.normal)
        var area = V3.zero
        for i in corners.indices { area += simd_cross(mesh.points[corners[i].vertex], mesh.points[corners[(i + 1) % corners.count].vertex]) }
        if let first = given.first {
            if simd_dot(area, first) < 0 {
                corners.reverse()
                area = -area
            }
            if given.contains(where: { simd_dot($0.normalizedOrZero, first.normalizedOrZero) < 0.9999 }) { mesh.smooth = true }
        }
        if corners.count == 4 {
            // El corte 0-2 tiene que salir de la esquina hundida, si la hay.
            let p = corners.map { mesh.points[$0.vertex] }
            let turns = (0..<4).map { simd_dot(simd_cross(p[$0] - p[($0 + 3) % 4], p[($0 + 1) % 4] - p[$0]), area) }
            if turns[1] < 0 || turns[3] < 0 { corners.append(corners.removeFirst()) }
        }
        mesh.addPolygon(corners.map(\.vertex), uv: corners.map(\.uv), texture: texture.map { .id($0.id) } ?? .unset)
    }

    private static func readMaterials(_ url: URL, _ model: inout Model, _ materials: inout [String: Int]) {
        guard let data = try? Data(contentsOf: url) else { return }
        var current = ""
        for (_, line) in lines(data) {
            let (command, rest) = split(line)
            switch command.lowercased() {
            case "newmtl": current = rest
            case "map_kd":
                guard materials[current] == nil, let file = image(rest, in: url.deletingLastPathComponent()) else { continue }
                if let shared = model.textures.firstIndex(where: { $0.path == file.path }) { materials[current] = shared; continue }
                guard let data = try? Data(contentsOf: file), let bitmap = Bitmap(data: data) else { continue }
                var texture = Texture(name: file.lastPathComponent, bitmap: bitmap)
                (texture.path, texture.isInternal, texture.isSaved) = (file.path, false, true)
                materials[current] = model.textures.count
                model.textures.append(texture)
            default: break
            }
        }
    }

    /// Archivo de `map_Kd`: la línea puede traer opciones delante, y el nombre, espacios.
    private static func image(_ text: String, in folder: URL) -> URL? {
        let words = text.split(separator: " ")
        for start in words.indices {
            let name = path(words[start...].joined(separator: " "))
            for url in [folder.appendingPathComponent(name), URL(fileURLWithPath: name)] where FileManager.default.fileExists(atPath: url.path) && url.hasDirectoryPath == false {
                return url.standardizedFileURL
            }
        }
        return nil
    }

    private static func path(_ text: String) -> String { text.replacingOccurrences(of: "\\", with: "/") }

    private static func split(_ line: String) -> (command: String, rest: String) {
        let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        return (parts.first.map(String.init) ?? "", parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
    }

    /// Líneas con contenido y su número. Una barra invertida al final une la línea con la siguiente.
    private static func lines(_ data: Data) -> [(number: Int, text: String)] {
        var result: [(number: Int, text: String)] = [], pending = ""
        for (i, line) in String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if line.hasSuffix("\\") { pending += line.dropLast() + " "; continue }
            let text = (pending + line).trimmingCharacters(in: .whitespaces)
            pending = ""
            if !text.isEmpty, !text.hasPrefix("#") { result.append((i + 1, text)) }
        }
        return result
    }
}
