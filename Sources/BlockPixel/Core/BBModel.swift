import Foundation

/// Lectura y escritura de .bbmodel (formato 5.0, Generic Model).
enum BBModel {
    static let formatVersion = "5.0"

    enum LoadError: LocalizedError {
        case notAModel, tooNew(String), compressed

        var errorDescription: String? {
            switch self {
            case .notAModel: return tr("El archivo no es un modelo de Blockbench.", "The file is not a Blockbench model.")
            case .tooNew(let version): return tr("El archivo usa el formato \(version), más nuevo que el que BlockPixel conoce (\(formatVersion)).", "The file uses format \(version), newer than the one BlockPixel knows (\(formatVersion)).")
            case .compressed: return tr("El archivo está comprimido. Ábrelo en Blockbench y guárdalo sin comprimir.", "The file is compressed. Open it in Blockbench and save it uncompressed.")
            }
        }
    }

    // MARK: Leer

    /// `folder` es la carpeta del archivo, para resolver las texturas con ruta relativa.
    static func load(_ data: Data, folder: URL? = nil) throws -> Project {
        if data.prefix(4) == Data("<lz>".utf8) { throw LoadError.compressed }
        guard let model = try JSON.parse(data).object, let meta = model["meta"]?.object else { throw LoadError.notAModel }
        let version = meta["format_version"]?.string ?? meta["format"]?.string ?? "3.2"
        if compare(version, formatVersion) > 0 { throw LoadError.tooNew(version) }
        let format = meta["model_format"]?.string ?? (meta["bone_rig"]?.bool == true ? "bedrock_old" : "java_block")

        var project = Project()
        project.name = model["name"]?.string ?? project.name
        project.boxUV = meta["box_uv"]?.bool ?? (format != "free" && format != "java_block")
        project.textureWidth = model["resolution"]?["width"]?.double ?? 16
        project.textureHeight = model["resolution"]?["height"]?.double ?? 16

        for item in model["texture_groups"]?.array ?? [] { project.textureGroups.append(textureGroup(item)) }
        for item in model["textures"]?.array ?? [] {
            project.textures.append(texture(item, project: project, folder: folder, isBackup: meta["backup"]?.bool == true))
        }

        let ids = project.textures.map(\.id)
        var loaded: [NodeID: Node] = [:]
        var order: [NodeID] = []
        func register(_ node: Node) {
            if loaded.updateValue(node, forKey: node.id) == nil { order.append(node.id) }
        }
        for item in model["elements"]?.array ?? model["cubes"]?.array ?? [] {
            if let node = element(item, textures: ids, version: version, projectBoxUV: project.boxUV) { register(node) }
        }
        for item in model["groups"]?.array ?? [] { register(group(item)) }

        // El árbol trae la jerarquía. Los archivos antiguos guardan los grupos dentro de él.
        var placed = Set<NodeID>()
        func place(_ list: [JSON], parent: NodeID?) {
            for item in list {
                if let id = item.string {
                    guard let node = loaded[id], placed.insert(id).inserted else { continue }
                    project.add(node, parent: parent)
                } else if let object = item.object {
                    let id = object["uuid"]?.string ?? newUUID()
                    if loaded[id] == nil || (object["name"] != nil && loaded[id]!.kind == .group) {
                        guard object["name"] != nil else { continue }
                        var legacy = group(item)
                        if compare(version, "3.2") < 0 { legacy.rotation.z *= -1 }
                        if legacy.id != id { legacy = copy(legacy, id: id) }
                        register(legacy)
                    }
                    guard var node = loaded[id], placed.insert(id).inserted else { continue }
                    node.isOpen = object["isOpen"]?.bool ?? node.isOpen
                    project.add(node, parent: parent)
                    place(object["children"]?.array ?? object["content"]?.array ?? [], parent: id)
                }
            }
        }
        place(model["outliner"]?.array ?? [], parent: nil)
        for id in order where !placed.contains(id) { project.add(loaded[id]!) }

        upgradeWeights(&project)
        if format == "java_block" { recenter(&project) }

        for item in model["animations"]?.array ?? [] { project.animations.append(animation(item, version: version, project: project)) }
        for item in model["collections"]?.array ?? [] { project.collections.append(collection(item)) }
        for item in model["reference_images"]?.array ?? [] { project.references.append(reference(item)) }
        for (codec, options) in model["export_options"]?.object?.pairs ?? [] {
            if let options = options.object { project.exportOptions[codec] = options }
        }

        project.extra = rest(model, except: [
            "meta", "name", "resolution", "elements", "cubes", "groups", "outliner", "textures", "texture_groups", "animations",
            "collections", "reference_images", "export_options", "history", "history_index", "editor_state", "display",
        ])
        return project
    }

    private static func compare(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    private static func rest(_ object: JSONObject, except known: Set<String>) -> JSONObject {
        var result = JSONObject()
        for (key, value) in object.pairs where !known.contains(key) { result[key] = value }
        return result
    }

    private static func copy(_ node: Node, id: NodeID) -> Node {
        var result = Node(node.kind, name: node.name, id: id)
        (result.origin, result.rotation, result.color, result.extra) = (node.origin, node.rotation, node.color, node.extra)
        (result.visible, result.locked, result.exports, result.isOpen) = (node.visible, node.locked, node.exports, node.isOpen)
        return result
    }

    private static func textureRef(_ json: JSON?, _ ids: [String]) -> TextureRef {
        switch json {
        case .some(.null): return .none
        case .some(.number(let value)):
            let index = Int(saturating: value)
            return ids.indices.contains(index) ? .id(ids[index]) : .unset
        case .some(.string(let id)): return ids.contains(id) ? .id(id) : .unset
        default: return .unset
        }
    }

    private static let baseKeys: Set<String> = [
        "uuid", "type", "name", "isOpen", "visibility", "locked", "export", "color", "allow_mirror_modeling", "origin", "position",
        "rotation", "children", "selected",
    ]

    private static func readBase(_ node: inout Node, _ json: JSON) {
        node.name = json["name"]?.string ?? node.name
        node.isOpen = json["isOpen"]?.bool ?? false
        node.visible = json["visibility"]?.bool ?? true
        node.locked = json["locked"]?.bool ?? false
        node.exports = json["export"]?.bool ?? true
        node.allowsMirror = json["allow_mirror_modeling"]?.bool ?? true
        node.color = json["color"]?.int ?? 0
        node.origin = json["origin"]?.v3 ?? json["position"]?.v3 ?? .zero
        node.rotation = json["rotation"]?.v3 ?? .zero
    }

    private static func group(_ json: JSON) -> Node {
        var node = Node(.group, id: json["uuid"]?.string ?? newUUID())
        readBase(&node, json)
        node.extra = rest(json.object ?? [:], except: baseKeys)
        return node
    }

    private static func element(_ json: JSON, textures: [String], version: String, projectBoxUV: Bool) -> Node? {
        guard let object = json.object, let kind = NodeKind(rawValue: json["type"]?.string ?? "cube") else { return nil }
        var node = Node(kind, id: json["uuid"]?.string ?? newUUID())
        readBase(&node, json)
        var known = baseKeys
        switch kind {
        case .cube:
            var cube = Cube()
            cube.from = json["from"]?.v3 ?? .zero
            cube.to = json["to"]?.v3 ?? cube.from
            cube.inflate = json["inflate"]?.double ?? 0
            cube.stretch = json["stretch"]?.v3 ?? V3(1, 1, 1)
            cube.uvOffset = json["uv_offset"]?.v2 ?? .zero
            cube.autoUV = json["autouv"]?.int ?? 0
            cube.boxUV = json["box_uv"]?.bool ?? projectBoxUV
            cube.mirrorUV = json["mirror_uv"]?.bool ?? false
            cube.shade = json["shade"]?.bool ?? true
            if compare(version, "4.5") < 0, projectBoxUV, !cube.shade { cube.mirrorUV = true }
            cube.lightEmission = json["light_emission"]?.double ?? 0
            cube.renderOrder = json["render_order"]?.string.flatMap(RenderOrder.init) ?? .normal
            // Java guarda la rotación como un único eje.
            if let single = json["rotation"]?.object, let angle = single["angle"]?.double {
                let axis = ["x": 0, "y": 1, "z": 2][single["axis"]?.string ?? "y"] ?? 1
                node.rotation = V3.unit(axis) * angle
                if let origin = single["origin"]?.v3 { node.origin = origin }
            }
            for side in Side.allCases {
                if let data = json["faces"]?[side.key] { cube[side] = cubeFace(data, textures) }
            }
            node.cube = cube
            known.formUnion(["from", "to", "inflate", "stretch", "uv_offset", "autouv", "box_uv", "mirror_uv", "shade", "light_emission",
                             "render_order", "faces"])
        case .mesh:
            node.mesh = mesh(json, textures)
            known.formUnion(["vertices", "faces", "seams", "shading", "smooth_shading", "render_order"])
        case .spline:
            node.spline = spline(json, textures)
            known.formUnion(["vertices", "handles", "curves", "texture", "radial_resolution", "tubular_resolution", "radius_multiplier",
                             "render_mode", "uv_mode", "shading", "display_space", "cyclic", "render_order", "render_mesh", "render_options",
                             "resolution"])
        case .billboard:
            var item = Billboard()
            item.size = json["size"]?.v2 ?? item.size
            item.offset = json["offset"]?.v2 ?? .zero
            item.facing = json["facing_mode"]?.string.flatMap(Billboard.Facing.init) ?? .lookAt
            if let face = json["faces"]?["front"] { item.face = cubeFace(face, textures) }
            node.billboard = item
            known.formUnion(["size", "offset", "facing_mode", "faces"])
        case .boundingBox:
            node.box = CollisionBox(from: json["from"]?.v3 ?? .zero, to: json["to"]?.v3 ?? V3(2, 2, 2), functions: json["function"]?.strings ?? [])
            known.formUnion(["from", "to", "function"])
        case .nullObject:
            node.ik = IKTarget(target: json["ik_target"]?.string ?? "", source: json["ik_source"]?.string ?? "",
                               pole: json["ik_pole"]?.string ?? "", lockTargetRotation: json["lock_ik_target_rotation"]?.bool ?? false)
            known.formUnion(["ik_target", "ik_source", "ik_pole", "lock_ik_target_rotation"])
        case .armatureBone:
            var bone = Bone()
            bone.length = json["length"]?.double ?? 8
            bone.width = json["width"]?.double ?? 2
            bone.connected = json["connected"]?.bool ?? false
            for (key, value) in json["vertex_weights"]?.object?.pairs ?? [] { bone.weights[key] = value.double }
            node.bone = bone
            known.formUnion(["length", "width", "connected", "vertex_weights"])
        case .group, .locator, .armature:
            break
        }
        node.extra = rest(object, except: known)
        return node
    }

    private static func cubeFace(_ json: JSON, _ textures: [String]) -> CubeFace {
        var face = CubeFace()
        if let uv = json["uv"]?.doubles, uv.count >= 4 { face.uv = V4(uv[0], uv[1], uv[2], uv[3]) }
        face.rotation = (((json["rotation"]?.int ?? 0) % 360) + 360) % 360
        face.texture = textureRef(json["texture"], textures)
        face.tint = json["tint"]?.int ?? -1
        face.cullface = json["cullface"]?.string ?? ""
        face.enabled = json["enabled"]?.bool ?? true
        face.materialName = json["material_name"]?.string ?? ""
        return face
    }

    private static func mesh(_ json: JSON, _ textures: [String]) -> Mesh {
        var mesh = Mesh()
        var index: [String: Int] = [:]
        for (key, value) in json["vertices"]?.object?.pairs ?? [] {
            index[key] = mesh.points.count
            mesh.keys.append(key)
            mesh.points.append(value.v3 ?? .zero)
        }
        for (key, value) in json["faces"]?.object?.pairs ?? [] {
            let corners = (value["vertices"]?.strings ?? []).filter { index[$0] != nil }.prefix(4)
            guard !corners.isEmpty else { continue }
            let vertices = corners.map { index[$0]! }
            let uv = corners.map { value["uv"]?[$0]?.v2 ?? .zero }
            let order = Mesh.sortedCorners(vertices.map { mesh.points[$0] })
            mesh.faces.append(MeshFace(key: key, vertices: order.map { vertices[$0] }, uv: order.map { uv[$0] },
                                       texture: textureRef(value["texture"], textures)))
        }
        for (key, value) in json["seams"]?.object?.pairs ?? [] {
            let ends = key.split(separator: "_").compactMap { index[String($0)] }
            if ends.count == 2, let seam = value.string.flatMap(Seam.init) { mesh.seams[Edge(ends[0], ends[1])] = seam }
        }
        mesh.smooth = json["shading"]?.string == "smooth" || json["smooth_shading"]?.bool == true
        mesh.renderOrder = json["render_order"]?.string.flatMap(RenderOrder.init) ?? .normal
        return mesh
    }

    private static func spline(_ json: JSON, _ textures: [String]) -> Spline {
        var spline = Spline()
        let vertices = json["vertices"]?.object ?? [:]
        func point(_ key: JSON?) -> SplinePoint {
            let name = key?.string ?? shortKey(4)
            return SplinePoint(key: name, position: vertices[name]?.v3 ?? .zero)
        }
        var index: [String: Int] = [:]
        for (key, value) in json["handles"]?.object?.pairs ?? [] {
            index[key] = spline.handles.count
            spline.handles.append(SplineHandle(key: key, control1: point(value["control1"]), joint: point(value["joint"]),
                                               control2: point(value["control2"]), tilt: value["tilt"]?.double ?? 0, size: value["size"]?.double ?? 1))
        }
        for (key, value) in json["curves"]?.object?.pairs ?? [] {
            func handle(_ name: String, _ joint: String) -> Int? {
                value[name]?.string.flatMap { index[$0] } ?? spline.handles.firstIndex { $0.joint.key == value[joint]?.string }
            }
            if let start = handle("start_handle", "start"), let end = handle("end_handle", "end") {
                spline.curves.append(SplineCurve(key: key, start: start, end: end))
            }
        }
        spline.texture = textureRef(json["texture"], textures)
        spline.radialResolution = json["radial_resolution"]?.int ?? json["resolution"]?[0]?.int ?? 6
        spline.tubularResolution = json["tubular_resolution"]?.int ?? json["resolution"]?[1]?.int ?? 12
        spline.radiusMultiplier = json["radius_multiplier"]?.double ?? json["resolution"]?[2]?.double ?? 1
        spline.drawsMesh = json["render_mode"]?.string.map { $0 == "mesh" } ?? json["render_mesh"]?.bool ?? true
        spline.uvMode = json["uv_mode"]?.string.flatMap(Spline.UVMode.init) ?? .lengthAccurate
        spline.smooth = json["shading"]?.string.map { $0 == "smooth" } ?? json["render_options"]?["shade_smooth"]?.bool ?? false
        spline.displaySpace = json["display_space"]?.bool ?? json["render_options"]?["display_space"]?.bool ?? false
        spline.cyclic = json["cyclic"]?.bool ?? false
        spline.renderOrder = json["render_order"]?.string.flatMap(RenderOrder.init) ?? .normal
        return spline
    }

    /// Los primeros armatures guardaban el peso solo con la clave del vértice.
    private static func upgradeWeights(_ project: inout Project) {
        for bone in project.all(.armatureBone) where bone.bone!.weights.keys.contains(where: { $0.count <= 6 }) {
            guard let armature = project.armature(of: bone.id) else { continue }
            let meshes = project.subtree(armature).compactMap { project[$0] }.filter { $0.mesh != nil }
            project.edit(bone.id) { node in
                for (key, weight) in node.bone!.weights where key.count <= 6 {
                    node.bone!.weights[key] = nil
                    for mesh in meshes where mesh.mesh!.keys.contains(key) { node.bone!.weights[Bone.weightKey(mesh: mesh.id, vertex: key)] = weight }
                }
            }
        }
    }

    /// Los bloques de Java van de 0 a 16; Generic Model está centrado en el origen.
    private static func recenter(_ project: inout Project) {
        let shift = V3(-8, 0, -8)
        for id in project.ordered {
            project.edit(id) { node in
                node.origin += shift
                if node.cube != nil { node.cube!.from += shift; node.cube!.to += shift }
            }
        }
    }

    private static func texture(_ json: JSON, project: Project, folder: URL?, isBackup: Bool) -> Texture {
        var texture = Texture(name: json["name"]?.string ?? "texture.png", bitmap: Bitmap(width: 16, height: 16), id: json["uuid"]?.string ?? newUUID())
        texture.path = json["path"]?.string ?? ""
        texture.relativePath = json["relative_path"]?.string ?? ""
        texture.folder = json["folder"]?.string ?? ""
        texture.group = json["group"]?.string ?? ""
        texture.useAsDefault = json["use_as_default"]?.bool ?? false
        texture.renderMode = json["render_mode"]?.string.flatMap(Texture.RenderMode.init) ?? .normal
        texture.sides = json["render_sides"]?.string.flatMap(Texture.Sides.init) ?? .auto
        texture.wrap = json["wrap_mode"]?.string.flatMap(Texture.Wrap.init) ?? .limited
        texture.pbrChannel = json["pbr_channel"]?.string.flatMap(Texture.PBRChannel.init) ?? .color
        texture.fps = json["fps"]?.double ?? 7
        texture.frameTime = json["frame_time"]?.double ?? 1
        texture.frameOrder = json["frame_order_type"]?.string.flatMap(Texture.FrameOrder.init) ?? .loop
        texture.customFrames = json["frame_order"]?.string ?? ""
        texture.frameInterpolate = json["frame_interpolate"]?.bool ?? false
        texture.visible = json["visible"]?.bool ?? true

        var bitmap: Bitmap?
        if !isBackup, let folder, !texture.relativePath.isEmpty {
            let url = folder.appendingPathComponent(texture.relativePath).standardizedFileURL
            if let data = try? Data(contentsOf: url) { bitmap = Bitmap(data: data) }
            texture.path = url.path
        }
        if bitmap == nil, !isBackup, texture.path.hasPrefix("/"), let data = try? Data(contentsOf: URL(fileURLWithPath: texture.path)) {
            bitmap = Bitmap(data: data)
        }
        // Con archivo propio sigue enlazada aunque los píxeles también vayan incrustados.
        texture.isSaved = bitmap != nil
        texture.isInternal = !texture.path.hasPrefix("/")
        if bitmap == nil, let source = json["source"]?.string { bitmap = Bitmap(dataURL: source) }
        if let bitmap { texture.bitmap = bitmap }
        texture.uvWidth = json["uv_width"]?.double.flatMap { $0 > 0 ? $0 : nil } ?? project.textureWidth
        texture.uvHeight = json["uv_height"]?.double.flatMap { $0 > 0 ? $0 : nil } ?? project.textureHeight

        if json["layers_enabled"]?.bool == true {
            texture.layers = (json["layers"]?.array ?? []).map { item in
                let image = item["data_url"]?.string.flatMap(Bitmap.init(dataURL:))
                var layer = Layer(name: item["name"]?.string ?? "layer",
                                  bitmap: image ?? Bitmap(width: clamp(item["width"]?.int ?? 1, 1, 16384), height: clamp(item["height"]?.int ?? 1, 1, 16384)))
                layer.id = item["uuid"]?.string ?? newUUID()
                layer.isGroup = item["type"]?.string == "layer_group"
                layer.parent = item["parent_uuid"]?.string ?? ""
                layer.folded = item["folded"]?.bool ?? false
                layer.x = item["offset"]?[0]?.int ?? 0
                layer.y = item["offset"]?[1]?.int ?? 0
                layer.scale = item["scale"]?.v2 ?? V2(1, 1)
                layer.opacity = item["opacity"]?.double ?? 100
                layer.visible = item["visible"]?.bool ?? true
                layer.blend = item["blend_mode"]?.string.flatMap(BlendMode.init) ?? .normal
                layer.extra = rest(item.object ?? [:], except: ["uuid", "type", "name", "parent_uuid", "folded", "offset", "scale", "opacity",
                                                                "visible", "blend_mode", "width", "height", "data_url", "in_limbo", "texture"])
                return layer
            }
            texture.layersEnabled = !texture.layers.isEmpty
            texture.selectedLayer = json["selected_layer"]?.string ?? texture.layers.last { !$0.isGroup }?.id ?? ""
            texture.composite()
        }
        texture.extra = rest(json.object ?? [:], except: [
            "uuid", "name", "path", "relative_path", "folder", "group", "use_as_default", "render_mode", "render_sides", "wrap_mode",
            "pbr_channel", "fps", "frame_time", "frame_order_type", "frame_order", "frame_interpolate", "visible", "internal", "saved", "source",
            "uv_width", "uv_height", "width", "height", "layers_enabled", "layers", "selected_layer", "selected",
        ])
        return texture
    }

    private static func textureGroup(_ json: JSON) -> TextureGroup {
        var group = TextureGroup()
        group.id = json["uuid"]?.string ?? group.id
        group.name = json["name"]?.string ?? group.name
        group.isMaterial = json["is_material"]?.bool ?? false
        let config = json["material_config"]
        if let color = config?["color_value"]?.doubles, color.count >= 4 { group.color = V4(color[0], color[1], color[2], color[3]) }
        group.mer = config?["mer_value"]?.v3 ?? .zero
        group.subsurface = config?["subsurface_value"]?.double ?? 0
        group.extra = rest(json.object ?? [:], except: ["uuid", "name", "is_material", "material_config"])
        return group
    }

    private static func collection(_ json: JSON) -> Collection {
        var item = Collection()
        item.id = json["uuid"]?.string ?? item.id
        item.name = json["name"]?.string ?? item.name
        item.children = json["children"]?.strings ?? []
        item.exportCodec = json["export_codec"]?.string ?? ""
        item.exportPath = json["export_path"]?.string ?? ""
        item.visible = json["visibility"]?.bool ?? true
        item.extra = rest(json.object ?? [:], except: ["uuid", "name", "children", "export_codec", "export_path", "visibility"])
        return item
    }

    private static func reference(_ json: JSON) -> ReferenceImage {
        var item = ReferenceImage()
        item.id = json["uuid"]?.string ?? item.id
        item.name = json["name"]?.string ?? item.name
        item.layer = json["layer"]?.string ?? item.layer
        item.position = json["position"]?.v2 ?? .zero
        item.size = json["size"]?.v2 ?? item.size
        item.rotation = json["rotation"]?.double ?? 0
        item.opacity = json["opacity"]?.double ?? 1
        item.visible = json["visibility"]?.bool ?? true
        item.flipX = json["flip_x"]?.bool ?? false
        item.flipY = json["flip_y"]?.bool ?? false
        item.source = json["source"]?.string ?? ""
        item.extra = rest(json.object ?? [:], except: ["uuid", "name", "layer", "position", "size", "rotation", "opacity", "visibility",
                                                       "flip_x", "flip_y", "source"])
        return item
    }

    static func animation(_ json: JSON, version: String = formatVersion, project: Project) -> Animation {
        var item = Animation()
        item.id = json["uuid"]?.string ?? item.id
        item.name = json["name"]?.string ?? item.name
        item.loop = json["loop"]?.string.flatMap(Animation.Loop.init) ?? (json["loop"]?.bool == true ? .loop : .once)
        item.override = json["override"]?.bool ?? false
        item.length = json["length"]?.double ?? 0
        item.snapping = clamp(json["snapping"]?.double ?? 24, 1, 500)
        item.timeUpdate = json["anim_time_update"]?.expression ?? ""
        item.blendWeight = json["blend_weight"]?.expression ?? ""
        item.startDelay = json["start_delay"]?.expression ?? ""
        item.loopDelay = json["loop_delay"]?.expression ?? ""
        item.markers = (json["markers"]?.array ?? []).compactMap { marker in
            marker["time"]?.double.map { TimelineMarker(time: $0, color: marker["color"]?.int ?? 0) }
        }
        for (key, value) in (json["animators"] ?? json["bones"])?.object?.pairs ?? [] {
            var id = key
            if key != Animator.effectsID, project[key] == nil,
               let match = project.ordered.compactMap({ project[$0] }).first(where: { $0.name.lowercased() == key.lowercased() }) { id = match.id }
            var animator = Animator(id: id, name: value["name"]?.string ?? "", type: value["type"]?.string ?? (key == Animator.effectsID ? "effect" : "bone"))
            animator.rotationGlobal = value["rotation_global"]?.bool ?? false
            animator.quaternion = value["quaternion_interpolation"]?.bool ?? false
            animator.keyframes = (value["keyframes"]?.array ?? value.array ?? []).compactMap { keyframe($0, version: version) }
            animator.extra = rest(value.object ?? [:], except: ["name", "type", "rotation_global", "quaternion_interpolation", "keyframes"])
            item.animators.append(animator)
        }
        item.extra = rest(json.object ?? [:], except: ["uuid", "name", "loop", "override", "length", "snapping", "selected", "anim_time_update",
                                                       "blend_weight", "start_delay", "loop_delay", "markers", "animators", "bones"])
        return item
    }

    private static func keyframe(_ json: JSON, version: String) -> Keyframe? {
        guard let channel = json["channel"]?.string.flatMap(Channel.init), let time = json["time"]?.double else { return nil }
        var item = Keyframe(channel: channel, time: time)
        item.id = json["uuid"]?.string ?? item.id
        item.color = json["color"]?.int ?? -1
        item.uniform = json["uniform"]?.bool ?? false
        item.interpolation = json["interpolation"]?.string.flatMap(Interpolation.init) ?? .linear
        let rest = KeyValue.number(channel.rest)
        item.points = (json["data_points"]?.array ?? []).map { data in
            var point = DataPoint()
            point.values = ["x", "y", "z"].map { KeyValue(json: data[$0]) ?? rest }
            point.effect = data["effect"]?.string ?? ""
            point.locator = data["locator"]?.string ?? ""
            point.script = data["script"]?.expression ?? ""
            point.file = data["file"]?.string ?? ""
            point.bindToActor = data["bind_to_actor"]?.bool ?? true
            return point
        }
        if item.points.isEmpty { item.points = [DataPoint(V3(repeating: channel.rest))] }
        item.bezierLinked = json["bezier_linked"]?.bool ?? true
        item.leftTime = json["bezier_left_time"]?.v3 ?? item.leftTime
        item.leftValue = json["bezier_left_value"]?.v3 ?? .zero
        item.rightTime = json["bezier_right_time"]?.v3 ?? item.rightTime
        item.rightValue = json["bezier_right_value"]?.v3 ?? .zero
        // Antes de 5.0 los ejes X (posición y rotación) e Y (rotación) iban invertidos.
        if compare(version, "5.0") < 0, channel == .rotation || channel == .position {
            for i in item.points.indices {
                item.points[i].values[0] = item.points[i].values[0].inverted
                if channel == .rotation { item.points[i].values[1] = item.points[i].values[1].inverted }
            }
            item.leftValue.x *= -1
            item.rightValue.x *= -1
            if channel == .rotation { item.leftValue.y *= -1; item.rightValue.y *= -1 }
        }
        return item
    }

    // MARK: Escribir

    struct SaveOptions {
        var embedTextures = true
        var isBackup = false
        /// "tabs", "spaces_4", "spaces_2", o nil para una sola línea.
        var indent: String?
        var folder: URL?
    }

    static func save(_ project: Project, options: SaveOptions = SaveOptions()) -> Data {
        var meta: JSONObject = ["format_version": .string(formatVersion)]
        if options.isBackup { meta["backup"] = true }
        meta["model_format"] = "free"
        meta["box_uv"] = .bool(project.boxUV)
        var model: JSONObject = ["meta": .object(meta), "name": .string(project.name)]
        model.fillMissing(from: project.extra)
        model["resolution"] = ["width": .number(project.textureWidth), "height": .number(project.textureHeight)]

        var textureIndex: [String: Int] = [:]
        for (i, texture) in project.textures.enumerated() { textureIndex[texture.id] = i }
        let nodes = project.ordered.compactMap { project[$0] }
        model["elements"] = .array(nodes.filter { $0.kind != .group }.map { element($0, textureIndex) })
        model["groups"] = .array(nodes.filter { $0.kind == .group }.map(group))
        model["outliner"] = .array(project.root.compactMap { outliner($0, project) })
        model["textures"] = .array(project.textures.map { texture($0, options) })
        if !project.textureGroups.isEmpty { model["texture_groups"] = .array(project.textureGroups.map(textureGroup)) }
        if !project.collections.isEmpty { model["collections"] = .array(project.collections.map(collection)) }
        if !project.animations.isEmpty { model["animations"] = .array(project.animations.map(animation)) }
        if !project.references.isEmpty, !options.isBackup { model["reference_images"] = .array(project.references.map(reference)) }
        let exports = project.exportOptions.filter { !$0.value.isEmpty }
        if !exports.isEmpty {
            var object = JSONObject()
            for key in exports.keys.sorted() { object[key] = .object(exports[key]!) }
            model["export_options"] = .object(object)
        }
        return JSON.object(model).data(indent: options.indent)
    }

    private static func outliner(_ id: NodeID, _ project: Project) -> JSON? {
        guard let node = project[id] else { return nil }
        guard node.kind.canHaveChildren else { return .string(id) }
        return ["uuid": .string(id), "isOpen": .bool(node.isOpen), "children": .array(node.children.compactMap { outliner($0, project) })]
    }

    private static func group(_ node: Node) -> JSON {
        var object: JSONObject = ["name": .string(node.name), "uuid": .string(node.id), "export": .bool(node.exports), "locked": .bool(node.locked),
                                  "origin": JSON(node.origin), "rotation": JSON(node.rotation), "color": JSON(node.color)]
        object["children"] = []
        object["isOpen"] = .bool(node.isOpen)
        object["visibility"] = .bool(node.visible)
        object["allow_mirror_modeling"] = .bool(node.allowsMirror)
        object.fillMissing(from: node.extra)
        return .object(object)
    }

    private static func reference(_ texture: TextureRef, _ index: [String: Int]) -> JSON? {
        switch texture {
        case .none: return .null
        case .unset: return nil
        case .id(let id): return index[id].map { JSON($0) }
        }
    }

    private static func cubeFace(_ face: CubeFace, _ index: [String: Int]) -> JSON {
        var object: JSONObject = ["uv": JSON([face.uv.x, face.uv.y, face.uv.z, face.uv.w])]
        if face.rotation != 0 { object["rotation"] = JSON(face.rotation) }
        if face.tint != -1 { object["tint"] = JSON(face.tint) }
        if !face.cullface.isEmpty { object["cullface"] = .string(face.cullface) }
        if !face.materialName.isEmpty { object["material_name"] = .string(face.materialName) }
        if !face.enabled { object["enabled"] = false }
        object["texture"] = reference(face.texture, index)
        return .object(object)
    }

    private static func element(_ node: Node, _ index: [String: Int]) -> JSON {
        var object: JSONObject = ["name": .string(node.name)]
        object["locked"] = .bool(node.locked)
        object["allow_mirror_modeling"] = .bool(node.allowsMirror)
        if !node.exports { object["export"] = false }
        if !node.visible { object["visibility"] = false }

        if let cube = node.cube {
            object["box_uv"] = .bool(cube.boxUV)
            object["render_order"] = .string(cube.renderOrder.rawValue)
            object["light_emission"] = .number(cube.lightEmission)
            object["from"] = JSON(cube.from)
            object["to"] = JSON(cube.to)
            object["autouv"] = JSON(cube.autoUV)
            object["color"] = JSON(node.color)
            if !cube.shade { object["shade"] = false }
            if cube.mirrorUV { object["mirror_uv"] = true }
            if cube.inflate != 0 { object["inflate"] = .number(cube.inflate) }
            if cube.stretch != V3(1, 1, 1) { object["stretch"] = JSON(cube.stretch) }
            if node.rotation != .zero { object["rotation"] = JSON(node.rotation) }
            object["origin"] = JSON(node.origin)
            if cube.uvOffset != .zero { object["uv_offset"] = JSON(cube.uvOffset) }
            var faces = JSONObject()
            for side in Side.allCases { faces[side.key] = cubeFace(cube[side], index) }
            object["faces"] = .object(faces)
        } else if let mesh = node.mesh {
            object["color"] = JSON(node.color)
            object["origin"] = JSON(node.origin)
            object["rotation"] = JSON(node.rotation)
            object["shading"] = mesh.smooth ? "smooth" : "flat"
            object["export"] = .bool(node.exports)
            object["visibility"] = .bool(node.visible)
            object["render_order"] = .string(mesh.renderOrder.rawValue)
            if !mesh.seams.isEmpty {
                var seams = JSONObject()
                let list = mesh.seams.map { edge, seam in ([mesh.keys[edge.a], mesh.keys[edge.b]].sorted().joined(separator: "_"), seam.rawValue) }
                for (key, value) in list.sorted(by: { $0.0 < $1.0 }) { seams[key] = .string(value) }
                object["seams"] = .object(seams)
            }
            var vertices = JSONObject()
            for i in mesh.points.indices { vertices[mesh.keys[i]] = JSON(mesh.points[i]) }
            object["vertices"] = .object(vertices)
            var faces = JSONObject()
            for face in mesh.faces {
                var uv = JSONObject()
                for i in 0..<face.count { uv[mesh.keys[face.vertex(i)]] = JSON(face.uv(i)) }
                var data: JSONObject = ["uv": .object(uv), "vertices": JSON(face.vertices.map { mesh.keys[$0] })]
                data["texture"] = reference(face.texture, index)
                faces[face.key] = .object(data)
            }
            object["faces"] = .object(faces)
        } else if let spline = node.spline {
            object["color"] = JSON(node.color)
            object["origin"] = JSON(node.origin)
            object["rotation"] = JSON(node.rotation)
            object["radial_resolution"] = JSON(spline.radialResolution)
            object["tubular_resolution"] = JSON(spline.tubularResolution)
            object["radius_multiplier"] = .number(spline.radiusMultiplier)
            object["render_mode"] = spline.drawsMesh ? "mesh" : "path"
            object["uv_mode"] = .string(spline.uvMode.rawValue)
            object["shading"] = spline.smooth ? "smooth" : "flat"
            object["display_space"] = .bool(spline.displaySpace)
            object["cyclic"] = .bool(spline.cyclic)
            object["render_order"] = .string(spline.renderOrder.rawValue)
            var vertices = JSONObject(), handles = JSONObject(), curves = JSONObject()
            for handle in spline.handles {
                for point in [handle.control1, handle.joint, handle.control2] { vertices[point.key] = JSON(point.position) }
                handles[handle.key] = ["control1": .string(handle.control1.key), "joint": .string(handle.joint.key),
                                       "control2": .string(handle.control2.key), "tilt": .number(handle.tilt), "size": .number(handle.size)]
            }
            for curve in spline.curves {
                let a = spline.handles[curve.start], b = spline.handles[curve.end]
                curves[curve.key] = ["start_handle": .string(a.key), "end_handle": .string(b.key), "start": .string(a.joint.key),
                                     "start_ctrl": .string(a.control2.key), "end_ctrl": .string(b.control1.key), "end": .string(b.joint.key)]
            }
            object["vertices"] = .object(vertices)
            object["handles"] = .object(handles)
            object["curves"] = .object(curves)
            // Las splines guardan el uuid de la textura, no su índice.
            object["texture"] = spline.texture == .none ? .null : spline.texture.id.map(JSON.string)
        } else if let billboard = node.billboard {
            object["position"] = JSON(node.origin)
            object["size"] = JSON(billboard.size)
            object["offset"] = JSON(billboard.offset)
            object["color"] = JSON(node.color)
            object["visibility"] = .bool(node.visible)
            object["facing_mode"] = .string(billboard.facing.rawValue)
            object["faces"] = ["front": cubeFace(billboard.face, index)]
        } else if let box = node.box {
            object["function"] = JSON(box.functions)
            object["color"] = JSON(node.color)
            object["from"] = JSON(box.from)
            object["to"] = JSON(box.to)
        } else if let bone = node.bone {
            object["isOpen"] = .bool(node.isOpen)
            object["origin"] = JSON(node.origin)
            object["rotation"] = JSON(node.rotation)
            object["length"] = .number(bone.length)
            object["width"] = .number(bone.width)
            object["connected"] = .bool(bone.connected)
            object["color"] = JSON(node.color)
            var weights = JSONObject()
            for key in bone.weights.keys.sorted() { weights[key] = .number(bone.weights[key]!) }
            object["vertex_weights"] = .object(weights)
            object["children"] = JSON(node.children)
        } else {
            object["position"] = JSON(node.origin)
            if node.kind == .locator { object["rotation"] = JSON(node.rotation) }
            if let ik = node.ik {
                object["ik_target"] = .string(ik.target)
                object["ik_source"] = .string(ik.source)
                object["ik_pole"] = .string(ik.pole)
                object["lock_ik_target_rotation"] = .bool(ik.lockTargetRotation)
            }
            if node.kind == .armature { object["position"] = nil; object["isOpen"] = .bool(node.isOpen) }
        }
        object.fillMissing(from: node.extra)
        object["type"] = .string(node.kind.rawValue)
        object["uuid"] = .string(node.id)
        return .object(object)
    }

    private static func texture(_ texture: Texture, _ options: SaveOptions) -> JSON {
        var object: JSONObject = ["path": .string(texture.path), "name": .string(texture.name), "folder": .string(texture.folder)]
        object["group"] = .string(texture.group)
        object["width"] = JSON(texture.width)
        object["height"] = JSON(texture.height)
        object["uv_width"] = .number(texture.uvWidth)
        object["uv_height"] = .number(texture.uvHeight)
        object["use_as_default"] = .bool(texture.useAsDefault)
        object["layers_enabled"] = .bool(texture.layersEnabled)
        object["render_mode"] = .string(texture.renderMode.rawValue)
        object["render_sides"] = .string(texture.sides.rawValue)
        object["wrap_mode"] = .string(texture.wrap.rawValue)
        object["pbr_channel"] = .string(texture.pbrChannel.rawValue)
        object["fps"] = .number(texture.fps)
        object["frame_time"] = .number(texture.frameTime)
        object["frame_order_type"] = .string(texture.frameOrder.rawValue)
        object["frame_order"] = .string(texture.customFrames)
        object["frame_interpolate"] = .bool(texture.frameInterpolate)
        object["visible"] = .bool(texture.visible)
        object["internal"] = .bool(texture.isInternal || options.embedTextures || options.isBackup)
        object["saved"] = .bool(texture.isSaved)
        object["uuid"] = .string(texture.id)
        if let folder = options.folder, texture.path.hasPrefix("/") {
            object["path"] = nil
            object["relative_path"] = .string(relativePath(from: folder, to: URL(fileURLWithPath: texture.path)))
        }
        if texture.layersEnabled {
            object["selected_layer"] = .string(texture.selectedLayer)
            object["layers"] = .array(texture.layers.map { layer in
                var item: JSONObject = ["type": layer.isGroup ? "layer_group" : "pixel_layer", "uuid": .string(layer.id), "name": .string(layer.name)]
                item["parent_uuid"] = .string(layer.parent)
                item["visible"] = .bool(layer.visible)
                if layer.isGroup {
                    item["folded"] = .bool(layer.folded)
                } else {
                    item["offset"] = .array([JSON(layer.x), JSON(layer.y)])
                    item["scale"] = JSON(layer.scale)
                    item["opacity"] = .number(layer.opacity)
                    item["blend_mode"] = .string(layer.blend.rawValue)
                    item["width"] = JSON(layer.bitmap.width)
                    item["height"] = JSON(layer.bitmap.height)
                    item["data_url"] = .string(layer.bitmap.dataURL)
                }
                item.fillMissing(from: layer.extra)
                return .object(item)
            })
        }
        object.fillMissing(from: texture.extra)
        if options.embedTextures || options.isBackup || texture.isInternal { object["source"] = .string(texture.bitmap.dataURL) }
        return .object(object)
    }

    static func relativePath(from folder: URL, to file: URL) -> String {
        let a = folder.standardizedFileURL.pathComponents, b = file.standardizedFileURL.pathComponents
        var shared = 0
        while shared < min(a.count, b.count), a[shared] == b[shared] { shared += 1 }
        return (Array(repeating: "..", count: a.count - shared) + b[shared...]).joined(separator: "/")
    }

    private static func textureGroup(_ group: TextureGroup) -> JSON {
        var object: JSONObject = ["uuid": .string(group.id), "name": .string(group.name), "is_material": .bool(group.isMaterial)]
        object["material_config"] = ["color_value": JSON([group.color.x, group.color.y, group.color.z, group.color.w]),
                                     "mer_value": JSON(group.mer), "subsurface_value": .number(group.subsurface), "saved": true]
        object.fillMissing(from: group.extra)
        return .object(object)
    }

    private static func collection(_ item: Collection) -> JSON {
        var object: JSONObject = ["uuid": .string(item.id), "name": .string(item.name), "children": JSON(item.children)]
        object["export_codec"] = .string(item.exportCodec)
        object["export_path"] = .string(item.exportPath)
        object["visibility"] = .bool(item.visible)
        object.fillMissing(from: item.extra)
        return .object(object)
    }

    private static func reference(_ item: ReferenceImage) -> JSON {
        var object: JSONObject = ["uuid": .string(item.id), "name": .string(item.name), "layer": .string(item.layer)]
        object["position"] = JSON(item.position)
        object["size"] = JSON(item.size)
        object["rotation"] = .number(item.rotation)
        object["opacity"] = .number(item.opacity)
        object["visibility"] = .bool(item.visible)
        object["flip_x"] = .bool(item.flipX)
        object["flip_y"] = .bool(item.flipY)
        object["source"] = .string(item.source)
        object.fillMissing(from: item.extra)
        return .object(object)
    }

    static func animation(_ item: Animation) -> JSON {
        var object: JSONObject = ["uuid": .string(item.id), "name": .string(item.name), "loop": .string(item.loop.rawValue)]
        object["override"] = .bool(item.override)
        object["length"] = .number(item.length)
        object["snapping"] = .number(item.snapping)
        object["anim_time_update"] = .string(item.timeUpdate)
        object["blend_weight"] = .string(item.blendWeight)
        object["start_delay"] = .string(item.startDelay)
        object["loop_delay"] = .string(item.loopDelay)
        if !item.markers.isEmpty { object["markers"] = .array(item.markers.map { ["color": JSON($0.color), "time": .number($0.time)] }) }
        var animators = JSONObject()
        for animator in item.animators {
            var data: JSONObject = ["name": .string(animator.name), "type": .string(animator.type)]
            if animator.id != Animator.effectsID {
                data["rotation_global"] = .bool(animator.rotationGlobal)
                data["quaternion_interpolation"] = .bool(animator.quaternion)
            }
            if !animator.keyframes.isEmpty { data["keyframes"] = .array(animator.keyframes.map(keyframe)) }
            data.fillMissing(from: animator.extra)
            animators[animator.id] = .object(data)
        }
        if !animators.isEmpty { object["animators"] = .object(animators) }
        object.fillMissing(from: item.extra)
        return .object(object)
    }

    private static func keyframe(_ item: Keyframe) -> JSON {
        var object: JSONObject = ["channel": .string(item.channel.rawValue)]
        object["data_points"] = .array(item.points.map { point in
            var data = JSONObject()
            if item.channel.isTransform {
                for (i, axis) in ["x", "y", "z"].enumerated() { data[axis] = point.values[i].json }
            } else {
                if item.channel != .timeline {
                    data["effect"] = .string(point.effect)
                    data["locator"] = .string(point.locator)
                    if !point.file.isEmpty { data["file"] = .string(point.file) }
                }
                if item.channel != .sound { data["script"] = .string(point.script) }
                if item.channel == .particle { data["bind_to_actor"] = .bool(point.bindToActor) }
            }
            return .object(data)
        })
        object["uuid"] = .string(item.id)
        object["time"] = .number(item.time)
        object["color"] = JSON(item.color)
        if item.channel == .scale { object["uniform"] = .bool(item.uniform) }
        object["interpolation"] = .string(item.interpolation.rawValue)
        if item.interpolation == .bezier {
            object["bezier_linked"] = .bool(item.bezierLinked)
            object["bezier_left_time"] = JSON(item.leftTime)
            object["bezier_left_value"] = JSON(item.leftValue)
            object["bezier_right_time"] = JSON(item.rightTime)
            object["bezier_right_value"] = JSON(item.rightValue)
        }
        return .object(object)
    }
}
