import Metal
import MetalKit
import simd

enum ViewMode: Int, CaseIterable {
    case textured, solid, normals, uv, material, weights, wireframe

    var id: String { ["textured", "solid", "normal", "uv", "material", "vertex_weight", "wireframe"][rawValue] }

    var title: String {
        switch self {
        case .textured: return tr("Con textura", "Textured")
        case .solid: return tr("Sólido", "Solid")
        case .normals: return tr("Normales", "Normals")
        case .uv: return tr("Damero UV", "UV checker")
        case .material: return tr("Material (PBR)", "Material (PBR)")
        case .weights: return tr("Pesos de hueso", "Bone weights")
        case .wireframe: return tr("Alambre", "Wireframe")
        }
    }
}

/// Lo que hace falta para dibujar un cuadro.
struct RenderInput {
    var project: Project
    var camera: Camera
    var viewMode = ViewMode.textured
    var pose: Pose?
    /// Cuadro actual de cada textura animada.
    var frames: [String: (current: Int, next: Int, mix: Double)] = [:]
    /// Resaltado por nodo: color y fuerza en alfa.
    var tints: [NodeID: Pixel] = [:]
    var overlay = Overlay()
    var activeBone: NodeID?
    var shading = true
    var brightness = 1.0
    var toneMapping = 0
    var doubleSided = false
    /// Muestra punteadas las caras vistas desde atrás, en lugar de esconderlas.
    var dotsBackFaces = false
    var checkerboard = true
    var transparentBackground = false
    var references: [ReferenceImage] = []
    var background = (top: Pixel(hex: "#454259")!, bottom: Pixel(hex: "#1c1a26")!)
}

final class Renderer {
    private struct FrameUniforms {
        var viewProjection: simd_float4x4
        var view: simd_float4x4
        var eye: SIMD4<Float>
        var viewport: SIMD2<Float>
        var brightness: Float
        var time: Float = 0
        var viewMode: UInt32
        var shading: UInt32
        var toneMapping: UInt32
        var pixelScale: Float
    }

    private struct NodeUniforms {
        var model: simd_float4x4
        var normal: simd_float4x4
        var tint: SIMD4<Float>
    }

    private struct MaterialUniforms {
        var frame: Float = 0
        var nextFrame: Float = 0
        var frameMix: Float = 0
        var frameCount: Float = 1
        var wrap: UInt32 = 0
        var hasTexture: UInt32 = 0
        var kind: UInt32 = 0
        var sides: UInt32 = 1
        var size = SIMD2<Float>(16, 16)
        var maps: UInt32 = 0
        var opacity: Float = 1
        var baseColor = SIMD4<Float>(1, 1, 1, 1)
        var mer = SIMD4<Float>(0, 0, 1, 0)
    }

    private struct BackgroundUniforms {
        var top: SIMD4<Float>
        var bottom: SIMD4<Float>
        var checker: UInt32
        var cell: Float = 12
    }

    private struct TextureEntry {
        var texture: MTLTexture
        var stamps: [UInt64]
    }

    private struct Batch {
        var key: MaterialKey
        var buffer: MTLBuffer
        var count: Int
    }

    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float

    let device: MTLDevice
    let queue: MTLCommandQueue
    let sampleCount: Int
    let scene = SceneCache()

    private let opaque, blended, line, point, flat, background, canvas: MTLRenderPipelineState
    private let depthWrite, depthRead, depthNone: MTLDepthStencilState
    private let blank: MTLTexture
    private var textures: [String: TextureEntry] = [:]
    private var batches: [Batch] = []
    private var skinBuffer: MTLBuffer?
    private var joints: [NodeID] = []
    private var batchVersion = -1
    private var weightSignature = 0

    /// Los shaders se compilan una sola vez aunque haya varias ventanas.
    nonisolated(unsafe) private static var library: MTLLibrary?

    init(device: MTLDevice, sampleCount: Int = 4) throws {
        self.device = device
        self.sampleCount = device.supportsTextureSampleCount(sampleCount) ? sampleCount : 1
        guard let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.queue = queue
        let library = try Renderer.library ?? device.makeLibrary(source: Shaders.source, options: nil)
        Renderer.library = library
        let samples = self.sampleCount

        func pipeline(_ vertex: String, _ fragment: String, blend: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.rasterSampleCount = samples
            descriptor.depthAttachmentPixelFormat = Renderer.depthFormat
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = Renderer.colorFormat
            if blend {
                // Los shaders entregan color premultiplicado.
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        opaque = try pipeline("meshVertex", "opaqueFragment", blend: false)
        blended = try pipeline("meshVertex", "blendedFragment", blend: true)
        line = try pipeline("lineVertex", "flatFragment", blend: true)
        point = try pipeline("pointVertex", "pointFragment", blend: true)
        flat = try pipeline("flatVertex", "flatFragment", blend: true)
        background = try pipeline("backgroundVertex", "backgroundFragment", blend: false)
        canvas = try pipeline("canvasVertex", "canvasFragment", blend: true)

        func depth(_ compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)!
        }
        depthWrite = depth(.lessEqual, write: true)
        depthRead = depth(.lessEqual, write: false)
        depthNone = depth(.always, write: false)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        blank = device.makeTexture(descriptor: descriptor)!
        var white = Pixel.white
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
    }

    // MARK: Texturas

    /// Sube solo los mosaicos que cambiaron.
    func gpuTexture(_ texture: Texture) -> MTLTexture {
        let bitmap = texture.bitmap
        var entry: TextureEntry
        if let cached = textures[texture.id], cached.texture.width == bitmap.width, cached.texture.height == bitmap.height {
            if cached.stamps == bitmap.stamps { return cached.texture }
            entry = cached
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: bitmap.width, height: bitmap.height, mipmapped: false)
            descriptor.usage = .shaderRead
            entry = TextureEntry(texture: device.makeTexture(descriptor: descriptor)!, stamps: Array(repeating: 0, count: bitmap.tiles.count))
        }
        for i in bitmap.tiles.indices where entry.stamps[i] != bitmap.stamps[i] {
            let x = i % bitmap.columns * Bitmap.side, y = i / bitmap.columns * Bitmap.side
            let region = MTLRegionMake2D(x, y, min(Bitmap.side, bitmap.width - x), min(Bitmap.side, bitmap.height - y))
            bitmap.tiles[i].withUnsafeBytes {
                entry.texture.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: Bitmap.side * 4)
            }
        }
        entry.stamps = bitmap.stamps
        textures[texture.id] = entry
        return entry.texture
    }

    // MARK: Lotes

    /// Une la geometría de todos los nodos en un búfer por material.
    private func rebuildBatches(_ input: RenderInput) {
        let project = input.project
        var hasher = Hasher()
        let bones = project.bones
        for id in bones { hasher.combine(id); hasher.combine(project.stamp(of: id)) }
        hasher.combine(input.viewMode == .weights ? input.activeBone : nil)
        hasher.combine(input.viewMode == .weights)
        let signature = hasher.finalize()
        guard scene.version != batchVersion || signature != weightSignature else { return }
        // Lo habitual al arrastrar: cambian pocos nodos y el resto queda como estaba.
        if scene.version == batchVersion + 1, signature == weightSignature, scene.textureSignature == mergedScene, bones.isEmpty, input.viewMode != .weights,
           let changes = scene.changes, patch(changes, project) {
            batchVersion = scene.version
            return
        }
        batchVersion = scene.version
        weightSignature = signature
        // Tamaños UV de las texturas: si cambian hay que reescribir todos los nodos.
        let sceneSignature = scene.textureSignature
        joints = bones
        let jointIndex = Dictionary(uniqueKeysWithValues: bones.enumerated().map { ($1, $0) })

        var skins: [GPUSkin] = []
        var skinBase: [NodeID: Int] = [:]
        var shown: [NodeID: [UInt8]] = [:]
        for id in scene.order {
            guard let mesh = project[id]?.mesh, let armature = project.armature(of: id) else { continue }
            let owned = project.subtree(armature).filter { project[$0]?.kind == .armatureBone }
            guard !owned.isEmpty else { continue }
            skinBase[id] = skins.count
            var amounts = [UInt8](repeating: 0, count: mesh.points.count)
            for i in mesh.points.indices {
                let key = Bone.weightKey(mesh: id, vertex: mesh.keys[i])
                var list = owned.compactMap { bone in project[bone]!.bone!.weights[key].map { (jointIndex[bone]!, $0) } }.filter { $0.1 > 0 }
                list.sort { $0.1 > $1.1 }
                var skin = GPUSkin(joints: .zero, weights: .zero)
                let total = list.prefix(4).reduce(0) { $0 + $1.1 }
                for (slot, item) in list.prefix(4).enumerated() {
                    skin.joints[slot] = UInt16(item.0)
                    skin.weights[slot] = Float(item.1 / total)
                }
                skins.append(skin)
                if let bone = input.activeBone { amounts[i] = UInt8(clamp((project[bone]?.bone?.weights[key] ?? 0) * 255, 0, 255)) }
            }
            shown[id] = amounts
        }
        skinBuffer = skins.isEmpty ? nil : device.makeBuffer(bytes: skins, length: MemoryLayout<GPUSkin>.stride * skins.count)

        /// Copia los vértices de un nodo a su lugar en el búfer, con su índice y su peso.
        func write(_ vertices: [GPUVertex], node: Int, id: NodeID, to target: UnsafeMutablePointer<GPUVertex>) {
            let base = skinBase[id], amounts = shown[id], isMesh = project[id]?.mesh != nil, showsWeights = input.viewMode == .weights
            for i in vertices.indices {
                var vertex = vertices[i]
                let source = Int(vertex.skin)
                vertex.node = UInt32(node)
                vertex.skin = GPUVertex.noSkin
                if isMesh, let base {
                    if skins[base + source].weights.x > 0 { vertex.skin = UInt32(base + source) }
                    vertex.color = vertex.color & 0x00FFFFFF | UInt32(amounts?[source] ?? 0) << 24
                } else if showsWeights { vertex.color &= 0x00FFFFFF }
                target[i] = vertex
            }
        }

        // Si cada nodo ocupa lo mismo que antes, solo se reescriben los que cambiaron.
        var layout: [Segment] = [], counts: [MaterialKey: Int] = [:], keys: [MaterialKey] = []
        for (index, id) in scene.order.enumerated() {
            for (part, item) in (scene.geometry(id)?.parts ?? []).enumerated() {
                if counts[item.key] == nil { counts[item.key] = 0; keys.append(item.key) }
                layout.append(Segment(id: id, node: index, part: part, key: item.key, start: counts[item.key]!, count: item.vertices.count, stamp: project[id]!.stamp))
                counts[item.key]! += item.vertices.count
            }
        }
        let sameSkin = signature == mergedSignature && sceneSignature == mergedScene
        let canPatch = sameSkin && layout.count == segments.count && zip(layout, segments).allSatisfy { $0.sameSpace(as: $1) }
        if canPatch { lastCommands?.waitUntilCompleted() } else {
            batches = keys.compactMap { key in
                guard let count = counts[key], count > 0, let buffer = device.makeBuffer(length: MemoryLayout<GPUVertex>.stride * count) else { return nil }
                return Batch(key: key, buffer: buffer, count: count)
            }
        }
        let targets = Dictionary(uniqueKeysWithValues: batches.map { ($0.key, $0.buffer.contents().assumingMemoryBound(to: GPUVertex.self)) })
        for (i, segment) in layout.enumerated() where !canPatch || segment.stamp != segments[i].stamp {
            guard let target = targets[segment.key], let geometry = scene.geometry(segment.id) else { continue }
            write(geometry.parts[segment.part].vertices, node: segment.node, id: segment.id, to: target + segment.start)
        }
        (segments, mergedSignature, mergedScene) = (layout, signature, sceneSignature)
    }

    /// Lugar que ocupa la geometría de un nodo dentro de su lote.
    private struct Segment {
        var id: NodeID
        var node: Int
        var part: Int
        var key: MaterialKey
        var start: Int
        var count: Int
        var stamp: UInt64

        func sameSpace(as other: Segment) -> Bool { id == other.id && node == other.node && part == other.part && key == other.key && start == other.start && count == other.count }
    }

    private var segments: [Segment] = []

    /// Reescribe solo los nodos indicados. Devuelve false si alguno ya no ocupa el mismo espacio.
    private func patch(_ changes: [Int], _ project: Project) -> Bool {
        var targets: [(range: Range<Int>, parts: [(key: MaterialKey, vertices: [GPUVertex])])] = []
        for node in changes {
            guard scene.order.indices.contains(node), let parts = scene.geometry(scene.order[node])?.parts else { return false }
            // Los segmentos van ordenados por nodo.
            var low = 0, high = segments.count
            while low < high { let middle = (low + high) / 2; if segments[middle].node < node { low = middle + 1 } else { high = middle } }
            let range = low..<(low + parts.count)
            guard range.upperBound <= segments.count, range.upperBound == segments.count || segments[range.upperBound].node != node,
                  zip(range, parts).allSatisfy({ segments[$0].node == node && segments[$0].key == $1.key && segments[$0].count == $1.vertices.count }) else { return false }
            targets.append((range, parts))
        }
        lastCommands?.waitUntilCompleted()
        for (range, parts) in targets {
            for (i, part) in zip(range, parts) {
                guard let buffer = batches.first(where: { $0.key == part.key })?.buffer else { return false }
                let target = buffer.contents().assumingMemoryBound(to: GPUVertex.self) + segments[i].start
                for v in part.vertices.indices {
                    var vertex = part.vertices[v]
                    (vertex.node, vertex.skin) = (UInt32(segments[i].node), GPUVertex.noSkin)
                    target[v] = vertex
                }
                segments[i].stamp = project.stamp(of: segments[i].id) ?? 0
            }
        }
        return true
    }

    private var mergedSignature = 0
    private var mergedScene = 0
    private var lastCommands: MTLCommandBuffer?

    // MARK: Dibujo

    func draw(_ input: RenderInput, pass: MTLRenderPassDescriptor, commands: MTLCommandBuffer, size: CGSize, pixelScale: Double) {
        guard size.width > 0, size.height > 0 else { return }
        scene.update(input.project)
        rebuildBatches(input)
        lastCommands = commands
        for id in textures.keys where !id.hasPrefix("reference-") && input.project.textureIndex(id) == nil { textures[id] = nil }
        let uploaded = Dictionary(uniqueKeysWithValues: input.project.textures.map { ($0.id, gpuTexture($0)) })

        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        let camera = input.camera, aspect = Double(size.width / size.height)
        var frame = FrameUniforms(
            viewProjection: camera.viewProjection(aspect: aspect).float, view: camera.view.float,
            eye: SIMD4<Float>(camera.eye.float, camera.isOrthographic ? 1 : 0),
            viewport: SIMD2<Float>(Float(size.width), Float(size.height)), brightness: Float(input.brightness),
            viewMode: UInt32(input.viewMode == .wireframe ? 0 : input.viewMode.rawValue), shading: input.shading ? 1 : 0,
            toneMapping: UInt32(input.toneMapping), pixelScale: Float(pixelScale))
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)

        if !input.transparentBackground {
            var uniforms = BackgroundUniforms(top: input.background.top.floats, bottom: input.background.bottom.floats, checker: input.checkerboard ? 1 : 0)
            encoder.setRenderPipelineState(background)
            encoder.setDepthStencilState(depthNone)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BackgroundUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        let viewSize = CGSize(width: size.width / pixelScale, height: size.height / pixelScale)
        drawReferences(input.references.filter { $0.layer == "background" }, encoder, viewSize)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)

        if !scene.order.isEmpty, input.viewMode != .wireframe {
            bindNodes(input, encoder)
            let ordered = batches.sorted { Renderer.rank($0.key.order) < Renderer.rank($1.key.order) }
            encoder.setRenderPipelineState(opaque)
            encoder.setDepthStencilState(depthWrite)
            encoder.setFrontFacing(.counterClockwise)
            for batch in ordered { draw(batch, input, uploaded, encoder) }
            encoder.setRenderPipelineState(blended)
            encoder.setDepthStencilState(depthRead)
            for batch in ordered where input.viewMode == .textured || input.viewMode == .material || input.dotsBackFaces { draw(batch, input, uploaded, encoder) }
        }
        draw(input.overlay.depth, encoder, depth: depthRead, bias: 0.00004)
        draw(input.overlay.front, encoder, depth: depthNone, bias: 0)
        drawReferences(input.references.filter { $0.layer != "background" }, encoder, viewSize)
    }

    // MARK: Imágenes de referencia

    private var referenceImages: [String: (source: String, texture: Texture)] = [:]

    /// Imágenes planas sobre la vista; su posición se mide en puntos desde el centro.
    private func drawReferences(_ list: [ReferenceImage], _ encoder: MTLRenderCommandEncoder, _ view: CGSize) {
        for item in list where item.visible && item.opacity > 0 {
            if referenceImages[item.id]?.source != item.source {
                let bitmap = Bitmap(dataURL: item.source) ?? (item.source.hasPrefix("/") ? (try? Data(contentsOf: URL(fileURLWithPath: item.source))).flatMap(Bitmap.init(data:)) : nil)
                guard let bitmap else { continue }
                referenceImages[item.id] = (item.source, Texture(name: item.name, bitmap: bitmap, id: "reference-" + item.id))
            }
            guard let image = referenceImages[item.id]?.texture else { continue }
            let w = Double(image.width), h = Double(image.height)
            let scale = V3(item.size.x / w * (item.flipX ? -1 : 1), item.size.y / h * (item.flipY ? -1 : 1), 1)
            // Píxeles de la imagen → puntos de la vista → coordenadas de recorte.
            let place = M4(translation: V3(Double(view.width) / 2 + item.position.x, Double(view.height) / 2 + item.position.y, 0))
                * M4(rotation: Quat(angle: radians(item.rotation), axis: .unitZ)) * M4(scale: scale) * M4(translation: V3(-w / 2, -h / 2, 0))
            let clip = M4(translation: V3(-1, 1, 0)) * M4(scale: V3(2 / Double(view.width), -2 / Double(view.height), 1))
            var frame = FrameUniforms(viewProjection: (clip * place).float, view: matrix_identity_float4x4, eye: .zero, viewport: .one, brightness: 1, viewMode: 0, shading: 0, toneMapping: 0, pixelScale: 1)
            var uniforms = CanvasUniforms(rect: SIMD4<Float>(0, 0, Float(w), Float(h)), size: V2(w, h).float, opacity: Float(item.opacity), checker: 0, checkerA: .zero, checkerB: .zero, shift: 0)
            encoder.setRenderPipelineState(canvas)
            encoder.setDepthStencilState(depthNone)
            encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 1)
            encoder.setFragmentTexture(gpuTexture(image), index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private static func rank(_ order: RenderOrder) -> Int { order == .behind ? 0 : order == .normal ? 1 : 2 }

    private func bindNodes(_ input: RenderInput, _ encoder: MTLRenderCommandEncoder) {
        let project = input.project
        // Al orbitar solo cambia la cámara: las matrices de los nodos siguen sirviendo.
        if input.pose == nil, let cache = nodeCache, cache.version == project.version, cache.scene == scene.version, cache.tints == input.tints {
            encoder.setVertexBuffer(cache.nodes, offset: 0, index: 1)
            encoder.setVertexBuffer(cache.joints, offset: 0, index: 4)
            bindSkins(encoder)
            return
        }
        let billboards = Set(project.billboards)
        let world = project.worldMatrices(pose: input.pose)
        var nodes: [NodeUniforms] = []
        nodes.reserveCapacity(scene.order.count)
        for id in scene.order {
            var matrix = world[id] ?? .identity
            if billboards.contains(id), let node = project[id] { matrix = SceneCache.billboardMatrix(node, world: matrix, camera: input.camera) }
            let tint = input.tints[id]?.floats ?? .zero
            nodes.append(NodeUniforms(model: matrix.float, normal: matrix.normalMatrix.float, tint: tint))
        }
        let nodeBuffer = device.makeBuffer(bytes: nodes, length: MemoryLayout<NodeUniforms>.stride * nodes.count)
        encoder.setVertexBuffer(nodeBuffer, offset: 0, index: 1)

        // Cada hueso lleva del modelo en reposo al modelo en la pose actual.
        var matrices = [matrix_identity_float4x4]
        if input.pose != nil, !joints.isEmpty {
            let rest = project.worldMatrices()
            matrices = joints.map { id in
                guard let armature = project.armature(of: id), let bone = world[id], let boneRest = rest[id],
                      let root = world[armature], let rootRest = rest[armature] else { return matrix_identity_float4x4 }
                return (bone * boneRest.inverse * rootRest * root.inverse).float
            }
        } else if !joints.isEmpty {
            matrices = Array(repeating: matrix_identity_float4x4, count: joints.count)
        }
        let jointBuffer = device.makeBuffer(bytes: matrices, length: MemoryLayout<simd_float4x4>.stride * matrices.count)
        encoder.setVertexBuffer(jointBuffer, offset: 0, index: 4)
        // Los billboards giran con la cámara, así que con ellos no se puede reutilizar.
        nodeCache = !billboards.isEmpty || input.pose != nil ? nil : nodeBuffer.flatMap { a in jointBuffer.map { NodeCache(version: project.version, scene: scene.version, tints: input.tints, nodes: a, joints: $0) } }
        bindSkins(encoder)
    }

    private struct NodeCache {
        var version: UInt64
        var scene: Int
        var tints: [NodeID: Pixel]
        var nodes: MTLBuffer
        var joints: MTLBuffer
    }

    private var nodeCache: NodeCache?

    private func bindSkins(_ encoder: MTLRenderCommandEncoder) {
        if let skinBuffer {
            encoder.setVertexBuffer(skinBuffer, offset: 0, index: 3)
        } else {
            var empty = GPUSkin(joints: .zero, weights: .zero)
            encoder.setVertexBytes(&empty, length: MemoryLayout<GPUSkin>.stride, index: 3)
        }
    }

    private func draw(_ batch: Batch, _ input: RenderInput, _ uploaded: [String: MTLTexture], _ encoder: MTLRenderCommandEncoder) {
        var material = MaterialUniforms()
        let hidden: UInt32 = input.dotsBackFaces ? 2 : 1
        material.sides = input.doubleSided ? 0 : hidden
        var normalMap: MTLTexture?, merMap: MTLTexture?, color: MTLTexture?
        if let id = batch.key.texture, let texture = input.project.textures.first(where: { $0.id == id }), texture.visible {
            color = uploaded[id]
            material.hasTexture = 1
            material.wrap = UInt32(Texture.Wrap.allCases.firstIndex(of: texture.wrap)!)
            material.kind = UInt32(Texture.RenderMode.allCases.firstIndex(of: texture.renderMode)!)
            if texture.sides != .auto { material.sides = texture.sides == .front ? hidden : 0 }
            material.size = texture.uvSize.float
            material.frameCount = Float(texture.frameCount)
            if let frame = input.frames[id] {
                (material.frame, material.nextFrame, material.frameMix) = (Float(frame.current), Float(frame.next), Float(frame.mix))
            }
            if let group = input.project.textureGroups.first(where: { $0.id == texture.group && $0.isMaterial }) {
                let members = input.project.textures.filter { $0.group == group.id }
                normalMap = members.first { $0.pbrChannel == .normal }.flatMap { uploaded[$0.id] }
                merMap = members.first { $0.pbrChannel == .mer }.flatMap { uploaded[$0.id] }
                material.maps = (normalMap == nil ? 0 : 1) | (merMap == nil ? 0 : 2)
                material.baseColor = SIMD4<Float>(group.color / 255)
                material.mer = SIMD4<Float>(SIMD3<Float>(group.mer / 255), 0)
            }
        }
        encoder.setVertexBuffer(batch.buffer, offset: 0, index: 0)
        encoder.setFragmentBytes(&material, length: MemoryLayout<MaterialUniforms>.stride, index: 1)
        encoder.setFragmentTexture(color ?? blank, index: 0)
        encoder.setFragmentTexture(normalMap ?? blank, index: 1)
        encoder.setFragmentTexture(merMap ?? blank, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: batch.count)
    }

    private func draw(_ layer: Overlay.Layer, _ encoder: MTLRenderCommandEncoder, depth: MTLDepthStencilState, bias: Float) {
        guard !layer.isEmpty else { return }
        var bias = bias
        encoder.setDepthStencilState(depth)
        encoder.setVertexBytes(&bias, length: 4, index: 5)
        func bind<T: BitwiseCopyable>(_ list: [T]) -> Bool {
            guard !list.isEmpty, let buffer = device.makeBuffer(bytes: list, length: MemoryLayout<T>.stride * list.count) else { return false }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            return true
        }
        if bind(layer.triangles) {
            encoder.setRenderPipelineState(flat)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: layer.triangles.count)
        }
        if bind(layer.lines) {
            encoder.setRenderPipelineState(line)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: layer.lines.count)
        }
        if bind(layer.points) {
            encoder.setRenderPipelineState(point)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: layer.points.count)
        }
    }

    // MARK: Editor 2D

    struct CanvasInput {
        var texture: Texture?
        /// Tamaño del área cuando no hay textura.
        var size: V2
        /// Puntos de pantalla por píxel y posición del origen de la textura en la vista.
        var zoom: Double
        var origin: CGPoint
        var tiled = false
        /// Cuadros vecinos para el papel cebolla: desplazamiento en píxeles y opacidad.
        var onion: [(shift: Double, opacity: Double)] = []
        var frameRect: PixelRect?
        var checkers = (Pixel(hex: "#353242")!, Pixel(hex: "#2b2936")!)
        var overlay = Overlay.Layer()
    }

    private struct CanvasUniforms {
        var rect: SIMD4<Float>
        var size: SIMD2<Float>
        var opacity: Float
        var checker: UInt32
        var checkerA: SIMD4<Float>
        var checkerB: SIMD4<Float>
        var shift: Float
        var pad: Float = 0
    }

    func draw(_ input: CanvasInput, pass: MTLRenderPassDescriptor, commands: MTLCommandBuffer, viewSize: CGSize, pixelScale: Double) {
        guard viewSize.width > 0, viewSize.height > 0 else { return }
        let image = input.texture.map(gpuTexture) ?? blankCanvas
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        // Píxeles de la textura a coordenadas de recorte, con la Y hacia abajo.
        let sx = 2 * input.zoom / Double(viewSize.width), sy = 2 * input.zoom / Double(viewSize.height)
        let transform = M4(columns: (V4(sx, 0, 0, 0), V4(0, -sy, 0, 0), V4(0, 0, 1, 0),
                                     V4(Double(input.origin.x) * 2 / Double(viewSize.width) - 1, 1 - Double(input.origin.y) * 2 / Double(viewSize.height), 0, 1)))
        var frame = FrameUniforms(viewProjection: transform.float, view: matrix_identity_float4x4, eye: .zero,
                                  viewport: SIMD2<Float>(Float(Double(viewSize.width) * pixelScale), Float(Double(viewSize.height) * pixelScale)),
                                  brightness: 1, viewMode: 0, shading: 0, toneMapping: 0, pixelScale: Float(pixelScale))
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setDepthStencilState(depthNone)
        encoder.setRenderPipelineState(canvas)
        encoder.setFragmentTexture(image, index: 0)
        let size = input.texture.map { V2(Double($0.width), Double($0.height)) } ?? input.size
        let area = input.tiled ? V4(-size.x, -size.y, size.x * 3, size.y * 3) : V4(0, 0, size.x, size.y)

        func quad(_ rect: V4, opacity: Double, checker: Bool, shift: Double) {
            var uniforms = CanvasUniforms(rect: SIMD4<Float>(rect), size: size.float, opacity: Float(opacity), checker: checker ? 1 : 0,
                                          checkerA: input.checkers.0.floats, checkerB: input.checkers.1.floats, shift: Float(shift))
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CanvasUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        quad(area, opacity: 1, checker: true, shift: 0)
        if let rect = input.frameRect {
            for item in input.onion { quad(V4(Double(rect.x), Double(rect.y), Double(rect.width), Double(rect.height)), opacity: item.opacity, checker: false, shift: item.shift) }
        }
        draw(input.overlay, encoder, depth: depthNone, bias: 0)
    }

    private lazy var blankCanvas: MTLTexture = {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let texture = device.makeTexture(descriptor: descriptor)!
        var clear = Pixel.clear
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
        return texture
    }()

    // MARK: Imagen

    /// Dibuja fuera de pantalla: capturas, miniaturas y pruebas.
    func image(_ input: RenderInput, width: Int, height: Int, pixelScale: Double = 1) -> Bitmap? {
        func target(_ format: MTLPixelFormat, samples: Int, readable: Bool) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.textureType = samples > 1 ? .type2DMultisample : .type2D
            descriptor.sampleCount = samples
            descriptor.usage = .renderTarget
            descriptor.storageMode = readable ? .shared : .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let output = target(Renderer.colorFormat, samples: 1, readable: true),
              let depth = target(Renderer.depthFormat, samples: sampleCount, readable: false),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        if sampleCount > 1 {
            pass.colorAttachments[0].texture = target(Renderer.colorFormat, samples: sampleCount, readable: false)
            pass.colorAttachments[0].resolveTexture = output
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        draw(input, pass: pass, commands: commands, size: CGSize(width: width, height: height), pixelScale: pixelScale)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.error == nil else { return nil }

        var pixels = [Pixel](repeating: .clear, count: width * height)
        pixels.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        for i in pixels.indices {
            let p = pixels[i]
            func restore(_ c: UInt8) -> UInt8 { p.w == 0 || p.w == 255 ? c : UInt8(min(255, Int(c) * 255 / Int(p.w))) }
            pixels[i] = Pixel(restore(p.z), restore(p.y), restore(p.x), p.w)
        }
        return Bitmap(width: width, height: height, pixels: pixels)
    }
}
