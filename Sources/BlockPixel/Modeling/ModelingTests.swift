import Foundation
import simd

extension SelfTest {
    /// Cerrada: cada arista tiene dos caras que la recorren en sentidos opuestos.
    private static func isClosed(_ mesh: Mesh) -> Bool {
        var directed: [SIMD2<Int>: Int] = [:]
        for face in mesh.faces { for c in 0..<face.count { directed[SIMD2(face.vertex(c), face.vertex((c + 1) % face.count)), default: 0] += 1 } }
        return directed.allSatisfy { $0.value == 1 && directed[SIMD2($0.key.y, $0.key.x)] == 1 }
    }

    /// Volumen con signo; positivo si las caras miran hacia afuera.
    private static func volume(_ mesh: Mesh) -> Double {
        mesh.faces.reduce(0) { total, face in
            total + (1..<max(1, face.count - 1)).reduce(0) { sum, i in
                sum + simd_dot(mesh.points[face.vertex(0)], simd_cross(mesh.points[face.vertex(i)], mesh.points[face.vertex(i + 1)])) / 6
            }
        }
    }

    static func meshes() {
        for kind in ShapeOptions.Kind.allCases {
            var options = ShapeOptions()
            options.kind = kind
            let mesh = Mesh.shape(options)
            expect(mesh.points.allSatisfy(\.isFinite) && mesh.faces.allSatisfy { mesh.areaNormal($0).length > 1e-6 }, "\(kind): caras con área")
            expect(kind.title != "dialog.add_primitive.shape.\(kind.rawValue)", "título de \(kind)")
            if kind != .plane, kind != .circle {
                expect(isClosed(mesh), "\(kind): cerrada")
                expect(volume(mesh) > 0, "\(kind): mira hacia afuera")
            }
        }
        let box = Mesh.shape(ShapeOptions(kind: .cuboid, diameter: 8, height: 8))
        near(volume(box), 512, "volumen del cubo")
        let top = box.faces.firstIndex { box.normal($0).y > 0.9 }!

        var mesh = box
        var selection = mesh.extrude(MeshSelection(faces: [top]), distance: 4)
        near(volume(mesh), 512 + 64 * 4, "extruir una cara")
        expect(isClosed(mesh) && selection.faces == [top] && mesh.faces.count == 10, "extruir deja la malla cerrada")
        near(mesh.center(mesh.faces[top]).y, 12, "la cara seleccionada es la que se movió")

        // Con textura solo dentro de la cara, las paredes no pueden quedar transparentes.
        var painted = Mesh(), image = Texture(name: "t.png", bitmap: Bitmap(width: 16, height: 16, fill: .clear))
        for y in 4..<12 { for x in 4..<12 { image.bitmap[x, y] = Pixel(200, 40, 40, 255) } }
        for p in [V3(0, 0, 0), V3(0, 0, 8), V3(8, 0, 8), V3(8, 0, 0)] { _ = painted.addVertex(p) }
        painted.addFace([0, 1, 2, 3], uv: [V2(4, 4), V2(4, 12), V2(12, 12), V2(12, 4)], texture: .id(image.id))
        let known = Set(painted.faces.map(\.key))
        _ = painted.extrude(MeshSelection(faces: [0]), distance: 3)
        painted.fillEmptyWalls([image]) { !known.contains($0.key) }
        expect(painted.faces.allSatisfy { face in (0..<4).allSatisfy { (4...12).contains(face.uv($0).x) && (4...12).contains(face.uv($0).y) } }, "las paredes extruidas usan píxeles pintados")

        mesh = Mesh.shape(ShapeOptions(kind: .plane, diameter: 8))
        _ = mesh.extrude(MeshSelection(faces: [0]), distance: 2)
        expect(isClosed(mesh), "extruir un plano da un sólido")
        near(volume(mesh), 128, "volumen del plano extruido")

        mesh = box
        selection = mesh.inset([top], amount: 1)
        expect(isClosed(mesh) && mesh.faces.count == 10, "insertar deja la malla cerrada")
        near(volume(mesh), 512, "insertar no cambia el volumen")
        near(mesh.areaNormal(mesh.faces[top]).length / 2, 36, "la cara insertada mide 6×6")

        mesh = box
        let edge = mesh.faces[top].edges[0]
        selection = mesh.loopCut(edge, cuts: 1, offset: 0.25)
        expect(isClosed(mesh) && mesh.faces.count == 10 && selection.edges.count == 4, "corte en bucle: \(mesh.faces.count) caras, \(selection.edges.count) aristas")
        near(volume(mesh), 512, "cortar no cambia el volumen")
        mesh.dissolve(selection.edges)
        expect(isClosed(mesh) && mesh.faces.count == 6 && mesh.points.count == 8, "disolver deshace el corte: \(mesh.faces.count) caras, \(mesh.points.count) vértices")
        near(volume(mesh), 512, "disolver no cambia el volumen")
        mesh = box
        _ = mesh.loopCut(edge, cuts: 3)
        expect(isClosed(mesh) && mesh.faces.count == 18, "tres cortes")
        expect(mesh.faces.allSatisfy { Set($0.uv.map { SIMD2($0.x, $0.y) }).count == $0.count }, "las UV cortadas no colapsan")

        mesh = box
        let e = mesh.faces[top].edges, v = mesh.faces[top].vertices, up = mesh.center(mesh.faces[top])
        /// Área de textura con signo: si se conserva, ninguna pieza quedó con la UV corrida.
        func uvArea(_ mesh: Mesh) -> Double {
            mesh.faces.reduce(0.0) { sum, face in
                var area = 0.0
                for i in 0..<face.count { let p = face.uv(i), q = face.uv((i + 1) % face.count); area += p.x * q.y - q.x * p.y }
                return sum + abs(area) / 2
            }
        }
        func cut(_ name: String, _ path: [Mesh.KnifePoint], faces: Int? = nil) {
            mesh = box
            selection = mesh.knife(zip(path, path.dropFirst()).map { Mesh.KnifeCut(from: $0, to: $1) })
            expect(isClosed(mesh), "\(name): la malla queda cerrada")
            near(volume(mesh), 512, "\(name): no cambia el volumen")
            near(uvArea(mesh), uvArea(box), "\(name): la textura no se corre")
            expect(!selection.edges.isEmpty && selection.edges.allSatisfy { mesh.edgeFaces[$0]?.count == 2 }, "\(name): los tramos quedan como aristas")
            expect(mesh.faces.allSatisfy { mesh.areaNormal($0).length > 1e-6 }, "\(name): sin caras aplastadas")
            if let faces { expect(mesh.faces.count == faces, "\(name): \(mesh.faces.count) caras en vez de \(faces)") }
        }
        cut("de arista a arista", [.edge(e[0], 0.5), .edge(e[1], 0.5)])
        cut("al medio", [.edge(e[0], 0.5), .edge(e[2], 0.5)], faces: 9)
        cut("por la diagonal", [.vertex(v[0]), .vertex(v[2])], faces: 7)
        cut("de un vértice a adentro", [.vertex(v[0]), .face(top, up + V3(1, 0, 0))])
        cut("solo adentro", [.face(top, up - V3(2, 0, 1)), .face(top, up + V3(1, 0, 2))])
        cut("con un quiebre adentro", [.edge(e[0], 0.25), .face(top, up), .edge(e[2], 0.25)])
        cut("en cruz", [.edge(e[0], 0.5), .edge(e[2], 0.5), .edge(e[3], 0.5), .edge(e[1], 0.5)])
        let hole = [up + V3(-2, 0, -2), up + V3(2, 0, -2), up + V3(2, 0, 2), up + V3(-2, 0, 2)].map { Mesh.KnifePoint.face(top, $0) }
        cut("un cuadrado cerrado", hole + [hole[0]])
        expect(mesh.faces.contains { face in face.count == 4 && (0..<4).allSatisfy { selection.edges.contains(face.edges[$0]) } }, "el cuadrado cerrado queda como una cara")
        mesh = box
        expect(mesh.knife([.init(from: .vertex(v[0]), to: .vertex(v[1]))]).isEmpty && mesh.points.count == 8 && mesh.faces.count == 6, "a lo largo de una arista no cambia nada")
        // De la tapa a la base, por un costado: cruza las caras que haya en el medio.
        let bottom = box.faces.indices.first { box.normal(box.faces[$0]).y < -0.9 }!
        let route = box.path(from: .face(top, up), to: .face(bottom, box.center(box.faces[bottom]) + V3(0.5, 0, 0)))
        expect(route?.count == 3, "camino entre caras opuestas: \(route?.count ?? -1) tramos")
        cut("por el costado", route.map { [$0[0].from] + $0.map(\.to) } ?? [])

        mesh = box
        selection = mesh.merge(Set(v))
        expect(isClosed(mesh) && mesh.points.count == 5, "unir la cara superior da una pirámide")
        mesh = box
        mesh.append(box, matrix: M4(translation: V3(8, 0, 0)))
        expect(mesh.points.count == 16 && Set(mesh.keys).count == 16, "unir mallas sin repetir claves")
        _ = mesh.merge(Set(mesh.points.indices), distance: 0.01)
        expect(mesh.points.count == 12, "unir por distancia")

        mesh = box
        let part = mesh.split([top])
        expect(part.faces.count == 1 && part.points.count == 4 && mesh.faces.count == 5 && mesh.points.count == 8, "separar")
        expect(mesh.createFace(Set(mesh.points.indices.filter { mesh.points[$0].y > 7 }), texture: .unset, viewer: .zero) != nil && isClosed(mesh),
               "crear cara respeta la orientación de las vecinas")
        mesh = box
        _ = mesh.solidify([top], thickness: 1)
        expect(mesh.faces.count == 11, "dar grosor")
        mesh = Mesh.shape(ShapeOptions(kind: .cylinder, diameter: 8, height: 8, sides: 8))
        expect(mesh.loop(from: mesh.faces[0].edges[1]).faces.count == 8, "bucle alrededor del cilindro")

        var cube = Cube()
        cube.to = V3(8, 8, 8)
        let converted = Mesh.from(cube, origin: .zero)
        expect(isClosed(converted) && converted.points.count == 8, "cubo a malla")
        near(volume(converted), 512, "cubo a malla conserva el volumen")
        var ring = Spline.starter
        ring.cyclic = true
        expect(isClosed(Mesh.from(ring, uvSize: V2(16, 16))), "spline cíclica a malla cerrada")
        let weights = box.proportionalWeights([0], range: 100, falloff: .linear, connectedOnly: true)
        expect(weights.count == 7 && weights.values.allSatisfy { $0 > 0 && $0 < 1 }, "edición proporcional")
    }

    static func modeling() {
        /// Puntos visibles de un cubo con la UV de cada esquina, para comparar antes y después.
        func corners(_ project: Project, _ id: NodeID) -> [(V3, V2)] {
            let node = project[id]!, matrix = project.worldMatrix(id)
            return Side.allCases.flatMap { side in zip(node.cube!.corners(side), node.cube![side].corners).map { (matrix.point($0 - node.origin), $1) } }
        }
        func same(_ a: [(V3, V2)], _ b: [(V3, V2)]) -> Bool { a.allSatisfy { x in b.contains { ($0.0 - x.0).length < 1e-4 && ($0.1 - x.1).length < 1e-6 } } }

        var project = Project()
        var group = Node(.group)
        group.origin = V3(2, 3, 4)
        group.rotation = V3(15, 30, -20)
        project.add(group)
        var cube = Node(.cube)
        cube.cube!.from = V3(1, 2, 3)
        cube.cube!.to = V3(5, 10, 9)
        cube.origin = V3(4, 4, 4)
        for side in Side.allCases { cube.cube![side].uv = V4(Double(side.rawValue), 1, 7 + Double(side.rawValue), 12) }
        cube.cube![.up].rotation = 90
        project.add(cube, parent: group.id)
        let start = corners(project, cube.id)

        var p = project
        p.translate([cube.id], by: V3(1, 2, 3))
        expect(same(corners(p, cube.id), start.map { ($0.0 + V3(1, 2, 3), $0.1) }), "mover en el mundo dentro de un grupo girado")
        p = project
        p.translate([group.id], by: V3(1, 2, 3))
        expect(same(corners(p, cube.id), start.map { ($0.0 + V3(1, 2, 3), $0.1) }), "mover un grupo mueve su contenido")
        p = project
        p.setOrigin(group.id, to: V3(-5, 0, 8))
        p.setOrigin(cube.id, to: V3(0, 1, 0))
        expect(same(corners(p, cube.id), start), "cambiar el pivote no mueve nada")
        p = project
        let turn = Quat(angle: 0.7, axis: simd_normalize(V3(1, 2, 3))), pivot = V3(3, 1, -2)
        p.rotate([cube.id], by: turn, pivot: pivot)
        expect(same(corners(p, cube.id), start.map { (pivot + turn.act($0.0 - pivot), $0.1) }), "girar alrededor de un pivote")
        p = project
        p.reparent(cube.id, to: nil)
        expect(same(corners(p, cube.id), start), "sacar de un grupo conserva el lugar")
        for axis in 0..<3 {
            p = project
            p.flip([group.id], axis: axis, center: 1)
            expect(same(corners(p, cube.id), start.map { item in var q = item.0; q[axis] = 2 - q[axis]; return (q, item.1) }), "espejar en el eje \(axis)")
            p = project
            p.reparent(cube.id, to: nil)
            p.edit(cube.id) { $0.rotation = .zero }
            let straight = corners(p, cube.id), quarter = Quat(angle: -.pi / 2, axis: .unit(axis))
            p.quarterTurn([cube.id], axis: axis, clockwise: true, pivot: pivot)
            expect(p[cube.id]!.rotation == .zero && same(corners(p, cube.id), straight.map { (pivot + quarter.act($0.0 - pivot), $0.1) }), "giro de 90° en el eje \(axis)")
        }
        p = project
        let copies = p.duplicate([group.id])
        expect(p.nodes.count == 4 && copies.count == 1 && p[copies[0]]!.children.count == 1, "duplicar con contenido")
        expect(p.group([cube.id]) != nil && same(corners(p, cube.id), start), "agrupar conserva el lugar")
        _ = p.ungroup(group.id)
        expect(p[group.id] == nil && same(corners(p, cube.id), start), "desagrupar conserva el lugar")
        let mesh = p.convertToMesh([cube.id])[0]
        expect((p.worldBounds([mesh]).size - project.worldBounds([cube.id]).size).length < 1e-4, "convertir a malla conserva el lugar")

        p = Project()
        var side = Node(.cube, name: "brazo_left")
        side.cube!.from = V3(4, 0, 0)
        side.cube!.to = V3(8, 4, 4)
        p.add(side)
        p.applyMirror([side.id])
        p.applyMirror([side.id])
        expect(p.nodes.count == 2 && p.mirrorPartner(of: side.id) != nil, "la simetría reemplaza su copia")
        expect(p.nodes.values.contains { $0.name == "brazo_right" }, "la copia cambia de lado en el nombre")

        p.resize(side.id, axis: 0, by: 4, side: 1, allowNegative: false)
        near(p[side.id]!.cube!.size.x, 8, "agrandar")
        p.resize(side.id, axis: 0, by: -20, side: 1, allowNegative: false)
        near(p[side.id]!.cube!.size.x, 0, "no queda negativo")

        p = sample()
        let armature = p.all(.armature)[0].id, meshID = p.all(.mesh)[0].id
        p.move(meshID, to: armature)
        p.calculateWeights(armature: armature)
        expect(p.all(.armatureBone)[0].bone!.weights.count == 5, "pesos automáticos")
        let extruded = p.extrudeTexture(p.textures[0].id)
        expect(extruded.map { p[$0]!.children.count } == 1, "extruir una textura opaca da un solo cubo")
    }

    static func splineEditing() {
        var project = Project()
        var node = Node(.spline)
        node.origin = V3(1, 2, 3)
        project.add(node)
        let before = node.spline!.path().points
        var divided = node.spline!
        _ = divided.divide(curve: 1)
        expect(divided.handles.count == 6 && divided.curves.count == 5, "dividir un tramo agrega una manija")
        for t in [0.0, 0.3, 0.5, 0.9] {
            let old = node.spline!.evaluate(node.spline!.curves[1], t).point
            let new = t < 0.5 ? divided.evaluate(divided.curves[1], t * 2).point : divided.evaluate(divided.curves[2], t * 2 - 1).point
            near(new, old, "dividir no cambia la forma")
        }
        guard let other = project.splitSpline(node.id, at: 2) else { expect(false, "partir la spline"); return }
        expect(project[node.id]!.spline!.curves.count == 2 && project[other]!.spline!.curves.count == 2, "partir reparte los tramos")
        near(project[node.id]!.spline!.path().points.last!, project[other]!.spline!.path().points[0], "las partes se tocan")
        expect(project.mergeSplines([node.id, other]) == node.id && project.nodes.count == 1, "unir splines")
        near(project[node.id]!.spline!.path().points.last!, before.last!, "unir conserva la punta")
        var trimmed = node.spline!
        trimmed.removeHandles([2])
        expect(trimmed.handles.count == 4 && trimmed.curves.map { [$0.start, $0.end] } == [[0, 1], [1, 2], [2, 3]], "quitar una manija del medio une los vecinos")
        var longer = node.spline!
        expect(longer.extend(from: 4) == 5 && longer.extend(from: 0) == 0 && longer.curves.count == 6, "extender por los dos extremos")

        var broken = sample()
        broken.edit(broken.all(.mesh)[0].id) { $0.mesh!.addVertex(V3(9, 9, 9)) }
        broken.add(Node(.group, name: "cuerpo"))
        expect(broken.problems().count >= 2 && Project().problems().isEmpty, "el validador encuentra vértices sueltos y nombres repetidos")
    }

    static func painting() {
        func points(_ texture: Texture) -> Set<PixelPoint> {
            var result = Set<PixelPoint>()
            for y in 0..<texture.height { for x in 0..<texture.width where texture.bitmap[x, y].w > 0 { result.insert(PixelPoint(x, y)) } }
            return result
        }
        func blank(_ size: Int = 16) -> Texture { Texture(name: "t", bitmap: Bitmap(width: size, height: size)) }

        var texture = blank()
        var stroke = Stroke(texture: texture, brush: Brush())
        for p in [PixelPoint(0, 0), PixelPoint(1, 0), PixelPoint(1, 1), PixelPoint(2, 1), PixelPoint(2, 2)] { _ = stroke.move(to: p, in: &texture) }
        expect(points(texture) == [PixelPoint(0, 0), PixelPoint(1, 1), PixelPoint(2, 2)], "pixel perfect quita las esquinas: \(points(texture))")
        var rough = Brush()
        rough.pixelPerfect = false
        texture = blank()
        stroke = Stroke(texture: texture, brush: rough)
        for p in [PixelPoint(0, 0), PixelPoint(1, 0), PixelPoint(1, 1)] { _ = stroke.move(to: p, in: &texture) }
        expect(points(texture).count == 3, "sin pixel perfect las conserva")

        var half = Brush()
        half.size = 3
        half.opacity = 0.5
        half.color = .black
        texture = Texture(name: "t", bitmap: Bitmap(width: 16, height: 16, fill: .white))
        stroke = Stroke(texture: texture, brush: half)
        for x in 2...12 { _ = stroke.move(to: PixelPoint(x, 8), in: &texture) }
        _ = stroke.move(to: PixelPoint(2, 8), in: &texture)
        expect(abs(Int(texture.bitmap[6, 8].x) - 128) <= 1, "repasar no acumula opacidad: \(texture.bitmap[6, 8])")

        texture = blank()
        stroke = Stroke(texture: texture, brush: Brush(), symmetry: Symmetry(horizontal: true, vertical: true))
        _ = stroke.move(to: PixelPoint(1, 2), in: &texture)
        expect(points(texture) == [PixelPoint(1, 2), PixelPoint(14, 2), PixelPoint(1, 13), PixelPoint(14, 13)], "simetría doble")
        texture = blank()
        stroke = Stroke(texture: texture, brush: Brush(), wraps: true)
        _ = stroke.move(to: PixelPoint(-1, 17), in: &texture)
        expect(points(texture) == [PixelPoint(15, 1)], "modo mosaico")
        var mask = PixelMask.rectangle(PixelRect(x: 0, y: 0, width: 4, height: 4), width: 16, height: 16)
        var big = Brush()
        big.size = 9
        texture = blank()
        stroke = Stroke(texture: texture, brush: big, mask: mask)
        _ = stroke.move(to: PixelPoint(4, 4), in: &texture)
        expect(points(texture).count == 16, "la selección limita el pincel")

        texture = blank()
        texture.enableLayers()
        var top = Layer(name: "arriba", bitmap: Bitmap(width: 8, height: 8))
        (top.x, top.y, top.opacity) = (4, 4, 50)
        texture.layers.append(top)
        texture.selectedLayer = top.id
        stroke = Stroke(texture: texture, brush: Brush())
        _ = stroke.move(to: PixelPoint(5, 6), in: &texture)
        _ = stroke.move(to: PixelPoint(0, 0), in: &texture)
        expect(texture.layers[1].bitmap[1, 2] == .black && texture.bitmap[5, 6].w == 128, "pinta en la capa activa con su desplazamiento")
        expect(texture.bitmap[0, 0].w == 0, "no pinta fuera de la capa")

        var shade = Brush()
        shade.ink = .shading
        shade.ramp = [.black, Pixel(128, 128, 128, 255), .white]
        texture = Texture(name: "t", bitmap: Bitmap(width: 4, height: 4, fill: .black))
        stroke = Stroke(texture: texture, brush: shade)
        _ = stroke.move(to: PixelPoint(1, 1), in: &texture)
        expect(texture.bitmap[1, 1] == Pixel(128, 128, 128, 255), "sombreado avanza un paso en la rampa")

        texture = blank()
        for p in Raster.rectangle(PixelRect(x: 2, y: 2, width: 6, height: 6), filled: false) { texture.bitmap[p.x, p.y] = .black }
        expect(Raster.flood(texture.bitmap, from: PixelPoint(4, 4)).count == 16, "relleno contenido por el borde")
        expect(Raster.flood(texture.bitmap, from: PixelPoint(0, 0), contiguous: false).count == 256 - 20, "relleno global")
        mask.expand(1)
        expect(mask.count == 24, "crecer la selección: \(mask.count)")
        mask.expand(-1)
        expect(mask.bounds == PixelRect(x: 0, y: 0, width: 4, height: 4) || mask.count <= 16, "achicar la selección")
        let circle = Raster.ellipse(PixelRect(x: 0, y: 0, width: 9, height: 9), filled: true)
        expect(circle.allSatisfy { p in circle.contains(PixelPoint(8 - p.x, p.y)) && circle.contains(PixelPoint(p.y, p.x)) }, "círculo simétrico")
        expect(Raster.snapped(.zero, PixelPoint(10, 6)) == PixelPoint(10, 5), "recta 2:1: \(Raster.snapped(.zero, PixelPoint(10, 6)))")
        expect(Raster.polygon([PixelPoint(0, 0), PixelPoint(4, 0), PixelPoint(4, 4), PixelPoint(0, 4)]).count == 25, "polígono")
        expect(PixelMask.rectangle(PixelRect(x: 2, y: 2, width: 3, height: 3), width: 16, height: 16).outline.count == 4, "contorno de la selección")
        let gradient = Gradient(from: .black, to: .white)
        expect(gradient.color(at: PixelPoint(5, 0), .zero, PixelPoint(10, 0)).x == 128, "degradado")
        texture = Texture(name: "t", bitmap: Bitmap(width: 8, height: 8, fill: .white))
        let cut = texture.extract(.rectangle(PixelRect(x: 1, y: 1, width: 2, height: 3), width: 8, height: 8), erase: true)
        expect(cut?.image.width == 2 && cut?.origin == PixelPoint(1, 1) && points(texture).count == 58, "cortar la selección")
    }
}
