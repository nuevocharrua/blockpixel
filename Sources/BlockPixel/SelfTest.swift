import Foundation
import simd

/// Pruebas propias: `BlockPixel --selftest`. No dependen de Xcode ni de XCTest.
enum SelfTest {
    nonisolated(unsafe) private static var failures = 0
    nonisolated(unsafe) private static var checks = 0

    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        checks += 1
        if !condition {
            failures += 1
            print("  FALLA (línea \(line)): \(message)")
        }
    }

    static func near(_ a: Double, _ b: Double, _ message: String, tolerance: Double = 1e-6, line: Int = #line) {
        expect(abs(a - b) <= tolerance, "\(message): \(a) ≠ \(b)", line: line)
    }

    static func near(_ a: V3, _ b: V3, _ message: String, tolerance: Double = 1e-6, line: Int = #line) {
        expect((a - b).length <= tolerance, "\(message): \(a) ≠ \(b)", line: line)
    }

    static var failureCount: Int { failures }

    static func summary() -> Int32 {
        print("\(checks) comprobaciones, \(failures) fallas")
        return failures == 0 ? 0 : 1
    }

    static func run() -> Int32 {
        let groups: [(String, () throws -> Void)] = [
            ("JSON", json), ("Idiomas", languages), ("Matemáticas", math), ("Imágenes", bitmaps), ("Cubos", cubes), ("Mallas", meshes), ("Edición", modeling), ("Edición de splines", splineEditing), ("Pintura", painting), ("Paletas", palettes),
            ("Splines", splines),
            ("Animación", animation), ("Cinemática inversa", inverseKinematics), ("Árbol", tree), ("bbmodel", bbmodel),
            ("Texturas en archivos", textureStore), ("Settings y atajos", preferences), ("Historial", history), ("Exportadores", exporters), ("Herramientas UV", uvTools),
        ]
        for (name, body) in groups {
            let before = failures
            do { try body() } catch { failures += 1; print("  ERROR: \(error)") }
            print("\(failures == before ? "ok  " : "MAL ") \(name)")
        }
        return summary()
    }

    /// Todos los idiomas del selector tienen todos los textos, con los valores y las teclas en su lugar.
    static func languages() throws {
        let wanted = Language.read("blockpixel_en"), inherited = Language.read("en")
        expect(wanted.count > 600 && inherited.count > 2000, "lista de textos: \(wanted.count) propios y \(inherited.count) heredados")
        func holes(_ text: String) -> [String] { zip(text, text.dropFirst()).filter { $0 == "%" && $1.isASCII && $1.isNumber }.map { "\($1)" }.sorted() }
        for (id, name) in Language.names {
            expect(Language.read(id).count > 2000, "\(name): textos heredados")
            guard id != "es", id != "en" else { continue }
            let own = Language.read("blockpixel_\(id)"), missing = wanted.keys.filter { own[$0]?.trimmingCharacters(in: .whitespaces).isEmpty ?? true }
            expect(missing.isEmpty, "\(name): faltan \(missing.count) textos, \(missing.sorted().prefix(3))")
            for key in wanted.keys.sorted() {
                guard let text = own[key] else { continue }
                expect(holes(text) == holes(key), "\(name): valores de \(key) en \(text)")
                expect("⌘⌥⇧⌃⌫".allSatisfy { mark in text.filter { $0 == mark }.count == key.filter { $0 == mark }.count }, "\(name): teclas de \(key) en \(text)")
            }
        }
        let phrase: Phrase = "\("100%1") de \(7)"
        expect(phrase.key == "%0 de %1" && phrase.text == "100%1 de 7" && phrase.values == ["100%1", "7"], "los textos recuerdan dónde va cada valor")
        // Un valor con “%1” adentro no se confunde con otro hueco.
        let before = Language.current
        Language.load("de")
        let name = "a%1b", line = tr("“\(name)”: \(3) vértices sueltos", "“\(name)”: \(3) loose vertices")
        expect(line.contains("a%1b") && line.contains("3") && !line.contains("loose"), "traduce con valores: \(line)")
        expect(tr("Cortar", "Cut") != "Cortar" && Language.missing.isEmpty, "traduce los propios: \(Language.missing)")
        Language.load(before.isEmpty ? "es" : before)
        expect(tr("Cortar", "Cut") == "Cortar", "vuelve al español")
    }

    static func json() throws {
        let text = #"{"b":1,"a":[1,2.5,-3e2],"s":"ñ\n\"\u00e9\ud83d\ude00","n":null,"t":true,"o":{}}"#
        let value = try JSON.parse(text)
        expect(value.object?.keys == ["b", "a", "s", "n", "t", "o"], "conserva el orden de las claves")
        expect(value["a"]?.doubles == [1, 2.5, -300], "lee números")
        expect(value["s"]?.string == "ñ\n\"é😀", "lee escapes")
        expect(try JSON.parse(value.text()).text() == value.text(), "ida y vuelta")
        for bad in ["", "{", "[1,]", "{\"a\"}", "nul", "1 2", "\"abc"] {
            expect((try? JSON.parse(bad)) == nil, "rechaza \(bad)")
        }
    }

    static func palettes() throws {
        let colors = ["010203", "ff0000", "00ff00", "0000ff", "ffee00", "7f3f1f"].map { Pixel(hex: $0)! }
        // Imagen con cantidades distintas de cada color: el orden es el de aparición, no el de uso.
        var image = Bitmap(width: 4, height: 4, fill: colors[5])
        for (i, color) in colors.enumerated() { image[i % 4, i / 4] = color }
        expect(ImageOps.colors(in: image) == colors, "la paleta de una imagen conserva su orden: \(ImageOps.colors(in: image).map(\.hex))")
        expect(PaletteFile.load(image.pngData, fileExtension: "png") == colors, "y también al leerla de un PNG")
        for type in ["gpl", "pal", "hex"] {
            expect(PaletteFile.load(PaletteFile.save(colors, name: "prueba", fileExtension: type), fileExtension: type) == colors, "ida y vuelta \(type)")
        }
        func load(_ text: String, _ type: String) -> [Pixel] { PaletteFile.load(Data(text.utf8), fileExtension: type) }
        expect(load("a { color: #ff0000; background: rgb(0, 255, 0) }\nb { color: #00f; border: 1px solid #010203ff }", "css") == [colors[1], colors[2], colors[3], colors[0]], "css en orden")
        expect(load("; Paint.NET\nFFFF0000\nFF00FF00\nFF010203", "txt") == [colors[1], colors[2], colors[0]], "txt de Paint.NET")
        expect(load("#ff0000\n#ff0000\n#0000ff", "hex") == [colors[1], colors[3]], "sin repetidos")
        // Binarios armados a mano, con un grupo intercalado en el de Adobe.
        func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(v >> ($0 * 8) & 255) } }
        func le(_ v: Int, _ n: Int) -> [UInt8] { be(v, n).reversed() }
        var act = colors.flatMap { [$0.x, $0.y, $0.z] }
        act += Array(repeating: 0, count: 768 - act.count)
        expect(PaletteFile.load(Data(act + be(6, 2) + be(0xffff, 2)), fileExtension: "act") == colors, "act")
        let aco = be(1, 2) + be(6, 2) + colors.flatMap { be(0, 2) + be(Int($0.x) * 257, 2) + be(Int($0.y) * 257, 2) + be(Int($0.z) * 257, 2) + be(0, 2) }
        expect(PaletteFile.load(Data(aco), fileExtension: "aco") == colors, "aco")
        var ase = Array("ASEF".utf8) + be(1, 2) + be(0, 2) + be(7, 4) + be(0xc001, 2) + be(6, 4) + be(2, 2) + be(65, 2) + be(0, 2)
        for color in colors {
            let values = [color.x, color.y, color.z].flatMap { be(Int((Float($0) / 255).bitPattern), 4) }
            ase += be(1, 2) + be(24, 4) + be(2, 2) + be(66, 2) + be(0, 2) + Array("RGB ".utf8) + values + be(0, 2)
        }
        expect(PaletteFile.load(Data(ase), fileExtension: "ase") == colors, "ase de Adobe")
        let chunk = le(6, 4) + le(0, 4) + le(5, 4) + le(0, 8) + colors.flatMap { le(0, 2) + [$0.x, $0.y, $0.z, 255] }
        let frame = le(16 + 6 + chunk.count, 4) + le(0xf1fa, 2) + le(1, 2) + le(100, 2) + le(0, 2) + le(1, 4) + le(6 + chunk.count, 4) + le(0x2019, 2) + chunk
        expect(PaletteFile.load(Data(le(128 + frame.count, 4) + le(0xa5e0, 2) + Array(repeating: 0, count: 122) + frame), fileExtension: "aseprite") == colors, "archivo de Aseprite")
        for type in PaletteFile.extensions { for size in [0, 3, 13, 140, 772] { _ = PaletteFile.load(Data(repeating: 0xff, count: size), fileExtension: type) } }
        let generated = ImageOps.generatePalette(from: image)
        expect(Set(generated) == Set(colors), "crear desde la textura no pierde colores")
        // Solo con carpeta de pruebas, para no pisar la paleta real.
        if ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] != nil {
            PaletteMemory.save(colors)
            expect(PaletteMemory.load() == colors, "la paleta se conserva")
            PaletteMemory.save(Palette.defaultColors)
        }
    }

    static func math() {
        for angles in [V3(10, 20, 30), V3(-80, 45, 170), V3(0, 89, 0), V3(33, -60, -120)] {
            near(Quat(eulerZYX: angles).eulerZYX, angles, "Euler ida y vuelta", tolerance: 1e-5)
        }
        near(Quat(eulerZYX: V3(0, 112.5, 0)).eulerZYX(near: V3(0, 80, 0)), V3(0, 112.5, 0), "ángulos sin saltos al pasar de 90°", tolerance: 1e-5)
        for angles in [V3(10, 20, 30), V3(-80, 45, 170), V3(33, -60, -120)] { near(Quat(eulerXYZ: angles).eulerXYZ, angles, "Euler XYZ ida y vuelta", tolerance: 1e-5) }
        // Rz·Ry·Rx: primero gira en X y al final en Z.
        near(M4(eulerZYX: V3(90, 0, 90)).direction(.unitY), V3(0, 0, 1), "orden ZYX")
        let matrix = M4.trs(V3(1, 2, 3), V3(20, 30, 40), V3(2, 3, 4))
        near(matrix.scale, V3(2, 3, 4), "escala")
        near(matrix.rotation.eulerZYX, V3(20, 30, 40), "rotación con escala", tolerance: 1e-5)
        let ray = Ray(origin: V3(0.2, 0.2, 5), direction: V3(0, 0, -1))
        near(ray.hit(.zero, .unitX, .unitY)?.t ?? 0, 5, "rayo contra triángulo")
        let projection = M4.perspective(fovY: 1, aspect: 1, near: 1, far: 100)
        near(projection.project(V3(0, 0, -1)).z, 0, "plano cercano")
        near(projection.project(V3(0, 0, -100)).z, 1, "plano lejano")
    }

    static func bitmaps() {
        var image = Bitmap(width: 130, height: 70)
        image[0, 0] = Pixel(255, 0, 0, 255)
        image[129, 69] = Pixel(1, 2, 3, 77)
        image[64, 63] = Pixel(200, 100, 50, 1)
        let copy = Bitmap(dataURL: image.dataURL)
        expect(copy?.width == 130 && copy?.height == 70, "tamaño tras PNG")
        expect(copy?.pixels == image.pixels, "PNG conserva cada píxel, también con alfa parcial")
        let snapshot = image
        image[0, 0] = .white
        expect(snapshot[0, 0] == Pixel(255, 0, 0, 255), "la copia no cambia al pintar")
        expect(zip(snapshot.stamps, image.stamps).filter { $0 != $1 }.count == 1, "solo cambia un mosaico")
        expect(image.flipped(horizontal: true)[129, 0] == .white, "voltear")
        expect(image.rotated(clockwise: true)[69, 0] == .white, "rotar a la derecha")
        expect(image.rotated(clockwise: true).rotated(clockwise: false).pixels == image.pixels, "rotar ida y vuelta")
        expect(BlendMode.normal.blend(.white, Pixel(0, 0, 0, 128)).x == 127, "mezcla normal")
        expect(BlendMode.multiply.blend(Pixel(128, 128, 128, 255), Pixel(128, 128, 128, 255)).x == 64, "multiplicar")
        expect(Pixel(hex: "#58C0FF")?.hex == "#58c0ff", "hexadecimal")
        let hsv = Pixel(30, 144, 255, 255).hsv
        expect(Pixel(h: hsv.h, s: hsv.s, v: hsv.v) == Pixel(30, 144, 255, 255), "HSV ida y vuelta")
    }

    static func cubes() {
        var cube = Cube()
        cube.from = V3(-4, 0, -2)
        cube.to = V3(4, 12, 2)
        cube.boxUV = true
        cube.uvOffset = V2(16, 16)
        cube.applyBoxUV()
        expect(cube[.north].uv == V4(20, 20, 28, 32), "Box UV norte")
        expect(cube[.up].uv == V4(28, 20, 20, 16), "Box UV arriba")
        expect(cube[.east].uv == V4(16, 20, 20, 32), "Box UV este")
        cube.mirrorUV = true
        cube.applyBoxUV()
        expect(cube[.north].uv == V4(28, 20, 20, 32), "Box UV espejada")
        expect(cube[.east].uv == V4(32, 20, 28, 32), "Box UV espejada intercambia este y oeste")
        for side in Side.allCases {
            let c = cube.corners(side)
            near(simd_cross(c[2] - c[0], c[1] - c[0]).normalizedOrZero, side.normal, "la cara \(side.key) mira hacia afuera")
        }
        var face = CubeFace()
        face.rotation = 90
        expect(face.corners[0] == V2(0, 16) && face.corners[1] == V2(0, 0), "rotación de UV")
    }

    static func splines() {
        let spline = Spline.starter
        let path = spline.path()
        expect(path.points.count == 4 * 12 + 1, "puntos sin duplicar: \(path.points.count)")
        near(path.points[0], V3(8, 0.5, 0), "empieza en la primera unión")
        near(path.points.last!, V3(-8, 8.5, 0), "termina en la última unión")
        let tube = spline.tube()
        expect(tube.quads.count == 48 * 6, "cuadriláteros del tubo: \(tube.quads.count)")
        expect(tube.points.allSatisfy(\.isFinite), "sin NaN")
        var closed = spline
        closed.cyclic = true
        near(closed.path().points.last!, V3(8, 0.5, 0), "la cíclica cierra")
    }

    static func animation() {
        let context = Molang.Context(time: 0.5, length: 2)
        near(Molang.evaluate("math.sin(query.anim_time * 180) * 10 + 2", context), 12, "Molang")
        near(Molang.evaluate("1 > 2 ? 5 : -3", context), -3, "Molang condicional")
        near(Molang.evaluate("2 + 3 * 4 - 6 / 2", context), 11, "precedencia")
        near(Molang.evaluate("math.sin((", context), 0, "expresión rota no falla")
        var animator = Animator(id: "x")
        animator.keyframes = [Keyframe(channel: .position, time: 0, value: .zero), Keyframe(channel: .position, time: 1, value: V3(10, 0, 0))]
        near(animator.sample(.position, time: 0.25, loops: false, context: context)!, V3(2.5, 0, 0), "lineal")
        animator.keyframes[0].interpolation = .step
        near(animator.sample(.position, time: 0.9, loops: false, context: context)!, .zero, "escalón")
        animator.keyframes[0].interpolation = .bezier
        near(animator.sample(.position, time: 0.5, loops: false, context: context)!.x, 5, "bézier simétrica", tolerance: 0.6)
        expect(animator.sample(.scale, time: 0, loops: false, context: context) == nil, "canal vacío")
    }

    static func tree() {
        var project = Project()
        var group = Node(.group, name: "a")
        group.origin = V3(5, 0, 0)
        group.rotation = V3(0, 90, 0)
        let inner = Node(.group, name: "b"), cube = Node(.cube)
        project.add(group)
        project.add(inner, parent: group.id)
        project.add(cube, parent: inner.id)
        expect(project.ordered == [group.id, inner.id, cube.id], "orden")
        near(project.worldMatrix(inner.id).translation, V3(5, 0, 5), "posición absoluta dentro de un grupo girado")
        expect(!project.move(group.id, to: inner.id), "no se mete dentro de sí mismo")
        expect(project.move(cube.id, to: nil, at: 0) && project.root == [cube.id, group.id], "mover a la raíz")
        project.remove(group.id)
        expect(project.nodes.count == 1, "borra con descendientes")
    }

    /// Proyecto con un elemento de cada tipo.
    static func sample() -> Project {
        var project = Project()
        project.name = "muestra"
        var bitmap = Bitmap(width: 16, height: 16, fill: Pixel(120, 200, 90, 255))
        for i in 0..<16 { bitmap[i, i] = Pixel(255, 80, 40, 255) }
        var texture = Texture(name: "piel.png", bitmap: bitmap)
        texture.enableLayers()
        project.textures = [texture]
        var group = Node(.group, name: "cuerpo")
        group.origin = V3(0, 4, 0)
        group.rotation = V3(10, 20, 30)
        project.add(group)
        var cube = Node(.cube, name: "caja")
        cube.cube!.to = V3(8, 8, 8)
        cube.rotation = V3(0, 45, 0)
        for i in 0..<6 { cube.cube!.faces[i].texture = .id(texture.id) }
        cube.cube![.up].texture = .none
        project.add(cube, parent: group.id)
        var mesh = Node(.mesh, name: "malla")
        let v = [V3(0, 0, 0), V3(8, 0, 0), V3(8, 8, 0), V3(0, 8, 0), V3(4, 4, 6)].map { mesh.mesh!.addVertex($0) }
        mesh.mesh!.addFace([v[0], v[1], v[2], v[3]], uv: [V2(0, 16), V2(16, 16), V2(16, 0), V2(0, 0)], texture: .id(texture.id))
        mesh.mesh!.addFace([v[0], v[1], v[4]], uv: [V2(0, 0), V2(8, 0), V2(4, 8)])
        mesh.mesh!.seams[Edge(v[0], v[1])] = .divide
        project.add(mesh)
        for kind in [NodeKind.spline, .billboard, .locator, .nullObject, .boundingBox] { project.add(Node(kind)) }
        let armature = Node(.armature)
        project.add(armature)
        var bone = Node(.armatureBone)
        bone.bone!.weights[Bone.weightKey(mesh: mesh.id, vertex: mesh.mesh!.keys[0])] = 0.75
        project.add(bone, parent: armature.id)
        var animation = Animation()
        animation.name = "caminar"
        animation.length = 1
        let index = animation.animatorIndex(for: group)
        var expression = Keyframe(channel: .rotation, time: 0.5)
        expression.points[0].values[0] = KeyValue("math.sin(query.anim_time * 360) * 20")
        expression.interpolation = .bezier
        animation.animators[index].keyframes = [Keyframe(channel: .rotation, time: 0, value: V3(1, 2, 3)), expression,
                                                Keyframe(channel: .scale, time: 1, value: V3(2, 2, 2))]
        project.animations = [animation]
        project.exportOptions["gltf"] = ["encoding": "binary", "scale": 16]
        return project
    }

    static func bbmodel() throws {
        let project = sample()
        let first = BBModel.save(project)
        let loaded = try BBModel.load(first)
        let second = BBModel.save(loaded)
        expect(first == second, "guardar, abrir y guardar da el mismo archivo")
        if first != second {
            let a = Array(String(decoding: first, as: UTF8.self)), b = Array(String(decoding: second, as: UTF8.self))
            if let i = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
                print("    antes:   …\(String(a[max(0, i - 80)..<min(a.count, i + 80)]))")
                print("    después: …\(String(b[max(0, i - 80)..<min(b.count, i + 80)]))")
            }
        }
        expect(loaded.nodes.count == project.nodes.count, "mismos elementos")
        let old = #"{"meta":{"format_version":"4.9","model_format":"free","box_uv":false},"elements":[],"outliner":[{"name":"g","uuid":"u1","origin":[0,0,0],"children":[]}],"animations":[{"name":"x","animators":{"u1":{"name":"g","keyframes":[{"channel":"rotation","time":0,"data_points":[{"x":"10","y":"5","z":"1"}]}]}}}]}"#
        let upgraded = try BBModel.load(Data(old.utf8))
        near(upgraded.animations[0].animators[0].keyframes[0].pre(Molang.Context()), V3(-10, -5, 1), "invierte ejes de archivos anteriores a 5.0")
        expect(upgraded.all(.group).count == 1, "grupos dentro del outliner antiguo")
        expect((try? BBModel.load(Data(#"{"meta":{"format_version":"9.0"}}"#.utf8))) == nil, "rechaza formatos futuros")
        // Archivos dañados: números imposibles, capas sin tamaño y referencias a nada. Se abren sin cerrar el programa.
        let cube = #"{"type":"cube","uuid":"c","from":[0,0,0],"to":[1e300,"nan",4],"origin":["inf",0,0],"faces":{"north":{"uv":[0,0,1e300,-1e300],"texture":99999999999999999999}}}"#
        let texture = #"{"uuid":"t","name":"t.png","uv_width":1e300,"uv_height":1e-300,"layers_enabled":true,"layers":[{"uuid":"l","width":1e12,"height":0,"scale":[0,0],"offset":[-1e300,4]}]}"#
        let mesh = #"{"type":"mesh","uuid":"m","vertices":{"a":[0,0,0],"b":[1e300,1,1]},"faces":{"f":{"vertices":["a","b","z","y"],"uv":{"a":[1e300,"nan"]},"texture":-5}}}"#
        let broken = #"{"meta":{"format_version":"5.0","model_format":"free"},"resolution":{"width":1e300,"height":-3},"elements":[\#(cube),\#(mesh)],"textures":[\#(texture)],"outliner":["c","m","c",{"uuid":"g","children":["g","c"]}]}"#
        let damaged = try? BBModel.load(Data(broken.utf8))
        expect(damaged?["c"] != nil && (damaged?.textures.first?.frameCount ?? 0) > 0, "abre un archivo dañado sin cerrarse")
        if let damaged {
            let points = damaged.editMesh("c")?.points ?? []
            expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "y sin números infinitos")
            expect((try? BBModel.load(BBModel.save(damaged))) != nil, "y se puede guardar y volver a abrir")
        }
        expect(Int(saturating: .nan) == 0 && Int(saturating: .infinity) > 0 && Int(saturating: -1e300) < 0 && Int(saturating: 2.9) == 2, "los decimales imposibles tienen un entero posible")
    }

    private static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blockpixel-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func textureStore() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = Project()
        project.textures = [Texture(name: "piel", bitmap: Bitmap(width: 16, height: 16, fill: .white)),
                            Texture(name: "Piel.png", bitmap: Bitmap(width: 8, height: 8, fill: .black)),
                            Texture(name: "../a/b", bitmap: Bitmap(width: 8, height: 8))]
        expect(TextureStore.status(of: project.textures[0]) == .embedded, "empieza dentro del modelo")
        let first = TextureStore.destinations(project.textures, in: folder.appendingPathComponent("tex"))
        expect(Set(first.values.map { $0.lastPathComponent.lowercased() }).count == 3, "no repite nombres")
        expect(first.values.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "tex" }, "el nombre no se sale de la carpeta")
        expect(TextureStore.relocate(&project, to: first, trashOld: false).isEmpty, "escribe en la carpeta")
        expect(project.textures.allSatisfy { TextureStore.status(of: $0) == .saved }, "quedan guardadas")
        project.textures[0].bitmap[0, 0] = .black
        project.textures[0].isSaved = false
        expect(TextureStore.status(of: project.textures[0]) == .modified, "avisa cambios sin guardar")
        expect(TextureStore.save(&project).isEmpty && TextureStore.status(of: project.textures[0]) == .saved, "guarda en su archivo")
        let model = folder.appendingPathComponent("m.bbmodel")
        try BBModel.save(project, options: .init(folder: folder)).write(to: model)
        let loaded = try BBModel.load(Data(contentsOf: model), folder: folder)
        expect(loaded.textures[0].bitmap.pixels == project.textures[0].bitmap.pixels, "abre la textura enlazada")
        expect(TextureStore.displayPath(of: loaded.textures[0], modelFolder: folder) == "tex/piel.png", "ruta relativa: \(TextureStore.displayPath(of: loaded.textures[0], modelFolder: folder))")
        try Data("otro".utf8).write(to: folder.appendingPathComponent("piel.png"))
        expect(TextureStore.conflicts(TextureStore.destinations([project.textures[0]], in: folder), in: project).count == 1, "detecta un archivo ajeno")
        try FileManager.default.removeItem(at: TextureStore.file(of: project.textures[1])!)
        expect(TextureStore.status(of: project.textures[1]) == .missing, "avisa si falta el archivo")
        TextureStore.embed(&project, ids: [project.textures[0].id])
        expect(TextureStore.status(of: project.textures[0]) == .embedded, "vuelve adentro del modelo")
    }

    static func preferences() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = Settings(folder: folder)
        near(settings.double("fov"), 45, "valor de fábrica")
        settings.set("fov", 500)
        near(settings.double("fov"), 120, "respeta el máximo")
        settings.set("render_sides", "nada")
        expect(settings.string("render_sides") == "auto", "rechaza opciones desconocidas")
        near(Settings(folder: folder).double("fov"), 120, "se conserva al reabrir")
        for definition in Settings.all {
            expect(Settings.title(definition) != "settings.\(definition.id)", "falta el título de \(definition.id)")
            expect(Settings.categories.contains(definition.category), "categoría de \(definition.id)")
        }
        let shortcuts = Shortcuts(folder: folder)
        shortcuts.register("export", [KeyCombo("e", .command), KeyCombo("e", .control)])
        shortcuts.set("export", [KeyCombo("k", [.command, .shift])])
        let reopened = Shortcuts(folder: folder)
        reopened.register("export", [KeyCombo("e", .command)])
        expect(reopened["export"] == [KeyCombo("k", [.command, .shift])], "el atajo cambiado se conserva")
        reopened.set("export", nil)
        expect(reopened["export"] == [KeyCombo("e", .command)], "vuelve al de fábrica")
        for text in ["cmd+e", "ctrl+alt+shift+cmd+f5", "num+", "cmd++", "cmd+num+", "+", "space"] {
            expect(KeyCombo(text: text)?.text == text, "atajo \(text): \(KeyCombo(text: text)?.text ?? "nil")")
        }
    }

    static func history() {
        let document = Document(project: sample())
        let cube = document.project.all(.cube)[0].id
        document.perform("mover") { project, _ in project.edit(cube) { $0.origin.x = 50 } }
        expect(document.isModified, "marca cambios")
        document.begin("arrastrar")
        for i in 0..<10 { document.update { project, _ in project.edit(cube) { $0.origin.y = Double(i) } } }
        document.commit()
        expect(document.undoSteps.count == 2, "un arrastre es un solo paso")
        document.undo()
        near(document.project[cube]!.origin, V3(50, 0, 0), "deshacer")
        document.redo()
        near(document.project[cube]!.origin, V3(50, 9, 0), "rehacer")
        document.undo()
        document.undo()
        expect(!document.isModified, "al volver al inicio no hay cambios")
        document.begin("cancelar")
        document.update { project, _ in project.remove(cube) }
        document.cancel()
        expect(document.project[cube] != nil, "cancelar restaura")
    }

    static func inverseKinematics() {
        /// Brazo de tres grupos con un localizador en la punta y un objeto nulo que lo guía.
        var project = Project()
        var parent: NodeID?, bones: [NodeID] = []
        for i in 0..<3 {
            var bone = Node(.group, name: "hueso\(i)")
            bone.origin = V3(0, Double(i) * 10, 0)
            project.add(bone, parent: parent)
            parent = bone.id
            bones.append(bone.id)
        }
        var tip = Node(.locator), control = Node(.nullObject)
        tip.origin = V3(0, 30, 0)
        project.add(tip, parent: parent)
        control.ik!.target = tip.id
        project.add(control)
        for goal in [V3(12, 14, 0), V3(5, 20, 8), V3(-9, -10, 3)] {
            var animation = Animation()
            animation.length = 1
            let index = animation.animatorIndex(for: control)
            animation.animators[index].keyframes = [Keyframe(channel: .position, time: 0, value: goal)]
            let world = project.worldMatrices(pose: project.pose(animation: animation, time: 0))
            near(world[tip.id]!.translation, goal, "la punta llega al objetivo", tolerance: 0.02)
            near((world[bones[1]]!.translation - world[bones[0]]!.translation).length, 10, "los huesos no se estiran", tolerance: 1e-4)
            let baked = project.bakingIK(animation, rate: 10)
            expect(baked.animators.count == 3, "hornear deja solo rotaciones")
            let result = project.worldMatrices(pose: project.pose(animation: baked, time: 0))
            near(result[tip.id]!.translation, goal, "la animación horneada da la misma pose", tolerance: 0.05)
        }
        var far = Animation()
        let index = far.animatorIndex(for: control)
        far.animators[index].keyframes = [Keyframe(channel: .position, time: 0, value: V3(100, 0, 0))]
        near(project.worldMatrices(pose: project.pose(animation: far, time: 0))[tip.id]!.translation, V3(30, 0, 0), "fuera de alcance se estira hacia él", tolerance: 1e-3)
    }
}
