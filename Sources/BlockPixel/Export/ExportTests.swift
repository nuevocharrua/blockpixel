import Foundation
import simd

extension SelfTest {
    /// Proyecto con todo lo que un exportador puede encontrar: materiales, huesos, animaciones y nombres difíciles.
    static func exportSample() -> Project {
        var project = Project()
        project.name = "exportación"
        var skin = Texture(name: "piel ñandú.png", bitmap: Bitmap(width: 32, height: 16, fill: Pixel(120, 200, 90, 255)))
        for i in 0..<16 { skin.bitmap[i, i] = Pixel(255, 80, 40, 255) }
        (skin.uvWidth, skin.uvHeight) = (16, 8)
        var glass = Texture(name: "vidrio.png", bitmap: Bitmap(width: 16, height: 16, fill: Pixel(80, 120, 255, 128)))
        glass.wrap = .repeat
        glass.sides = .front
        var fire = Texture(name: "vidrio.png", bitmap: Bitmap(width: 8, height: 32, fill: Pixel(255, 160, 0, 255)))
        fire.bitmap[0, 0] = .clear
        (fire.uvWidth, fire.uvHeight) = (8, 8)
        project.textures = [skin, glass, fire]

        var body = Node(.group, name: "cuerpo")
        (body.origin, body.rotation) = (V3(0, 4, 0), V3(10, 20, 30))
        project.add(body)
        var arm = Node(.group, name: "brazo \"izq\"/ñ")
        (arm.origin, arm.rotation) = (V3(8, 12, 2), V3(-15, 0, 40))
        project.add(arm, parent: body.id)

        func cube(_ name: String, _ from: V3, _ to: V3, _ texture: TextureRef, parent: NodeID?) -> Node {
            var node = Node(.cube, name: name)
            (node.cube!.from, node.cube!.to) = (from, to)
            for i in 0..<6 {
                node.cube!.faces[i].texture = texture
                node.cube!.faces[i].uv = V4(Double(i), 1, Double(i) + 2, 5)
            }
            project.add(node, parent: parent)
            return project[node.id]!
        }
        let box = cube("caja", V3(-4, 0, -2), V3(4, 8, 6), .id(skin.id), parent: body.id)
        project.edit(box.id) { node in
            (node.origin, node.rotation) = (V3(1, 2, 3), V3(0, 45, 12))
            node.cube!.inflate = 0.5
            node.cube![.up].texture = .none
            node.cube![.north].texture = .id(glass.id)
            node.cube![.east].rotation = 90
            node.cube![.down].texture = .unset
        }
        _ = cube("caja", V3(6, 8, 0), V3(12, 11, 3), .id(fire.id), parent: arm.id)
        let hidden = cube("oculta", V3(0, 20, 0), V3(1, 21, 1), .id(skin.id), parent: nil)
        project.edit(hidden.id) { $0.visible = false }
        let skipped = cube("no exportar", V3(0, 30, 0), V3(1, 31, 1), .id(skin.id), parent: body.id)
        project.edit(skipped.id) { $0.exports = false }
        _ = cube("plano", V3(20, 0, 0), V3(20, 4, 4), .id(skin.id), parent: nil)

        var ball = Node(.mesh, name: "bola")
        ball.mesh = Mesh.shape(ShapeOptions())
        ball.mesh!.smooth = true
        (ball.origin, ball.rotation) = (V3(-20, 3, 1), V3(5, 6, 7))
        for i in ball.mesh!.faces.indices { ball.mesh!.faces[i].texture = .id(i % 2 == 0 ? skin.id : glass.id) }
        project.add(ball)
        for kind in [NodeKind.spline, .billboard, .locator, .nullObject, .boundingBox] {
            var node = Node(kind)
            node.origin = V3(3, 5, 7)
            project.add(node, parent: kind == .locator ? arm.id : nil)
        }

        let armature = Node(.armature, name: "esqueleto")
        project.add(armature, parent: nil)
        var strip = Node(.mesh, name: "tira")
        (strip.origin, strip.rotation) = (V3(30, 1, 0), V3(0, 25, 0))
        var rings: [[Int]] = []
        for level in 0..<5 { rings.append([V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1)].map { strip.mesh!.addVertex($0 + V3(0, Double(level) * 4, 0)) }) }
        for level in 0..<4 {
            for i in 0..<4 {
                let j = (i + 1) % 4
                strip.mesh!.addFace([rings[level][j], rings[level][i], rings[level + 1][i], rings[level + 1][j]],
                                    uv: [V2(2, 4), V2(0, 4), V2(0, 0), V2(2, 0)], texture: .id(level < 2 ? skin.id : fire.id))
            }
        }
        project.add(strip, parent: armature.id)
        var parent = armature.id
        for (i, name) in ["raíz", "medio", "punta"].enumerated() {
            var bone = Node(.armatureBone, name: name)
            (bone.origin, bone.rotation) = i == 0 ? (V3(30, 1, 0), V3(0, 25, 0)) : (V3(0, 6, 0), V3(3, 0, Double(i) * 5))
            // El primer anillo queda sin pesos y los demás reparten entre huesos vecinos, sin sumar 1.
            for level in 1..<5 {
                let weight = max(0, 1 - abs(Double(level) - Double(i) * 1.5 - 1) / 2) * 0.8
                if weight > 0 { for vertex in rings[level] { bone.bone!.weights[Bone.weightKey(mesh: strip.id, vertex: strip.mesh!.keys[vertex])] = weight } }
            }
            project.add(bone, parent: parent)
            parent = bone.id
        }
        let bones = project.all(.armatureBone).map(\.id)

        func key(_ channel: Channel, _ time: Double, _ value: V3, _ interpolation: Interpolation = .linear) -> Keyframe {
            var result = Keyframe(channel: channel, time: time, value: value)
            result.interpolation = interpolation
            return result
        }
        var walk = Animation()
        (walk.name, walk.length, walk.loop) = ("caminar", 2, .loop)
        var jump = key(.position, 1, V3(0, 6, 0))
        jump.points.append(DataPoint(V3(5, 0, 0)))
        var wave = key(.rotation, 0, .zero)
        wave.points[0].values[2] = KeyValue("math.sin(query.anim_time * 360) * 20")
        walk.animators = [body.id, arm.id].map { Animator(id: $0) } + bones.map { Animator(id: $0, type: "armature_bone") }
        walk.animators[0].keyframes = [key(.rotation, 0, .zero), key(.rotation, 1, V3(0, 360, 0)), key(.rotation, 1.5, V3(30, 300, 20)),
                                       key(.position, 0, .zero), jump, key(.position, 1.5, V3(5, 5, 5))]
        walk.animators[1].keyframes = [wave, key(.scale, 0, V3(1, 1, 1), .step), key(.scale, 0.5, V3(2, 1, 1), .step), key(.scale, 1, V3(1, 1.5, 1), .step)]
        walk.animators[2].keyframes = [key(.position, 0.25, .zero, .catmullrom), key(.position, 1, V3(0, 3, 1), .catmullrom), key(.position, 2, .zero, .catmullrom)]
        walk.animators[3].keyframes = [key(.rotation, 0, .zero, .bezier), key(.rotation, 1, V3(40, 0, 0), .bezier), key(.rotation, 2, .zero, .bezier)]
        walk.animators[4].keyframes = [key(.rotation, 0, .zero), key(.rotation, 1, V3(0, 0, 60)), key(.rotation, 2, .zero), key(.scale, 0, V3(1, 1, 1)), key(.scale, 2, V3(1.5, 1.5, 1.5))]
        var turn = Animation()
        (turn.name, turn.length) = ("girar", 1)
        turn.animators = [Animator(id: arm.id), Animator(id: body.id)]
        turn.animators[0].rotationGlobal = true
        turn.animators[0].keyframes = [key(.rotation, 0, .zero), key(.rotation, 1, V3(0, 90, 0))]
        turn.animators[1].keyframes = [key(.rotation, 0, .zero), key(.rotation, 1, V3(0, 0, 90))]
        // Un control de cinemática inversa que dobla dos huesos, con la intensidad y el tiempo alterados.
        var chain: [Node] = []
        for (i, height) in [0.0, 6, 12].enumerated() {
            var link = Node(.group, name: "eslabón \(i)")
            link.origin = V3(-30, height, 0)
            project.add(link, parent: chain.last?.id)
            chain.append(link)
            _ = cube("tramo \(i)", V3(-31, height, -1), V3(-29, height + 5, 1), .id(skin.id), parent: link.id)
        }
        var control = Node(.nullObject, name: "control")
        control.origin = V3(-30, 12, 0)
        (control.ik!.target, control.ik!.source) = (chain[2].id, chain[0].id)
        project.add(control)
        var reach = Animation()
        (reach.name, reach.length, reach.blendWeight, reach.timeUpdate) = ("alcanzar", 1, "0.5", "query.anim_time * 0.5")
        reach.animators = [Animator(id: control.id, type: "null_object"), Animator(id: arm.id)]
        reach.animators[0].keyframes = [key(.position, 0, .zero), key(.position, 1, V3(20, -12, 8))]
        reach.animators[1].keyframes = [key(.scale, 0, V3(1, 1, 1)), key(.scale, 1, V3(3, 1, 1)), key(.position, 0, .zero), key(.position, 1, V3(0, 4, 0))]
        project.animations = [walk, turn, reach]
        return project
    }

    static func exporters() throws {
        let project = exportSample()
        exportOptions(project)
        exportCurves(project)
        try exportGLTF(project)
        try exportFBX(project)
        try exportOBJ(project)
        try exportOthers(project)
        try exportOddProjects()
    }

    private static func result(_ id: String, _ project: Project, _ options: JSONObject = [:]) throws -> ExportResult {
        guard let format = Exporters.format(id) else { throw CocoaError(.featureUnsupported) }
        return try format.export(project, options, "modelo")
    }

    private static func exportOptions(_ project: Project) {
        expect(Exporters.all.map(\.id) == ["gltf", "fbx", "obj", "stl", "collada"], "formatos")
        expect(Exporters.format("gltf")?.options.map(\.id) == ["encoding", "scale", "embed_textures", "armature", "merge_armature", "animations"], "opciones de glTF")
        expect(Exporters.format("fbx")?.options.map(\.id) == ["encoding", "scale", "embed_textures", "include_animations"], "opciones de FBX")
        expect(Exporters.format("gltf")?.fileExtension([:]) == "gltf", "extensión por defecto")
        expect(Exporters.format("gltf")?.fileExtension(["encoding": "binary"]) == "glb", "extensión binaria")
        expect(Exporters.format("gltf")?.options.first { $0.id == "merge_armature" }?.isVisible(Project()) == false, "sin armature no se ofrece unir su malla")
        let scene = ExportScene(project, scale: 16)
        expect(!scene.items.contains { $0.name == "no exportar" || $0.node.kind == .boundingBox }, "omite lo que no se exporta")
        expect(scene.items.contains { $0.name == "oculta" }, "exporta lo oculto, como Blockbench")
        let alphas = Dictionary(uniqueKeysWithValues: scene.materials.map { ($0.name, $0.alpha) })
        expect(alphas == ["piel ñandú": .opaque, "vidrio": .blend, "vidrio_2": .mask, "none": .opaque], "transparencia de cada material: \(alphas)")
        expect(Set(scene.images.map(\.name)) == ["piel ñandú.png", "vidrio.png", "vidrio_2.png"], "imágenes sin nombres repetidos")
        expect(ExportScene(project, scale: -1).scale > 0, "ignora una escala imposible")
    }

    /// Las curvas exportadas valen lo mismo que la animación original en cada instante de muestreo.
    private static func exportCurves(_ project: Project) {
        for curves in [ExportScene.Curves.quaternions, .angles] {
            let clips = ExportScene(project, scale: 16).clips(for: curves)
            expect(clips.map(\.name) == ["caminar", "girar", "alcanzar"], "animaciones")
            expect(clips[2].tracks.contains { project[$0.node]?.name == "eslabón 1" && $0.channel == .rotation && $0.times.count > 20 }, "la cinemática inversa se exporta como giros")
            for (clip, animation) in zip(clips, project.animations) {
                for track in clip.tracks {
                    expect(zip(track.times, track.times.dropFirst()).allSatisfy { $0 < $1 }, "tiempos crecientes")
                    near(track.times.last ?? 0, animation.length, "llega al final de la animación")
                    guard let node = project[track.node], let animator = animation.animator(track.node), !animator.keyframes(track.channel).isEmpty, !animator.rotationGlobal, clip.name != "alcanzar" else { continue }
                    let rest = track.channel == .position ? project.localPosition(node) : track.channel == .rotation ? node.rotation : .zero
                    for time in stride(from: 0, through: animation.length, by: 0.125) {
                        guard let value = animator.sample(track.channel, time: time, loops: animation.loop == .loop, context: Molang.Context(time: time, length: animation.length)),
                              let exported = track.isStep ? track.values[track.times.lastIndex { $0 <= time } ?? 0] : track.value(at: time) else { continue }
                        // Entre muestras de una rotación por cuaterniones los ángulos no son comparables uno a uno.
                        let (a, b) = track.channel == .rotation ? (Quat(eulerZYX: exported).act(V3(1, 1, 1)), Quat(eulerZYX: rest + value).act(V3(1, 1, 1))) : (exported, rest + value)
                        near(a, b, "\(clip.name) \(node.name) \(track.channel) en \(time)", tolerance: 1e-6)
                    }
                }
            }
            let channels = clips.map { clip in clip.tracks.map { "\($0.node) \($0.channel)" } }
            expect(channels.allSatisfy { $0 == channels[0] } == (curves == .angles), "los mismos canales en cada animación")
            expect(clips[0].tracks.contains(where: \.isStep) == (curves == .quaternions), "tramos escalonados")
        }
    }

    /// Lee los números de un accessor de un .glb.
    private static func accessor(_ json: JSON, _ bytes: Data, _ index: Int?) -> [[Double]] {
        guard let index, let item = json["accessors"]?[index], let view = json["bufferViews"]?[item["bufferView"]?.int ?? -1], let count = item["count"]?.int,
              let offset = view["byteOffset"]?.int, let type = item["componentType"]?.int else { return [] }
        let width = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16][item["type"]?.string ?? ""] ?? 1
        return bytes.withUnsafeBytes { raw in
            (0..<count).map { row in
                (0..<width).map { column in
                    let i = row * width + column
                    switch type {
                    case 5126: return Double(raw.loadUnaligned(fromByteOffset: offset + i * 4, as: Float.self))
                    case 5125: return Double(raw.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self))
                    default: return Double(raw.loadUnaligned(fromByteOffset: offset + i * 2, as: UInt16.self))
                    }
                }
            }
        }
    }

    private static func exportGLTF(_ project: Project) throws {
        let file = try result("gltf", project, ["encoding": "binary", "scale": 8]).main
        let words = file.withUnsafeBytes { raw in [4, 8, 12].map { Int(raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) } }
        expect(file.prefix(4) == Data("glTF".utf8) && words[0] == 2 && words[1] == file.count, "cabecera glb")
        let json = try JSON.parse(Data(file[20..<20 + words[2]])), bytes = Data(file[(28 + words[2])...])
        expect(words[2] % 4 == 0 && file.count % 4 == 0 && json["buffers"]?[0]?["byteLength"]?.int == bytes.count, "bloques alineados")
        expect(json["bufferViews"]?.array?.allSatisfy { ($0["byteOffset"]?.int ?? 1) % 4 == 0 } == true, "vistas alineadas")
        expect(json["samplers"]?.array?.allSatisfy { $0["magFilter"]?.int == 9728 } == true, "píxeles sin suavizar")
        expect(json["animations"]?.array?.count == 3 && json["skins"]?.array?.count == 1, "animaciones y huesos")

        // Recorre la jerarquía del archivo y compara con las matrices del proyecto.
        let nodes = json["nodes"]?.array ?? [], world = project.worldMatrices()
        var matrices = [M4?](repeating: nil, count: nodes.count)
        func visit(_ index: Int, _ parent: M4) {
            let node = nodes[index], q = node["rotation"]?.doubles ?? [0, 0, 0, 1]
            matrices[index] = parent * M4(translation: node["translation"]?.v3 ?? .zero) * M4(rotation: Quat(ix: q[0], iy: q[1], iz: q[2], r: q[3]))
            for child in node["children"]?.doubles ?? [] { visit(Int(child), matrices[index]!) }
        }
        for root in json["scenes"]?[0]?["nodes"]?.doubles ?? [] { visit(Int(root), .identity) }
        for (index, node) in nodes.enumerated() {
            guard let name = node["name"]?.string, let source = project.nodes.values.first(where: { $0.name == name }), name != "caja",
                  let matrix = matrices[index], let original = world[source.id] else { continue }
            guard let skin = node["skin"]?.int else { near(matrix.translation * 8, original.translation, "posición de \(name)", tolerance: 1e-4); continue }
            // Con huesos, cada vértice en reposo tiene que quedar donde lo muestra el visor.
            let joints = (json["skins"]?[skin]?["joints"]?.doubles ?? []).map { matrices[Int($0)] ?? .identity }
            let binds = accessor(json, bytes, json["skins"]?[skin]?["inverseBindMatrices"]?.int).map { m in
                M4(columns: (V4(m[0], m[1], m[2], m[3]), V4(m[4], m[5], m[6], m[7]), V4(m[8], m[9], m[10], m[11]), V4(m[12], m[13], m[14], m[15])))
            }
            let points = source.mesh?.points.map(original.point) ?? []
            for primitive in json["meshes"]?[node["mesh"]?.int ?? -1]?["primitives"]?.array ?? [] {
                let p = accessor(json, bytes, primitive["attributes"]?["POSITION"]?.int), j = accessor(json, bytes, primitive["attributes"]?["JOINTS_0"]?.int)
                let w = accessor(json, bytes, primitive["attributes"]?["WEIGHTS_0"]?.int)
                expect(!p.isEmpty && p.count == j.count && w.allSatisfy { abs($0.reduce(0, +) - 1) < 1e-5 }, "pesos normalizados")
                for i in p.indices {
                    var moved = V3.zero
                    for k in 0..<4 { moved += (joints[Int(j[i][k])] * binds[Int(j[i][k])]).point(V3(p[i][0], p[i][1], p[i][2])) * w[i][k] }
                    expect(points.contains { ($0 - moved * 8).length < 1e-3 }, "vértice con huesos en reposo")
                }
            }
        }
        let linked = try result("gltf", project, ["embed_textures": false, "animations": false])
        expect(linked.extras.count == 3 && linked.extras.allSatisfy { Bitmap(data: $0.data) != nil }, "imágenes aparte")
        expect(try JSON.parse(linked.main)["animations"] == nil, "sin animaciones si no se piden")
        let bones = try JSON.parse(try result("gltf", project, ["armature": true, "merge_armature": true]).main)
        expect(bones["skins"]?.array?.count == 3, "los grupos como huesos")
    }

    private static func exportFBX(_ project: Project) throws {
        let binary = try result("fbx", project, ["embed_textures": true]).main
        /// Recorre los registros comprobando que cada desplazamiento cae justo donde termina.
        var counts: [String: Int] = [:]
        func walk(_ start: Int, _ end: Int) -> Bool {
            var offset = start
            while offset < end {
                let header = binary.withUnsafeBytes { raw in (0..<3).map { Int(raw.loadUnaligned(fromByteOffset: offset + $0 * 4, as: UInt32.self)) } }
                if header[0] == 0 { return offset + 13 == end }
                let name = Int(binary[offset + 12]), body = offset + 13 + name + header[2]
                counts[String(decoding: binary[(offset + 13)..<(offset + 13 + name)], as: UTF8.self), default: 0] += 1
                guard header[0] <= end, body <= header[0], body == header[0] || walk(body, header[0]) else { return false }
                offset = header[0]
            }
            return offset == end
        }
        // Al final van el registro nulo y el pie: firma, relleno, versión y marca.
        let footer = binary.range(of: Data([0xFA, 0xBC, 0xAB, 0x09, 0xD0, 0xC8, 0xD4, 0x66]))?.lowerBound ?? 0
        expect(walk(27, footer), "registros binarios bien encadenados")
        expect((binary.count - 16 - 120 - 4) % 16 == 0, "pie alineado")
        expect(counts["Geometry"] == 11 && counts["AnimationStack"] == 3 && counts["Video"] == 3 && counts["Content"] == 3, "objetos del FBX: \(counts)")
        let text = String(decoding: try result("fbx", project, ["encoding": "ascii"]).main, as: UTF8.self)
        expect(text.hasPrefix("; FBX 7.4.0 project file"), "cabecera de texto")
        expect(text.filter { $0 == "{" }.count == text.filter { $0 == "}" }.count, "llaves equilibradas")
        expect(text.components(separatedBy: "\n\t\tC: ").count + text.components(separatedBy: "\n\tC: ").count - 2 == counts["C"], "las mismas conexiones que en binario")
        expect(text.contains("Model::brazo &quot;izq&quot;/ñ"), "comillas en los nombres")
        expect(try result("fbx", project).extras.count == 3, "imágenes junto al FBX")
    }

    private static func exportOBJ(_ project: Project) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("blockpixel-obj-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exported = try result("obj", project), file = folder.appendingPathComponent("modelo.obj")
        try exported.main.write(to: file)
        for extra in exported.extras { try extra.data.write(to: folder.appendingPathComponent(extra.name)) }
        let scene = ExportScene(project, scale: nil), model = try OBJImport.load(file, scale: scene.scale)
        expect(model.textures.count == 3 && model.textures.allSatisfy { TextureStore.status(of: $0) == .saved }, "texturas del .mtl")
        let meshes = scene.items.filter { scene.meshes[$0.node.id] != nil }
        expect(model.nodes.map(\.name) == meshes.map(\.name), "un objeto por elemento")
        for (node, item) in zip(model.nodes, meshes) {
            guard let mesh = node.mesh, let original = scene.meshes[item.node.id] else { continue }
            expect(mesh.smooth == (item.name == "bola"), "suavizado de \(item.name)")
            guard item.name != "plano" else { continue }
            expect(mesh.faces.count == original.faces.count, "caras de \(item.name)")
            for (face, source) in zip(mesh.faces, original.faces) {
                let size = model.textures.first { $0.id == face.texture.id }?.uvSize ?? V2(16, 16)
                for corner in source.corners {
                    let point = item.world.point(original.points[original.corners[corner]]), uv = original.uvs[corner]
                    expect(face.vertices.indices.contains { (mesh.points[face.vertex($0)] - point).length < 1e-5 && simd_length(face.uv($0) / size - uv) < 1e-6 }, "esquina de \(item.name)")
                }
            }
        }
        // Índices negativos, polígono de cinco lados, cuadrilátero cóncavo y línea partida.
        let text = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0.5 1.5 0\nv 0 1 0\nf -5 -4 -3 \\\n-2 -1\no c\nv 0 0 0\nv 4 0 0\nv 1 1 0\nv 0 4 0\nf 6 7 8 9\n"
        try Data(text.utf8).write(to: file)
        let odd = try OBJImport.load(file, scale: 1)
        expect(odd.nodes.count == 2 && odd.nodes[0].mesh!.faces.count == 2, "divide el polígono")
        expect(odd.nodes.last?.mesh?.faces.first.map { [$0.vertex(0), $0.vertex(2)].contains(2) } == true, "corta el cuadrilátero por la esquina hundida")
        try Data("v 0 0 0\nf 1 2 3\n".utf8).write(to: file)
        expect((try? OBJImport.load(file)) == nil, "rechaza índices inexistentes")
    }

    private static func exportOthers(_ project: Project) throws {
        let scene = ExportScene(project, scale: 1), triangles = scene.meshes.values.flatMap(\.faces).reduce(0) { $0 + $1.corners.count - 2 }
        expect(try result("stl", project, ["encoding": "binary"]).main.count == 84 + 50 * triangles, "tamaño del STL")
        let text = String(decoding: try result("stl", project).main, as: UTF8.self)
        expect(text.components(separatedBy: "endfacet").count - 1 == triangles, "triángulos del STL")
        let collada = try result("collada", project)
        expect(XMLParser(data: collada.main).parse(), "XML válido")
        expect(collada.extras.count == 3 && String(decoding: collada.main, as: UTF8.self).components(separatedBy: "<animation_clip ").count == 4, "animaciones de Collada")
    }

    /// Nada de esto debería cerrar la aplicación ni producir un archivo ilegible.
    private static func exportOddProjects() throws {
        var odd = Project()
        odd.add(Node(.mesh, name: "sin caras"))
        var cube = Node(.cube, name: "a\"'/\\<&>\n\u{1}ñ")
        cube.cube!.to = cube.cube!.from
        for i in 0..<6 { cube.cube!.faces[i].texture = .id("no existe") }
        odd.add(cube)
        var broken = Node(.mesh, name: "")
        let v = (0..<3).map { broken.mesh!.addVertex(V3(Double($0), 0, 0)) }
        broken.mesh!.addFace(v)
        broken.mesh!.addFace([v[0], v[1]])
        broken.mesh!.faces.append(MeshFace(key: "x", vertices: [0, 1, 99]))
        odd.add(broken)
        odd.add(Node(.armature))
        odd.add(Node(.group))
        var animation = Animation()
        animation.animators = [Animator(id: "nadie"), Animator(id: cube.id)]
        odd.animations = [animation]
        for project in [Project(), odd] {
            for format in Exporters.all {
                for encoding in ["ascii", "binary"] {
                    let options: JSONObject = ["encoding": .string(encoding), "armature": true, "merge_armature": true, "scale": 0]
                    let file = try format.export(project, options, "x").main
                    expect(!file.isEmpty, "\(format.id) vacío")
                    if format.id == "collada" { expect(XMLParser(data: file).parse(), "XML con nombres raros") }
                    if format.id == "gltf", encoding == "ascii" {
                        expect(try JSON.parse(file).object?.pairs.allSatisfy { $0.value.array?.isEmpty != true } == true, "sin listas vacías")
                    }
                }
            }
        }
    }
}
