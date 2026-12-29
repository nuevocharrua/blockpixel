import Foundation
import simd

/// Creación de texturas con las caras ya acomodadas, y traslado de píxeles cuando cambian las UV.
enum TextureTemplate {
    /// Recorre los píxeles de un triángulo con sus baricéntricas. Incluye medio píxel de borde.
    static func rasterize(_ a: V2, _ b: V2, _ c: V2, width: Int, height: Int, _ body: (Int, Int, V3) -> Void) {
        let area = cross2(a, b, c)
        guard abs(area) > 1e-9 else { return }
        let low = simd_min(simd_min(a, b), c), high = simd_max(simd_max(a, b), c)
        let x0 = max(0, Int(low.x.rounded(.down))), x1 = min(width, Int(high.x.rounded(.up))), y0 = max(0, Int(low.y.rounded(.down))), y1 = min(height, Int(high.y.rounded(.up)))
        guard x0 < x1, y0 < y1 else { return }
        let reach = V3(abs(b.x - c.x) + abs(b.y - c.y), abs(c.x - a.x) + abs(c.y - a.y), abs(a.x - b.x) + abs(a.y - b.y)) * 0.5 / abs(area)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = V2(Double(x) + 0.5, Double(y) + 0.5)
                var w = V3(cross2(b, c, p), cross2(c, a, p), cross2(a, b, p)) / area
                guard w.x >= -reach.x + 1e-9, w.y >= -reach.y + 1e-9, w.z >= -reach.z + 1e-9 else { continue }
                // En el borde se toma el punto más cercano dentro del triángulo.
                w = simd_max(w, .zero)
                body(x, y, w / (w.x + w.y + w.z))
            }
        }
    }

    /// Triángulos de un proyecto por cara, con la UV en píxeles de su textura.
    private static func triangles(_ project: Project, _ nodes: [NodeID]) -> [UVFaceID: (texture: String?, list: [[V2]])] {
        var result: [UVFaceID: (texture: String?, list: [[V2]])] = [:]
        for id in nodes {
            guard let node = project[id], node.kind.isPaintable, node.spline == nil else { continue }
            for (key, vertices) in SceneCache.build(node, project).parts {
                let size = key.texture.flatMap { id in project.textures.first { $0.id == id } }.map { V2(Double($0.width), Double($0.frameHeight)) } ?? V2(1, 1)
                for i in stride(from: 0, to: vertices.count - 2, by: 3) {
                    result[UVFaceID(node: id, face: Int(vertices[i].face)), default: (key.texture, [])].list.append((0..<3).map { vertices[i + $0].uv * size })
                }
            }
        }
        return result
    }

    /// Copia a la textura `id` lo que cada cara mostraba en `old`, en su lugar nuevo.
    /// Las caras sin textura previa se pintan con el color de su elemento.
    static func transfer(from old: Project, to project: inout Project, texture id: String, nodes: [NodeID], clears: Bool) {
        guard let index = project.textureIndex(id) else { return }
        let before = triangles(old, nodes), after = triangles(project, nodes)
        let sources = Dictionary(uniqueKeysWithValues: old.textures.map { ($0.id, $0) })
        let width = project.textures[index].width, height = project.textures[index].frameHeight
        var result = clears ? Bitmap(width: width, height: project.textures[index].height) : project.textures[index].bitmap
        for (face, item) in after where item.texture == id {
            let previous = before[face], source = previous?.texture.flatMap { sources[$0] }
            let node = project[face.node]!, marker = MarkerColor[node.color].pastel, shade = [0.92, 0.84, 0.92, 0.84, 1.0, 0.72][node.cube == nil ? face.face % 4 : face.face]
            let flat = Pixel(UInt8(Double(marker.x) * shade), UInt8(Double(marker.y) * shade), UInt8(Double(marker.z) * shade), 255)
            for (i, triangle) in item.list.enumerated() {
                rasterize(triangle[0], triangle[1], triangle[2], width: width, height: height) { x, y, w in
                    if let source, let origin = previous?.list, i < origin.count {
                        let p = origin[i][0] * w.x + origin[i][1] * w.y + origin[i][2] * w.z
                        result[x, y] = source.bitmap[clamp(Int(p.x.rounded(.down)), 0, source.width - 1), clamp(Int(p.y.rounded(.down)), 0, source.height - 1)]
                    } else {
                        result[x, y] = flat
                    }
                }
            }
        }
        project.textures[index].editTarget { bitmap, _ in bitmap = result }
        if project.textures[index].activeLayer == nil { project.textures[index].bitmap = result }
    }

    /// Mueve solo los píxeles de las caras dadas: borra los del lugar viejo y los pinta en el nuevo.
    static func move(from old: Project, to project: inout Project, texture id: String, faces: Set<UVFaceID>, nodes: [NodeID]) {
        guard let index = project.textureIndex(id) else { return }
        let before = triangles(old, nodes).filter { faces.contains($0.key) && $0.value.texture == id }, after = triangles(project, nodes), source = old.textures[index].bitmap
        let width = source.width, height = old.textures[index].frameHeight
        project.textures[index].editTarget { bitmap, offset in
            for item in before.values { for t in item.list { rasterize(t[0], t[1], t[2], width: width, height: height) { x, y, _ in bitmap[x - offset.x, y - offset.y] = .clear } } }
            for (face, item) in before {
                for (a, b) in zip(item.list, after[face]?.list ?? []) {
                    rasterize(b[0], b[1], b[2], width: width, height: height) { x, y, w in
                        let p = a[0] * w.x + a[1] * w.y + a[2] * w.z
                        bitmap[x - offset.x, y - offset.y] = source[clamp(Int(p.x.rounded(.down)), 0, width - 1), clamp(Int(p.y.rounded(.down)), 0, height - 1)]
                    }
                }
            }
        }
    }

    /// Acomoda las caras de los nodos en una textura nueva del menor tamaño donde entren.
    static func make(_ project: inout Project, nodes: [NodeID], density: Double, margin: Int, powerOfTwo: Bool) -> Texture {
        let old = project
        let targets = nodes.filter { project[$0].map { $0.cube != nil || $0.mesh != nil || $0.billboard != nil } ?? false }
        let texture = Texture(name: "template", bitmap: Bitmap(width: 1, height: 1))
        var area = 0.0
        for id in targets {
            project.edit(id) { node in
                if node.cube != nil {
                    for side in Side.allCases where node.cube![side].texture != .none {
                        let axes = side.uvAxes, size = V2(max(1, abs(node.cube!.size[axes.0])), max(1, abs(node.cube!.size[axes.1])))
                        node.cube![side].texture = .id(texture.id)
                        if !node.cube!.boxUV {
                            node.cube![side].uv = V4(0, 0, size.x.rounded(.up), size.y.rounded(.up))
                            node.cube![side].rotation = 0
                            node.cube!.autoUV = 0
                        }
                        area += size.x * size.y
                    }
                }
                if node.mesh != nil {
                    for i in node.mesh!.faces.indices where node.mesh!.faces[i].texture != .none {
                        node.mesh!.faces[i].texture = .id(texture.id)
                        area += node.mesh!.areaNormal(node.mesh!.faces[i]).length / 2
                    }
                }
                if node.billboard != nil {
                    node.billboard!.face.texture = .id(texture.id)
                    node.billboard!.face.uv = V4(0, 0, max(1, node.billboard!.size.x), max(1, node.billboard!.size.y))
                    area += node.billboard!.size.x * node.billboard!.size.y
                }
            }
        }
        project.textures.append(texture)
        let index = project.textures.count - 1
        let faces = UVTools.allFaces(project, targets), meshes = UVTools.allFaces(project, targets.filter { project[$0]?.mesh != nil })
        if !meshes.isEmpty { UVTools.unwrap(&project, meshes, method: .smart(angleLimit: 50), texelDensity: 1, margin: Double(margin), pack: false) }

        // Prueba tamaños crecientes, alternando ancho y alto.
        var width = max(16.0, area.squareRoot().rounded(.up)), height = width
        if powerOfTwo { width = pow(2, log2(width).rounded(.down)); height = max(16, width / 2) }
        let layout = project
        while true {
            project = layout
            // El tamaño real de la imagen define qué es un píxel para el acomodador.
            project.textures[index].bitmap = Bitmap(width: Int(width * density), height: Int(height * density))
            (project.textures[index].uvWidth, project.textures[index].uvHeight) = (width, height)
            var options = UVTools.PackOptions()
            options.margin = Double(margin) / density
            let result = UVTools.pack(&project, faces, options: options)
            if result.fits || width >= 8192 { break }
            if powerOfTwo { if height < width { height *= 2 } else { width *= 2 } } else { width = (width * 1.08).rounded(.up); height = width }
        }
        transfer(from: old, to: &project, texture: texture.id, nodes: targets, clears: true)
        return project.textures.remove(at: index)
    }
}
