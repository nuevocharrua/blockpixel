import Foundation
import simd

/// Etiqueta XML con texto o con hijos.
private struct Tag {
    let name: String
    let attributes: [(String, String)]
    var text: String?
    var children: [Tag]

    init(_ name: String, _ attributes: [(String, String)] = [], text: String? = nil, _ children: [Tag] = []) {
        (self.name, self.attributes, self.text, self.children) = (name, attributes, text, children)
    }

    static func escaped(_ text: String) -> String {
        // XML 1.0 no admite caracteres de control ni escapados.
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    func write(to output: inout String, level: Int = 0) {
        let indent = String(repeating: "  ", count: level)
        output += "\(indent)<\(name)" + attributes.map { " \($0)=\"\(Tag.escaped($1))\"" }.joined()
        if let text {
            output += ">\(Tag.escaped(text))</\(name)>\n"
        } else if children.isEmpty {
            output += "/>\n"
        } else {
            output += ">\n"
            for child in children { child.write(to: &output, level: level + 1) }
            output += "\(indent)</\(name)>\n"
        }
    }
}

/// Collada 1.4.1 con jerarquía, huesos y animaciones; las imágenes van aparte.
struct ColladaExport {
    static var format: ExportFormat {
        ExportFormat(id: "collada", title: "Collada (dae)", fileExtension: { _ in "dae" }, export: { project, _, _ in
            let writer = ColladaExport(scene: ExportScene(project, scale: nil))
            return ExportResult(main: writer.document(), extras: writer.scene.images)
        })
    }

    private let scene: ExportScene

    // MARK: Piezas

    /// Un identificador XML no puede empezar con un número, y los uuid sí.
    private func id(_ node: NodeID) -> String {
        "n-" + String(node.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" })
    }

    private func list(_ values: [Double]) -> String { values.map { JSON.format(roundTo($0, 6)) }.joined(separator: " ") }
    private func list(_ value: V3) -> String { list([value.x, value.y, value.z]) }

    /// Matriz por filas, como la espera Collada, con la posición en metros.
    private func list(_ matrix: M4) -> String {
        var matrix = matrix
        matrix.columns.3 = V4(matrix.translation / scene.scale, 1)
        return list((0..<16).map { matrix[$0 % 4][$0 / 4] })
    }

    private func source(_ id: String, _ values: [Double], _ parameters: [String]) -> Tag {
        source(id, Tag("float_array", [("id", "\(id)-array"), ("count", "\(values.count)")], text: list(values)),
               count: values.count / parameters.count, parameters.count, parameters, "float")
    }

    private func source(_ id: String, names: [String], _ parameter: String) -> Tag {
        source(id, Tag("Name_array", [("id", "\(id)-array"), ("count", "\(names.count)")], text: names.joined(separator: " ")), count: names.count, 1, [parameter], "name")
    }

    private func source(_ id: String, _ array: Tag, count: Int, _ width: Int, _ parameters: [String], _ type: String) -> Tag {
        Tag("source", [("id", id)], [array, Tag("technique_common", [], [
            Tag("accessor", [("source", "#\(id)-array"), ("count", "\(count)"), ("stride", "\(width)")], parameters.map { Tag("param", [("name", $0), ("type", type)]) }),
        ])])
    }

    private func input(_ semantic: String, _ source: String, offset: Int? = nil, set: Int? = nil) -> Tag {
        var attributes = [("semantic", semantic), ("source", "#\(source)")]
        if let offset { attributes.append(("offset", "\(offset)")) }
        if let set { attributes.append(("set", "\(set)")) }
        return Tag("input", attributes)
    }

    // MARK: Documento

    private func document() -> Data {
        let date = ISO8601DateFormatter().string(from: Date())
        let animations = animations(), controllers = scene.skins.flatMap(controllers)
        var nodes = scene.items.filter { $0.parent == nil }.map(node)
        // Blender no gira al eje Z los nodos animados ni los que acompañan a un esqueleto: el archivo ya va con
        // Z hacia arriba y un nodo que lo contiene todo.
        let isUpright = !animations.isEmpty || !controllers.isEmpty
        if isUpright { nodes = [Tag("node", [("id", "root"), ("name", "root"), ("type", "NODE")], [Tag("rotate", [("sid", "rotationX")], text: "1 0 0 90")] + nodes)] }
        var libraries = [
            Tag("asset", [], [
                Tag("contributor", [], [Tag("authoring_tool", text: Exporters.credit)]), Tag("created", text: date), Tag("modified", text: date),
                Tag("unit", [("name", "meter"), ("meter", "1")]), Tag("up_axis", text: isUpright ? "Z_UP" : "Y_UP"),
            ]),
            Tag("library_images", [], images), Tag("library_effects", [], effects), Tag("library_materials", [], materials),
            Tag("library_geometries", [], scene.items.compactMap { item in scene.meshes[item.node.id].map { geometry($0, id(item.node.id), item.name) } }),
            Tag("library_controllers", [], controllers),
        ] + animations
        libraries.append(Tag("library_visual_scenes", [], [
            Tag("visual_scene", [("id", "Scene"), ("name", "Scene")], nodes),
        ]))
        // Una biblioteca vacía no es válida.
        libraries.removeAll { $0.text == nil && $0.children.isEmpty }
        libraries.append(Tag("scene", [], [Tag("instance_visual_scene", [("url", "#Scene")])]))
        var output = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        Tag("COLLADA", [("xmlns", "http://www.collada.org/2005/11/COLLADASchema"), ("version", "1.4.1")], libraries).write(to: &output)
        return Data(output.utf8)
    }

    private var images: [Tag] {
        scene.materials.enumerated().filter { $1.texture != nil }.map { i, material in
            Tag("image", [("id", "image\(i)"), ("name", material.name)], [
                Tag("init_from", text: material.fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? material.fileName),
            ])
        }
    }

    private var effects: [Tag] {
        scene.materials.enumerated().map { i, material in
            func color(_ name: String, _ value: String) -> Tag { Tag(name, [], [Tag("color", text: value)]) }
            let texture = Tag("texture", [("texture", "image\(i)-sampler"), ("texcoord", "UVMap")])
            var parameters: [Tag] = []
            if let image = material.texture {
                let wrap = image.wrap == .repeat ? "WRAP" : "CLAMP"
                parameters = [
                    Tag("newparam", [("sid", "image\(i)-surface")], [Tag("surface", [("type", "2D")], [Tag("init_from", text: "image\(i)")])]),
                    Tag("newparam", [("sid", "image\(i)-sampler")], [Tag("sampler2D", [], [
                        Tag("source", text: "image\(i)-surface"), Tag("wrap_s", text: wrap), Tag("wrap_t", text: wrap), Tag("minfilter", text: "NEAREST"), Tag("magfilter", text: "NEAREST"),
                    ])]),
                ]
            }
            var shading = [color("emission", "0 0 0 1"), material.texture == nil ? color("diffuse", "1 1 1 1") : Tag("diffuse", [], [texture])]
            if material.alpha != .opaque { shading.append(Tag("transparent", [("opaque", "A_ONE")], [texture])) }
            return Tag("effect", [("id", "material\(i)-effect")], [
                Tag("profile_COMMON", [], parameters + [Tag("technique", [("sid", "common")], [Tag("lambert", [], shading)])]),
            ])
        }
    }

    private var materials: [Tag] {
        scene.materials.enumerated().map { i, material in
            Tag("material", [("id", "material\(i)"), ("name", material.name)], [Tag("instance_effect", [("url", "#material\(i)-effect")])])
        }
    }

    private func geometry(_ mesh: ExportMesh, _ id: String, _ name: String) -> Tag {
        let base = "\(id)-mesh"
        var content = [
            source("\(base)-positions", mesh.points.flatMap { [$0.x, $0.y, $0.z] }.map { $0 / scene.scale }, ["X", "Y", "Z"]),
            source("\(base)-normals", mesh.normals.flatMap { [$0.x, $0.y, $0.z] }, ["X", "Y", "Z"]),
            source("\(base)-map", mesh.uvs.flatMap { [$0.x, 1 - $0.y] }, ["S", "T"]),
            Tag("vertices", [("id", "\(base)-vertices")], [input("POSITION", "\(base)-positions")]),
        ]
        for material in mesh.materials {
            let faces = mesh.faces.filter { $0.material == material }
            content.append(Tag("polylist", [("material", "material\(material)"), ("count", "\(faces.count)")], [
                input("VERTEX", "\(base)-vertices", offset: 0), input("NORMAL", "\(base)-normals", offset: 1), input("TEXCOORD", "\(base)-map", offset: 2, set: 0),
                Tag("vcount", text: faces.map { "\($0.corners.count)" }.joined(separator: " ")),
                Tag("p", text: faces.flatMap(\.corners).map { "\(mesh.corners[$0]) \($0) \($0)" }.joined(separator: " ")),
            ]))
        }
        return Tag("geometry", [("id", base), ("name", name)], [Tag("mesh", [], content)])
    }

    // MARK: Nodos

    private func node(_ item: ExportScene.Item) -> Tag {
        let id = id(item.node.id), isBone = item.node.kind == .armatureBone
        // Los huesos van con una sola matriz: Blender lee mal su animación si está separada en posición, giro y escala.
        var tag = Tag("node", [("id", id), ("name", item.name), ("sid", id), ("type", isBone ? "JOINT" : "NODE")], isBone ? [
            Tag("matrix", [("sid", "transform")], text: list(.trs(item.position, item.rotation))),
        ] : [
            Tag("translate", [("sid", "location")], text: list(item.position / scene.scale)),
            Tag("rotate", [("sid", "rotationZ")], text: "0 0 1 \(list([item.rotation.z]))"),
            Tag("rotate", [("sid", "rotationY")], text: "0 1 0 \(list([item.rotation.y]))"),
            Tag("rotate", [("sid", "rotationX")], text: "1 0 0 \(list([item.rotation.x]))"),
            Tag("scale", [("sid", "scale")], text: "1 1 1"),
        ])
        if let mesh = scene.meshes[item.node.id] {
            let materials = Tag("bind_material", [], [Tag("technique_common", [], mesh.materials.map { i in
                Tag("instance_material", [("symbol", "material\(i)"), ("target", "#material\(i)")], [
                    Tag("bind_vertex_input", [("semantic", "UVMap"), ("input_semantic", "TEXCOORD"), ("input_set", "0")]),
                ])
            })])
            if let armature = item.parent, scene.influences[item.node.id] != nil {
                let roots = scene[armature]?.children.filter { scene[$0]?.node.kind == .armatureBone } ?? []
                tag.children.append(Tag("instance_controller", [("url", "#\(id)-skin")], roots.map { Tag("skeleton", text: "#\(self.id($0))") } + [materials]))
            } else {
                tag.children.append(Tag("instance_geometry", [("url", "#\(id)-mesh"), ("name", item.name)], [materials]))
            }
        }
        tag.children += item.children.compactMap { scene[$0] }.map(node)
        return tag
    }

    private func controllers(_ skin: ExportScene.Skin) -> [Tag] {
        skin.meshes.compactMap { mesh in
            guard let item = scene[mesh], let influences = scene.influences[mesh] else { return nil }
            let base = "\(id(mesh))-skin"
            var weights: [Double] = [], pairs: [String] = []
            for influence in influences.joined() {
                pairs.append("\(influence.bone) \(weights.count)")
                weights.append(influence.weight)
            }
            let binds = skin.bones.map { (scene[$0]?.world ?? .identity).inverse }
            return Tag("controller", [("id", base), ("name", item.name)], [Tag("skin", [("source", "#\(id(mesh))-mesh")], [
                Tag("bind_shape_matrix", text: list(item.world)),
                source("\(base)-joints", names: skin.bones.map(id), "JOINT"),
                source("\(base)-binds", Tag("float_array", [("id", "\(base)-binds-array"), ("count", "\(binds.count * 16)")], text: binds.map(list).joined(separator: " ")),
                       count: binds.count, 16, ["TRANSFORM"], "float4x4"),
                source("\(base)-weights", weights, ["WEIGHT"]),
                Tag("joints", [], [input("JOINT", "\(base)-joints"), input("INV_BIND_MATRIX", "\(base)-binds")]),
                Tag("vertex_weights", [("count", "\(influences.count)")], [
                    input("JOINT", "\(base)-joints", offset: 0), input("WEIGHT", "\(base)-weights", offset: 1),
                    Tag("vcount", text: influences.map { "\($0.count)" }.joined(separator: " ")), Tag("v", text: pairs.joined(separator: " ")),
                ]),
            ])])
        }
    }

    // MARK: Animaciones

    /// Collada tiene una sola línea de tiempo: las animaciones van una tras otra y cada `animation_clip` marca su tramo.
    private func animations() -> [Tag] {
        let clips = scene.clips(for: .angles)
        guard !clips.isEmpty else { return [] }
        // Todas las animaciones traen los mismos canales en el mismo orden.
        var joined = clips[0].tracks.map { ExportTrack(node: $0.node, channel: $0.channel) }, marks: [Tag] = [], offset = 0.0
        for (i, clip) in clips.enumerated() {
            for (slot, track) in clip.tracks.enumerated() {
                for (time, value) in zip(track.times, track.values) { joined[slot].add(offset + time, value) }
            }
            marks.append(Tag("animation_clip", [("id", "clip\(i)"), ("name", clip.name), ("start", list([offset])), ("end", list([offset + clip.duration]))],
                             [Tag("instance_animation", [("url", "#animations")])]))
            offset += clip.duration + 0.01
        }
        let isBone = { (track: ExportTrack) in scene[track.node]?.node.kind == .armatureBone }
        let loose = joined.filter { !isBone($0) }, bones = Dictionary(grouping: joined.filter(isBone), by: \.node)
        var tags: [Tag] = []
        for track in loose {
            let base = "animation\(tags.count)", name = "\(scene[track.node]?.name ?? "")_\(track.channel.rawValue)"
            if track.channel == .rotation {
                tags.append(animation(base, name, track.node, track.times, ["X", "Y", "Z"].enumerated().map { axis, letter in
                    (letter, source("\(base)\(letter)-output", track.values.map { $0[axis] }, ["ANGLE"]), "rotation\(letter).ANGLE")
                }))
            } else {
                let factor = track.channel == .position ? 1 / scene.scale : 1
                let output = source("\(base)-output", track.values.flatMap { [$0.x * factor, $0.y * factor, $0.z * factor] }, ["X", "Y", "Z"])
                tags.append(animation(base, name, track.node, track.times, [("", output, track.channel == .position ? "location" : "scale")]))
            }
        }
        for item in scene.items {
            guard let tracks = bones[item.node.id] else { continue }
            let base = "animation\(tags.count)", times = Set(tracks.flatMap(\.times)).sorted()
            let matrices = times.map { time -> String in
                func value(_ channel: Channel) -> V3? { tracks.first { $0.channel == channel }?.value(at: time) }
                return list(.trs(value(.position) ?? item.position, value(.rotation) ?? item.rotation, value(.scale) ?? V3(1, 1, 1)))
            }
            let array = Tag("float_array", [("id", "\(base)-output-array"), ("count", "\(times.count * 16)")], text: matrices.joined(separator: " "))
            tags.append(animation(base, "\(item.name)_transform", item.node.id, times,
                                  [("", source("\(base)-output", array, count: times.count, 16, ["TRANSFORM"], "float4x4"), "transform")]))
        }
        return [Tag("library_animations", [], [Tag("animation", [("id", "animations")], tags)]), Tag("library_animation_clips", [], marks)]
    }

    /// Una animación con un canal por salida: sufijo de los identificadores, valores y propiedad del nodo.
    private func animation(_ base: String, _ name: String, _ node: NodeID, _ times: [Double], _ outputs: [(suffix: String, output: Tag, target: String)]) -> Tag {
        let samplers = outputs.map { suffix, _, _ in
            Tag("sampler", [("id", "\(base)\(suffix)-sampler")], [
                input("INPUT", "\(base)-input"), input("OUTPUT", "\(base)\(suffix)-output"), input("INTERPOLATION", "\(base)-interpolation"),
            ])
        }
        let channels = outputs.map { suffix, _, target in Tag("channel", [("source", "#\(base)\(suffix)-sampler"), ("target", "\(id(node))/\(target)")]) }
        return Tag("animation", [("id", base), ("name", name)], [
            source("\(base)-input", times, ["TIME"]), source("\(base)-interpolation", names: Array(repeating: "LINEAR", count: times.count), "INTERPOLATION"),
        ] + outputs.map(\.output) + samplers + channels)
    }
}
