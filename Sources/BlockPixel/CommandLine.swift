import Foundation
import Metal
import simd

/// Usos sin ventana, para pruebas y automatización.
enum CommandLineTool {
    /// Devuelve el código de salida, o nil si hay que abrir la aplicación.
    static func run(_ arguments: [String]) -> Int32? {
        guard let command = arguments.dropFirst().first else { return nil }
        let rest = Array(arguments.dropFirst(2))
        do {
            switch command {
            case "--selftest": return SelfTest.run()
            case "--uitest": return UITest.run(only: rest)
            case "--sample":
                try BBModel.save(rest.count > 1 ? SelfTest.exportSample() : SelfTest.sample()).write(to: URL(fileURLWithPath: rest[0]))
                return 0
            case "--convert":
                try BBModel.save(open(rest[0])).write(to: URL(fileURLWithPath: rest[1]))
                return 0
            case "--dump": return try dump(rest)
            case "--meshops": return try meshOps(rest)
            case "--bench": return try bench(output: rest.first)
            case "--render": return try render(rest)
            default: return nil
            }
        } catch {
            print("error: \(error.localizedDescription)")
            return 1
        }
    }

    static func open(_ path: String) throws -> Project {
        let url = URL(fileURLWithPath: path)
        return try BBModel.load(Data(contentsOf: url), folder: url.deletingLastPathComponent())
    }

    /// --render modelo.bbmodel salida.png [modo]
    private static func render(_ arguments: [String]) throws -> Int32 {
        let project = try open(arguments[0])
        guard let device = MTLCreateSystemDefaultDevice() else { return 1 }
        let renderer = try Renderer(device: device)
        var camera = Camera()
        camera.frame(project.worldBounds(project.ordered))
        var input = RenderInput(project: project, camera: camera)
        if arguments.count > 2, let mode = ViewMode.allCases.first(where: { $0.id == arguments[2] }) { input.viewMode = mode }
        input.overlay.grid(.shared, cell: 1)
        let world = project.worldMatrices()
        for id in project.ordered {
            guard let node = project[id], let matrix = world[id] else { continue }
            input.overlay.symbol(node, matrix: matrix, unit: camera.worldSize(perPointAt: matrix.translation, viewHeight: 700), selected: false, project: project)
        }
        guard let image = renderer.image(input, width: 1000, height: 700, pixelScale: 1) else { return 1 }
        try image.pngData.write(to: URL(fileURLWithPath: arguments[1]))
        return 0
    }

    /// Mide las operaciones que más se repiten sobre modelos grandes.
    private static func bench(output: String?) throws -> Int32 {
        guard let device = MTLCreateSystemDefaultDevice() else { return 1 }
        let renderer = try Renderer(device: device)
        func measure(_ name: String, _ times: Int = 20, _ body: (Int) -> Void) {
            var samples: [Double] = []
            for i in 0..<times {
                let start = DispatchTime.now().uptimeNanoseconds
                body(i)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            samples.sort()
            print(String(format: "%8.2f ms  (peor %7.2f)  %@", samples[times / 2], samples[times - 1], name as NSString))
        }
        var project = Project()
        var texture = Texture(name: "grande", bitmap: Bitmap(width: 2048, height: 2048, fill: Pixel(200, 180, 160, 255)))
        (texture.uvWidth, texture.uvHeight) = (2048, 2048)
        project.textures = [texture]
        for i in 0..<5000 {
            var cube = Node(.cube, name: "c\(i)")
            let p = V3(Double(i % 50) * 3, Double(i / 2500) * 3, Double(i / 50 % 50) * 3)
            (cube.cube!.from, cube.cube!.to) = (p, p + 2)
            for side in Side.allCases { cube.cube![side].texture = .id(texture.id) }
            project.add(cube)
        }
        var node = Node(.mesh)
        node.mesh = .shape(ShapeOptions(kind: .sphere, diameter: 100, sides: 400))
        for i in node.mesh!.faces.indices { node.mesh!.faces[i].texture = .id(texture.id) }
        project.add(node)
        print("5000 cubos, una malla de \(node.mesh!.faces.count) caras y una textura de 2048 × 2048")
        var camera = Camera()
        camera.frame(project.worldBounds(project.ordered))
        func frame() { _ = renderer.image(RenderInput(project: project, camera: camera), width: 1600, height: 1000, pixelScale: 2) }
        measure("primer cuadro", 1) { _ in frame() }
        measure("orbitar (cuadro completo con lectura de la imagen)") { i in camera.yaw += 3; frame() }
        let first = project.root[0]
        measure("mover un cubo y dibujar") { _ in project.shift(first, by: V3(0, 0.1, 0)); frame() }
        measure("  · revisar la escena") { _ in project.shift(first, by: V3(0, 0.1, 0)); renderer.scene.update(project) }
        measure("  · matrices de todos los nodos") { _ in _ = project.worldMatrices() }
        measure("mover un vértice de la malla y dibujar") { _ in project.edit(node.id) { $0.mesh!.points[500].y += 0.1 }; frame() }
        measure("elegir con un rayo") { i in
            renderer.scene.update(project)
            let ray = camera.ray(at: CGPoint(x: 300 + i * 20, y: 300), in: CGSize(width: 800, height: 500))
            for id in renderer.scene.order { _ = renderer.scene.geometry(id)?.hit(ray.transformed(by: project.worldMatrix(id).inverse)) }
        }
        let document = Document(project: project)
        measure("trazo de 200 píxeles con pincel de 8, con historial") { i in
            var brush = Brush()
            (brush.size, brush.color) = (8, .black)
            document.begin("trazo")
            let stroke = Stroke(texture: document.project.textures[0], brush: brush)
            document.update(.textures) { project, _ in
                _ = stroke.move(to: PixelPoint(100, 100 + i * 20), in: &project.textures[0])
                _ = stroke.move(to: PixelPoint(300, 120 + i * 20), in: &project.textures[0])
            }
            document.commit()
        }
        measure("deshacer el trazo") { _ in document.undo() }
        measure("rellenar 2048 × 2048", 3) { _ in _ = Raster.flood(texture.bitmap, from: PixelPoint(5, 5)) }
        measure("codificar la textura a PNG (lo que Blockbench hace en cada trazo)", 3) { _ in _ = texture.bitmap.dataURL }
        var data = Data()
        measure("guardar el .bbmodel", 3) { _ in data = BBModel.save(project) }
        measure("abrir el .bbmodel", 3) { _ in _ = try? BBModel.load(data) }
        if let output { try data.write(to: URL(fileURLWithPath: output)) }
        return 0
    }

    /// --dump modelo.bbmodel [animación tiempo]: vértices en el mundo y UV por elemento, para comparar con otros programas.
    private static func dump(_ arguments: [String]) throws -> Int32 {
        let project = try open(arguments[0])
        var pose = Pose()
        if arguments.count > 2, let time = Double(arguments[2]), let animation = project.animations.first(where: { $0.name == arguments[1] }) { pose = project.pose(animation: animation, time: time) }
        let world = project.worldMatrices(pose: pose)
        var result = JSONObject()
        for id in project.ordered {
            guard let node = project[id], let matrix = world[id] else { continue }
            var points = [matrix.translation], uvs: [V2] = []
            if node.mesh != nil { points = project.skinnedPoints(id, pose: pose) } else if node.kind == .cube || node.kind == .spline {
                points = SceneCache.build(node, project).parts.flatMap { $0.vertices.map { matrix.point($0.position) } }
            }
            if node.kind == .cube || node.kind == .mesh { uvs = SceneCache.build(node, project).parts.flatMap { $0.vertices.map(\.uv) } }
            result[id] = ["type": .string(node.kind.rawValue), "name": .string(node.name), "points": .array(points.map { JSON($0) }), "uv": .array(uvs.map { JSON($0) })]
        }
        print(JSON.object(result).text())
        return 0
    }

    /// `--meshops casos.json salida.json`: aplica operaciones de malla por el mismo camino que la interfaz,
    /// para comparar el resultado con otro programa.
    private static func meshOps(_ arguments: [String]) throws -> Int32 {
        guard arguments.count == 2 else { return 1 }
        Actions.register()
        let cases = try JSON.parse(Data(contentsOf: URL(fileURLWithPath: arguments[0]))).array ?? []
        let results = cases.map { item -> JSON in
            var node = Node(.mesh), mesh = Mesh()
            for p in item["before"]?["points"]?.array ?? [] { let d = p.doubles ?? []; _ = mesh.addVertex(V3(d[0], d[1], d[2])) }
            for face in item["before"]?["faces"]?.array ?? [] {
                mesh.addFace((face["v"]?.doubles ?? []).map { Int($0) }, uv: (face["uv"]?.array ?? []).map { V2($0.doubles![0], $0.doubles![1]) })
            }
            node.mesh = mesh
            var project = Project()
            project.add(node)
            let editor = Editor(document: Document(project: project)), mode = MeshMode(rawValue: item["mode"]?.string ?? "face") ?? .face
            editor.select(node.id)
            editor.meshMode = mode
            let chosen = (item["select"]?.doubles ?? []).map { Int($0) }
            editor.document.select { selection in
                switch mode {
                case .face: selection.mesh[node.id] = mesh.selecting(faces: Set(chosen))
                case .edge: selection.mesh[node.id] = MeshSelection(vertices: Set(chosen), edges: Set(stride(from: 0, to: chosen.count - 1, by: 2).map { Edge(chosen[$0], chosen[$0 + 1]) }))
                default: selection.mesh[node.id] = MeshSelection(vertices: Set(chosen))
                }
            }
            Actions.run(item["action"]?.string ?? "", editor)
            for (key, value) in item["amend"]?.object?.pairs ?? [] { editor.amendment?.set(key, value) }
            let after = editor.project[node.id]!.mesh!
            var result = JSONObject()
            result["points"] = .array(after.points.map { JSON($0) })
            result["faces"] = .array(after.faces.map { face in
                var entry = JSONObject()
                entry["v"] = JSON(face.vertices.map(Double.init))
                entry["uv"] = .array((0..<face.count).map { JSON(face.uv($0)) })
                return .object(entry)
            })
            result["steps"] = JSON(editor.document.undoSteps.count)
            return .object(result)
        }
        try JSON.array(results).data(indent: nil).write(to: URL(fileURLWithPath: arguments[1]))
        return 0
    }
}
