import Foundation
import simd

/// Vértice tal como lo lee el shader (48 bytes).
struct GPUVertex {
    var px: Float, py: Float, pz: Float
    var nx: Float, ny: Float, nz: Float
    var u: Float, v: Float
    var node: UInt32
    var color: UInt32
    var skin: UInt32
    var face: UInt32

    static let noSkin: UInt32 = .max

    var position: V3 { V3(Double(px), Double(py), Double(pz)) }
    var uv: V2 { V2(Double(u), Double(v)) }
}

struct GPUSkin {
    var joints: SIMD4<UInt16>
    var weights: SIMD4<Float>
}

extension SIMD4 where Scalar == UInt8 {
    var packed: UInt32 { UInt32(x) | UInt32(y) << 8 | UInt32(z) << 16 | UInt32(w) << 24 }
}

/// Todo lo que obliga a dibujar por separado.
struct MaterialKey: Hashable {
    var texture: String?
    var order = RenderOrder.normal
}

/// Triángulos de un nodo en coordenadas locales, con UV normalizada a un cuadro de textura.
struct NodeGeometry {
    var parts: [(key: MaterialKey, vertices: [GPUVertex])] = []
    /// Aristas para el contorno de selección y el modo alambre. En las mallas se calculan al pedirlas.
    var edges: [(V3, V3)] {
        guard let mesh else { return fixedEdges }
        var seen = Set<Edge>(), result: [(V3, V3)] = []
        for face in mesh.faces { for edge in face.edges where seen.insert(edge).inserted { result.append((mesh.points[edge.a], mesh.points[edge.b])) } }
        return result
    }
    fileprivate var fixedEdges: [(V3, V3)] = []
    fileprivate var mesh: Mesh?
    var bounds = AABB()

    struct Hit {
        var distance: Double
        var face: Int
        var texture: String?
        /// 0…1 dentro de un cuadro de la textura.
        var uv: V2
        var normal: V3
        var isBack: Bool
    }

    /// Impacto más cercano de un rayo en coordenadas locales. `accept` permite dejar pasar píxeles transparentes.
    func hit(_ ray: Ray, frontOnly: Bool = false, accept: (Hit) -> Bool = { _ in true }) -> Hit? {
        guard !bounds.isEmpty else { return nil }
        let margin = AABB(low: bounds.low - 1e-4, high: bounds.high + 1e-4)
        guard ray.intersects(margin) else { return nil }
        var best: Hit?
        for (key, vertices) in parts {
            var i = 0
            while i + 2 < vertices.count {
                defer { i += 3 }
                let a = vertices[i], b = vertices[i + 1], c = vertices[i + 2]
                guard let r = ray.hit(a.position, b.position, c.position), r.t < best?.distance ?? .infinity, !(frontOnly && r.back) else { continue }
                let hit = Hit(distance: r.t, face: Int(a.face), texture: key.texture, uv: a.uv + (b.uv - a.uv) * r.u + (c.uv - a.uv) * r.v,
                              normal: V3(Double(a.nx), Double(a.ny), Double(a.nz)), isBack: r.back)
                if accept(hit) { best = hit }
            }
        }
        return best
    }
}

/// Convierte el proyecto en geometría, rehaciendo solo los nodos que cambiaron.
final class SceneCache {
    private struct Entry {
        var stamp: UInt64
        var signature: Int
        var geometry: NodeGeometry
    }

    private var entries: [NodeID: Entry] = [:]
    /// Tamaño UV de cada textura: si cambia, cambian las UV normalizadas.
    private var signature = 0
    private var seen: UInt64?

    private(set) var order: [NodeID] = []
    private(set) var index: [NodeID: Int] = [:]
    /// Aumenta cuando hay que volver a subir los vértices.
    private(set) var version = 0
    /// Nodos rehechos en la última revisión, o nil si cambió la lista y hay que revisar todo.
    private(set) var changes: [Int]?

    var textureSignature: Int { signature }

    func geometry(_ id: NodeID) -> NodeGeometry? { entries[id]?.geometry }

    /// Devuelve true si algo cambió desde la última llamada.
    @discardableResult
    func update(_ project: Project) -> Bool {
        var hasher = Hasher()
        for texture in project.textures {
            hasher.combine(texture.id)
            hasher.combine(texture.uvWidth)
            hasher.combine(texture.uvHeight)
        }
        hasher.combine(project.textureWidth)
        hasher.combine(project.textureHeight)
        let next = hasher.finalize()
        // Orbitar o pintar no cambia la geometría: no hay nada que revisar.
        if next == signature, seen == project.version { return false }
        (signature, seen) = (next, project.version)

        var changed = false, rebuilt: [Int] = [], sameOrder = true
        let drawable = project.drawable
        if drawable != order {
            order = drawable
            index = Dictionary(uniqueKeysWithValues: drawable.enumerated().map { ($1, $0) })
            (changed, sameOrder) = (true, false)
        }
        for (position, id) in drawable.enumerated() {
            guard let stamp = project.stamp(of: id) else { continue }
            if let index = entries.index(forKey: id), entries.values[index].stamp == stamp, entries.values[index].signature == signature { continue }
            guard let node = project[id] else { continue }
            entries[id] = Entry(stamp: node.stamp, signature: signature, geometry: SceneCache.build(node, project))
            rebuilt.append(position)
            changed = true
        }
        if entries.count > project.nodes.count * 2 + 64 { entries = entries.filter { project[$0.key] != nil } }
        if changed { version += 1; changes = sameOrder ? rebuilt : nil }
        return changed
    }

    static func build(_ node: Node, _ project: Project) -> NodeGeometry {
        var geometry = NodeGeometry()
        var parts: [MaterialKey: [GPUVertex]] = [:]
        var keys: [MaterialKey] = []
        let marker = MarkerColor[node.color].pastel.packed
        var sizes: [TextureRef: (id: String?, scale: V2)] = [:]

        func material(_ reference: TextureRef) -> (id: String?, scale: V2) {
            if let cached = sizes[reference] { return cached }
            let texture = project.texture(for: reference)
            let size = texture?.uvSize ?? V2(project.textureWidth, project.textureHeight)
            let result = (texture?.id, V2(1 / max(size.x, 1e-9), 1 / max(size.y, 1e-9)))
            sizes[reference] = result
            return result
        }

        func emit(_ key: MaterialKey, _ points: [V3], _ normals: [V3], _ uvs: [V2], face: Int) {
            if parts[key] == nil { parts[key] = []; keys.append(key) }
            for i in points.indices {
                let p = points[i], n = normals[i], uv = uvs[i]
                parts[key]!.append(GPUVertex(px: Float(p.x), py: Float(p.y), pz: Float(p.z), nx: Float(n.x), ny: Float(n.y), nz: Float(n.z),
                                             u: Float(uv.x), v: Float(uv.y), node: 0, color: marker, skin: GPUVertex.noSkin, face: UInt32(face)))
            }
        }

        if let cube = node.cube {
            for side in Side.allCases {
                let face = cube[side]
                guard face.texture != .none, face.enabled else { continue }
                let corners = cube.corners(side).map { $0 - node.origin }
                let (texture, scale) = material(face.texture)
                let uv = face.corners.map { $0 * scale }
                let order = [0, 2, 1, 1, 2, 3]
                emit(MaterialKey(texture: texture, order: cube.renderOrder), order.map { corners[$0] },
                     Array(repeating: side.normal, count: 6), order.map { uv[$0] }, face: side.rawValue)
            }
            let (a, b) = cube.inflated
            let c = (0..<8).map { V3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) - node.origin }
            geometry.fixedEdges = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)].map { (c[$0.0], c[$0.1]) }
            for point in c { geometry.bounds.add(point) }
        } else if let mesh = node.mesh {
            meshParts(mesh, marker, material, &parts, &keys)
            geometry.mesh = mesh
            geometry.bounds = mesh.bounds
        } else if let spline = node.spline {
            if spline.drawsMesh {
                let tube = spline.tube()
                let (texture, _) = material(spline.texture)
                for (i, quad) in tube.quads.enumerated() {
                    let corner = [Int(quad.x), Int(quad.y), Int(quad.z), Int(quad.w)]
                    let p = corner.map { tube.points[$0] }
                    let flat = simd_cross(p[1] - p[0], p[2] - p[0]).normalizedOrZero
                    let order = [0, 1, 2, 0, 2, 3]
                    emit(MaterialKey(texture: texture, order: spline.renderOrder), order.map { p[$0] },
                         order.map { spline.smooth ? tube.normals[corner[$0]] : flat },
                         order.map { V2(tube.uvs[corner[$0]].x, 1 - tube.uvs[corner[$0]].y) }, face: i)
                }
                for point in tube.points { geometry.bounds.add(point) }
            }
            let path = spline.path().points
            for i in path.indices.dropFirst() { geometry.fixedEdges.append((path[i - 1], path[i])) }
            for point in path { geometry.bounds.add(point) }
        } else if let billboard = node.billboard {
            let corners = billboard.corners
            if billboard.face.texture != .none {
                let (texture, scale) = material(billboard.face.texture)
                let uv = billboard.face.corners.map { $0 * scale }
                let order = [0, 2, 1, 1, 2, 3]
                emit(MaterialKey(texture: texture), order.map { corners[$0] }, Array(repeating: .unitZ, count: 6), order.map { uv[$0] }, face: 0)
            }
            geometry.fixedEdges = [(corners[0], corners[1]), (corners[1], corners[3]), (corners[3], corners[2]), (corners[2], corners[0])]
            for corner in corners { geometry.bounds.add(corner) }
        }
        geometry.parts = keys.map { ($0, parts[$0]!) }
        return geometry
    }

    /// Triángulos de una malla sin listas intermedias, porque se rehacen en cada paso al arrastrar.
    private static func meshParts(_ mesh: Mesh, _ marker: UInt32, _ material: (TextureRef) -> (id: String?, scale: V2),
                                  _ parts: inout [MaterialKey: [GPUVertex]], _ keys: inout [MaterialKey]) {
        let smooth = mesh.smooth ? mesh.vertexNormals : []
        var groups: [TextureRef: [Int]] = [:], order: [TextureRef] = []
        for (i, face) in mesh.faces.enumerated() where face.count >= 3 && face.texture != .none {
            if groups[face.texture] == nil { groups[face.texture] = []; order.append(face.texture) }
            groups[face.texture]!.append(i)
        }
        for reference in order {
            let (texture, scale) = material(reference), key = MaterialKey(texture: texture, order: mesh.renderOrder), list = groups[reference]!
            var vertices = parts.removeValue(forKey: key) ?? []
            if vertices.isEmpty { keys.append(key) }
            vertices.reserveCapacity(vertices.count + list.count * 6)
            for i in list {
                let face = mesh.faces[i], flat = mesh.normal(face)
                func corner(_ c: Int) -> GPUVertex {
                    let vertex = face.vertex(c), p = mesh.points[vertex], n = mesh.smooth ? smooth[vertex] : flat, uv = face.uv(c) * scale
                    // En las mallas `skin` lleva el vértice de origen; al unir los lotes se cambia por su peso.
                    return GPUVertex(px: Float(p.x), py: Float(p.y), pz: Float(p.z), nx: Float(n.x), ny: Float(n.y), nz: Float(n.z), u: Float(uv.x), v: Float(uv.y),
                                     node: 0, color: marker, skin: UInt32(vertex), face: UInt32(i))
                }
                let a = corner(0), c = corner(2)
                vertices.append(a); vertices.append(corner(1)); vertices.append(c)
                if face.count == 4 { vertices.append(a); vertices.append(c); vertices.append(corner(3)) }
            }
            parts[key] = vertices
        }
    }

    /// Orientación de los billboards hacia la cámara; reemplaza su matriz.
    static func billboardMatrix(_ node: Node, world: M4, camera: Camera) -> M4 {
        guard let billboard = node.billboard else { return world }
        let position = world.translation
        let rotation: Quat
        switch billboard.facing {
        case .rotate: rotation = camera.orientation
        case .rotateY: rotation = Quat(angle: radians(camera.yaw), axis: .unitY)
        case .lookAt, .lookAtY:
            var direction = camera.eye - position
            if billboard.facing == .lookAtY { direction.y = 0 }
            direction = direction.normalizedOrZero
            if direction == .zero { direction = .unitZ }
            let yaw = atan2(direction.x, direction.z), pitch = -asin(clamp(direction.y, -1, 1))
            rotation = Quat(angle: yaw, axis: .unitY) * Quat(angle: pitch, axis: .unitX)
        }
        return M4(translation: position) * M4(rotation: rotation) * M4(scale: world.scale)
    }
}
