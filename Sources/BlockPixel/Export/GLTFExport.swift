import Foundation
import simd

/// glTF 2.0, como texto (.gltf) o en un solo archivo binario (.glb).
struct GLTFExport {
    static var format: ExportFormat {
        ExportFormat(id: "gltf", title: "glTF", options: [
            .encoding(ascii: "ASCII (glTF)", binary: tr("Binario (glb)", "Binary (glb)")), .scale(), .embedTextures(true),
            ExportOption(id: "armature", title: tl("codec.common.armature"), kind: .toggle, fallback: false),
            ExportOption(id: "merge_armature", title: tl("codec.common.merge_armature_mesh"), kind: .toggle, fallback: false,
                         isVisible: { !$0.all(.armature).isEmpty }),
            ExportOption(id: "animations", title: tl("codec.common.export_animations"), kind: .toggle, fallback: true),
        ], fileExtension: { $0["encoding"]?.string == "binary" ? "glb" : "gltf" }, export: { project, options, _ in
            var writer = GLTFExport(project, options)
            return writer.run()
        })
    }

    private enum Target: Int { case vertices = 34962, indices = 34963 }

    /// Malla con la matriz que la lleva al espacio donde se escribe y los huesos de cada punto.
    private struct Source {
        let mesh: ExportMesh
        var matrix = M4.identity
        var influences: [[ExportScene.Influence]]?
    }

    private struct VertexKey: Hashable {
        let point: Int
        let uv: V2
        let normal: V3
    }

    private let scene: ExportScene
    private let isBinary: Bool
    private let embeds: Bool
    private let groupsAsBones: Bool
    private let mergesArmature: Bool
    private let withAnimations: Bool

    private var buffer = Data()
    private var lists: [String: [JSON]] = [:]
    private var nodes: [JSONObject] = []
    private var children: [Int: [Int]] = [:]
    private var roots: [Int] = []
    private var nodeIndex: [NodeID: Int] = [:]
    private var materialIndex: [Int: Int] = [:]
    private var extras: [ExportFile] = []

    private init(_ project: Project, _ options: JSONObject) {
        groupsAsBones = options["armature"]?.bool ?? false
        scene = ExportScene(project, scale: options["scale"]?.double, keepGroups: groupsAsBones)
        isBinary = options["encoding"]?.string == "binary"
        embeds = options["embed_textures"]?.bool ?? true
        mergesArmature = options["merge_armature"]?.bool ?? false
        withAnimations = options["animations"]?.bool ?? true
    }

    private mutating func run() -> ExportResult {
        addNodes()
        if withAnimations { for clip in scene.clips(for: .quaternions) { addAnimation(clip) } }

        var root: JSONObject = ["asset": ["version": "2.0", "generator": .string(Exporters.credit)], "scene": 0]
        // La especificación no admite listas vacías.
        var sceneObject: JSONObject = ["name": .string(scene.project.name)]
        if !roots.isEmpty { sceneObject["nodes"] = .array(roots.map { JSON($0) }) }
        root["scenes"] = [.object(sceneObject)]
        for (i, list) in children { nodes[i]["children"] = .array(list.map { JSON($0) }) }
        if !nodes.isEmpty { root["nodes"] = .array(nodes.map(JSON.object)) }
        for key in ["meshes", "materials", "textures", "images", "samplers", "skins", "animations", "accessors", "bufferViews"] {
            if let list = lists[key] { root[key] = .array(list) }
        }
        pad(&buffer, 0)
        if !buffer.isEmpty {
            var entry: JSONObject = ["byteLength": JSON(buffer.count)]
            if !isBinary { entry["uri"] = .string("data:application/octet-stream;base64," + buffer.base64EncodedString()) }
            root["buffers"] = [.object(entry)]
        }
        // El .gltf de texto sale legible, salvo que se pida compacto.
        var text = JSON.object(root).data(indent: isBinary || Settings.shared.bool("minifiedout") ? nil : "\t")
        guard isBinary else { return ExportResult(main: text, extras: extras) }

        pad(&text, 0x20)
        var file = Data("glTF".utf8)
        let total = 12 + 8 + text.count + (buffer.isEmpty ? 0 : 8 + buffer.count)
        file.append(little: UInt32(2))
        file.append(little: UInt32(total))
        for (chunk, kind) in [(text, "JSON"), (buffer, "BIN\0")] where !chunk.isEmpty {
            file.append(little: UInt32(chunk.count))
            file.append(contentsOf: Array(kind.utf8))
            file.append(chunk)
        }
        return ExportResult(main: file, extras: extras)
    }

    // MARK: Buffer

    private func pad(_ data: inout Data, _ byte: UInt8) { while data.count % 4 != 0 { data.append(byte) } }

    private mutating func add(_ list: String, _ value: JSON) -> Int {
        lists[list, default: []].append(value)
        return lists[list]!.count - 1
    }

    private mutating func addView(_ data: Data, _ target: Target?) -> Int {
        pad(&buffer, 0)
        var view: JSONObject = ["buffer": 0, "byteOffset": JSON(buffer.count), "byteLength": JSON(data.count)]
        if let target { view["target"] = JSON(target.rawValue) }
        buffer.append(data)
        return add("bufferViews", .object(view))
    }

    /// `width` son las componentes por elemento; `bounds` agrega el mínimo y el máximo.
    private mutating func addFloats(_ values: [Float], width: Int, target: Target? = nil, bounds: Bool = false) -> Int {
        var data = Data(capacity: values.count * 4)
        for value in values { data.append(little: value.bitPattern) }
        let type = [1: "SCALAR", 2: "VEC2", 3: "VEC3", 4: "VEC4", 16: "MAT4"][width] ?? "SCALAR"
        var accessor: JSONObject = ["bufferView": JSON(addView(data, target)), "componentType": 5126, "count": JSON(values.count / width), "type": .string(type)]
        if bounds {
            var low = [Float](repeating: .infinity, count: width), high = [Float](repeating: -.infinity, count: width)
            for (i, value) in values.enumerated() { low[i % width] = min(low[i % width], value); high[i % width] = max(high[i % width], value) }
            accessor["min"] = JSON(low.map(Double.init))
            accessor["max"] = JSON(high.map(Double.init))
        }
        return add("accessors", .object(accessor))
    }

    private mutating func addIntegers(_ values: [Int], width: Int, target: Target) -> Int {
        // 65535 es el valor reservado para reiniciar primitivas.
        let isShort = (values.max() ?? 0) < 65535
        var data = Data(capacity: values.count * 4)
        for value in values { if isShort { data.append(little: UInt16(value)) } else { data.append(little: UInt32(value)) } }
        return add("accessors", ["bufferView": JSON(addView(data, target)), "componentType": isShort ? 5123 : 5125,
                                 "count": JSON(values.count / width), "type": width == 4 ? "VEC4" : "SCALAR"])
    }

    // MARK: Materiales

    private mutating func addMaterial(_ index: Int) -> Int {
        if let known = materialIndex[index] { return known }
        let material = scene.materials[index]
        var surface: JSONObject = [:]
        if let image = material.image, let texture = material.texture {
            var source: JSONObject = ["name": .string(material.name)]
            if !embeds {
                source["uri"] = .string(image.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? image.name)
                extras.append(image)
            } else if isBinary {
                source["bufferView"] = JSON(addView(image.data, nil))
                source["mimeType"] = "image/png"
            } else {
                source["uri"] = .string("data:image/png;base64," + image.data.base64EncodedString())
                source["mimeType"] = "image/png"
            }
            let wrap: JSON = texture.wrap == .repeat ? 10497 : 33071
            let entry: JSON = ["sampler": JSON(add("samplers", ["magFilter": 9728, "minFilter": 9728, "wrapS": wrap, "wrapT": wrap])),
                               "source": JSON(add("images", .object(source))), "name": .string(material.name)]
            surface["baseColorTexture"] = ["index": JSON(add("textures", entry))]
        }
        surface["metallicFactor"] = 0
        surface["roughnessFactor"] = 1
        var object: JSONObject = ["name": .string(material.name), "pbrMetallicRoughness": .object(surface)]
        switch material.alpha {
        case .opaque: break
        case .mask: object["alphaMode"] = "MASK"; object["alphaCutoff"] = 0.5
        case .blend: object["alphaMode"] = "BLEND"
        }
        if material.isDoubleSided { object["doubleSided"] = true }
        let result = add("materials", .object(object))
        materialIndex[index] = result
        return result
    }

    // MARK: Mallas

    /// Escribe las fuentes como una malla con una primitiva por material.
    private mutating func addMesh(_ name: String, _ sources: [Source]) -> Int? {
        var order: [Int] = []
        for source in sources { for material in source.mesh.materials where !order.contains(material) { order.append(material) } }
        guard !order.isEmpty else { return nil }
        let isSkinned = sources.contains { $0.influences != nil }
        var primitives: [JSON] = []
        for material in order {
            var positions: [Float] = [], normals: [Float] = [], uvs: [Float] = [], joints: [Int] = [], weights: [Float] = [], indices: [Int] = []
            var count = 0
            for source in sources {
                var known: [VertexKey: Int] = [:]
                let normalMatrix = source.matrix.normalMatrix, mesh = source.mesh
                for face in mesh.faces where face.material == material {
                    for corner in ExportMesh.triangles(face.corners) {
                        let key = VertexKey(point: mesh.corners[corner], uv: mesh.uvs[corner], normal: mesh.normals[corner])
                        if let index = known[key] { indices.append(index); continue }
                        known[key] = count
                        indices.append(count)
                        count += 1
                        let p = source.matrix.point(mesh.points[key.point]) / scene.scale, n = normalMatrix.direction(key.normal).normalizedOrZero
                        positions += [Float(p.x), Float(p.y), Float(p.z)]
                        normals += [Float(n.x), Float(n.y), Float(n.z)]
                        uvs += [Float(key.uv.x), Float(key.uv.y)]
                        if let influences = source.influences?[key.point] {
                            for slot in 0..<4 {
                                joints.append(slot < influences.count ? influences[slot].bone : 0)
                                weights.append(slot < influences.count ? Float(influences[slot].weight) : 0)
                            }
                        }
                    }
                }
            }
            var attributes: JSONObject = ["POSITION": JSON(addFloats(positions, width: 3, target: .vertices, bounds: true)),
                                          "NORMAL": JSON(addFloats(normals, width: 3, target: .vertices)),
                                          "TEXCOORD_0": JSON(addFloats(uvs, width: 2, target: .vertices))]
            if isSkinned {
                attributes["JOINTS_0"] = JSON(addIntegers(joints, width: 4, target: .vertices))
                attributes["WEIGHTS_0"] = JSON(addFloats(weights, width: 4, target: .vertices))
            }
            primitives.append(["attributes": .object(attributes), "indices": JSON(addIntegers(indices, width: 1, target: .indices)), "material": JSON(addMaterial(material))])
        }
        return add("meshes", ["name": .string(name), "primitives": .array(primitives)])
    }

    // MARK: Nodos

    private mutating func addNode(_ object: JSONObject, parent: Int?) -> Int {
        nodes.append(object)
        let index = nodes.count - 1
        if let parent { children[parent, default: []].append(index) } else { roots.append(index) }
        return index
    }

    private mutating func addNodes() {
        // Elementos que van dentro de una malla con huesos y no como nodo propio.
        var absorbed = Set<NodeID>()
        var boneRoots: [(item: ExportScene.Item, elements: [ExportScene.Item])] = []
        if groupsAsBones {
            for item in scene.items where item.parent == nil && item.node.kind == .group {
                let elements = scene.subtree(item.node.id).filter { element in
                    scene.meshes[element.node.id] != nil && element.parent.flatMap { scene[$0]?.node.kind } == .group
                }
                boneRoots.append((item, elements))
                absorbed.formUnion(elements.map(\.node.id))
            }
        }
        for skin in scene.skins { absorbed.formUnion(skin.meshes) }

        // Cada esqueleto lleva un nodo propio que lo contiene: si el hueso principal quedara en la raíz de la
        // escena, Blender tomaría la escena entera como esqueleto.
        var containers: [NodeID: Int] = [:]
        for (item, elements) in boneRoots where !elements.isEmpty { containers[item.node.id] = addNode(["name": .string(item.name)], parent: nil) }

        for item in scene.items where !absorbed.contains(item.node.id) {
            var object: JSONObject = ["name": .string(item.name)]
            if item.position != .zero { object["translation"] = JSON(item.position / scene.scale) }
            if item.rotation != .zero { object["rotation"] = GLTFExport.json(Quat(eulerZYX: item.rotation)) }
            if let mesh = scene.meshes[item.node.id], let index = addMesh(item.name, [Source(mesh: mesh)]) { object["mesh"] = JSON(index) }
            nodeIndex[item.node.id] = addNode(object, parent: containers[item.node.id] ?? item.parent.flatMap { nodeIndex[$0] })
        }

        for (item, elements) in boneRoots {
            guard let container = containers[item.node.id] else { continue }
            let bones = scene.subtree(item.node.id).filter { $0.node.kind == .group }
            let slot = Dictionary(uniqueKeysWithValues: bones.enumerated().map { ($1.node.id, $0) })
            let sources = elements.compactMap { element -> Source? in
                guard let mesh = scene.meshes[element.node.id], let bone = element.parent.flatMap({ slot[$0] }) else { return nil }
                return Source(mesh: mesh, matrix: element.world, influences: Array(repeating: [(bone, 1)], count: mesh.points.count))
            }
            let joints = bones.compactMap { bone in nodeIndex[bone.node.id].map { ($0, bone.world.inverse) } }
            addSkinnedNode(item.name, sources, skin: addSkin(item.name, joints, root: container), parent: container)
        }

        for skin in scene.skins {
            guard let armature = scene[skin.armature], let parent = nodeIndex[skin.armature] else { continue }
            let joints = skin.bones.compactMap { bone in nodeIndex[bone].map { ($0, (scene[bone]?.world ?? .identity).inverse * armature.world) } }
            let index = addSkin(armature.name, joints, root: parent)
            let sources = skin.meshes.compactMap { id -> (name: String, source: Source)? in
                guard let mesh = scene.meshes[id], let item = scene[id] else { return nil }
                return (item.name, Source(mesh: mesh, matrix: .trs(item.position, item.rotation), influences: scene.influences[id]))
            }
            if mergesArmature {
                addSkinnedNode(armature.name, sources.map(\.source), skin: index, parent: parent)
            } else {
                for (name, source) in sources { addSkinnedNode(name, [source], skin: index, parent: parent) }
            }
        }
    }

    private mutating func addSkinnedNode(_ name: String, _ sources: [Source], skin: Int, parent: Int) {
        guard let mesh = addMesh(name, sources) else { return }
        _ = addNode(["name": .string(name), "mesh": JSON(mesh), "skin": JSON(skin)], parent: parent)
    }

    private mutating func addSkin(_ name: String, _ joints: [(node: Int, inverseBind: M4)], root: Int) -> Int {
        var values: [Float] = []
        for joint in joints {
            var matrix = joint.inverseBind
            matrix.columns.3 = V4(matrix.translation / scene.scale, 1)
            for column in 0..<4 { for row in 0..<4 { values.append(Float(matrix[column][row])) } }
        }
        return add("skins", ["name": .string(name), "inverseBindMatrices": JSON(addFloats(values, width: 16)),
                             "joints": .array(joints.map { JSON($0.node) }), "skeleton": JSON(root)])
    }

    // MARK: Animaciones

    private mutating func addAnimation(_ clip: ExportClip) {
        var inputs: [[Double]: Int] = [:], samplers: [JSON] = [], channels: [JSON] = []
        for track in clip.tracks {
            guard let node = nodeIndex[track.node] else { continue }
            let input = inputs[track.times] ?? addFloats(track.times.map(Float.init), width: 1, bounds: true)
            inputs[track.times] = input
            let output: Int, path: String
            switch track.channel {
            case .rotation:
                path = "rotation"
                output = addFloats(track.quaternions.flatMap { [Float($0.imag.x), Float($0.imag.y), Float($0.imag.z), Float($0.real)] }, width: 4)
            default:
                path = track.channel == .position ? "translation" : "scale"
                let factor = track.channel == .position ? 1 / scene.scale : 1
                output = addFloats(track.values.flatMap { [Float($0.x * factor), Float($0.y * factor), Float($0.z * factor)] }, width: 3)
            }
            samplers.append(["input": JSON(input), "output": JSON(output), "interpolation": track.isStep ? "STEP" : "LINEAR"])
            channels.append(["sampler": JSON(samplers.count - 1), "target": ["node": JSON(node), "path": .string(path)]])
        }
        guard !channels.isEmpty else { return }
        _ = add("animations", ["name": .string(clip.name), "channels": .array(channels), "samplers": .array(samplers)])
    }

    private static func json(_ q: Quat) -> JSON { JSON([q.imag.x, q.imag.y, q.imag.z, q.real]) }
}

extension Data {
    mutating func append<T: FixedWidthInteger>(little value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
