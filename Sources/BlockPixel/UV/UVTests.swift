import Foundation
import simd

extension SelfTest {
    private static func scene(_ nodes: [Node], texture: V2 = V2(64, 64)) -> (project: Project, faces: Set<UVFaceID>) {
        var project = Project()
        project.textureWidth = texture.x
        project.textureHeight = texture.y
        for node in nodes { project.add(node) }
        return (project, UVTools.allFaces(project, nodes.map(\.id)))
    }

    private static func node(_ mesh: Mesh) -> Node {
        var node = Node(.mesh)
        node.mesh = mesh
        return node
    }

    private static func cube(_ size: V3, boxUV: Bool = false) -> Node {
        var node = Node(.cube)
        node.cube!.to = size
        node.cube!.boxUV = boxUV
        node.cube!.applyBoxUV()
        return node
    }

    private static func shape(_ kind: ShapeOptions.Kind, _ diameter: Double = 16, _ height: Double = 16, sides: Int = 12) -> Mesh {
        Mesh.shape(ShapeOptions(kind: kind, diameter: diameter, height: height, sides: sides))
    }

    /// Cuadrícula de `n`×`n` caras de 4 unidades sobre el suelo, con las UV a escala 1.
    private static func grid(_ n: Int) -> Mesh {
        var mesh = Mesh()
        for z in 0...n { for x in 0...n { mesh.addVertex(V3(Double(x) * 4, 0, Double(z) * 4)) } }
        for z in 0..<n {
            for x in 0..<n {
                let a = z * (n + 1) + x, list = [a, a + n + 1, a + n + 2, a + 1]
                mesh.addFace(list, uv: list.map { V2(mesh.points[$0].x, mesh.points[$0].z) })
            }
        }
        return mesh
    }

    /// Peor y medio estiramiento respecto de la densidad pedida; infinito si algo quedó espejado.
    private static func stretch(_ project: Project, _ faces: Set<UVFaceID>, density: Double = 1) -> (worst: Double, mean: Double) {
        let sheet = UVSheet(project, faces)
        var worst = 1.0, sum = 0.0, total = 0.0
        for i in sheet.faces.indices {
            guard let d = UVTools.distortion(sheet, i) else { continue }
            let value = d.low > 0 ? max(d.high / density, density / d.low) : .infinity, area = sheet.area(i)
            worst = max(worst, value)
            sum += value * area
            total += area
        }
        return (worst, sum / total)
    }

    /// Menor distancia en píxeles libres entre dos islas, muestreando cada píxel en 4×4 puntos. Negativa si se pisan.
    private static func gap(_ islands: [UVIsland], size: V2) -> Int {
        let step = 4, width = Int(size.x) * step, height = Int(size.y) * step, reach = 4 * step
        var owner = [Int32](repeating: -1, count: width * height), collides = false
        for (i, island) in islands.enumerated() {
            for polygon in island.polygons {
                let p = polygon.map { $0 * Double(step) }, box = UVRect(p)
                let x0 = max(0, Int(box.low.x)), x1 = min(width - 1, Int(box.high.x)), y0 = max(0, Int(box.low.y)), y1 = min(height - 1, Int(box.high.y))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let q = V2(Double(x) + 0.5, Double(y) + 0.5)
                        var isInside = false
                        for k in p.indices {
                            let a = p[k], b = p[(k + 1) % p.count]
                            if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { isInside.toggle() }
                        }
                        guard isInside else { continue }
                        if owner[y * width + x] >= 0, owner[y * width + x] != Int32(i) { collides = true }
                        owner[y * width + x] = Int32(i)
                    }
                }
            }
        }
        if collides { return -1 }
        var best = reach
        for y in 0..<height {
            for x in 0..<width where owner[y * width + x] >= 0 {
                // Mirar solo hacia la derecha y abajo alcanza para ver todos los pares.
                for dy in 0..<min(best, height - y) {
                    for dx in (dy == 0 ? 1 : -min(best - 1, x))..<min(best, width - x) {
                        let other = owner[(y + dy) * width + x + dx]
                        if other >= 0, other != owner[y * width + x] { best = min(best, max(abs(dx), dy) - 1) }
                    }
                    if best <= 0 { return 0 }
                }
            }
        }
        return best / step
    }

    private static func corners(_ project: Project, id: NodeID, _ test: (V2) -> Bool) -> Set<UVCornerID> {
        var result = Set<UVCornerID>()
        for (f, face) in project[id]!.mesh!.faces.enumerated() { for c in 0..<face.count where test(face.uv(c)) { result.insert(UVCornerID(node: id, face: f, corner: c)) } }
        return result
    }

    static func uvTools() throws {
        unwrapping()
        projections()
        packing()
        editing()
        joining()
        relaxing()
        rectangles()
        oddMeshes()
        largeMesh()
    }

    private static func unwrapping() {
        // Sin costuras, una caja sale de una pieza y exacta.
        for method in [UVTools.Method.angleBased, .conformal] {
            for kind in [ShapeOptions.Kind.cuboid, .cylinder, .cone, .pyramid] {
                var (project, faces) = scene([node(shape(kind))])
                UVTools.unwrap(&project, faces, method: method)
                expect(UVTools.islands(project, faces).count == 1, "\(kind): una sola isla")
                near(stretch(project, faces).worst, 1, "\(kind): sin deformación", tolerance: 1e-4)
                expect(UVTools.overlapping(project, faces).isEmpty, "\(kind): no se pisa")
            }
        }
        // Las costuras mandan: con todas las aristas cortadas quedan seis islas; con una unida, cinco.
        var box = shape(.cuboid)
        for edge in box.edgeFaces.keys { box.seams[edge] = .divide }
        var (project, faces) = scene([node(box)])
        UVTools.unwrap(&project, faces)
        expect(UVTools.islands(project, faces).count == 6, "todas las aristas cortadas")
        near(stretch(project, faces).worst, 1, "caras sueltas sin deformación", tolerance: 1e-6)
        box.seams[box.faces[0].edges[0]] = nil
        (project, faces) = scene([node(box)])
        UVTools.unwrap(&project, faces)
        expect(UVTools.islands(project, faces).count == 5, "una arista sin costura une dos caras")
        box = shape(.cuboid)
        for edge in box.faces[0].edges { box.seams[edge] = .join }
        (project, faces) = scene([node(box)])
        UVTools.unwrap(&project, faces, method: .smart(angleLimit: 30))
        expect(UVTools.islands(project, faces).count == 2, "unir evita el corte: \(UVTools.islands(project, faces).count) islas")

        for (kind, worst, mean) in [(ShapeOptions.Kind.sphere, 1.5, 1.2), (.torus, 1.5, 1.3), (.beveledCuboid, 1.5, 1.1), (.tube, 1.001, 1.001)] {
            for method in [UVTools.Method.angleBased, .conformal, .smart(angleLimit: 66)] {
                var (project, faces) = scene([node(shape(kind))])
                UVTools.unwrap(&project, faces, method: method)
                let result = stretch(project, faces)
                expect(result.worst < worst && result.mean < mean, "\(kind) \(method): estiramiento \(result)")
                expect(UVTools.overlapping(project, faces).isEmpty, "\(kind) \(method): no se pisa")
            }
        }
        // Un cuerpo con brazos: cada parte se abre como una caja, sin deformar.
        var body = shape(.cuboid, 8, 12)
        for normal in [V3.unitX, -V3.unitX, V3.unitY] {
            let face = body.faces.indices.max { simd_dot(body.normal(body.faces[$0]), normal) < simd_dot(body.normal(body.faces[$1]), normal) }!
            let inner = body.inset([face], amount: 1.5)
            _ = body.extrude(inner, distance: 6)
        }
        (project, faces) = scene([node(body)])
        UVTools.unwrap(&project, faces)
        expect(UVTools.islands(project, faces).count == 4, "un cuerpo y tres extremidades: \(UVTools.islands(project, faces).count) islas")
        near(stretch(project, faces).worst, 1, "el cuerpo no se deforma", tolerance: 1e-4)
        // Una esfera con una costura de polo a polo se respeta entera, aunque se estire.
        var ball = shape(.sphere)
        let meridian = ball.points.indices.filter { abs(ball.points[$0].x - ball.points[$0].z * tan(radians(15))) < 1e-6 && ball.points[$0].z > -1e-6 }
        for edge in ball.edgeFaces.keys where meridian.contains(edge.a) && meridian.contains(edge.b) { ball.seams[edge] = .divide }
        (project, faces) = scene([node(ball)])
        UVTools.unwrap(&project, faces)
        expect(ball.seams.count == 6 && UVTools.islands(project, faces).count == 1, "una costura abre la esfera sin más cortes")
        expect(UVTools.flipped(project, faces).isEmpty && UVTools.overlapping(project, faces).isEmpty, "la esfera abierta no se dobla")

        (project, faces) = scene([node(shape(.cuboid, 8, 8))])
        UVTools.unwrap(&project, faces, texelDensity: 2)
        near(stretch(project, faces, density: 2).worst, 1, "densidad pedida", tolerance: 1e-4)
        let side = project.root[0], front = box.faces.indices.first { project[side]!.mesh!.normal(project[side]!.mesh!.faces[$0]).z < -0.9 }!
        let face = project[side]!.mesh!.faces[front], top = (0..<4).max { project[side]!.mesh!.points[face.vertex($0)].y < project[side]!.mesh!.points[face.vertex($1)].y }!
        near(face.uv(top).y, UVRect(face.uv).low.y, "lo de arriba queda arriba")
    }

    private static func projections() {
        for method in [UVTools.Method.cube, .cylinder, .sphere, .perFace, .lightmap] {
            for kind in ShapeOptions.Kind.allCases {
                var (project, faces) = scene([node(shape(kind))])
                UVTools.unwrap(&project, faces, method: method)
                expect(UVTools.flipped(project, faces).isEmpty, "\(kind) \(method): nada espejado")
                expect(UVTools.overlapping(project, faces).isEmpty, "\(kind) \(method): no se pisa")
            }
        }
        var (project, faces) = scene([node(shape(.cylinder))])
        UVTools.unwrap(&project, faces, method: .cylinder)
        expect(stretch(project, faces).worst < 1.02 && UVTools.islands(project, faces).count == 3, "cilindro: tira y dos tapas")

        var camera = Camera()
        camera.set(.south)
        for isOrthographic in [true, false] {
            camera.isOrthographic = isOrthographic
            (project, faces) = scene([node(shape(.plane))])
            project.edit(project.root[0]) { $0.rotation = V3(90, 0, 0); $0.origin = V3(0, 8, 0) }
            UVTools.projectFromView(&project, faces, camera: camera, aspect: 1.6)
            near(stretch(project, faces).worst, 1, "proyección de frente a escala 1", tolerance: 1e-5)
        }
    }

    private static func packing() {
        for (kind, method) in [(ShapeOptions.Kind.cylinder, UVTools.Method.perFace), (.sphere, .smart(angleLimit: 66)), (.tube, .angleBased), (.torus, .smart(angleLimit: 66)), (.cone, .lightmap)] {
            for margin in [0.0, 1, 2] {
                var (project, faces) = scene([node(shape(kind))])
                let result = UVTools.unwrap(&project, faces, method: method, margin: margin)
                let space = gap(UVTools.islands(project, faces), size: result.suggestedSize)
                expect(result.fits && space >= Int(margin), "\(kind) \(method): separación \(space) con margen \(margin)")
                expect(UVTools.outOfBounds(project, faces).isEmpty, "\(kind) \(method): dentro de la textura")
                let starts = UVTools.islands(project, faces).map(\.bounds.low)
                expect(starts.allSatisfy { simd_distance($0, $0.rounded(.toNearestOrAwayFromZero)) < 1e-4 }, "\(kind) \(method): empieza en píxeles enteros")
            }
        }
        // Una mezcla de tamaños llena la mayor parte de la textura.
        var nodes: [Node] = []
        for i in 0..<20 { nodes.append(cube(V3(Double(3 + i * 5 % 11), Double(2 + i * 7 % 9), Double(4 + i * 3 % 8)))) }
        var (project, faces) = scene(nodes)
        var options = UVTools.PackOptions()
        options.margin = 0
        UVTools.unwrap(&project, faces, margin: 0, pack: false)
        var result = UVTools.pack(&project, faces, options: options)
        expect(!result.fits && result.suggestedSize.x * result.suggestedSize.y > 64 * 64, "avisa que no entra y propone \(result.suggestedSize)")
        project.textureWidth = result.suggestedSize.x
        project.textureHeight = result.suggestedSize.y
        expect(UVTools.outOfBounds(project, faces).isEmpty && UVTools.overlapping(project, faces).isEmpty, "queda listo para la textura propuesta")
        options.scaleToFit = true
        options.keepTexelDensity = false
        options.snapToPixels = false
        result = UVTools.pack(&project, faces, options: options)
        expect(result.fits && result.coverage > 0.85, "llena la textura: \(result.coverage)")
        expect(UVTools.overlapping(project, faces).isEmpty, "llena sin pisarse")
        options.keepTexelDensity = true
        result = UVTools.pack(&project, faces, options: options)
        near(result.scale, 1, "si ya entra no cambia de tamaño")

        // Con una textura de cuatro píxeles por unidad, la grilla y el margen son de un cuarto.
        (project, faces) = scene([node(shape(.tube, 7, 5))])
        var fine = Texture(name: "fina", bitmap: Bitmap(width: 256, height: 256))
        (fine.uvWidth, fine.uvHeight) = (64, 64)
        project.textures = [fine]
        project.edit(project.root[0]) { for i in $0.mesh!.faces.indices { $0.mesh!.faces[i].texture = .id(fine.id) } }
        UVTools.unwrap(&project, faces, margin: 2)
        var enlarged = UVTools.islands(project, faces)
        for i in enlarged.indices { enlarged[i].polygons = enlarged[i].polygons.map { $0.map { $0 * 4 } } }
        expect(gap(enlarged, size: V2(256, 256)) >= 2, "margen en píxeles de la textura")
        expect(enlarged.allSatisfy { simd_distance($0.bounds.low * 4, ($0.bounds.low * 4).rounded(.toNearestOrAwayFromZero)) < 1e-4 }, "píxeles de la textura")
        expect(enlarged.contains { $0.bounds.low != $0.bounds.low.rounded(.down) }, "aprovecha los píxeles intermedios")

        // Las demás caras son lugar ocupado y cada textura va por su lado.
        (project, faces) = scene([cube(V3(8, 8, 8)), cube(V3(8, 8, 8))])
        UVTools.unwrap(&project, faces, margin: 0)
        let second = faces.filter { $0.node == project.root[1] }
        options = UVTools.PackOptions()
        options.avoidUnselected = true
        expect(UVTools.pack(&project, second, options: options).fits && UVTools.overlapping(project, faces).isEmpty, "esquiva lo que no está elegido")
        let texture = Texture(name: "a", bitmap: Bitmap(width: 64, height: 64))
        project.textures = [texture]
        project.edit(project.root[1]) { for i in 0..<6 { $0.cube!.faces[i].texture = .id(texture.id) } }
        UVTools.pack(&project, faces)
        let lows = project.root.map { id in UVRect(UVTools.islands(project, faces.filter { $0.node == id }).map(\.bounds.low)).low }
        expect(lows == [.zero, .zero], "cada textura empieza en su esquina")

        // Islas superpuestas a propósito.
        (project, faces) = scene([cube(V3(8, 8, 8)), cube(V3(8, 8, 8))])
        UVTools.unwrap(&project, faces, margin: 0)
        let copy = project[project.root[0]]!.cube!.faces
        project.edit(project.root[1]) { $0.cube!.faces = copy }
        options = UVTools.PackOptions()
        options.mergeOverlapping = true
        UVTools.pack(&project, faces, options: options)
        expect(UVTools.overlapping(project, faces).count == 12, "siguen superpuestas")
        UVTools.pack(&project, faces)
        expect(UVTools.overlapping(project, faces).isEmpty, "por defecto se separan")
    }

    private static func editing() {
        var (project, faces) = scene([node(shape(.sphere)), cube(V3(4, 6, 8))])
        UVTools.unwrap(&project, faces)
        let original = project
        func difference() -> Double {
            let a = UVSheet(original, faces), b = UVSheet(project, faces)
            return zip(a.uv, b.uv).reduce(0) { max($0, simd_distance($1.0, $1.1)) }
        }
        for pivot in [UVTools.Pivot.island, .selection, .point(V2(7, 3))] {
            for _ in 0..<4 { UVTools.rotate(&project, .faces(faces), degrees: 90, pivot: pivot) }
            near(difference(), 0, "girar cuatro veces", tolerance: 1e-4)
            for axis in [UVTools.Axis.horizontal, .vertical] {
                UVTools.mirror(&project, .faces(faces), axis, pivot: pivot)
                expect(UVTools.flipped(project, faces).count == faces.count, "espejar da vuelta todas las caras")
                UVTools.mirror(&project, .faces(faces), axis, pivot: pivot)
                near(difference(), 0, "espejar dos veces", tolerance: 1e-4)
            }
        }
        UVTools.scale(&project, .faces(faces), by: V2(2, 2), pivot: .selection)
        UVTools.scale(&project, .faces(faces), by: V2(0.5, 0.5), pivot: .selection)
        UVTools.translate(&project, .faces(faces), by: V2(3, -2))
        UVTools.translate(&project, .faces(faces), by: V2(-3, 2))
        near(difference(), 0, "escalar y mover ida y vuelta", tolerance: 1e-4)

        // Densidad pareja aunque cada isla empiece con otra escala.
        for (i, island) in UVTools.islands(project, faces).enumerated() {
            UVTools.scale(&project, .faces(Set(island.faces)), by: V2(repeating: 0.5 + Double(i) * 0.3))
        }
        UVTools.averageScale(&project, faces)
        let sheet = UVSheet(project, faces)
        let densities = sheet.islands().map { list in (list.reduce(0) { $0 + abs(sheet.signedArea($1)) / 2 } / list.reduce(0) { $0 + sheet.area($1) }).squareRoot() }
        expect(densities.max()! - densities.min()! < 1e-4, "densidad pareja: \(densities)")
        UVTools.averageScale(&project, faces, density: 1)
        expect(UVTools.stretch(project, faces, kind: .area).values.allSatisfy { $0 < 0.3 }, "densidad 1")

        // Alinear y repartir islas.
        (project, faces) = scene([cube(V3(4, 6, 8))])
        UVTools.unwrap(&project, faces)
        UVTools.align(&project, .faces(faces), .left)
        expect(Set(UVTools.islands(project, faces).map(\.bounds.low.x)).count == 1, "alinear a la izquierda")
        UVTools.align(&project, .faces(faces), .centerY)
        let centers = UVTools.islands(project, faces).map(\.bounds.center.y)
        expect(centers.allSatisfy { abs($0 - centers[0]) < 1e-6 }, "alinear por el centro")
        UVTools.distribute(&project, faces, .horizontal, gap: 2)
        let boxes = UVTools.islands(project, faces).map(\.bounds).sorted { $0.low.x < $1.low.x }
        expect(zip(boxes, boxes.dropFirst()).allSatisfy { abs($1.low.x - $0.high.x - 2) < 1e-6 }, "repartir con separación fija")

        (project, faces) = scene([node(grid(4))])
        UVTools.rotate(&project, .faces(faces), degrees: 17)
        UVTools.alignRotation(&project, faces)
        near(UVTools.islands(project, faces)[0].bounds.size.x, 16, "enderezar la rotación", tolerance: 1e-4)
        UVTools.fitToTexture(&project, faces)
        expect(UVTools.islands(project, faces)[0].bounds.size == V2(64, 64), "llenar la textura")
        expect(UVTools.outOfBounds(project, faces).isEmpty, "llenar no se sale")
        UVTools.translate(&project, .faces(faces), by: V2(1, 0))
        expect(UVTools.outOfBounds(project, faces).count == 4, "detecta lo que queda afuera")

        // Esquinas sueltas.
        (project, faces) = scene([node(grid(4))])
        UVTools.translate(&project, .corners(corners(project, id: project.root[0]) { $0 == V2(8, 8) }), by: V2(0.3, -0.4))
        UVTools.snapToPixels(&project, .faces(faces))
        near(stretch(project, faces).worst, 1, "ajustar a píxeles")
    }

    private static func joining() {
        var (project, faces) = scene([node(shape(.cuboid, 8, 8))])
        let id = project.root[0]
        UVTools.unwrap(&project, faces, method: .perFace)
        UVTools.stitch(&project, faces)
        expect(UVTools.islands(project, faces).count == 1, "coser las seis caras de una caja")
        expect(UVTools.overlapping(project, faces).isEmpty && stretch(project, faces).worst < 1.0001, "coser no pisa ni deforma")
        expect(UVTools.outOfBounds(project, faces).isEmpty, "lo cosido queda dentro de la textura")

        UVTools.seamsFromIslands(&project, faces)
        expect(project[id]!.mesh!.seams.count == 7, "costuras desde las islas: \(project[id]!.mesh!.seams.count)")
        let before = Set(UVTools.islands(project, faces).map { Set($0.faces) })
        UVTools.unwrap(&project, faces)
        expect(Set(UVTools.islands(project, faces).map { Set($0.faces) }) == before, "desplegar respeta esas costuras")
        UVTools.markSharpSeams(&project, faces, angle: 60)
        expect(project[id]!.mesh!.seams.count == 12, "costuras en las aristas marcadas")

        let one = UVFaceID(node: id, face: 2)
        UVTools.split(&project, [one])
        expect(UVTools.islands(project, faces).count == 2 || UVTools.islands(project, faces).count == 3, "separar una cara")
        UVTools.unwrap(&project, faces, method: .perFace)
        let active = UVFaceID(node: id, face: 0), place = project[id]!.mesh!.faces[0].uv
        UVTools.connectFaces(&project, faces, active: active)
        expect(project[id]!.mesh!.faces[0].uv == place && UVTools.islands(project, faces).count == 1, "conectar deja quieta la activa")

        // Un cilindro cosido: cada tapa se une por una sola arista.
        (project, faces) = scene([node(shape(.cylinder))])
        UVTools.unwrap(&project, faces, method: .cylinder)
        UVTools.stitch(&project, faces)
        expect(UVTools.overlapping(project, faces).isEmpty && stretch(project, faces).worst < 1.05, "coser un cilindro: \(stretch(project, faces))")

        // Las caras de un cubo también se cosen, sin dejar de ser rectángulos.
        (project, faces) = scene([cube(V3(4, 6, 8))])
        UVTools.unwrap(&project, faces)
        UVTools.stitch(&project, faces)
        expect(UVTools.islands(project, faces).count == 1 && UVTools.overlapping(project, faces).isEmpty, "coser un cubo")
        near(stretch(project, faces).worst, 1, "el cubo cosido conserva sus tamaños")

        (project, faces) = scene([node(grid(4))])
        let center = corners(project, id: project.root[0]) { $0 == V2(8, 8) }
        for (i, corner) in center.sorted(by: { $0.face < $1.face }).enumerated() { UVTools.translate(&project, .corners([corner]), by: V2(Double(i) * 0.1, 0)) }
        func places() -> Int { Set(center.map { project[$0.node]!.mesh!.faces[$0.face].uv($0.corner) }).count }
        expect(center.count == 4 && places() == 4, "esquinas separadas")
        UVTools.weld(&project, .faces(faces), distance: 0.15)
        expect(places() == 1, "soldar")
        let moved = center.sorted { $0.face < $1.face }
        UVTools.translate(&project, .corners([moved[0]]), by: V2(1, 1))
        UVTools.mergeCorners(&project, center, active: moved[1].faceID)
        expect(places() == 1, "unir por vértice")
    }

    private static func relaxing() {
        // Una grilla con el interior revuelto vuelve a quedar pareja.
        var (project, faces) = scene([node(grid(6))])
        let id = project.root[0], flat = project
        func shake(_ amount: Double) {
            project = flat
            project.edit(id) { node in
                for f in node.mesh!.faces.indices {
                    for c in 0..<4 {
                        let uv = node.mesh!.faces[f].uv(c)
                        if uv.x > 0, uv.y > 0, uv.x < 24, uv.y < 24 { node.mesh!.faces[f].uv(c, set: uv + V2(sin(uv.x * 7 + uv.y), cos(uv.y * 5 + uv.x)) * amount) }
                    }
                }
            }
        }
        shake(1)
        let before = stretch(project, faces).mean
        UVTools.minimizeStretch(&project, faces)
        expect(before > 1.2 && stretch(project, faces).worst < 1.01, "relajar: de \(before) a \(stretch(project, faces).worst)")
        shake(1)
        let pinned = corners(project, id: id) { $0 == V2(0, 0) || $0 == V2(24, 24) || $0 == V2(0, 24) }
        UVTools.minimizeStretch(&project, faces, pinned: pinned)
        expect(corners(project, id: id) { $0 == V2(0, 0) || $0 == V2(24, 24) || $0 == V2(0, 24) } == pinned, "los fijados no se mueven")
        shake(5)
        expect(!UVTools.flipped(project, faces).isEmpty, "empieza doblada")
        UVTools.minimizeStretch(&project, faces)
        expect(UVTools.flipped(project, faces).isEmpty && stretch(project, faces).worst < 1.01, "desdobla: \(stretch(project, faces).worst)")

        // Seguir al activo y rectificar.
        for spacing in [UVTools.QuadSpacing.even, .length, .lengthAverage] {
            shake(0.8)
            let active = UVFaceID(node: id, face: 0)
            project.edit(id) { $0.mesh!.faces[0].uv = flat[id]!.mesh!.faces[0].uv }
            UVTools.followActiveQuads(&project, faces, active: active, spacing: spacing)
            near(stretch(project, faces).worst, 1, "seguir cuadriláteros", tolerance: 1e-4)
        }
        shake(0.8)
        UVTools.straighten(&project, faces)
        near(stretch(project, faces).worst, 1, "rectificar una grilla", tolerance: 0.05)
        expect(UVTools.islands(project, faces).count == 1 && UVTools.flipped(project, faces).isEmpty, "rectificar conserva la isla")
        shake(0.8)
        let row = Set(corners(flat, id: id) { $0.y == 12 })
        UVTools.straighten(&project, row)
        let heights = row.map { project[id]!.mesh!.faces[$0.face].uv($0.corner).y }
        near(heights.max()!, heights.min()!, "enderezar una línea")

        expect(UVTools.stretch(flat, faces).values.allSatisfy { $0 < 1e-6 }, "sin deformación da cero")
        UVTools.scale(&project, .faces(faces), by: V2(3, 1))
        expect(UVTools.stretch(project, faces, kind: .angle).values.allSatisfy { $0 > 0.4 && $0 <= 1 }, "estirar se nota")
    }

    private static func rectangles() {
        // Girar un cubo 30° no puede representarse: queda igual. 80° es casi un cuarto de vuelta.
        var (project, faces) = scene([cube(V3(4, 6, 8))])
        let id = project.root[0]
        UVTools.unwrap(&project, faces)
        expect(project[id]!.cube!.faces.allSatisfy { $0.rotation == 0 && $0.uvSize.min() > 0 }, "si sobra lugar no gira nada")
        let before = project[id]!.cube!.faces.map(\.uv)
        UVTools.rotate(&project, .faces(faces), degrees: 30)
        expect(project[id]!.cube!.faces.map(\.uv) == before, "un cubo conserva sus rectángulos")
        UVTools.rotate(&project, .faces(faces), degrees: 80)
        expect(project[id]!.cube!.faces.allSatisfy { $0.rotation % 180 == 90 && $0.uvSize.min() > 0 } && project[id]!.cube!.autoUV == 0, "gira por cuartos")
        near(stretch(project, faces).worst, 1, "girar conserva la proporción")
        UVTools.turnMapping(&project, faces)
        UVTools.turnMapping(&project, faces)
        near(stretch(project, faces).worst, 1, "intercambiar ejes dos veces")

        // Una esquina arrastra sus dos lados.
        UVTools.unwrap(&project, faces)
        let old = project[id]!.cube!.faces[0].uv
        UVTools.translate(&project, .corners([UVCornerID(node: id, face: 0, corner: 3)]), by: V2(2, 1))
        expect(project[id]!.cube!.faces[0].uv == old + V4(0, 0, 2, 1), "mover una esquina del rectángulo")
        UVTools.autoUV(&project, faces)
        near(stretch(project, faces).worst, 1, "tamaño automático")
        UVTools.maximize(&project, faces)
        expect(project[id]!.cube!.faces.allSatisfy { $0.uv == V4(0, 0, 64, 64) }, "ocupar toda la textura")
        UVTools.relativeAuto(&project, faces)
        expect(project[id]!.cube![.south].uv == V4(8, 58, 12, 64), "relativo a la posición: \(project[id]!.cube![.south].uv)")

        // La Box UV se mueve entera.
        (project, faces) = scene([cube(V3(4, 6, 8), boxUV: true), cube(V3(8, 8, 8), boxUV: true), cube(V3(3, 3, 3), boxUV: true)], texture: V2(64, 32))
        let result = UVTools.pack(&project, faces)
        expect(result.fits && result.islands == 3, "plantillas de Box UV")
        let templates = project.root.map { UVRect(low: project[$0]!.cube!.uvOffset, high: project[$0]!.cube!.uvOffset + project[$0]!.cube!.boxUVSize) }
        for i in 0..<3 {
            var expected = project[project.root[i]]!.cube!
            expected.applyBoxUV()
            expect(expected.faces.map(\.uv) == project[project.root[i]]!.cube!.faces.map(\.uv), "la plantilla no se rompe")
            for j in 0..<i {
                let a = templates[i], b = templates[j]
                expect(a.low.x >= b.high.x + 1 || b.low.x >= a.high.x + 1 || a.low.y >= b.high.y + 1 || b.low.y >= a.high.y + 1, "plantillas separadas")
            }
        }
        let offset = project[project.root[0]]!.cube!.uvOffset
        UVTools.translate(&project, .faces([UVFaceID(node: project.root[0], face: 1)]), by: V2(2, 3))
        expect(project[project.root[0]]!.cube!.uvOffset == offset + V2(2, 3), "mover una cara mueve la plantilla")
        UVTools.mirror(&project, .faces(faces), .horizontal)
        expect(project[project.root[0]]!.cube!.mirrorUV, "espejar usa el espejo de la Box UV")

        var card = Node(.billboard)
        card.billboard!.size = V2(8, 4)
        (project, faces) = scene([card])
        UVTools.unwrap(&project, faces)
        near(stretch(project, faces).worst, 1, "billboard a escala")
    }

    private static func oddMeshes() {
        var line = Mesh(), triangle = Mesh(), flat = Mesh(), fins = Mesh(), bowtie = Mesh(), same = Mesh()
        for mesh in [0, 1] { line.addVertex(V3(Double(mesh), 0, 0)) }
        line.addFace([0, 1])
        line.addFace([0])
        for p in [V3(0, 0, 0), V3(4, 0, 0), V3(0, 4, 0)] { triangle.addVertex(p) }
        triangle.addFace([0, 1, 2])
        for i in 0..<4 { flat.addVertex(V3(Double(i), 0, 0)) }
        flat.addFace([0, 1, 2, 3])
        flat.addFace([0, 1, 2])
        // Tres caras sobre la misma arista, y dos orientadas al revés.
        for p in [V3(0, 0, 0), V3(0, 4, 0), V3(4, 0, 0), V3(-4, 0, 0), V3(0, 0, 4)] { fins.addVertex(p) }
        for i in 2...4 { fins.addFace([0, 1, i]) }
        for p in [V3(0, 0, 0), V3(4, 0, 0), V3(0, 4, 0), V3(4, 4, 0)] { bowtie.addVertex(p) }
        bowtie.addFace([0, 1, 2, 3])
        for _ in 0..<4 { same.addVertex(V3(1, 1, 1)) }
        same.addFace([0, 1, 2, 3])
        var half = shape(.sphere)
        half.points[3] = half.points[4]
        half.faces.append(MeshFace(key: "x", vertices: [1, 1, 2], uv: [V2(.nan, 0), .zero, .zero]))
        let camera = Camera()
        for (name, mesh) in [("línea", line), ("triángulo", triangle), ("sin área", flat), ("tres caras", fins), ("cruzada", bowtie), ("un punto", same), ("esfera rota", half), ("vacía", Mesh())] {
            for method in [UVTools.Method.angleBased, .conformal, .smart(angleLimit: 66), .perFace, .cube, .cylinder, .sphere, .view(camera, aspect: 1), .lightmap] {
                for pack in [true, false] {
                    var (project, faces) = scene([node(mesh)])
                    UVTools.unwrap(&project, faces, method: method, pack: pack)
                    let isFinite = project[project.root[0]]!.mesh!.faces.allSatisfy { face in face.count < 3 || face.uv.allSatisfy { $0.x.isFinite && $0.y.isFinite } }
                    expect(isFinite, "\(name) \(method): sin NaN")
                    UVTools.minimizeStretch(&project, faces)
                    UVTools.averageScale(&project, faces)
                    UVTools.straighten(&project, faces)
                    UVTools.alignRotation(&project, faces)
                    UVTools.stitch(&project, faces)
                    UVTools.weld(&project, .faces(faces), distance: 0.1)
                    UVTools.snapToPixels(&project, .faces(faces))
                    UVTools.fitToTexture(&project, faces)
                    _ = UVTools.stretch(project, faces)
                }
            }
        }
        var (project, _) = scene([node(triangle)])
        UVTools.unwrap(&project, [])
        UVTools.unwrap(&project, [UVFaceID(node: project.root[0], face: 99), UVFaceID(node: "nada", face: 0)])
        expect(UVTools.pack(&project, []).islands == 0, "selección vacía")
    }

    private static func largeMesh() {
        #if DEBUG
        let sides = 32, limit = 60.0
        #else
        // Tarda cerca de un segundo; el margen es para Mac más lentas u ocupadas. Busca que no se dispare, no medir velocidad.
        let sides = 100, limit = 6.0
        #endif
        let mesh = shape(.sphere, 64, 64, sides: sides)
        for method in [UVTools.Method.angleBased, .conformal, .smart(angleLimit: 66), .perFace] {
            var (project, faces) = scene([node(mesh)], texture: V2(256, 256))
            let start = workTime
            UVTools.unwrap(&project, faces, method: method)
            let seconds = workTime - start
            expect(seconds < limit, "\(mesh.faces.count) caras, \(method): \(seconds) s")
            expect(stretch(project, faces).worst < 1.4 && UVTools.overlapping(project, faces).isEmpty, "malla grande \(method): \(stretch(project, faces))")
        }
        // Rugosa y con una costura que la obliga a salir de una pieza.
        var rough = mesh
        for i in rough.points.indices { rough.points[i] *= 1 + 0.04 * sin(Double(i * i % 97)) }
        for isSeamed in [false, true] {
            if isSeamed {
                rough = mesh
                let meridian = mesh.points.indices.filter { abs(mesh.points[$0].x - mesh.points[$0].z * tan(.pi / Double(sides))) < 1e-4 && mesh.points[$0].z > -1e-4 }
                for edge in rough.edgeFaces.keys where meridian.contains(edge.a) && meridian.contains(edge.b) { rough.seams[edge] = .divide }
            }
            var (project, faces) = scene([node(rough)], texture: V2(256, 256))
            let start = workTime
            UVTools.unwrap(&project, faces)
            let seconds = workTime - start
            expect(seconds < limit, "\(mesh.faces.count) caras, con costura \(isSeamed): \(seconds) s")
            expect(UVTools.flipped(project, faces).isEmpty && UVTools.overlapping(project, faces).isEmpty, "malla difícil, con costura \(isSeamed): no se dobla")
            expect(!isSeamed || UVTools.islands(project, faces).count == 1, "la costura da una sola pieza")
        }
    }

    /// Segundos de trabajo del procesador en este proceso. A diferencia del reloj, no cuenta lo que se esperó
    /// porque la Mac estaba ocupada con otra cosa.
    private static var workTime: Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9 }
}
