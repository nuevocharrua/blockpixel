import Foundation
import simd

/// Registro de un archivo FBX. El mismo árbol se escribe como texto o en binario.
struct FBXNode {
    enum Value {
        case bool(Bool), int(Int), long(Int), double(Double), string(String), data(Data)
        /// Nombre de un objeto con su clase: se escribe distinto en cada variante.
        case object(String, String)
        case ints([Int]), longs([Int]), floats([Double]), doubles([Double])
    }

    let name: String
    var values: [Value]
    var children: [FBXNode]
    /// Lleva bloque aunque no tenga hijos.
    var isBlock = false

    init(_ name: String, _ values: Value..., children: [FBXNode] = []) {
        (self.name, self.values, self.children) = (name, values, children)
    }

    /// Propiedad a partir de "nombre;tipo;etiqueta;opciones"; el tipo decide cómo se guardan los números.
    static func property(_ head: String, _ numbers: Double..., text: String? = nil) -> FBXNode { property(head, numbers, text) }

    static func property(_ head: String, _ numbers: [Double], _ text: String?) -> FBXNode {
        let parts = head.components(separatedBy: ";")
        var node = FBXNode("P")
        node.values = parts.map(Value.string)
        switch parts[1] {
        case "KString": node.values.append(.string(text ?? ""))
        case "KTime": node.values += numbers.map { .long(Int(saturating: $0)) }
        case "bool", "enum", "int", "ULongLong", "Visibility Inheritance": node.values += numbers.map { .int(Int(saturating: $0)) }
        default: node.values += numbers.map(Value.double)
        }
        return node
    }

    static func properties(_ list: [FBXNode]) -> FBXNode { FBXNode("Properties70", children: list) }

    // MARK: Binario

    /// Versión 7.4: los desplazamientos son de 32 bits.
    static let version = 7400

    static func binary(_ nodes: [FBXNode]) -> Data {
        var data = Data("Kaydara FBX Binary  ".utf8)
        data.append(contentsOf: [0x00, 0x1A, 0x00])
        data.append(little: UInt32(version))
        for node in nodes { node.write(to: &data, isLast: false) }
        data.append(contentsOf: [UInt8](repeating: 0, count: 13))
        data.append(contentsOf: footer)
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(contentsOf: [UInt8](repeating: 0, count: 16 - data.count % 16))
        data.append(little: UInt32(version))
        data.append(contentsOf: [UInt8](repeating: 0, count: 120))
        data.append(contentsOf: [0xF8, 0x5A, 0x8C, 0x6A, 0xDE, 0xF5, 0xD9, 0x7E, 0xEC, 0xE9, 0x0C, 0xE3, 0x75, 0x8F, 0x29, 0x0B])
        return data
    }

    /// El pie es una firma calculada con la fecha y el FileId; estos tres valores van juntos (los mismos que usa Blender).
    static let creationTime = "1970-01-01 10:00:00:000"
    static let fileID = Data([0x28, 0xB3, 0x2A, 0xEB, 0xB6, 0x24, 0xCC, 0xC2, 0xBF, 0xC8, 0xB0, 0x2A, 0xA9, 0x2B, 0xFC, 0xF1])
    private static let footer: [UInt8] = [0xFA, 0xBC, 0xAB, 0x09, 0xD0, 0xC8, 0xD4, 0x66, 0xB1, 0x76, 0xFB, 0x83, 0x1C, 0xF7, 0x26, 0x7E]

    private func write(to data: inout Data, isLast: Bool) {
        let start = data.count
        for value in [0, values.count, 0] { data.append(little: UInt32(value)) }
        data.append(UInt8(name.utf8.count))
        data.append(contentsOf: Array(name.utf8))
        let valuesStart = data.count
        for value in values { FBXNode.write(value, to: &data) }
        data.patch(little: UInt32(data.count - valuesStart), at: start + 8)
        for (i, child) in children.enumerated() { child.write(to: &data, isLast: i == children.count - 1) }
        if !children.isEmpty || isBlock || values.isEmpty && !isLast { data.append(contentsOf: [UInt8](repeating: 0, count: 13)) }
        data.patch(little: UInt32(data.count), at: start)
    }

    private static func write(_ value: Value, to data: inout Data) {
        func tag(_ letter: Character) { data.append(letter.asciiValue!) }
        func blob(_ bytes: Data) {
            data.append(little: UInt32(bytes.count))
            data.append(bytes)
        }
        /// Listas sin comprimir: cantidad, codificación 0 y bytes.
        func list<T, U: FixedWidthInteger>(_ letter: Character, _ values: [T], _ convert: (T) -> U) {
            tag(letter)
            for number in [values.count, 0, values.count * MemoryLayout<U>.size] { data.append(little: UInt32(number)) }
            for value in values { data.append(little: convert(value)) }
        }
        switch value {
        case .bool(let value): tag("C"); data.append(value ? 1 : 0)
        case .int(let value): tag("I"); data.append(little: Int32(clamping: value))
        case .long(let value): tag("L"); data.append(little: Int64(value))
        case .double(let value): tag("D"); data.append(little: value.bitPattern)
        case .string(let value): tag("S"); blob(Data(value.utf8))
        case .data(let value): tag("R"); blob(value)
        case .object(let name, let kind): tag("S"); blob(Data("\(name)\u{0}\u{1}\(kind)".utf8))
        case .ints(let list_): list("i", list_) { Int32(clamping: $0) }
        case .longs(let list_): list("l", list_) { Int64($0) }
        case .floats(let list_): list("f", list_) { Float($0).bitPattern }
        case .doubles(let list_): list("d", list_) { $0.bitPattern }
        }
    }

    // MARK: Texto

    static func ascii(_ nodes: [FBXNode]) -> Data {
        var output = "; FBX 7.4.0 project file\n; \(Exporters.credit)\n; ----------------------------------------------------\n\n"
        for node in nodes { node.write(to: &output, level: 0) }
        return Data(output.utf8)
    }

    private func write(to output: inout String, level: Int) {
        let indent = String(repeating: "\t", count: level)
        output += "\(indent)\(name): "
        var array: String?
        let texts = values.map { value -> String in
            switch value {
            case .bool(let value): return value ? "T" : "F"
            case .int(let value), .long(let value): return "\(value)"
            case .double(let value): return JSON.format(value)
            case .string(let value): return FBXNode.quoted(value)
            case .object(let name, let kind): return FBXNode.quoted("\(kind)::\(name)")
            // El SDK de Autodesk deja vacío el primer valor antes del contenido en base64.
            case .data(let value): return ",\n\(indent)\"\(value.base64EncodedString())\""
            case .ints(let list), .longs(let list): array = list.map(String.init).joined(separator: ","); return "*\(list.count)"
            case .floats(let list), .doubles(let list): array = list.map(JSON.format).joined(separator: ","); return "*\(list.count)"
            }
        }
        output += texts.joined(separator: ", ")
        if let array {
            output += " {\n\(indent)\ta: \(array)\n\(indent)}"
        } else if !children.isEmpty || isBlock || values.isEmpty {
            output += " {\n"
            for child in children { child.write(to: &output, level: level + 1) }
            output += "\(indent)}"
        }
        output += "\n"
    }

    private static func quoted(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\"", with: "&quot;").components(separatedBy: .newlines).joined(separator: " ")
        return "\"\(clean)\""
    }
}

private extension Data {
    mutating func patch(little value: UInt32, at offset: Int) {
        Swift.withUnsafeBytes(of: value.littleEndian) { replaceSubrange(offset..<offset + 4, with: $0) }
    }
}

/// FBX 7.4 con jerarquía, materiales, huesos y animaciones, en centímetros.
struct FBXExport {
    static var format: ExportFormat {
        ExportFormat(id: "fbx", title: "FBX", options: [
            // Blender solo abre la variante binaria.
            .encoding(fallback: "binary"), .scale(), .embedTextures(false),
            ExportOption(id: "include_animations", title: tl("codec.common.export_animations"), kind: .toggle, fallback: true),
        ], fileExtension: { _ in "fbx" }, export: { project, options, _ in
            var writer = FBXExport(project, options)
            return writer.run()
        })
    }

    private static let ticksPerSecond = 46_186_158_000.0

    private let scene: ExportScene
    private let isBinary: Bool
    private let embeds: Bool
    private let clips: [ExportClip]
    /// Unidades del modelo a centímetros.
    private let factor: Double

    private var objects: [FBXNode] = []
    private var connections: [FBXNode] = []
    private var ids: [String: Int] = [:]

    private init(_ project: Project, _ options: JSONObject) {
        scene = ExportScene(project, scale: options["scale"]?.double)
        isBinary = options["encoding"]?.string != "ascii"
        embeds = options["embed_textures"]?.bool ?? false
        clips = options["include_animations"]?.bool ?? true ? scene.clips(for: .angles) : []
        factor = 100 / scene.scale
    }

    private mutating func run() -> ExportResult {
        addMaterials()
        addModels()
        for skin in scene.skins { addSkin(skin) }
        for (i, clip) in clips.enumerated() { addAnimation(clip, i) }

        let end = (clips.map(\.duration).max() ?? 0) * FBXExport.ticksPerSecond
        let stamp = ["Version": 1000, "Year": 1970, "Month": 1, "Day": 1, "Hour": 10, "Minute": 0, "Second": 0, "Millisecond": 0]
        var nodes = [FBXNode("FBXHeaderExtension", children: [
            FBXNode("FBXHeaderVersion", .int(1003)), FBXNode("FBXVersion", .int(FBXNode.version)), FBXNode("EncryptionType", .int(0)),
            FBXNode("CreationTimeStamp", children: ["Version", "Year", "Month", "Day", "Hour", "Minute", "Second", "Millisecond"].map { FBXNode($0, .int(stamp[$0] ?? 0)) }),
            FBXNode("Creator", .string(Exporters.credit)),
            FBXNode("SceneInfo", .object("GlobalInfo", "SceneInfo"), .string("UserData"), children: [
                FBXNode("Type", .string("UserData")), FBXNode("Version", .int(100)),
                FBXNode("MetaData", children: [FBXNode("Version", .int(100))] + ["Title", "Subject", "Author", "Keywords", "Revision", "Comment"].map { FBXNode($0, .string("")) }),
                .properties([.property("Original;Compound;;"), .property("Original|ApplicationName;KString;;", text: "BlockPixel"),
                             .property("LastSaved;Compound;;"), .property("LastSaved|ApplicationName;KString;;", text: "BlockPixel")]),
            ]),
        ])]
        if isBinary { nodes.append(FBXNode("FileId", .data(FBXNode.fileID))) }
        nodes += [
            FBXNode("CreationTime", .string(FBXNode.creationTime)), FBXNode("Creator", .string(Exporters.credit)),
            FBXNode("GlobalSettings", children: [FBXNode("Version", .int(1000)), .properties([
                .property("UpAxis;int;Integer;", 1), .property("UpAxisSign;int;Integer;", 1), .property("FrontAxis;int;Integer;", 2),
                .property("FrontAxisSign;int;Integer;", 1), .property("CoordAxis;int;Integer;", 0), .property("CoordAxisSign;int;Integer;", 1),
                .property("OriginalUpAxis;int;Integer;", -1), .property("OriginalUpAxisSign;int;Integer;", 1),
                .property("UnitScaleFactor;double;Number;", 1), .property("OriginalUnitScaleFactor;double;Number;", 1),
                .property("AmbientColor;ColorRGB;Color;", 0, 0, 0), .property("DefaultCamera;KString;;", text: "Producer Perspective"),
                .property("TimeMode;enum;;", 14), .property("TimeSpanStart;KTime;Time;", 0),
                .property("TimeSpanStop;KTime;Time;", end > 0 ? end.rounded() : FBXExport.ticksPerSecond),
                .property("CustomFrameRate;double;Number;", Settings.shared.double("animation_sample_rate")),
            ])]),
            FBXNode("Documents", children: [FBXNode("Count", .int(1)), FBXNode("Document", .long(id("document")), .string("Scene"), .string("Scene"), children: [
                .properties([.property("SourceObject;object;;"), .property("ActiveAnimStackName;KString;;", text: clips.first?.name ?? "")]),
                FBXNode("RootNode", .long(0)),
            ])]),
            FBXNode("References"),
            definitions(),
            FBXNode("Objects", children: objects), FBXNode("Connections", children: connections),
            FBXNode("Takes", children: [FBXNode("Current", .string(clips.first?.name ?? ""))] + clips.map { clip in
                let end = Int(saturating: (clip.duration * FBXExport.ticksPerSecond).rounded())
                return FBXNode("Take", .string(clip.name), children: [FBXNode("FileName", .string("\(clip.name).tak")),
                                                                      FBXNode("LocalTime", .long(0), .long(end)), FBXNode("ReferenceTime", .long(0), .long(end))])
            }),
        ]
        return ExportResult(main: isBinary ? FBXNode.binary(nodes) : FBXNode.ascii(nodes), extras: embeds ? [] : scene.images)
    }

    // MARK: Objetos

    private mutating func id(_ key: String) -> Int {
        if let known = ids[key] { return known }
        ids[key] = 1_000_000 + ids.count
        return 1_000_000 + ids.count - 1
    }

    /// Conecta por clave; sin `parent` va a la raíz.
    private mutating func connect(_ child: String, to parent: String?, property: String? = nil) {
        var node = FBXNode("C", .string(property == nil ? "OO" : "OP"), .long(id(child)), .long(parent.map { id($0) } ?? 0))
        if let property { node.values.append(.string(property)) }
        connections.append(node)
    }

    private mutating func addMaterials() {
        for (i, material) in scene.materials.enumerated() {
            objects.append(FBXNode("Material", .long(id("material\(i)")), .object(material.name, "Material"), .string(""), children: [
                FBXNode("Version", .int(102)), FBXNode("ShadingModel", .string("lambert")), FBXNode("MultiLayer", .int(0)),
                .properties([.property("DiffuseColor;Color;;A", 1, 1, 1), .property("Diffuse;Vector3D;Vector;", 1, 1, 1), .property("Opacity;double;Number;", 1)]),
            ]))
            guard let texture = material.texture else { continue }
            let file = FBXNode.Value.string(material.fileName)
            let wrap: Double = texture.wrap == .repeat ? 0 : 1
            objects.append(FBXNode("Texture", .long(id("texture\(i)")), .object(material.name, "Texture"), .string(""), children: [
                FBXNode("Type", .string("TextureVideoClip")), FBXNode("Version", .int(202)), FBXNode("TextureName", .object(material.name, "Texture")),
                .properties([.property("WrapModeU;enum;;", wrap), .property("WrapModeV;enum;;", wrap), .property("UseMaterial;bool;;", 1)]),
                FBXNode("Media", .object(material.name, "Video")), FBXNode("FileName", file), FBXNode("RelativeFilename", file),
                FBXNode("ModelUVTranslation", .double(0), .double(0)), FBXNode("ModelUVScaling", .double(1), .double(1)),
                FBXNode("Texture_Alpha_Source", .string("None")), FBXNode("Cropping", .int(0), .int(0), .int(0), .int(0)),
            ]))
            var video = FBXNode("Video", .long(id("video\(i)")), .object(material.name, "Video"), .string("Clip"), children: [
                FBXNode("Type", .string("Clip")), .properties([.property("Path;KString;XRefUrl;", text: material.fileName)]), FBXNode("UseMipMap", .int(0)),
                FBXNode("Filename", file), FBXNode("RelativeFilename", file),
            ])
            if embeds, let image = material.image { video.children.append(FBXNode("Content", .data(image.data))) }
            objects.append(video)
            connect("texture\(i)", to: "material\(i)", property: "DiffuseColor")
            if material.alpha != .opaque { connect("texture\(i)", to: "material\(i)", property: "TransparentColor") }
            connect("video\(i)", to: "texture\(i)")
        }
    }

    private mutating func addModels() {
        var names = UniqueNames()
        for item in scene.items {
            let node = item.node, name = names.take(item.name), mesh = scene.meshes[node.id]
            let isBone = node.kind == .armatureBone
            var properties: [FBXNode] = [.property("RotationActive;bool;;", 1), .property("InheritType;enum;;", 1), .property("ScalingMax;Vector3D;Vector;", 0, 0, 0)]
            if isBone || mesh != nil || node.kind == .armature { properties.append(.property("DefaultAttributeIndex;int;Integer;", 0)) }
            let p = item.position * factor, r = item.rotation
            // El orden 0 de FBX gira primero en X y al final en Z, igual que el modelo.
            properties += [.property("RotationOrder;enum;;", 0), .property("Lcl Translation;Lcl Translation;;A", p.x, p.y, p.z),
                           .property("Lcl Rotation;Lcl Rotation;;A", r.x, r.y, r.z), .property("Lcl Scaling;Lcl Scaling;;A", 1, 1, 1)]
            objects.append(FBXNode("Model", .long(id(node.id)), .object(name, "Model"), .string(isBone ? "LimbNode" : mesh != nil ? "Mesh" : "Null"), children: [
                FBXNode("Version", .int(232)), .properties(properties), FBXNode("Shading", .bool(true)), FBXNode("Culling", .string("CullingOff")),
            ]))
            connect(node.id, to: item.parent)
            if isBone || node.kind == .armature {
                let key = node.id + ".attribute"
                var attribute = FBXNode("NodeAttribute", .long(id(key)), .object(name, "NodeAttribute"), .string(isBone ? "LimbNode" : "Null"))
                if isBone { attribute.children.append(.properties([.property("Size;double;Number;", (node.bone?.length ?? 8) * factor)])) }
                attribute.children.append(FBXNode("TypeFlags", .string(isBone ? "Skeleton" : "Null")))
                objects.append(attribute)
                connect(key, to: node.id)
            }
            if let mesh { addGeometry(mesh, node.id, name) }
        }
    }

    private mutating func addGeometry(_ mesh: ExportMesh, _ owner: String, _ name: String) {
        let materials = mesh.materials, key = owner + ".geometry"
        var polygons = mesh.corners
        // La última esquina de cada polígono va negada.
        for face in mesh.faces { polygons[face.corners.upperBound - 1] = -1 - polygons[face.corners.upperBound - 1] }
        func layer(_ name: String, _ mapping: String, _ reference: String, _ data: FBXNode) -> FBXNode {
            FBXNode(name, .int(0), children: [FBXNode("Version", .int(101)), FBXNode("Name", .string("")), FBXNode("MappingInformationType", .string(mapping)),
                                              FBXNode("ReferenceInformationType", .string(reference)), data])
        }
        let slots = Dictionary(uniqueKeysWithValues: materials.enumerated().map { ($1, $0) })
        objects.append(FBXNode("Geometry", .long(id(key)), .object(name, "Geometry"), .string("Mesh"), children: [
            FBXNode("Vertices", .doubles(mesh.points.flatMap { [$0.x * factor, $0.y * factor, $0.z * factor] })),
            FBXNode("PolygonVertexIndex", .ints(polygons)), FBXNode("GeometryVersion", .int(124)),
            layer("LayerElementNormal", "ByPolygonVertex", "Direct", FBXNode("Normals", .doubles(mesh.normals.flatMap { [$0.x, $0.y, $0.z] }))),
            layer("LayerElementUV", "ByPolygonVertex", "Direct", FBXNode("UV", .doubles(mesh.uvs.flatMap { [$0.x, 1 - $0.y] }))),
            layer("LayerElementMaterial", materials.count > 1 ? "ByPolygon" : "AllSame", "IndexToDirect",
                  FBXNode("Materials", .ints(materials.count > 1 ? mesh.faces.map { slots[$0.material] ?? 0 } : [0]))),
            FBXNode("Layer", .int(0), children: [FBXNode("Version", .int(100))] + ["LayerElementNormal", "LayerElementMaterial", "LayerElementUV"].map {
                FBXNode("LayerElement", children: [FBXNode("Type", .string($0)), FBXNode("TypedIndex", .int(0))])
            }),
        ]))
        connect(key, to: owner)
        for material in materials { connect("material\(material)", to: owner) }
    }

    // MARK: Huesos

    private func matrix(_ name: String, _ value: M4) -> FBXNode {
        var value = value
        value.columns.3 = V4(value.translation * factor, 1)
        return FBXNode(name, .doubles((0..<16).map { value[$0 / 4][$0 % 4] }))
    }

    private mutating func addSkin(_ group: ExportScene.Skin) {
        for mesh in group.meshes {
            guard let world = scene[mesh]?.world, let name = scene[mesh]?.name, let influences = scene.influences[mesh] else { continue }
            let skin = mesh + ".skin"
            objects.append(FBXNode("Deformer", .long(id(skin)), .object(name, "Deformer"), .string("Skin"),
                                   children: [FBXNode("Version", .int(101)), FBXNode("Link_DeformAcuracy", .double(50))]))
            connect(skin, to: mesh + ".geometry")
            for (i, bone) in group.bones.enumerated() {
                guard let item = scene[bone] else { continue }
                var points: [Int] = [], weights: [Double] = []
                for (point, list) in influences.enumerated() {
                    for influence in list where influence.bone == i { points.append(point); weights.append(influence.weight) }
                }
                guard !points.isEmpty else { continue }
                let key = "\(mesh).skin.\(bone)"
                objects.append(FBXNode("Deformer", .long(id(key)), .object(item.name, "SubDeformer"), .string("Cluster"), children: [
                    FBXNode("Version", .int(100)), FBXNode("UserData", .string(""), .string("")),
                    FBXNode("Indexes", .ints(points)), FBXNode("Weights", .doubles(weights)),
                    // En el archivo, Transform es la malla vista desde el hueso y no en el mundo.
                    matrix("Transform", item.world.inverse * world), matrix("TransformLink", item.world),
                ]))
                connect(key, to: skin)
                connect(bone, to: key)
            }
        }
        let posed = [group.armature] + group.bones + group.meshes
        objects.append(FBXNode("Pose", .long(id(group.armature + ".pose")), .object(scene[group.armature]?.name ?? "", "Pose"), .string("BindPose"), children: [
            FBXNode("Type", .string("BindPose")), FBXNode("Version", .int(100)), FBXNode("NbPoseNodes", .int(posed.count)),
        ] + posed.map { node in
            FBXNode("PoseNode", children: [FBXNode("Node", .long(id(node))), matrix("Matrix", scene[node]?.world ?? .identity)])
        }))
    }

    // MARK: Animaciones

    private mutating func addAnimation(_ clip: ExportClip, _ index: Int) {
        let stack = "stack\(index)", layer = "layer\(index)"
        let end = (clip.duration * FBXExport.ticksPerSecond).rounded()
        objects.append(FBXNode("AnimationStack", .long(id(stack)), .object(clip.name, "AnimStack"), .string(""), children: [
            .properties([.property("LocalStop;KTime;Time;", end), .property("ReferenceStop;KTime;Time;", end)]),
        ]))
        var layerNode = FBXNode("AnimationLayer", .long(id(layer)), .object(clip.name, "AnimLayer"), .string(""))
        layerNode.isBlock = true
        objects.append(layerNode)
        connect(layer, to: stack)
        for (i, track) in clip.tracks.enumerated() {
            let key = "\(stack).\(i)", scale = track.channel == .position ? factor : 1
            let (letter, property) = track.channel == .position ? ("T", "Lcl Translation") : track.channel == .rotation ? ("R", "Lcl Rotation") : ("S", "Lcl Scaling")
            let first = (track.values.first ?? .zero) * scale
            objects.append(FBXNode("AnimationCurveNode", .long(id(key)), .object(letter, "AnimCurveNode"), .string(""), children: [
                .properties([.property("d|X;Number;;A", first.x), .property("d|Y;Number;;A", first.y), .property("d|Z;Number;;A", first.z)]),
            ]))
            connect(key, to: layer)
            connect(key, to: track.node, property: property)
            let times = track.times.map { Int(saturating: ($0 * FBXExport.ticksPerSecond).rounded()) }
            for (axis, name) in ["X", "Y", "Z"].enumerated() {
                objects.append(FBXNode("AnimationCurve", .long(id(key + name)), .object("", "AnimCurve"), .string(""), children: [
                    FBXNode("Default", .double(first[axis])), FBXNode("KeyVer", .int(4008)), FBXNode("KeyTime", .longs(times)),
                    FBXNode("KeyValueFloat", .floats(track.values.map { $0[axis] * scale })),
                    // Interpolación lineal para todos los keyframes.
                    FBXNode("KeyAttrFlags", .ints([24836])), FBXNode("KeyAttrDataFloat", .floats([0, 0, 0, 0])), FBXNode("KeyAttrRefCount", .ints([times.count])),
                ]))
                connect(key + name, to: key, property: "d|\(name)")
            }
        }
    }

    // MARK: Definiciones

    private func definitions() -> FBXNode {
        var templates: [String: FBXNode] = [:], current = ""
        for line in FBXExport.templates.split(separator: "\n") {
            if line.hasPrefix("# ") {
                let parts = line.dropFirst(2).split(separator: " ").map(String.init)
                current = parts[0]
                templates[current] = FBXNode("PropertyTemplate", .string(parts[1]), children: [.properties([])])
            } else {
                let parts = line.components(separatedBy: ";"), value = parts.count > 4 ? parts[4] : ""
                templates[current]?.children[0].children.append(.property(parts.prefix(4).joined(separator: ";"), value.split(separator: ",").compactMap { Double($0) }, value))
            }
        }
        var counts: [(name: String, count: Int)] = [("GlobalSettings", 1)]
        for object in objects {
            if let i = counts.firstIndex(where: { $0.name == object.name }) { counts[i].count += 1 } else { counts.append((object.name, 1)) }
        }
        return FBXNode("Definitions", children: [FBXNode("Version", .int(100)), FBXNode("Count", .int(objects.count + 1))] + counts.map { entry in
            FBXNode("ObjectType", .string(entry.name), children: [FBXNode("Count", .int(entry.count))] + (templates[entry.name].map { [$0] } ?? []))
        })
    }

    /// Valores por defecto de cada clase, los mismos que declara el SDK de Autodesk.
    private static let templates = """
    # NodeAttribute FbxNull
    Color;ColorRGB;Color;;0.8,0.8,0.8
    Size;double;Number;;100
    Look;enum;;;1
    # Model FbxNode
    QuaternionInterpolate;enum;;;0
    RotationOffset;Vector3D;Vector;;0,0,0
    RotationPivot;Vector3D;Vector;;0,0,0
    ScalingOffset;Vector3D;Vector;;0,0,0
    ScalingPivot;Vector3D;Vector;;0,0,0
    TranslationActive;bool;;;0
    TranslationMin;Vector3D;Vector;;0,0,0
    TranslationMax;Vector3D;Vector;;0,0,0
    TranslationMinX;bool;;;0
    TranslationMinY;bool;;;0
    TranslationMinZ;bool;;;0
    TranslationMaxX;bool;;;0
    TranslationMaxY;bool;;;0
    TranslationMaxZ;bool;;;0
    RotationOrder;enum;;;0
    RotationSpaceForLimitOnly;bool;;;0
    RotationStiffnessX;double;Number;;0
    RotationStiffnessY;double;Number;;0
    RotationStiffnessZ;double;Number;;0
    AxisLen;double;Number;;10
    PreRotation;Vector3D;Vector;;0,0,0
    PostRotation;Vector3D;Vector;;0,0,0
    RotationActive;bool;;;0
    RotationMin;Vector3D;Vector;;0,0,0
    RotationMax;Vector3D;Vector;;0,0,0
    RotationMinX;bool;;;0
    RotationMinY;bool;;;0
    RotationMinZ;bool;;;0
    RotationMaxX;bool;;;0
    RotationMaxY;bool;;;0
    RotationMaxZ;bool;;;0
    InheritType;enum;;;0
    ScalingActive;bool;;;0
    ScalingMin;Vector3D;Vector;;0,0,0
    ScalingMax;Vector3D;Vector;;1,1,1
    ScalingMinX;bool;;;0
    ScalingMinY;bool;;;0
    ScalingMinZ;bool;;;0
    ScalingMaxX;bool;;;0
    ScalingMaxY;bool;;;0
    ScalingMaxZ;bool;;;0
    GeometricTranslation;Vector3D;Vector;;0,0,0
    GeometricRotation;Vector3D;Vector;;0,0,0
    GeometricScaling;Vector3D;Vector;;1,1,1
    MinDampRangeX;double;Number;;0
    MinDampRangeY;double;Number;;0
    MinDampRangeZ;double;Number;;0
    MaxDampRangeX;double;Number;;0
    MaxDampRangeY;double;Number;;0
    MaxDampRangeZ;double;Number;;0
    MinDampStrengthX;double;Number;;0
    MinDampStrengthY;double;Number;;0
    MinDampStrengthZ;double;Number;;0
    MaxDampStrengthX;double;Number;;0
    MaxDampStrengthY;double;Number;;0
    MaxDampStrengthZ;double;Number;;0
    PreferedAngleX;double;Number;;0
    PreferedAngleY;double;Number;;0
    PreferedAngleZ;double;Number;;0
    LookAtProperty;object;;
    UpVectorProperty;object;;
    Show;bool;;;1
    NegativePercentShapeSupport;bool;;;1
    DefaultAttributeIndex;int;Integer;;-1
    Freeze;bool;;;0
    LODBox;bool;;;0
    Lcl Translation;Lcl Translation;;A;0,0,0
    Lcl Rotation;Lcl Rotation;;A;0,0,0
    Lcl Scaling;Lcl Scaling;;A;1,1,1
    Visibility;Visibility;;A;1
    Visibility Inheritance;Visibility Inheritance;;;1
    # Geometry FbxMesh
    Color;ColorRGB;Color;;0.8,0.8,0.8
    BBoxMin;Vector3D;Vector;;0,0,0
    BBoxMax;Vector3D;Vector;;0,0,0
    Primary Visibility;bool;;;1
    Casts Shadows;bool;;;1
    Receive Shadows;bool;;;1
    # Material FbxSurfaceLambert
    ShadingModel;KString;;;Lambert
    MultiLayer;bool;;;0
    EmissiveColor;Color;;A;0,0,0
    EmissiveFactor;Number;;A;1
    AmbientColor;Color;;A;0.2,0.2,0.2
    AmbientFactor;Number;;A;1
    DiffuseColor;Color;;A;0.8,0.8,0.8
    DiffuseFactor;Number;;A;1
    Bump;Vector3D;Vector;;0,0,0
    NormalMap;Vector3D;Vector;;0,0,0
    BumpFactor;double;Number;;1
    TransparentColor;Color;;A;0,0,0
    TransparencyFactor;Number;;A;0
    DisplacementColor;ColorRGB;Color;;0,0,0
    DisplacementFactor;double;Number;;1
    VectorDisplacementColor;ColorRGB;Color;;0,0,0
    VectorDisplacementFactor;double;Number;;1
    # Texture FbxFileTexture
    TextureTypeUse;enum;;;0
    Texture alpha;Number;;A;1
    CurrentMappingType;enum;;;0
    WrapModeU;enum;;;0
    WrapModeV;enum;;;0
    UVSwap;bool;;;0
    PremultiplyAlpha;bool;;;1
    Translation;Vector;;A;0,0,0
    Rotation;Vector;;A;0,0,0
    Scaling;Vector;;A;1,1,1
    TextureRotationPivot;Vector3D;Vector;;0,0,0
    TextureScalingPivot;Vector3D;Vector;;0,0,0
    CurrentTextureBlendMode;enum;;;1
    UVSet;KString;;;default
    UseMaterial;bool;;;0
    UseMipMap;bool;;;0
    # Video FbxVideo
    ImageSequence;bool;;;0
    ImageSequenceOffset;int;Integer;;0
    FrameRate;double;Number;;0
    LastFrame;int;Integer;;0
    Width;int;Integer;;0
    Height;int;Integer;;0
    Path;KString;XRefUrl;;
    StartFrame;int;Integer;;0
    StopFrame;int;Integer;;0
    PlaySpeed;double;Number;;0
    Offset;KTime;Time;;0
    InterlaceMode;enum;;;0
    FreeRunning;bool;;;0
    Loop;bool;;;0
    AccessMode;enum;;;0
    # AnimationStack FbxAnimStack
    Description;KString;;;
    LocalStart;KTime;Time;;0
    LocalStop;KTime;Time;;0
    ReferenceStart;KTime;Time;;0
    ReferenceStop;KTime;Time;;0
    # AnimationLayer FbxAnimLayer
    Weight;Number;;A;100
    Mute;bool;;;0
    Solo;bool;;;0
    Lock;bool;;;0
    Color;ColorRGB;Color;;0.8,0.8,0.8
    BlendMode;enum;;;0
    RotationAccumulationMode;enum;;;0
    ScaleAccumulationMode;enum;;;0
    BlendModeBypass;ULongLong;;;0
    # AnimationCurveNode FbxAnimCurveNode
    d;Compound;;
    """
}
