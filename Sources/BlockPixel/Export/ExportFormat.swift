import Foundation
import simd

/// Archivo que acompaña al principal, con ruta relativa a él.
struct ExportFile {
    var name: String
    var data: Data
}

struct ExportResult {
    var main: Data
    var extras: [ExportFile] = []
}

struct ExportOption {
    enum Kind {
        case toggle
        case number(min: Double, max: Double)
        case choice([(id: String, title: String)])
    }

    /// Igual al de Blockbench: las opciones se guardan dentro del .bbmodel.
    let id: String
    let title: String
    let kind: Kind
    let fallback: JSON
    var isVisible: (Project) -> Bool = { _ in true }

    static func scale() -> ExportOption {
        ExportOption(id: "scale", title: tl("settings.model_export_scale"), kind: .number(min: 0.0001, max: 4096),
                     fallback: .number(Settings.shared.double("model_export_scale")))
    }

    static func encoding(ascii: String = "ASCII", binary: String = tr("Binario", "Binary"), fallback: String = "ascii") -> ExportOption {
        ExportOption(id: "encoding", title: tl("codec.common.encoding"), kind: .choice([("ascii", ascii), ("binary", binary)]), fallback: .string(fallback))
    }

    static func embedTextures(_ fallback: Bool) -> ExportOption {
        ExportOption(id: "embed_textures", title: tl("codec.common.embed_textures"), kind: .toggle, fallback: .bool(fallback))
    }
}

struct ExportFormat {
    let id: String
    let title: String
    let options: [ExportOption]
    let fileExtension: (JSONObject) -> String
    /// Proyecto, opciones y nombre del archivo sin extensión.
    let export: (Project, JSONObject, String) throws -> ExportResult

    init(id: String, title: String, options: [ExportOption] = [], fileExtension: @escaping (JSONObject) -> String,
         export: @escaping (Project, JSONObject, String) throws -> ExportResult) {
        // Quien exporta siempre recibe todas las opciones, aunque el archivo guarde solo algunas.
        func completed(_ given: JSONObject) -> JSONObject {
            var result = given
            for option in options where result[option.id] == nil { result[option.id] = option.fallback }
            return result
        }
        (self.id, self.title, self.options) = (id, title, options)
        self.fileExtension = { fileExtension(completed($0)) }
        self.export = { try export($0, completed($1), $2) }
    }
}

enum Exporters {
    /// Se arma en cada uso porque la escala por defecto sale de los settings.
    static var all: [ExportFormat] { [GLTFExport.format, FBXExport.format, OBJExport.format, STLExport.format, ColladaExport.format] }

    static func format(_ id: String) -> ExportFormat? { all.first { $0.id == id } }

    static var credit: String {
        let text = Settings.shared.string("credit").components(separatedBy: .newlines).joined(separator: " ")
        return text.isEmpty ? "BlockPixel" : text
    }
}

/// Reparte nombres sin repetir.
struct UniqueNames {
    private var used = Set<String>()
    private var next: [String: Int] = [:]

    mutating func take(_ base: String) -> String {
        if used.insert(base).inserted { return base }
        var number = next[base] ?? 1
        while !used.insert("\(base)_\(number)").inserted { number += 1 }
        next[base] = number + 1
        return "\(base)_\(number)"
    }
}

// MARK: - Geometría

/// Polígonos de 3 o 4 lados en coordenadas locales del nodo.
struct ExportMesh {
    var points: [V3] = []
    var faces: [(corners: Range<Int>, material: Int)] = []
    /// Por esquina: índice del punto, UV de 0 a 1 con el origen arriba a la izquierda, y normal.
    var corners: [Int] = []
    var uvs: [V2] = []
    var normals: [V3] = []

    mutating func add(_ points: [Int], _ uvs: [V2], _ normals: [V3], material: Int) {
        let start = corners.count
        corners += points
        self.uvs += uvs
        // Una cara sin área no tiene normal, pero los formatos exigen un vector unitario.
        self.normals += normals.map { $0 == .zero ? .unitY : $0 }
        faces.append((start..<corners.count, material))
    }

    /// Esquinas de los triángulos de una cara, con el mismo corte que el visor.
    static func triangles(_ face: Range<Int>) -> [Int] {
        let a = face.lowerBound
        return face.count == 3 ? [a, a + 1, a + 2] : [a, a + 1, a + 2, a, a + 2, a + 3]
    }

    /// Materiales que usa, en orden de aparición.
    var materials: [Int] {
        var seen = Set<Int>()
        return faces.map(\.material).filter { seen.insert($0).inserted }
    }
}

struct ExportMaterial {
    enum Alpha { case opaque, mask, blend }

    let name: String
    /// nil en las caras sin textura.
    let texture: Texture?
    let fileName: String
    let alpha: Alpha
    let isDoubleSided: Bool

    var image: ExportFile? { texture.map { ExportFile(name: fileName, data: $0.bitmap.pngData) } }
}

/// Parte del proyecto que se exporta, lista para que cada formato la escriba.
struct ExportScene {
    struct Item {
        let node: Node
        let name: String
        /// Padre dentro de lo exportado.
        let parent: NodeID?
        var children: [NodeID] = []
        let position: V3
        /// Grados, orden ZYX.
        let rotation: V3
        let world: M4
    }

    struct Skin {
        let armature: NodeID
        let bones: [NodeID]
        let meshes: [NodeID]
    }

    /// Hueso, como índice en `Skin.bones`, y su peso.
    typealias Influence = (bone: Int, weight: Double)

    let project: Project
    /// Unidades del modelo por metro.
    let scale: Double
    /// Los padres van antes que sus hijos.
    private(set) var items: [Item] = []
    private(set) var meshes: [NodeID: ExportMesh] = [:]
    private(set) var materials: [ExportMaterial] = []
    private(set) var skins: [Skin] = []
    /// Por punto de cada malla con huesos: hasta cuatro, con pesos que suman 1.
    private(set) var influences: [NodeID: [[Influence]]] = [:]
    private var index: [NodeID: Int] = [:]
    private var materialIndex: [String?: Int] = [:]
    private var materialNames = UniqueNames()
    private var fileNames: [String: String] = [:]

    init(_ project: Project, scale: Double?, keepGroups: Bool = false) {
        self.project = project
        self.scale = [scale, Settings.shared.double("model_export_scale")].compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? 16
        fileNames = TextureStore.destinations(project.textures, in: URL(fileURLWithPath: "/")).mapValues(\.lastPathComponent)
        let world = project.worldMatrices()
        let withGroups = keepGroups || Settings.shared.bool("export_groups")
        for id in project.ordered {
            guard let node = project[id], node.kind != .boundingBox, withGroups || node.kind != .group,
                  project.isExported(id), let matrix = world[id] else { continue }
            var parent = node.parent
            while let above = parent, index[above] == nil { parent = project[above]?.parent }
            var position = project.localPosition(node), rotation = node.kind == .armature ? .zero : node.rotation
            // Los formatos usan un solo orden de ejes; las mallas guardan el suyo.
            if node.mesh != nil || node.spline != nil { rotation = node.orientation().eulerZYX }
            if parent != node.parent {
                let local = (parent.flatMap { world[$0] } ?? .identity).inverse * matrix
                (position, rotation) = (local.translation, local.rotation.eulerZYX)
            }
            index[id] = items.count
            items.append(Item(node: node, name: node.name.isEmpty ? node.kind.rawValue : node.name, parent: parent,
                              position: position, rotation: rotation, world: matrix))
            if let parent, let i = index[parent] { items[i].children.append(id) }
            if let mesh = self.mesh(node), !mesh.faces.isEmpty { meshes[id] = mesh }
        }
        addSkins()
    }

    subscript(id: NodeID) -> Item? { index[id].map { items[$0] } }

    /// El nodo y sus descendientes exportados.
    func subtree(_ id: NodeID) -> [Item] {
        guard let item = self[id] else { return [] }
        return [item] + item.children.flatMap(subtree)
    }

    var images: [ExportFile] { materials.compactMap(\.image) }

    // MARK: Mallas

    private mutating func material(_ reference: TextureRef) -> (index: Int, uv: V2) {
        let texture = project.texture(for: reference)
        let size = texture?.uvSize ?? V2(project.textureWidth, project.textureHeight)
        // La UV mide un cuadro; el archivo lleva todos apilados y se ve el primero.
        let uv = V2(1 / max(size.x, 1e-9), 1 / max(size.y, 1e-9) / Double(texture?.frameCount ?? 1))
        if let known = materialIndex[texture?.id] { return (known, uv) }
        var alpha = ExportMaterial.Alpha.opaque
        for pixel in texture?.bitmap.pixels ?? [] where pixel.w < 255 {
            alpha = .mask
            if pixel.w > 0 { alpha = .blend; break }
        }
        let fileName = texture.flatMap { fileNames[$0.id] } ?? ""
        let sides = texture?.sides ?? .auto
        materials.append(ExportMaterial(name: materialNames.take(texture == nil ? "none" : String(fileName.dropLast(4))), texture: texture, fileName: fileName,
                                        alpha: alpha, isDoubleSided: sides == .double || sides == .auto && Settings.shared.string("render_sides") != "front"))
        materialIndex[texture?.id] = materials.count - 1
        return (materials.count - 1, uv)
    }

    private mutating func mesh(_ node: Node) -> ExportMesh? {
        var result = ExportMesh()
        if let cube = node.cube {
            let (a, b) = cube.inflated
            result.points = (0..<8).map { V3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) - node.origin }
            // Esquinas de la cara en sentido antihorario vista desde afuera.
            let order = [(0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0)]
            for side in Side.allCases where cube[side].texture != .none && cube[side].enabled {
                let (index, scale) = material(cube[side].texture)
                let uv = cube[side].corners
                result.add(order.map { u, v in
                    let bits = Cube.point(side, u, v, from: .zero, to: V3(1, 1, 1))
                    return Int(bits.x) + Int(bits.y) * 2 + Int(bits.z) * 4
                }, [uv[0], uv[2], uv[3], uv[1]].map { $0 * scale }, Array(repeating: side.normal, count: 4), material: index)
            }
        } else if let mesh = node.mesh {
            result.points = mesh.points
            let smooth = mesh.smooth ? mesh.vertexNormals : []
            for face in mesh.faces where face.count >= 3 && face.texture != .none {
                let vertices = face.vertices
                guard vertices.allSatisfy(mesh.points.indices.contains) else { continue }
                let (index, scale) = material(face.texture)
                let flat = mesh.normal(face)
                result.add(vertices, face.uv.map { $0 * scale }, vertices.map { mesh.smooth ? smooth[$0] : flat }, material: index)
            }
        } else if let spline = node.spline, spline.drawsMesh, spline.texture != .none {
            let tube = spline.tube()
            let index = material(spline.texture).index
            let frames = Double(materials[index].texture?.frameCount ?? 1)
            result.points = tube.points
            for quad in tube.quads {
                let vertices = [Int(quad.x), Int(quad.y), Int(quad.z), Int(quad.w)], p = vertices.map { tube.points[$0] }
                let flat = simd_cross(p[1] - p[0], p[2] - p[0]).normalizedOrZero
                result.add(vertices, vertices.map { V2(tube.uvs[$0].x, (1 - tube.uvs[$0].y) / frames) },
                           vertices.map { spline.smooth ? tube.normals[$0] : flat }, material: index)
            }
        } else if let billboard = node.billboard, billboard.face.texture != .none {
            let (index, scale) = material(billboard.face.texture)
            let uv = billboard.face.corners
            result.points = billboard.corners
            result.add([0, 2, 3, 1], [uv[0], uv[2], uv[3], uv[1]].map { $0 * scale }, Array(repeating: .unitZ, count: 4), material: index)
        } else {
            return nil
        }
        return result
    }

    // MARK: Huesos

    /// Prepara las mallas que cada armature deforma: las que cuelgan de él y tienen algún peso.
    private mutating func addSkins() {
        for armature in items where armature.node.kind == .armature {
            var bones = subtree(armature.node.id).filter { $0.node.kind == .armatureBone }.map(\.node.id)
            let deformed = armature.children.filter { id in
                guard meshes[id] != nil, project[id]?.kind == .mesh else { return false }
                let list = influences(of: id, bones)
                if list.contains(where: { !$0.isEmpty }) { influences[id] = list }
                return influences[id] != nil
            }
            guard !deformed.isEmpty else { continue }
            if deformed.contains(where: { influences[$0]?.contains(where: \.isEmpty) == true }) {
                // Un vértice sin huesos sigue al armature. glTF no admite vértices sin peso y Godot los manda al origen,
                // así que van a un hueso fijo.
                let anchor = Node(.armatureBone, name: "\(armature.name)_root", id: armature.node.id + "-root")
                if let i = index[armature.node.id] { items[i].children.append(anchor.id) }
                index[anchor.id] = items.count
                items.append(Item(node: anchor, name: anchor.name, parent: armature.node.id, position: .zero, rotation: .zero, world: armature.world))
                for id in deformed { influences[id] = influences[id]?.map { $0.isEmpty ? [(bones.count, 1)] : $0 } }
                bones.append(anchor.id)
            }
            skins.append(Skin(armature: armature.node.id, bones: bones, meshes: deformed))
        }
    }

    private func influences(of id: NodeID, _ bones: [NodeID]) -> [[Influence]] {
        guard let mesh = project[id]?.mesh else { return [] }
        let weights = bones.map { project[$0]?.bone?.weights ?? [:] }
        return mesh.keys.map { vertex in
            let key = Bone.weightKey(mesh: id, vertex: vertex)
            var list: [Influence] = []
            for (i, table) in weights.enumerated() { if let weight = table[key], weight > 0 { list.append((i, weight)) } }
            list = Array(list.sorted { $0.weight > $1.weight }.prefix(4))
            let total = list.reduce(0) { $0 + $1.weight }
            return list.map { ($0.bone, $0.weight / total) }
        }
    }
}

// MARK: - Animación

struct ExportTrack {
    let node: NodeID
    /// Rotación, posición o escala.
    let channel: Channel
    var times: [Double] = []
    /// Valores locales finales: grados en orden ZYX, unidades del modelo o factor de escala.
    var values: [V3] = []
    /// El valor se mantiene hasta el keyframe siguiente; si no, la interpolación es lineal.
    var isStep = false

    mutating func add(_ time: Double, _ value: V3) {
        guard time > (times.last ?? -1) + 1e-6 else { return }
        times.append(time)
        values.append(value)
    }

    /// Quita los puntos intermedios de los tramos donde el valor no cambia.
    mutating func simplify() {
        let kept = times.indices.filter { $0 == 0 || $0 == times.count - 1 || values[$0] != values[$0 - 1] || values[$0] != values[$0 + 1] }
        (times, values) = (kept.map { times[$0] }, kept.map { values[$0] })
    }

    /// Valor en `time` entre dos keyframes lineales.
    func value(at time: Double) -> V3? {
        guard let next = times.firstIndex(where: { $0 >= time }) else { return values.last }
        guard next > 0, times[next] > time else { return values[next] }
        let t = (time - times[next - 1]) / (times[next] - times[next - 1])
        return values[next - 1] + (values[next] - values[next - 1]) * t
    }

    /// Cuaterniones consecutivos en el mismo hemisferio, para que interpolen por el camino corto.
    var quaternions: [Quat] {
        var result: [Quat] = []
        for value in values {
            let q = Quat(eulerZYX: value)
            result.append(simd_dot(result.last?.vector ?? q.vector, q.vector) < 0 ? Quat(vector: -q.vector) : q)
        }
        return result
    }
}

struct ExportClip {
    let name: String
    let duration: Double
    let tracks: [ExportTrack]
}

extension ExportScene {
    /// Cómo guarda el formato las curvas de animación.
    enum Curves {
        /// glTF: cuaterniones y tramos escalonados.
        case quaternions
        /// FBX y Collada: ángulos y solo tramos lineales. Los escalones son dos keyframes casi juntos y los giros van
        /// muestreados, porque quien importa cambia de ejes y ya no interpola los mismos ángulos.
        case angles
    }

    /// Animaciones con keyframes lineales, muestreadas donde la curva no lo es.
    func clips(for curves: Curves) -> [ExportClip] {
        var names = UniqueNames()
        let clips = project.animations.compactMap { animation -> ExportClip? in
            let duration = animation.length > 0 ? animation.length : animation.lastKeyframeTime
            let posed = posedTracks(animation, duration: duration)
            var tracks: [ExportTrack] = []
            for item in items where item.parent == item.node.parent {
                let id = item.node.id, animator = item.node.kind.canAnimate ? animation.animator(id) : nil
                for channel in [Channel.position, .rotation, .scale] {
                    if let track = posed[id]?[channel] {
                        tracks.append(track)
                    } else if let animator, let track = track(animator, item, channel, animation, duration, curves) {
                        tracks.append(track)
                    }
                }
            }
            return tracks.isEmpty ? nil : ExportClip(name: names.take(animation.name.isEmpty ? "animation" : animation.name), duration: duration, tracks: tracks)
        }
        return curves == .angles ? completed(clips) : clips
    }

    /// Hace que todas las animaciones muevan los mismos canales, en reposo donde no los usan. Collada las pone en una
    /// sola línea de tiempo, y en FBX Godot le daría al canal que falta la curva de otro nodo.
    private func completed(_ clips: [ExportClip]) -> [ExportClip] {
        let used = Dictionary(grouping: clips.flatMap(\.tracks), by: \.node).mapValues { Set($0.map(\.channel)) }
        return clips.map { clip in
            let present = Dictionary(grouping: clip.tracks, by: \.node)
            let tracks = items.flatMap { item in
                [Channel.position, .rotation, .scale].filter { used[item.node.id]?.contains($0) == true }.map { channel -> ExportTrack in
                    if let track = present[item.node.id]?.first(where: { $0.channel == channel }) { return track }
                    var track = ExportTrack(node: item.node.id, channel: channel)
                    let rest = channel == .position ? item.position : channel == .rotation ? item.rotation : V3(1, 1, 1)
                    for time in [0, clip.duration] { track.add(time, rest) }
                    return track
                }
            }
            return ExportClip(name: clip.name, duration: clip.duration, tracks: tracks)
        }
    }

    /// Instantes de muestreo estrictamente entre `start` y `end`.
    private func grid(_ start: Double, _ end: Double) -> [Double] {
        let rate = clamp(Settings.shared.double("animation_sample_rate"), 1, 640)
        // Más cerca que esto, `Animator.sample` devuelve el keyframe vecino.
        let margin = 0.001
        guard end - start > margin * 2 else { return [] }
        let first = Int(saturating: ((start + margin) * rate).rounded(.up)), last = Int(saturating: ((end - margin) * rate).rounded(.down))
        return first <= last ? (first...last).map { Double($0) / rate } : []
    }

    private func track(_ animator: Animator, _ item: Item, _ channel: Channel, _ animation: Animation, _ duration: Double, _ curves: Curves) -> ExportTrack? {
        let keys = animator.keyframes(channel).filter { $0.time >= 0 }
        guard let first = keys.first, first.time <= duration else { return nil }
        var animator = animator
        animator.keyframes = keys
        let rest = channel == .position ? item.position : channel == .rotation ? item.rotation : .zero
        let loops = animation.loop == .loop
        /// Separación entre los dos lados de un salto.
        let jump = 0.001

        func context(_ time: Double) -> Molang.Context { Molang.Context(time: time, length: animation.length) }
        func value(_ time: Double) -> V3 { rest + (animator.sample(channel, time: time, loops: loops, context: context(time)) ?? .zero) }
        func isTimed(_ key: Keyframe?) -> Bool {
            key?.points.contains { $0.values.contains { if case .expression = $0 { return true } else { return false } } } ?? false
        }

        var track = ExportTrack(node: item.node.id, channel: channel)
        track.isStep = curves == .quaternions && keys.allSatisfy { $0.interpolation == .step && $0.points.count == 1 && !isTimed($0) }
        if isTimed(first) { for time in [0] + grid(0, first.time) { track.add(time, value(time)) } }
        for (i, key) in keys.enumerated() where key.time <= duration {
            track.add(key.time, value(key.time))
            let next = i + 1 < keys.count ? keys[i + 1] : nil
            let end = min(next?.time ?? duration, duration)
            if !track.isStep {
                let post = rest + key.post(context(key.time))
                if key.points.count > 1, end - key.time > jump * 2 { track.add(key.time + jump, value(key.time + jump)) }
                var isCurved = isTimed(key) || isTimed(next)
                if let next, key.interpolation != .step {
                    isCurved = isCurved || key.interpolation != .linear || [.catmullrom, .bezier].contains(next.interpolation)
                    if channel == .rotation, !isCurved {
                        // Girar en un solo eje es igual con ángulos que con cuaterniones. Los pasos de 30° evitan que un giro de más
                        // de media vuelta vaya por el lado corto, y el error de Blender, que mezcla cuaterniones sin normalizar el ángulo.
                        let change = simd_abs(rest + next.pre(context(next.time)) - post)
                        let axes = (0..<3).filter { change[$0] > 1e-6 }.count
                        isCurved = animator.quaternion || axes > (curves == .angles ? 0 : 1)
                        let steps = Int(saturating: (change.max() / 30).rounded(.up))
                        if !isCurved, steps > 1 {
                            for step in 1..<steps {
                                let time = lerp(key.time, next.time, Double(step) / Double(steps))
                                if time < end { track.add(time, value(time)) }
                            }
                        }
                    }
                }
                if isCurved { for time in grid(key.time, end) { track.add(time, value(time)) } }
                if key.interpolation == .step, let next, next.time <= duration { track.add(end - jump, value(end - jump)) }
            }
            // Llega hasta el final para que el archivo conserve la duración de la animación.
            if next.map({ $0.time > duration }) ?? true { track.add(duration, value(duration)) }
        }
        track.simplify()
        return track
    }

    /// Curvas que no salen de un solo canal y se leen de la pose completa: rotaciones globales, cinemática inversa,
    /// y toda la animación si altera el tiempo o su intensidad con expresiones.
    private func posedTracks(_ animation: Animation, duration: Double) -> [NodeID: [Channel: ExportTrack]] {
        let isWarped = !animation.timeUpdate.isEmpty || !animation.blendWeight.isEmpty
        let global = animation.animators.filter { $0.rotationGlobal && !$0.keyframes(.rotation).isEmpty }.map(\.id)
        let hasIK = animation.animators.contains { !$0.keyframes.isEmpty && project[$0.id]?.ik?.target.isEmpty == false }
        guard isWarped || !global.isEmpty || hasIK else { return [:] }
        let keyTimes = animation.animators.flatMap(\.keyframes).filter(\.channel.isTransform).map(\.time).filter { $0 > 0 && $0 < duration }
        var result: [NodeID: [Channel: ExportTrack]] = [:]
        for time in Set([0, duration] + grid(0, duration) + keyTimes).sorted() {
            let pose = project.pose(animation: animation, time: time), world = project.worldMatrices(pose: pose)
            func add(_ id: NodeID, _ channel: Channel, _ value: V3) {
                result[id, default: [:]][channel, default: ExportTrack(node: id, channel: channel)].add(time, value)
            }
            let solved = Set(global).union(pose.rotations.keys)
            for id in solved {
                guard let node = project[id], let matrix = world[id] else { continue }
                let local = (node.parent.flatMap { world[$0] } ?? .identity).inverse * matrix
                add(id, .rotation, ExportScene.nearestEuler(local.rotation.eulerZYX, to: result[id]?[.rotation]?.values.last))
            }
            guard isWarped else { continue }
            for animator in animation.animators {
                guard let node = project[animator.id], let offset = pose.offsets[animator.id] else { continue }
                if !animator.keyframes(.position).isEmpty { add(node.id, .position, project.localPosition(node) + offset.position) }
                if !animator.keyframes(.rotation).isEmpty, !solved.contains(node.id) { add(node.id, .rotation, node.rotation + offset.rotation) }
                if !animator.keyframes(.scale).isEmpty { add(node.id, .scale, offset.scale) }
            }
        }
        return result.mapValues { $0.mapValues { track in
            var track = track
            track.simplify()
            return track
        } }
    }

    /// Los mismos ángulos escritos lo más cerca posible de los anteriores, para que la curva no salte.
    private static func nearestEuler(_ angles: V3, to previous: V3?) -> V3 {
        guard let previous else { return angles }
        let options = [angles, V3(angles.x + 180, 180 - angles.y, angles.z + 180)].map { option in
            option - ((option - previous) / 360).rounded(.toNearestOrAwayFromZero) * 360
        }
        return (options[0] - previous).length <= (options[1] - previous).length ? options[0] : options[1]
    }
}
