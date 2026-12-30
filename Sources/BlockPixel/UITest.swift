import AppKit
import Metal
import simd

/// Pruebas de interacción: `BlockPixel --uitest`. Arma una ventana real sin mostrarla y le envía
/// eventos de mouse y teclado como los de una persona.
enum UITest {
    final class Driver {
        let window: EditorWindow
        let editor: Editor
        var viewport: ViewportView { editor.viewport! }
        var canvas: TextureCanvas { editor.canvas! }

        init(_ project: Project, _ renderer: Renderer) {
            window = EditorWindow(document: Document(project: project), renderer: renderer)
            editor = window.editor
            let host = window.window!
            host.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 860), display: false)
            // AppKit solo reparte eventos a ventanas en pantalla: va transparente, detrás de todo y sin atrapar clics ajenos.
            (host.alphaValue, host.ignoresMouseEvents) = (0, true)
            host.orderBack(nil)
            settle()
        }

        deinit { window.window?.orderOut(nil) }

        /// Deja correr lo que se programó para el siguiente ciclo.
        func settle(_ seconds: Double = 0.02) {
            window.window!.contentView!.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        enum Button { case left, right, middle }

        private func event(_ button: Button, _ phase: Int, _ point: CGPoint, _ view: NSView, _ delta: CGPoint, _ flags: NSEvent.ModifierFlags, _ clicks: Int) -> NSEvent {
            let types: [[CGEventType]] = [[.leftMouseDown, .leftMouseDragged, .leftMouseUp], [.rightMouseDown, .rightMouseDragged, .rightMouseUp], [.otherMouseDown, .otherMouseDragged, .otherMouseUp]]
            let index = button == .left ? 0 : button == .right ? 1 : 2
            // `point` va desde arriba a la izquierda de la vista.
            let local = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
            let inWindow = view.convert(local, to: nil), screen = view.window!.convertPoint(toScreen: inWindow)
            let height = NSScreen.screens.first?.frame.height ?? 0
            let cg = CGEvent(mouseEventSource: nil, mouseType: types[index][phase], mouseCursorPosition: CGPoint(x: screen.x, y: height - screen.y), mouseButton: [.left, .right, .center][index])!
            cg.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x))
            cg.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y))
            cg.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(view.window!.windowNumber))
            cg.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
            let source = NSEvent(cgEvent: cg)!
            // NSEvent(cgEvent:) no conoce la ventana: se rehace con la posición correcta si se puede.
            guard button != .middle else { return MiddleEvent.wrap(source, inWindow) }
            let kinds: [[NSEvent.EventType]] = [[.leftMouseDown, .leftMouseDragged, .leftMouseUp], [.rightMouseDown, .rightMouseDragged, .rightMouseUp]]
            return NSEvent.mouseEvent(with: kinds[index][phase], location: inWindow, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }

        func drag(_ view: NSView, _ path: [CGPoint], button: Button = .left, flags: NSEvent.ModifierFlags = [], clicks: Int = 1, settles: Bool = true, release: () -> Void = {}) {
            let window = view.window!, frameView = window.contentView!.superview!
            hover(view, path[0])
            // Los eventos entran por la ventana, como los reales: si algo tapa la vista, el clic no le llega.
            let start = view.convert(view.isFlipped ? path[0] : CGPoint(x: path[0].x, y: view.bounds.height - path[0].y), to: nil)
            let hit = frameView.hitTest(frameView.convert(start, from: nil))
            SelfTest.expect(hit === view, "el clic en \(Int(path[0].x)), \(Int(path[0].y)) llega a \(type(of: view)) y no a \(hit.map { "\(type(of: $0))" } ?? "nada")")
            func send(_ phase: Int, _ point: CGPoint, _ delta: CGPoint) {
                let event = event(button, phase, point, view, delta, flags, clicks)
                switch (button, phase) {
                case (.middle, 0): view.otherMouseDown(with: event)
                case (.middle, 1): view.otherMouseDragged(with: event)
                case (.middle, _): view.otherMouseUp(with: event)
                default: window.sendEvent(event)
                }
            }
            send(0, path[0], .zero)
            for i in path.indices.dropFirst() {
                for step in 1...4 {
                    let t = CGFloat(step) / 4, a = path[i - 1], b = path[i]
                    send(1, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), CGPoint(x: (b.x - a.x) / 4, y: (b.y - a.y) / 4))
                }
            }
            release()
            send(2, path[path.count - 1], .zero)
            if settles { settle() }
        }

        /// Pasa el puntero por encima, como antes de cualquier clic de verdad.
        func hover(_ view: NSView, _ point: CGPoint) {
            let place = view.convert(view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y), to: nil)
            view.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }

        /// `quick` no espera a que se refresquen los paneles, para probar muchos clics seguidos.
        func click(_ view: NSView, _ point: CGPoint, flags: NSEvent.ModifierFlags = [], quick: Bool = false) { drag(view, [point], flags: flags, settles: !quick) }

        /// Ejecuta el atajo por el mismo camino que una tecla real.
        func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.window!.windowNumber, context: nil,
                                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            // Mismo camino que una tecla real: la aplicación la reparte y, si no la usa, le llega a la ventana.
            if AppDelegate.shared.key(event) != nil { window.window!.sendEvent(event) }
            settle()
        }

        /// Posición en el visor de un punto del mundo.
        func screen(_ point: V3) -> CGPoint { editor.camera.screen(point, in: viewport.bounds.size)! }
    }

    /// NSEvent no permite crear clics del botón central con ventana; esta subclase agrega la posición.
    private final class MiddleEvent: NSEvent {
        nonisolated(unsafe) static var location = CGPoint.zero
        nonisolated(unsafe) static var source: NSEvent!

        static func wrap(_ source: NSEvent, _ location: CGPoint) -> NSEvent {
            (self.source, self.location) = (source, location)
            return MiddleEvent()
        }

        private let base = MiddleEvent.source!, place = MiddleEvent.location
        override var locationInWindow: NSPoint { place }
        override var buttonNumber: Int { 2 }
        override var modifierFlags: NSEvent.ModifierFlags { base.modifierFlags }
        override var deltaX: CGFloat { base.deltaX }
        override var deltaY: CGFloat { base.deltaY }
        override var subtype: NSEvent.EventSubtype { .mouseEvent }
        override var type: NSEvent.EventType { base.type }
    }

    /// Con nombres en `only` corre solo esos grupos.
    static func run(only: [String] = []) -> Int32 {
        guard ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] != nil else {
            print("Define BLOCKPIXEL_HOME con una carpeta de pruebas, para no tocar tus ajustes.")
            return 1
        }
        setbuf(stdout, nil)
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Language.load(ProcessInfo.processInfo.environment["BLOCKPIXEL_LANG"] ?? "es")
        Actions.register()
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = try? Renderer(device: device) else { print("sin Metal"); return 1 }
        let groups: [(String, (Renderer) throws -> Void)] = [
            ("Menús", menus), ("Navegación", navigation), ("Vistas y referencias", views), ("Dibujo incremental", incremental), ("Selección y gizmo", gizmo), ("Edición de malla", meshEditing), ("Elegir partes", parts), ("Recorrido real", journey), ("Extruir y cortar", modeling), ("Borrar partes", deletion), ("Caras desde atrás", backFaces), ("Diálogos de creación", creation), ("Distribución", layout), ("Pintar", painting), ("Editor UV", uv), ("Animación", animation), ("Exportar", export), ("Exportar con Intro, Intro", exportSheet),
            ("Archivos y texturas", files), ("Plantillas de textura", templates), ("Cada herramienta de edición", editTools), ("Mover en todas las direcciones", everyDirection), ("Órdenes sobre partes", partCommands), ("Valores de lo elegido", partValues), ("Abrir los .bbmodel", defaultApp), ("Cuchillo", knifeTool), ("Herramientas del costado", sideTools), ("Textura de lo extruido", extrudedTexture), ("Cuchillo entre elementos", knifeAcross), ("Cada herramienta de pintura", paintTools), ("Píxeles elegidos", pixelSelection), ("Listas y línea de tiempo", listsAndTimeline), ("Todas las acciones", everyAction), ("Textos en pantalla", texts),
        ]
        for (name, body) in groups where only.isEmpty || only.contains(name) {
            let before = SelfTest.failureCount
            do { try body(renderer) } catch { SelfTest.expect(false, "\(error)") }
            print("\(SelfTest.failureCount == before ? "ok  " : "MAL ") \(name)")
        }
        for name in only where !groups.contains(where: { $0.0 == name }) { SelfTest.expect(false, "no existe el grupo \(name)") }
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["BLOCKPIXEL_KEYS"] {
            for action in Actions.all { _ = action.title() }
            for definition in Settings.byID.values { _ = (tl("settings.\(definition.id)"), tl("settings.\(definition.id).desc")) }
            try? Language.used.sorted().joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        #endif
        for text in Language.missing.sorted() { SelfTest.expect(false, "sin traducir en \(Language.current): \(text)") }
        return SelfTest.summary()
    }

    static func cubeProject(texture: Bool = false) -> Project {
        var project = Project()
        var cube = Node(.cube, name: "caja")
        cube.cube!.from = V3(-4, 0, -4)
        cube.cube!.to = V3(4, 8, 4)
        if texture {
            let image = Texture(name: "t.png", bitmap: Bitmap(width: 16, height: 16, fill: .white))
            project.textures = [image]
            for side in Side.allCases { cube.cube![side].texture = .id(image.id); cube.cube![side].uv = V4(0, 0, 8, 8) }
        }
        project.add(cube)
        return project
    }

    // MARK: Casos

    private static func menus(_ renderer: Renderer) {
        let bar = Menus.main(), prints = ProcessInfo.processInfo.environment["BLOCKPIXEL_PRINT"] != nil
        func walk(_ menu: NSMenu, _ depth: Int) {
            if prints { print(String(repeating: "    ", count: depth) + "▸ " + menu.title + " (\(menu.items.filter { !$0.isSeparatorItem }.count))") }
            var seen = Set<String>()
            for (i, item) in menu.items.enumerated() {
                if item.isSeparatorItem {
                    SelfTest.expect(i > 0 && i < menu.items.count - 1 && !menu.items[i - 1].isSeparatorItem, "\(menu.title): separador suelto en \(i)")
                    continue
                }
                if let submenu = item.submenu { walk(submenu, depth + 1); continue }
                if prints { print(String(repeating: "    ", count: depth + 1) + item.title) }
                SelfTest.expect(!item.title.isEmpty && !item.title.hasPrefix("action."), "\(menu.title): “\(item.title)” tiene nombre")
                SelfTest.expect(seen.insert(item.title).inserted, "\(menu.title): “\(item.title)” no se repite")
                if depth > 0 { SelfTest.expect(!item.title.contains(": "), "\(menu.title): “\(item.title)” no repite el nombre del submenú") }
            }
        }
        for item in bar.items { if let menu = item.submenu, menu.items.count > 0 { walk(menu, 0) } }
        SelfTest.expect(Menus.missing.isEmpty, "todas las órdenes de los menús existen: \(Menus.missing.sorted())")
        // Todo lo registrado tiene que tener nombre, esté o no en un menú.
        for action in Actions.all {
            let symbol = action.symbol ?? ""
            SelfTest.expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(action.id) tiene un icono que existe: “\(symbol)”")
        }
        func iconless(_ menu: NSMenu) -> [String] { menu.items.flatMap { item in item.isSeparatorItem ? [] : (item.image == nil ? [item.title] : []) + (item.submenu.map(iconless) ?? []) } }
        SelfTest.expect(bar.items.dropFirst().dropLast(2).allSatisfy { iconless($0.submenu!).isEmpty }, "todas las opciones llevan icono: \(bar.items.dropFirst().dropLast(2).flatMap { iconless($0.submenu!) })")
        // Menús del botón derecho, según lo que haya elegido.
        let d = Driver(cubeProject(texture: true), renderer), id = d.editor.project.root[0]
        for (name, prepare) in [("vacío", { d.editor.select(nil) }), ("cubo", { d.editor.select(id) }), ("lado", { d.editor.meshMode = .face; d.editor.document.select { $0.sides[id] = [.up] } }),
                                ("pintar", { d.editor.document.mode = .paint }), ("animar", { d.editor.document.mode = .animate })] as [(String, () -> Void)] {
            prepare()
            let menu = Menus.context(d.editor)
            if prints { print("derecho, \(name): \(menu.items.map { $0.isSeparatorItem ? "—" : $0.title })") }
            for (i, item) in menu.items.enumerated() where item.isSeparatorItem { SelfTest.expect(i > 0 && i < menu.items.count - 1 && !menu.items[i - 1].isSeparatorItem, "menú derecho, \(name): separador suelto en \(i)") }
            SelfTest.expect(menu.items.count > 3 && iconless(menu).isEmpty, "menú derecho, \(name): con iconos, faltan \(iconless(menu))")
        }
        for action in Actions.all { SelfTest.expect(!action.title().hasPrefix("action.") && !action.title().isEmpty, "\(action.id) tiene nombre") }
        var listed = Set<String>()
        func collect(_ menu: NSMenu) { for item in menu.items { if let id = item.representedObject as? String { listed.insert(id) }; item.submenu.map(collect) } }
        collect(bar)
        let hidden = Actions.all.filter { !listed.contains($0.id) && $0.category != "tools" && !$0.id.hasSuffix("_tool") }.map(\.id)
        if prints { print("fuera de los menús: \(hidden)") }
        if prints { for action in Actions.all { print("@\t\(action.id)\t\(action.title())\t\(action.symbol ?? "")") } }
    }

    private static func navigation(_ renderer: Renderer) {
        Settings.shared.set("navigation_style", "godot")
        let d = Driver(cubeProject(), renderer), view = d.viewport, start = d.editor.camera
        d.drag(view, [CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 340)], button: .middle)
        SelfTest.expect(d.editor.camera.yaw != start.yaw && d.editor.camera.pitch > start.pitch, "el botón central orbita: \(d.editor.camera.yaw), \(d.editor.camera.pitch)")
        SelfTest.near(d.editor.camera.target, start.target, "orbitar no mueve el centro")
        let orbited = d.editor.camera
        d.drag(view, [CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 340)], button: .middle, flags: .shift)
        SelfTest.expect((d.editor.camera.target - orbited.target).length > 1 && d.editor.camera.yaw == orbited.yaw, "Mayúsculas + central desplaza")
        let eye = d.editor.camera.eye
        d.drag(view, [CGPoint(x: 300, y: 300), CGPoint(x: 360, y: 300)], button: .right)
        // El evento derecho sintético no lleva desplazamiento, pero tampoco debe mover la cámara de lugar.
        SelfTest.near(d.editor.camera.eye, eye, "mirar con el derecho no mueve la cámara", tolerance: 1e-6)
        // Volar: botón derecho apretado y W A S D Q E.
        func fly(_ key: String, _ code: UInt16) -> V3 {
            let window = view.window!, place = view.convert(CGPoint(x: 300, y: 300), to: nil), camera = d.editor.camera
            func mouse(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
            func press(_ type: NSEvent.EventType) -> NSEvent { NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)! }
            window.sendEvent(mouse(.rightMouseDown))
            if AppDelegate.shared.key(press(.keyDown)) != nil { SelfTest.expect(false, "\(key) llega a la cámara al volar") }
            d.settle(0.15)
            window.sendEvent(press(.keyUp))
            let moved = d.editor.camera.eye - camera.eye
            d.settle(0.05)
            let stopped = d.editor.camera.eye - camera.eye
            window.sendEvent(mouse(.rightMouseUp))
            SelfTest.expect((stopped - moved).length < 0.6, "\(key): al soltar la tecla se detiene")
            return V3(simd_dot(moved, camera.right), simd_dot(moved, .unitY), simd_dot(moved, camera.forward))
        }
        let tool = d.editor.tool
        SelfTest.expect(fly("w", 13).z > 1, "W avanza")
        SelfTest.expect(fly("s", 1).z < -1, "S retrocede")
        SelfTest.expect(fly("a", 0).x < -1, "A va a la izquierda")
        SelfTest.expect(fly("d", 2).x > 1, "D va a la derecha")
        SelfTest.expect(fly("e", 14).y > 1, "E sube")
        SelfTest.expect(fly("q", 12).y < -1, "Q baja")
        SelfTest.expect(d.editor.tool == tool && d.editor.project.nodes.count == 1, "volar no cambia de herramienta ni toca el modelo")
        d.editor.select(d.editor.project.root[0])
        d.key("f", code: 3)
        d.settle(0.4)
        SelfTest.near(d.editor.camera.target, V3(0, 4, 0), "F encuadra la selección", tolerance: 0.01)
        d.key("7", code: 89)
        d.settle(0.4)
        SelfTest.near(d.editor.camera.pitch, 90, "el 7 numérico mira desde arriba", tolerance: 0.01)
        d.key("5", code: 87)
        SelfTest.expect(d.editor.camera.isOrthographic, "el 5 numérico cambia a ortográfica")
    }

    private static func views(_ renderer: Renderer) {
        let d = Driver(cubeProject(), renderer), first = d.viewport, camera = d.editor.camera
        d.editor.perform("split_screen_quad")
        d.settle()
        let views = first.superview!.subviews.compactMap { $0 as? ViewportView }
        SelfTest.expect(views.count == 4 && Set(views.map { "\($0.frame)" }).count == 4, "cuatro vistas sin superponerse")
        SelfTest.expect(d.editor.camera == camera && views[1].camera.isOrthographic, "la principal conserva su cámara")
        d.click(views[2], CGPoint(x: views[2].bounds.midX, y: views[2].bounds.midY))
        SelfTest.expect(d.editor.viewport === views[2] && d.editor.selection.nodes == d.editor.project.root, "se puede trabajar en cualquiera")
        d.editor.perform("split_screen_single")
        d.settle()
        SelfTest.expect(d.editor.viewport === views[2] && d.viewport.frame.width > 500, "al volver queda la vista en uso: \(d.viewport.frame.width)")

        // Una referencia roja a la izquierda del centro tiene que verse en la imagen.
        var item = ReferenceImage()
        item.source = Bitmap(width: 4, height: 4, fill: Pixel(255, 0, 0, 255)).dataURL
        (item.position, item.size, item.layer) = (V2(-150, 0), V2(100, 100), "float")
        d.editor.document.perform("referencia") { project, _ in project.references = [item] }
        let size = CGSize(width: 600, height: 400), image = renderer.image(d.viewport.scene(size: size), width: 600, height: 400)
        SelfTest.expect(image?[150, 200] == Pixel(255, 0, 0, 255) && image?[450, 200] != Pixel(255, 0, 0, 255), "la referencia aparece en su lugar: \(image?[150, 200].hex ?? "nada")")
        d.key(" ", code: 49)
        SelfTest.expect(d.editor.tool == .resize, "Espacio alterna herramientas")
        d.key(" ", code: 49)
        SelfTest.expect(d.editor.tool == .move, "y vuelve")
        for action in Actions.all where ["tools", "view"].contains(action.category) && action.enabled(d.editor) { action.run(d.editor) }
        d.settle()
        SelfTest.expect(true, "todas las acciones de vista se ejecutan")
    }

    private static func templates(_ renderer: Renderer) {
        /// Torso, cabeza y cuatro extremidades, más una malla.
        var project = Project()
        for (a, b) in [(V3(-4, 12, -2), V3(4, 24, 2)), (V3(-4, 24, -4), V3(4, 32, 4)), (V3(-8, 12, -2), V3(-4, 24, 2)), (V3(4, 12, -2), V3(8, 24, 2)), (V3(-4, 0, -2), V3(0, 12, 2)), (V3(0, 0, -2), V3(4, 12, 2))] {
            var cube = Node(.cube)
            (cube.cube!.from, cube.cube!.to) = (a, b)
            project.add(cube)
        }
        var mesh = Node(.mesh)
        mesh.mesh = .shape(ShapeOptions(kind: .cylinder, diameter: 8, height: 8, sides: 8))
        project.add(mesh)
        for density in [1.0, 4] {
            for margin in [0, 2] {
                var copy = project
                let texture = TextureTemplate.make(&copy, nodes: copy.ordered, density: density, margin: margin, powerOfTwo: true), name = "densidad \(density), separación \(margin)"
                copy.textures = [texture]
                SelfTest.expect(texture.uvWidth <= 128 && texture.uvHeight <= 128, "\(name): tamaño razonable, \(texture.uvWidth) × \(texture.uvHeight)")
                SelfTest.near(Double(texture.width), texture.uvWidth * density, "\(name): píxeles por unidad")
                let faces = UVTools.allFaces(copy, copy.ordered)
                SelfTest.expect(UVTools.overlapping(copy, faces).isEmpty, "\(name): nada se superpone")
                SelfTest.expect(UVTools.outOfBounds(copy, faces).isEmpty, "\(name): nada queda afuera")
                let north = copy[copy.root[0]]!.cube![.north]
                SelfTest.expect([abs(north.uvSize.x), abs(north.uvSize.y)].sorted() == [8, 12], "\(name): la cara conserva su tamaño: \(north.uvSize)")
                SelfTest.expect(copy.ordered.allSatisfy { copy[$0]!.cube?.faces.allSatisfy { $0.texture == .id(texture.id) } ?? true }, "\(name): textura asignada")
            }
        }
        // Pintar un píxel, reacomodar moviendo la textura, y comprobar que sigue en el mismo punto del modelo.
        var copy = project
        var texture = TextureTemplate.make(&copy, nodes: copy.ordered, density: 1, margin: 1, powerOfTwo: true)
        let id = copy.root[1], face = copy[id]!.cube![.north].uv, mark = Pixel(255, 0, 255, 255)
        texture.bitmap[Int(min(face.x, face.z)) + 2, Int(min(face.y, face.w)) + 3] = mark
        copy.textures = [texture]
        /// Punto local de la cara norte donde está la marca.
        func place(_ project: Project) -> V3? {
            let geometry = SceneCache.build(project[id]!, project), image = project.textures[0].bitmap
            for x in 0..<8 { for y in 0..<8 {
                let ray = Ray(origin: V3(Double(x) - 3.5, Double(y) + 24.5, -50), direction: .unitZ)
                if let hit = geometry.hit(ray), image[Int(hit.uv.x * Double(image.width)), Int(hit.uv.y * Double(image.height))] == mark { return ray.origin }
            } }
            return nil
        }
        let before = place(copy), old = copy
        var options = UVTools.PackOptions()
        options.margin = 3
        UVTools.pack(&copy, UVTools.allFaces(copy, copy.ordered), options: options)
        TextureTemplate.transfer(from: old, to: &copy, texture: texture.id, nodes: copy.ordered, clears: true)
        SelfTest.expect(before != nil && place(copy) == before, "la textura acompaña a las caras al reacomodar: \(String(describing: before)) → \(String(describing: place(copy)))")
    }

    /// Ejecuta cada acción de modelado sin diálogo sobre un proyecto variado: ninguna debe fallar.
    private static func everyAction(_ renderer: Renderer) {
        let skipped: Set<String> = ["new_project", "open_model", "save_project", "save_project_as", "save_project_incremental", "export", "export_again", "import_project", "add_reference_image", "close_project", "view_backups",
                                    "screenshot_model", "record_model_gif", "settings_window", "keybindings_window", "action_control", "import_texture", "manage_textures", "export_texture_copy", "load_animation_file", "export_animation_file",
                                    "duplicate_project", "open_model_folder", "import_layer"]
        for mode in Mode.allCases {
            for action in Actions.all where !skipped.contains(action.id) && !["view", "tools"].contains(action.category) {
                // Sin ventana: los diálogos no se muestran y va mucho más rápido.
                let editor = Editor(document: Document(project: SelfTest.sample())), project = editor.project
                editor.document.mode = mode
                let mesh = project.all(.mesh)[0].id
                editor.document.select { $0.nodes = mode == .animate ? [project.all(.group)[0].id] : [mesh]; $0.texture = project.textures[0].id }
                if mode == .edit { editor.meshMode = .face; editor.document.select { $0.mesh[mesh] = project[mesh]!.mesh!.selecting(faces: [0]) } }
                if mode == .animate, let animation = editor.document.activeAnimation { editor.document.select { $0.keyframes = Set(animation.animators.flatMap(\.keyframes).map(\.id)) } }
                if mode == .paint { editor.setMask(.rectangle(PixelRect(x: 2, y: 2, width: 6, height: 6), width: 16, height: 16)) }
                guard action.enabled(editor) else { continue }
                action.run(editor)
                editor.document.commit()
                editor.stop()
                let after = editor.project
                let finite = after.nodes.values.allSatisfy { $0.origin.isFinite && $0.rotation.isFinite && ($0.mesh?.points.allSatisfy(\.isFinite) ?? true) }
                SelfTest.expect(finite, "\(mode) · \(action.id): sin valores inválidos")
                let valid = after.nodes.values.allSatisfy { node in node.mesh?.faces.allSatisfy { face in face.vertices.allSatisfy { node.mesh!.points.indices.contains($0) } } ?? true }
                SelfTest.expect(valid, "\(mode) · \(action.id): caras con vértices que existen")
                SelfTest.expect((try? BBModel.load(BBModel.save(after))) != nil, "\(mode) · \(action.id): se puede guardar y abrir")
            }
        }
    }

    /// Lo que se dibuja reaprovechando el cuadro anterior tiene que ser igual a dibujarlo desde cero.
    private static func incremental(_ shared: Renderer) throws {
        try incremental(shared, SelfTest.exportSample())
        // Sin huesos ni billboards se usan los caminos más rápidos.
        var simple = SelfTest.exportSample()
        for node in simple.all(.armature) + simple.all(.billboard) { simple.remove(node.id) }
        try incremental(shared, simple)
    }

    private static func incremental(_ shared: Renderer, _ start: Project) throws {
        let renderer = try Renderer(device: shared.device)
        var project = start, camera = Camera()
        camera.frame(project.worldBounds(project.ordered))
        func check(_ name: String, _ mode: ViewMode = .textured, pose: Pose? = nil, tints: [NodeID: Pixel] = [:]) throws {
            var input = RenderInput(project: project, camera: camera, viewMode: mode, pose: pose, tints: tints)
            input.activeBone = project.all(.armatureBone).first?.id
            let a = renderer.image(input, width: 320, height: 240), b = try Renderer(device: shared.device).image(input, width: 320, height: 240)
            SelfTest.expect(a != nil && a?.pixels == b?.pixels, "igual que desde cero: \(name)")
        }
        try check("primer cuadro")
        camera.yaw += 40
        try check("orbitar")
        let cube = project.all(.cube)[0].id, mesh = project.all(.mesh)[0].id
        project.shift(cube, by: V3(3, 2, 1))
        try check("mover un cubo")
        project.edit(mesh) { $0.mesh!.points[0] += V3(1, 4, 0) }
        try check("mover un vértice")
        project.shift(project.all(.group)[0].id, by: V3(0, 2, 0))
        try check("mover un grupo")
        project.shift(cube, by: V3(1, 0, 0))
        project.shift(cube, by: V3(0, 1, 0))
        try check("mover dos veces entre cuadros")
        project.edit(cube) { $0.cube![.south].texture = .none }
        try check("ocultar una cara")
        project.textures[0].bitmap[3, 3] = Pixel(255, 0, 255, 255)
        try check("pintar")
        (project.textures[0].uvWidth, project.textures[0].uvHeight) = (32, 16)
        try check("cambiar el tamaño UV")
        try check("resaltar", tints: [cube: Pixel(255, 0, 0, 90)])
        try check("quitar el resaltado")
        for animation in project.animations { try check("animar \(animation.name)", pose: project.pose(animation: animation, time: 0.7)) }
        try check("volver al reposo")
        try check("pesos", .weights)
        try check("volver a la textura")
        project.edit(cube) { $0.visible = false }
        try check("ocultar un elemento")
        project.remove(mesh)
        try check("borrar una malla")
        project.textures.swapAt(0, 1)
        try check("reordenar texturas")
    }

    private static func gizmo(_ renderer: Renderer) {
        let d = Driver(cubeProject(), renderer), view = d.viewport, id = d.editor.project.root[0]
        d.click(view, d.screen(V3(0, 4, 0)))
        SelfTest.expect(d.editor.selection.nodes == [id], "un clic selecciona el cubo")
        guard let gizmo = d.editor.currentGizmo() else { SelfTest.expect(false, "aparece el gizmo"); return }
        let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3(size * 0.6, 0, 0)
        d.drag(view, [d.screen(grab), d.screen(grab + V3(5, 0, 0))])
        SelfTest.near(d.editor.project[id]!.cube!.from, V3(1, 0, -4), "arrastrar la flecha X mueve 5 unidades justas")
        SelfTest.expect(d.editor.document.undoSteps.count == 1, "queda un solo paso de historial")
        d.key("z", code: 6, .command)
        SelfTest.near(d.editor.project[id]!.cube!.from, V3(-4, 0, -4), "⌘Z deshace el arrastre")

        d.key("s", code: 1)
        SelfTest.expect(d.editor.tool == .resize, "S cambia a redimensionar")
        if let gizmo = d.editor.currentGizmo(), let extent = gizmo.extent {
            let unit = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)) * 0.2
            let handle = gizmo.position + V3((extent.low.x + extent.high.x) / 2, extent.high.y + unit, (extent.low.z + extent.high.z) / 2)
            d.drag(view, [d.screen(handle), d.screen(handle + V3(0, 4, 0))])
            SelfTest.near(d.editor.project[id]!.cube!.size, V3(8, 12, 8), "tirar del lado superior agranda 4")
        }
        d.key("r", code: 15)
        if let gizmo = d.editor.currentGizmo() {
            // Agarra el anillo Y por la parte que mira a la cámara y recorre un arco.
            let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), base = atan2(d.editor.camera.eye.x - gizmo.position.x, d.editor.camera.eye.z - gizmo.position.z)
            func ring(_ angle: Double) -> CGPoint { d.screen(gizmo.position + V3(sin(base + angle), 0, cos(base + angle)) * size) }
            d.drag(view, [ring(0), ring(0.2), ring(radians(30))])
            SelfTest.near(d.editor.project[id]!.rotation, V3(0, 30, 0), "girar 30° con el anillo Y", tolerance: 2.6)
        }
        d.click(view, CGPoint(x: 5, y: view.bounds.height - 60))
        SelfTest.expect(d.editor.selection.nodes.isEmpty, "clic en el vacío quita la selección")
        d.drag(view, [CGPoint(x: 5, y: view.bounds.height - 60), CGPoint(x: view.bounds.width - 5, y: 45)])
        SelfTest.expect(d.editor.selection.nodes == [id], "el recuadro selecciona")
        d.key("d", code: 2, .command)
        SelfTest.expect(d.editor.project.nodes.count == 2, "⌘D duplica")
        d.key("", code: 51)
        SelfTest.expect(d.editor.project.nodes.count == 1, "Retroceso borra")
    }

    private static func meshEditing(_ renderer: Renderer) {
        var project = Project()
        var node = Node(.mesh)
        node.mesh = .shape(ShapeOptions(kind: .cuboid, diameter: 8, height: 8))
        project.add(node)
        let d = Driver(project, renderer), view = d.viewport
        d.editor.select(node.id)
        d.key("4", code: 21)
        SelfTest.expect(d.editor.meshMode == .face, "4 elige caras")
        d.click(view, d.screen(V3(0, 8, 0)))
        SelfTest.expect(d.editor.selection.mesh[node.id]?.faces.count == 1, "clic elige una cara")
        d.key("e", code: 14, .shift)
        SelfTest.expect(d.editor.project[node.id]!.mesh!.faces.count == 10, "⇧E extruye")
        SelfTest.near(d.editor.project[node.id]!.mesh!.bounds.high.y, 9, "extruye una unidad")
        if let gizmo = d.editor.currentGizmo() {
            let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3(0, size * 0.6, 0)
            d.drag(view, [d.screen(grab), d.screen(grab + V3(0, 3, 0))])
            SelfTest.near(d.editor.project[node.id]!.mesh!.bounds.high.y, 12, "mueve solo la cara elegida")
            SelfTest.near(d.editor.project[node.id]!.mesh!.bounds.low.y, 0, "el resto queda quieto")
        }
        d.key("2", code: 19)
        d.click(view, d.screen(V3(-4, 12, -4)))
        SelfTest.expect(d.editor.selection.mesh[node.id]?.vertices.count == 1, "2 y clic eligen un vértice")
        d.key("k", code: 40)
        SelfTest.expect(d.editor.tool == .knife, "K elige el cuchillo")
        let faces = d.editor.project[node.id]!.mesh!.faces.count
        // Corta la tapa de lado a lado y termina con Intro.
        d.click(view, d.screen(V3(-4, 12, 0)))
        d.click(view, d.screen(V3(4, 12, 0)))
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        SelfTest.expect(d.editor.project[node.id]!.mesh!.faces.count > faces, "el cuchillo divide caras: \(faces) → \(d.editor.project[node.id]!.mesh!.faces.count)")
    }

    /// Un cubo con caras borradas, mirado por el lado abierto: lo que queda de espaldas se ve punteado y se puede usar.
    private static func backFaces(_ renderer: Renderer) {
        let size = CGSize(width: 700, height: 500)
        func shot(_ d: Driver) -> Bitmap? { var input = d.viewport.scene(size: size); input.overlay = Overlay(); return renderer.image(input, width: 700, height: 500) }
        func difference(_ a: Bitmap?, _ b: Bitmap?) -> Int { guard let a, let b else { return -1 }; return zip(a.pixels, b.pixels).filter { $0 != $1 }.count }
        for asMesh in [false, true] {
            let name = asMesh ? "malla" : "cubo"
            // Cerrado no cambia nada: las caras de adelante tapan a las otras.
            var closed = cubeProject()
            if asMesh { _ = closed.convertToMesh(closed.root) }
            let c = Driver(closed, renderer), with = shot(c)
            Settings.shared.set("back_faces", false)
            SelfTest.expect(difference(with, shot(c)) == 0, "\(name) cerrado: se ve igual, \(difference(with, shot(c))) píxeles distintos")
            Settings.shared.set("back_faces", true)

            // Abierto por los tres lados que miran a la cámara: solo quedan las caras de espaldas.
            var open = cubeProject()
            let id = open.root[0], toward = c.editor.camera.eye - V3(0, 4, 0)
            let facing = Side.allCases.filter { simd_dot($0.normal, toward) > 0 }, away = Side.allCases.filter { !facing.contains($0) }
            open.edit(id) { node in for side in facing { node.cube![side].texture = .none } }
            if asMesh { _ = open.convertToMesh([id]) }
            let d = Driver(open, renderer), view = d.viewport, visible = shot(d)
            Settings.shared.set("back_faces", false)
            let hidden = shot(d), shown = difference(visible, hidden)
            SelfTest.expect(d.viewport.pick(d.screen(V3(0, 4, 0))) == nil, "\(name): con el ajuste apagado no se ven ni se eligen")
            Settings.shared.set("back_faces", true)
            SelfTest.expect(shown > 3000, "\(name) abierto: aparecen las caras de espaldas, \(shown) píxeles")
            if let visible, let hidden {
                // A puntos: una parte resalta mucho y el resto es apenas un velo.
                let change = zip(visible.pixels, hidden.pixels).map { a, b in abs(Int(a.x) - Int(b.x)) + abs(Int(a.y) - Int(b.y)) + abs(Int(a.z) - Int(b.z)) }.filter { $0 > 0 }
                let strong = Double(change.filter { $0 > 150 }.count) / Double(change.count)
                SelfTest.expect(strong > 0.04 && strong < 0.4, "\(name): son puntos y no una cara llena, \(Int(strong * 100)) %")
            }
            // Se elige y se mueve como cualquier otra.
            d.editor.meshMode = .face
            d.settle(0.05)
            for side in away {
                d.editor.select(nil)
                d.click(view, d.screen(V3(0, 4, 0) + side.normal * 4))
                let mesh = d.editor.project.editMesh(id)!, part = d.editor.selection.mesh[id]
                let chosen = asMesh ? part?.faces.first.map { simd_dot(mesh.normal(mesh.faces[$0]), side.normal) > 0.99 } == true : d.editor.selection.sides[id] == [side]
                SelfTest.expect(chosen, "\(name): clic elige la cara \(side) desde atrás")
            }
            let before = d.editor.project.editMesh(id)!.points
            if let gizmo = d.editor.currentGizmo() {
                let axis = away.last!.axis, step = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3.unit(axis) * step * 0.6
                d.drag(view, [d.screen(grab), d.screen(grab + V3.unit(axis) * -3)])
                SelfTest.expect(d.editor.project.editMesh(id)!.points != before, "\(name): y se puede mover")
            } else { SelfTest.expect(false, "\(name): aparece la flecha") }
            d.click(view, d.screen(V3(0, 4, 0) + away[0].normal * 4))
            d.key("", code: 51)
            SelfTest.expect(d.editor.project.nodes.count == 1, "\(name): Retroceso borra solo esa cara")
            // Los vértices que se ven a través de los puntos también se eligen.
            d.editor.meshMode = .vertex
            d.settle(0.05)
            d.click(view, d.screen(d.editor.project.editMesh(id)!.points[0] + d.editor.project[id]!.origin))
            SelfTest.expect(d.editor.selection.mesh[id]?.vertices.count == 1, "\(name): sus vértices también se eligen")
            // Al pintar y al animar se ve como quedará el modelo.
            for mode in [Mode.paint, .animate] {
                d.editor.document.mode = mode
                d.settle(0.05)
                SelfTest.expect(!d.viewport.scene(size: size).dotsBackFaces, "\(name), \(mode): sin puntos")
            }
        }
    }

    /// Retroceso borra lo elegido: una cara, una arista o un vértice, y nunca el elemento entero por descuido.
    private static func deletion(_ renderer: Renderer) throws {
        func back(_ d: Driver) { d.key("", code: 51) }
        // Una cara de un cubo.
        let c = Driver(cubeProject(texture: true), renderer), view = c.viewport, cube = c.editor.project.root[0]
        c.editor.meshMode = .face
        c.settle(0.1)
        c.click(view, c.screen(V3(0, 8, 0)))
        back(c)
        SelfTest.expect(c.editor.project[cube]?.cube != nil, "borrar una cara no borra el cubo")
        SelfTest.expect(c.editor.project[cube]?.cube?[.up].texture == TextureRef.none && c.editor.project[cube]?.cube?.faces.filter { $0.texture == .none }.count == 1, "quita solo esa cara")
        SelfTest.expect(c.viewport.pick(c.screen(V3(0, 8, 0)))?.geometry.face != Side.up.rawValue, "y deja de verse")
        back(c)
        SelfTest.expect(c.editor.project.nodes.count == 1, "otra vez Retroceso, sin cara elegida, no borra el cubo")
        SelfTest.expect(!c.editor.statusText.isEmpty, "y explica por qué: \(c.editor.statusText)")
        c.key("z", code: 6, .command)
        SelfTest.expect(c.editor.project[cube]?.cube?[.up].texture != TextureRef.none, "deshacer la devuelve")
        let saved = try BBModel.load(BBModel.save({ var p = c.editor.project; p.edit(cube) { $0.cube![.up].texture = .none }; return p }()))
        SelfTest.expect(saved[saved.root[0]]?.cube?[.up].texture == TextureRef.none, "la cara borrada se guarda en el archivo")
        c.editor.meshMode = .object
        c.click(view, c.screen(V3(0, 4, -4)))
        back(c)
        SelfTest.expect(c.editor.project.nodes.isEmpty, "en modo Objeto sí borra el elemento")

        // Partes de una malla: 6 caras, 8 vértices.
        for (mode, point, faces) in [(MeshMode.face, V3(0, 8, 0), 5), (.edge, V3(0, 8, -4), 4), (.vertex, V3(-4, 8, -4), 3)] {
            var project = Project()
            var node = Node(.mesh)
            node.mesh = .shape(ShapeOptions(kind: .cuboid, diameter: 8, height: 8))
            project.add(node)
            for asCube in [false, true] {
                let d = Driver(asCube ? cubeProject(texture: true) : project, renderer), id = d.editor.project.root[0]
                guard !(asCube && mode == .face) else { continue }
                d.editor.meshMode = mode
                d.settle(0.1)
                d.click(d.viewport, d.screen(point))
                back(d)
                let left = d.editor.project[id]?.mesh?.faces.filter { $0.count > 2 }.count ?? -1
                SelfTest.expect(mode == .vertex ? left > 0 && left <= 6 : left == faces, "\(mode), \(asCube ? "cubo" : "malla"): borra solo eso, quedan \(left) caras de 6")
                SelfTest.expect(d.editor.document.undoSteps.count == 1, "\(mode): en un paso")
                d.key("z", code: 6, .command)
                SelfTest.expect(d.editor.project[id]?.mesh?.faces.count == 6 || d.editor.project[id]?.cube != nil, "\(mode): se puede deshacer")
            }
        }
    }

    /// El recorrido de una persona: cubo, cara, extruir, y después aristas y vértices del resultado.
    private static func journey(_ renderer: Renderer) {
        var project = cubeProject()
        var other = Node(.cube, name: "otro")
        (other.cube!.from, other.cube!.to) = (V3(12, 0, -4), V3(20, 8, 4))
        project.add(other)
        let d = Driver(project, renderer), view = d.viewport, cube = project.root[0], second = project.root[1]
        d.editor.document.mode = .edit
        for (mode, point) in [(MeshMode.vertex, V3(-4, 8, -4)), (.edge, V3(0, 8, -4))] {
            d.editor.meshMode = .object
            d.click(view, d.screen(V3(0, 4, -4)))
            d.editor.meshMode = mode
            d.settle(0.1)
            d.click(view, d.screen(point))
            let part = d.editor.selection.mesh[cube]
            SelfTest.expect(mode == .vertex ? part?.vertices.count == 1 : part?.edges.count == 1, "\(mode) en un cubo: queda elegido: \(String(describing: part))")
        }
        d.editor.meshMode = .face
        d.click(view, d.screen(V3(0, 8, 0)))
        d.key("e", code: 14, .shift)
        d.settle(0.1)
        SelfTest.expect(d.editor.project[cube]?.mesh?.faces.count == 10, "extruye")
        for (mode, key, code, point) in [(MeshMode.vertex, "2", UInt16(19), V3(-4, 9, -4)), (.edge, "3", 20, V3(0, 9, -4))] {
            d.key(key, code: code)
            d.settle(0.1)
            d.click(view, d.screen(point))
            let part = d.editor.selection.mesh[cube]
            SelfTest.expect(mode == .vertex ? part?.vertices.count == 1 : part?.edges.count == 1, "\(mode) en la malla extruida: \(String(describing: part))")
            if let gizmo = d.editor.currentGizmo() {
                let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3(0, size * 0.6, 0)
                SelfTest.near(gizmo.position, point, "\(mode): el manipulador sale de la parte elegida")
                d.drag(view, [d.screen(grab), d.screen(grab + V3(0, 2, 0))])
                SelfTest.near(d.editor.project[cube]?.mesh?.bounds.high.y ?? 0, 11, "\(mode): se mueve", tolerance: 1.01)
                d.key("z", code: 6, .command)
            } else { SelfTest.expect(false, "\(mode): aparece el manipulador") }
        }
        // Recorre el cubo punto por punto: lo que se elige tiene que estar siempre en una cara a la vista.
        for (name, start) in [("cubo", cubeProject()), ("malla", { var p = cubeProject(); _ = p.convertToMesh(p.root); return p }())] {
            let e = Driver(start, renderer), id = e.editor.project.root[0], eye = e.editor.camera.eye
            e.editor.setView(.initial)
            e.settle(0.3)
            var tried = 0, missed = 0, hidden = 0
            for mode in [MeshMode.vertex, .edge, .face] {
                e.editor.meshMode = mode
                for x in stride(from: 200.0, to: e.viewport.bounds.width - 100, by: 11) { for y in stride(from: 120.0, to: e.viewport.bounds.height - 60, by: 13) {
                    let point = CGPoint(x: x, y: y)
                    guard e.viewport.pick(point) != nil else { continue }
                    e.editor.document.select { $0 = Selection() }
                    e.click(e.viewport, point, quick: true)
                    tried += 1
                    let mesh = e.editor.project.editMesh(id)!, origin = e.editor.project[id]!.origin
                    let part = e.editor.selection.sides[id].map { mesh.selecting(sides: $0) } ?? e.editor.selection.mesh[id] ?? MeshSelection()
                    guard !part.isEmpty else { missed += 1; continue }
                    // A la vista: pertenece a alguna cara que mira a la cámara.
                    let chosen = mesh.affectedVertices(part)
                    let seen = mesh.faces.contains { face in chosen.isSubset(of: Set(face.vertices)) && simd_dot(mesh.normal(face), eye - mesh.center(face) - origin) > 0 }
                    if !seen { hidden += 1 }
                } }
            }
            SelfTest.expect(tried > 300, "\(name): \(tried) clics sobre el modelo")
            SelfTest.expect(missed == 0, "\(name): todos eligen algo; \(missed) no eligieron nada")
            SelfTest.expect(hidden == 0, "\(name): nunca elige algo oculto; \(hidden) veces sí")
        }
        // Sin apuntar fino: en medio de la cara toma lo más cercano, y nunca se queda sin elegir nada.
        for (mode, near) in [(MeshMode.edge, V3(1, 7, -4)), (.vertex, V3(-1, 6, -4))] {
            let e = Driver(cubeProject(), renderer), box = e.editor.project.root[0]
            e.editor.meshMode = mode
            e.settle(0.1)
            e.click(e.viewport, e.screen(near))
            let mesh = e.editor.project.editMesh(box)!, part = e.editor.selection.mesh[box] ?? MeshSelection()
            let expected = mode == .vertex ? [V3(-4, 8, -4)] : [V3(-4, 8, -4), V3(4, 8, -4)]
            SelfTest.expect(part.vertices.count == expected.count && part.vertices.allSatisfy { i in expected.contains { ($0 - mesh.points[i] - e.editor.project[box]!.origin).length < 1e-6 } }, "\(mode): clic a distancia toma lo más cercano: \(part.vertices.map { mesh.points[$0] })")
        }
        // El otro cubo, sin seleccionarlo antes.
        d.key("2", code: 19)
        d.click(view, d.screen(V3(12, 8, -4)))
        SelfTest.expect(d.editor.selection.mesh[second]?.vertices.count == 1, "vértice de otro cubo sin seleccionarlo antes: \(d.editor.selection.mesh)")
    }

    /// Vértices, aristas y caras: con el botón de la barra y un clic, sobre mallas y cubos.
    private static func parts(_ renderer: Renderer) {
        var project = Project()
        var node = Node(.mesh)
        node.mesh = .shape(ShapeOptions(kind: .cuboid, diameter: 8, height: 8))
        project.add(node)
        let d = Driver(project, renderer), view = d.viewport, id = node.id
        func reset(_ mode: MeshMode) { d.editor.meshMode = .object; d.editor.select(nil); d.editor.meshMode = mode; d.settle() }
        // La malla no está seleccionada: un solo clic tiene que alcanzar.
        reset(.vertex)
        d.click(view, d.screen(V3(-4, 8, -4)))
        SelfTest.expect(d.editor.selection.nodes == [id] && d.editor.selection.mesh[id]?.vertices.count == 1, "un clic elige un vértice de una malla sin seleccionar")
        SelfTest.expect(d.editor.currentGizmo() != nil, "aparece el manipulador en el vértice")
        d.click(view, d.screen(V3(4, 8, -4)), flags: .shift)
        SelfTest.expect(d.editor.selection.mesh[id]?.vertices.count == 2, "con Mayúsculas suma otro")
        reset(.edge)
        d.click(view, d.screen(V3(0, 8, -4)))
        SelfTest.expect(d.editor.selection.mesh[id]?.edges.count == 1, "un clic elige una arista")
        reset(.face)
        d.click(view, d.screen(V3(0, 8, 0)))
        SelfTest.expect(d.editor.selection.mesh[id]?.faces.count == 1, "un clic elige una cara")
        // El primer clic afuera suelta la cara y conserva la malla; el segundo suelta todo.
        d.click(view, CGPoint(x: 5, y: view.bounds.height - 60))
        SelfTest.expect(d.editor.selection.nodes == [id] && d.editor.selection.mesh.isEmpty, "clic afuera suelta la cara")
        d.click(view, CGPoint(x: 5, y: view.bounds.height - 60))
        SelfTest.expect(d.editor.selection.nodes.isEmpty, "y después la malla")

        let c = Driver(cubeProject(texture: true), renderer), box = c.viewport, cube = c.editor.project.root[0]
        c.editor.meshMode = .face
        c.settle()
        c.click(box, c.screen(V3(0, 8, 0)))
        SelfTest.expect(c.editor.selection.nodes == [cube] && c.editor.selection.sides[cube] == [.up], "un clic elige un lado del cubo: \(c.editor.selection.sides)")
        SelfTest.expect(c.editor.uvSelection.count == 4, "y queda marcado en el editor UV")
        if let gizmo = c.editor.currentGizmo() {
            SelfTest.near(gizmo.position, V3(0, 8, 0), "la flecha sale del centro del lado")
            let size = gizmo.size(c.editor.camera, viewHeight: Double(box.bounds.height)), grab = gizmo.position + V3(0, size * 0.6, 0)
            c.drag(box, [c.screen(grab), c.screen(grab + V3(0, 3, 0))])
            SelfTest.near(c.editor.project[cube]!.cube!.size, V3(8, 11, 8), "empujar el lado agranda el cubo")
            SelfTest.near(c.editor.project[cube]!.cube!.from, V3(-4, 0, -4), "y el lado opuesto queda quieto")
        } else { SelfTest.expect(false, "aparece la flecha del lado") }
        c.click(box, c.screen(V3(-4, 5, 0)), flags: .shift)
        SelfTest.expect(c.editor.selection.sides[cube]?.count == 2, "con Mayúsculas suma otro lado")
        c.editor.meshMode = .vertex
        SelfTest.expect(c.editor.project[cube]?.cube != nil && c.editor.selection.mesh[cube]?.vertices.count == 6, "al pasar a vértices, los dos lados se traducen a sus seis vértices: \(c.editor.selection.mesh)")
        c.click(box, c.screen(V3(-4, 11, -4)))
        SelfTest.expect(c.editor.selection.mesh[cube]?.vertices.count == 1 && c.editor.project[cube]?.cube != nil, "elegir un vértice no convierte el cubo")
        c.key("e", code: 14, .shift)
        SelfTest.expect(c.editor.project[cube]?.mesh != nil && c.editor.project.nodes.count == 1, "cambiarlo sí, y sin dejar el cubo original")
        measuring(renderer)
    }

    /// Extruir y corte en bucle, con su panel de ajustes, sobre cubos y mallas.
    private static func modeling(_ renderer: Renderer) {
        let d = Driver(cubeProject(texture: true), renderer), view = d.viewport
        d.editor.meshMode = .face
        d.click(view, d.screen(V3(0, 8, 0)))
        d.key("e", code: 14, .shift)
        guard let id = d.editor.selection.nodes.first, d.editor.project[id]?.mesh != nil else { SelfTest.expect(false, "extruir un lado de cubo lo convierte en malla"); return }
        func mesh() -> Mesh { d.editor.project[id]!.mesh! }
        SelfTest.expect(d.editor.project.nodes.count == 1 && mesh().faces.count == 10, "⇧E sobre un cubo: lo convierte y extruye: \(mesh().faces.count) caras")
        SelfTest.near(mesh().bounds.high.y + d.editor.project[id]!.origin.y, 9, "una unidad, el paso de la rejilla")
        SelfTest.expect(d.editor.document.undoSteps.count == 1, "en un solo paso de historial")
        SelfTest.expect(d.editor.amendment != nil, "queda el panel para ajustar")
        d.editor.amendment?.set("extend", 5)
        SelfTest.near(mesh().bounds.high.y + d.editor.project[id]!.origin.y, 13, "cambiar la distancia rehace la extrusión")
        SelfTest.expect(d.editor.document.undoSteps.count == 1 && mesh().faces.count == 10, "sin acumular pasos ni caras")
        d.settle()
        SelfTest.expect(d.editor.amendment != nil, "y el panel sigue ahí")
        // Con la cara todavía elegida, el manipulador la sigue moviendo.
        if let gizmo = d.editor.currentGizmo() {
            let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3(0, size * 0.6, 0)
            d.drag(view, [d.screen(grab), d.screen(grab + V3(0, 2, 0))])
            SelfTest.near(mesh().bounds.high.y + d.editor.project[id]!.origin.y, 15, "se puede seguir arrastrando la cara extruida")
        } else { SelfTest.expect(false, "la cara extruida queda elegida, con su manipulador") }
        SelfTest.expect(d.editor.amendment == nil, "al hacer otra cosa, el panel se va")
        d.key("z", code: 6, .command)
        d.key("z", code: 6, .command)
        SelfTest.expect(d.editor.project.all(.cube).count == 1 && d.editor.project.all(.mesh).isEmpty, "deshacer vuelve al cubo original")

        // Corte en bucle: elegir una arista y ⇧R.
        var project = Project()
        var node = Node(.mesh)
        node.mesh = .shape(ShapeOptions(kind: .cuboid, diameter: 8, height: 8))
        project.add(node)
        let c = Driver(project, renderer), box = c.viewport
        func cut() -> Mesh { c.editor.project[node.id]!.mesh! }
        c.editor.meshMode = .edge
        c.click(box, c.screen(V3(0, 8, -4)))
        c.key("r", code: 15, .shift)
        SelfTest.expect(cut().faces.count == 10 && cut().points.count == 12, "⇧R corta alrededor: \(cut().faces.count) caras")
        SelfTest.expect(cut().points.dropFirst(8).allSatisfy { abs($0.x) < 1e-6 }, "por la mitad de la arista elegida")
        SelfTest.expect(c.editor.selection.mesh[node.id]?.edges.count == 4, "el corte nuevo queda elegido")
        c.editor.amendment?.set("offset", 2)
        SelfTest.expect(Set(cut().points.dropFirst(8).map { abs($0.x) }) == [2], "a 2 unidades de un extremo: \(cut().points.dropFirst(8).map(\.x))")
        c.editor.amendment?.set("unit", "percent")
        SelfTest.expect(c.editor.amendment?.values["offset"]?.double == 25, "en porcentaje es 25: \(c.editor.amendment?.values["offset"]?.double ?? -1)")
        SelfTest.expect(Set(cut().points.dropFirst(8).map { abs($0.x) }) == [2], "y el corte no se mueve")
        c.editor.amendment?.set("cuts", 3)
        SelfTest.expect(cut().faces.count == 18, "tres cortes: \(cut().faces.count) caras")
        SelfTest.expect(c.editor.document.undoSteps.count == 1, "todo en un paso")
        c.key("z", code: 6, .command)
        SelfTest.expect(cut().faces.count == 6, "que se deshace de una vez")
        // Sin nada elegido, explica qué falta en lugar de no hacer nada.
        c.editor.select(nil)
        c.editor.meshMode = .object
        c.key("r", code: 15, .shift)
        SelfTest.expect(c.editor.statusText.contains("Corte en bucle"), "avisa qué falta: \(c.editor.statusText)")
        c.editor.perform("extrude_mesh_selection")
        SelfTest.expect(c.editor.statusText.contains("Extruir"), "también desde el menú: \(c.editor.statusText)")
    }

    /// La medida se ve al lado de lo que se arrastra, y desaparece al soltar.
    private static func measuring(_ renderer: Renderer) {
        let d = Driver(cubeProject(texture: true), renderer), view = d.viewport, id = d.editor.project.root[0]
        d.editor.select(id)
        d.settle()
        func hold(_ from: CGPoint, _ to: CGPoint, _ check: () -> Void) {
            var seen = false
            // Lee la etiqueta durante el arrastre, justo antes de soltar.
            let token = d.editor.onRedraw.sink { if d.editor.measurement != nil, !seen { seen = true } }
            d.drag(view, [from, to], release: check)
            token.cancel()
            SelfTest.expect(seen, "hay una medida mientras se arrastra")
        }
        guard let gizmo = d.editor.currentGizmo() else { SelfTest.expect(false, "aparece el gizmo"); return }
        let size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), grab = gizmo.position + V3(size * 0.6, 0, 0)
        hold(d.screen(grab), d.screen(grab + V3(5, 0, 0))) {
            SelfTest.expect(view.measure.string == "X +5", "dice cuánto se movió: “\(view.measure.string)”")
            let object = d.screen(V3(5, 4, 0)), label = CGPoint(x: view.measure.frame.minX, y: view.bounds.height - view.measure.frame.minY)
            SelfTest.expect(hypot(label.x - object.x, label.y - object.y) < 40, "al lado del objeto: \(label) y \(object)")
        }
        SelfTest.expect(view.measure.isHidden && d.editor.measurement == nil, "al soltar desaparece")
        SelfTest.expect(d.editor.statusText.isEmpty && d.window.window!.subtitle.isEmpty, "nada en la barra de título")
        d.editor.tool = .resize
        if let gizmo = d.editor.currentGizmo(), let extent = gizmo.extent {
            let unit = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)) * 0.2, top = gizmo.position + V3((extent.low.x + extent.high.x) / 2, extent.high.y + unit, 0)
            hold(d.screen(top), d.screen(top + V3(0, 4, 0))) { SelfTest.expect(view.measure.string == "Y 12  (+4)", "al redimensionar dice el tamaño y el cambio: “\(view.measure.string)”") }
        }
        d.canvas.fit()
        let zoom = d.canvas.zoom, side = 16 * zoom, corner = CGPoint(x: (d.canvas.bounds.width - side) / 2, y: (d.canvas.bounds.height - side) / 2)
        func point(_ u: Double, _ v: Double) -> CGPoint { CGPoint(x: corner.x + u * zoom, y: corner.y + v * zoom) }
        d.drag(d.canvas, [point(4, 4), point(7, 4)], release: { SelfTest.expect(d.canvas.measure.string == "U +3", "también en el editor UV: “\(d.canvas.measure.string)”") })
        SelfTest.expect(d.canvas.measure.isHidden, "y al soltar desaparece")
    }

    static func pressReturn(_ d: Driver, _ window: NSWindow) {
        guard let sheet = SheetPresenter.current(window) else { SelfTest.expect(false, "hay un diálogo abierto"); return }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        if !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
        d.settle(0.35)
    }

    /// Crear un cubo pide el tamaño, y lo recuerda; un modelo nuevo pide sus datos.
    private static func creation(_ renderer: Renderer) throws {
        try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("forms.json"))
        let d = Driver(Project(), renderer), window = d.window.window!
        window.orderFrontRegardless()
        /// Escribe en el campo que tiene el teclado, como una persona.
        func type(_ text: String) {
            guard let editor = SheetPresenter.current(window)?.firstResponder as? NSTextView else { SelfTest.expect(false, "el primer número tiene el teclado"); return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            d.settle(0.05)
        }
        d.editor.perform("add_cube")
        d.settle(0.5)
        SelfTest.expect(SheetPresenter.current(window) != nil, "agregar cubo abre su diálogo")
        SelfTest.near(d.editor.project.ordered.first.flatMap { d.editor.project[$0]?.cube?.size } ?? .zero, V3(16, 16, 16), "empieza en 16 y ya se ve en el modelo")
        if let panel = SheetPresenter.current(window) {
            let viewport = window.convertToScreen(d.viewport.convert(d.viewport.bounds, to: nil))
            SelfTest.expect(panel.frame.minX >= viewport.maxX, "el diálogo no tapa el modelo: \(panel.frame.minX) ≥ \(viewport.maxX)")
            SelfTest.expect(window.frame.contains(panel.frame) && panel.frame.maxY > viewport.midY, "y queda dentro de la ventana, en la parte alta: \(panel.frame) en \(window.frame)")
        }
        d.key("z", code: 6, .command)
        SelfTest.expect(d.editor.document.isEditing, "los atajos esperan mientras está abierto")
        type("6")
        SelfTest.near(d.editor.project.ordered.first.flatMap { d.editor.project[$0]?.cube?.size } ?? .zero, V3(6, 6, 6), "la vista previa sigue lo escrito")
        pressReturn(d, window)
        SelfTest.expect(SheetPresenter.current(window) == nil && d.editor.project.nodes.count == 1 && d.editor.document.undoSteps.count == 1, "Intro lo agrega en un solo paso")
        SelfTest.near(d.editor.project[d.editor.project.root[0]]!.cube!.size, V3(6, 6, 6), "con el tamaño escrito")
        SelfTest.near(d.editor.project[d.editor.project.root[0]]!.cube!.from, V3(-3, 0, -3), "centrado y apoyado en el suelo")
        d.editor.perform("add_cube")
        d.settle(0.5)
        pressReturn(d, window)
        SelfTest.near(d.editor.project[d.editor.project.root.last!]!.cube!.size, V3(6, 6, 6), "recuerda el último tamaño")
        Settings.shared.set("add_cube_dialog", false)
        d.editor.perform("add_cube")
        SelfTest.expect(SheetPresenter.current(window) == nil && d.editor.project.nodes.count == 3, "con el ajuste apagado no pregunta")
        Settings.shared.set("add_cube_dialog", true)
        var project = Project(), selection = Selection()
        ModelCommands.insertCube(&project, &selection, size: V3(4, 6, 8), asMesh: true, parent: nil)
        SelfTest.near(project[selection.nodes[0]]!.mesh!.bounds.size, V3(4, 6, 8), "como malla mide lo mismo")

        // Modelo nuevo.
        var created: Project?
        Prompts.newModel(d.editor) { created = $0 }
        d.settle(0.5)
        SelfTest.expect(SheetPresenter.current(window) != nil, "un modelo nuevo abre su diálogo")
        type("64")
        // ⌘A dentro del campo selecciona su texto en lugar de buscar una orden del menú.
        if let sheet = SheetPresenter.current(window), let field = sheet.firstResponder as? NSTextView {
            field.setSelectedRange(NSRange(location: 0, length: 0))
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
            SelfTest.expect(TextEditing.handle(event) && field.selectedRange().length == 2, "⌘A funciona dentro de los diálogos: \(field.selectedRange())")
        }
        pressReturn(d, window)
        SelfTest.expect(created?.textureWidth == 64 && created?.textureHeight == 64, "usa el tamaño UV escrito, ancho y alto unidos: \(created?.textureWidth ?? 0) × \(created?.textureHeight ?? 0)")
        window.orderOut(nil)
        let full = Prompts.newProject(["name": "nave", "model_identifier": "nave_1", "uv_mode": "box_uv", "uv_size": JSON([32, 16]), "density": "2", "texture": true])
        SelfTest.expect(full.name == "nave" && full.boxUV && full.pixelDensity == 2 && full.textures.first?.width == 64 && full.textures.first?.height == 32 && full.textures.first?.uvWidth == 32, "nombre, modo UV, densidad y textura")
        SelfTest.expect(full.textures.first?.bitmap.pixels.allSatisfy { $0.w == 255 } == true, "la textura inicial es opaca: el modelo se ve")
        let loaded = try BBModel.load(BBModel.save(full))
        SelfTest.expect(loaded.extra["model_identifier"]?.string == "nave_1" && loaded.pixelDensity == 2 && loaded.boxUV, "todo eso se guarda en el .bbmodel")
        try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("forms.json"))
    }

    /// Abre los paneles con más texto en el idioma en uso. Con BLOCKPIXEL_SHOTS los guarda como imagen para revisarlos.
    private static func texts(_ renderer: Renderer) {
        var project = cubeProject(texture: true)
        _ = project.convertToMesh(project.root)
        let d = Driver(project, renderer), window = d.window.window!, folder = ProcessInfo.processInfo.environment["BLOCKPIXEL_SHOTS"]
        window.orderFrontRegardless()
        func shot(_ name: String, _ view: NSView?) {
            guard let view else { SelfTest.expect(false, "\(name): no se abrió"); return }
            view.layoutSubtreeIfNeeded()
            SelfTest.expect(view.bounds.width > 200 && view.bounds.width <= 1400, "\(name) en \(Language.current): ancho \(Int(view.bounds.width))")
            guard let folder, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(Language.current)-\(name).png"))
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 700), display: false)
        d.editor.select(project.root[0])
        d.editor.meshMode = .face
        d.settle(0.1)
        shot("modelar", window.contentView)
        for (mode, name) in [(Mode.paint, "pintar"), (.animate, "animar")] { d.editor.document.mode = mode; d.settle(0.1); shot(name, window.contentView) }
        d.editor.document.mode = .edit
        for (name, action) in [("exportar", "export"), ("nuevo", "new_project"), ("texturas", "manage_textures"), ("propiedades", "project_window")] {
            if action == "new_project" { Prompts.newModel(d.editor) { _ in } } else { d.editor.perform(action) }
            d.settle(0.3)
            let sheet = SheetPresenter.current(window)
            shot(name, sheet?.contentView)
            if let sheet { if window.attachedSheet === sheet { window.endSheet(sheet) } else { window.removeChildWindow(sheet) }; sheet.orderOut(nil) }
            d.editor.isPrompting = false
            d.settle(0.1)
        }
    }

    /// Las zonas llenan la ventana: sin huecos entre ellas ni paneles que no se estiran.
    private static func layout(_ renderer: Renderer) {
        let d = Driver(cubeProject(texture: true), renderer), content = d.window.window!.contentView!
        func zones() -> [NSRect] {
            func visible(_ view: NSView) -> [NSView] { view.isHidden ? [] : view is PanelView ? [view] : view.subviews.flatMap(visible) }
            let panels = visible(content).map { $0.convert($0.bounds, to: content) }
            let columns = content.subviews.first { $0 is NSSplitView }!, side = columns.subviews.last { !($0 is PanelView) }!
            return panels + (side.isHidden ? [] : [side.convert(side.bounds, to: content)])
        }
        for (mode, uv, paint) in [(Mode.edit, true, PaintLayout.split), (.edit, false, .split), (.paint, true, .split), (.paint, true, .model), (.paint, true, .texture), (.animate, true, .split)] {
            for width in [900.0, 1400, 2000] {
                d.window.window!.setFrame(NSRect(x: 0, y: 0, width: width, height: 860), display: false)
                d.editor.document.mode = mode
                d.editor.showsUV = uv
                d.editor.paintLayout = paint
                d.settle(0.06)
                if width == 900, let folder = ProcessInfo.processInfo.environment["BLOCKPIXEL_SHOTS"], let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    // Para revisar a ojo los paneles en el tamaño mínimo; los lienzos de Metal salen vacíos.
                    content.cacheDisplay(in: content.bounds, to: image)
                    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(mode)-\(uv)-\(paint).png"))
                }
                let area = zones().reduce(0) { $0 + $1.width * $1.height }, safe = content.safeAreaLayoutGuide.frame, name = "\(mode), UV \(uv), \(paint), ancho \(Int(width))"
                let share = area / (safe.width * safe.height)
                SelfTest.expect(share > 0.95 && share <= 1, "\(name): las zonas cubren la ventana: \(share)")
                let rects = zones()
                for i in rects.indices { for j in rects.indices where j > i { SelfTest.expect(rects[i].insetBy(dx: 0.5, dy: 0.5).intersection(rects[j]).isEmpty, "\(name): las zonas \(i) y \(j) no se pisan") } }
            }
        }
        // Cada ventana nueva empieza con las mismas proporciones, sin importar cuántas haya.
        for number in 1...4 {
            let other = Driver(cubeProject(texture: true), renderer)
            let share = other.viewport.frame.width / (other.viewport.frame.width + other.canvas.frame.width)
            SelfTest.expect(abs(share - 0.6) < 0.03, "ventana \(number): el visor ocupa el 60 %: \(share), \(other.viewport.frame.width) y \(other.canvas.frame.width)")
            other.settle(0.2)
            let later = other.viewport.frame.width / (other.viewport.frame.width + other.canvas.frame.width)
            SelfTest.expect(abs(later - share) < 0.01, "ventana \(number): y no cambia sola: \(share) → \(later)")
        }
        // El editor de textura y todo lo suyo, en el mismo panel.
        d.window.window!.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 860), display: false)
        d.editor.document.mode = .edit
        d.editor.showsUV = true
        d.settle(0.06)
        SelfTest.expect(d.canvas.superview is TextureDock && d.canvas.frame.height > 550, "el lienzo usa casi todo el alto: \(d.canvas.frame.height)")
        for preset in Camera.Preset.allCases where preset != .initial {
            var camera = Camera()
            camera.set(preset)
            camera.isOrthographic = true
            SelfTest.expect(camera.title == tr(preset.titles.0, preset.titles.1), "la vista \(preset) se llama \(camera.title)")
        }
        // Las puntas de los ejes llevan a su lado.
        let axes = d.viewport.axes
        for (i, direction) in [V3.unitX, -V3.unitX, .unitY, -V3.unitY, .unitZ, -V3.unitZ].enumerated() {
            var camera = Camera()
            camera.set(AxisWidget.presets[i])
            SelfTest.near((camera.eye - camera.target).normalizedOrZero, direction, "la punta \(i) mira desde su lado", tolerance: 1e-6)
        }
        SelfTest.expect(axes.tips().count == 6 && axes.frame.maxX <= d.viewport.bounds.width && axes.frame.minX > d.viewport.bounds.width / 2, "los ejes están en la esquina")
    }

    private static func painting(_ renderer: Renderer) {
        let d = Driver(cubeProject(texture: true), renderer), view = d.viewport
        d.editor.document.mode = .paint
        d.settle()
        d.editor.color = Pixel(255, 0, 0, 255)
        func red() -> Int { d.editor.project.textures[0].bitmap.pixels.filter { $0 == Pixel(255, 0, 0, 255) }.count }
        d.click(view, d.screen(V3(-4, 4.5, -0.5)))
        SelfTest.expect(red() == 1, "un clic en el modelo pinta un píxel: \(red())")
        d.drag(view, [d.screen(V3(-4, 1.5, -3.5)), d.screen(V3(-4, 1.5, 3.5))])
        SelfTest.expect(red() == 9, "un trazo recto pinta la fila completa: \(red())")
        SelfTest.expect(d.editor.document.undoSteps.count == 2, "cada trazo es un paso")
        d.key("z", code: 6, .command)
        SelfTest.expect(red() == 1, "deshacer un trazo")

        let canvas = d.canvas
        SelfTest.expect(!canvas.isHidden && canvas.bounds.width > 200, "el editor de textura está a la vista: \(canvas.bounds.width)")
        canvas.fit()
        /// Centro de un píxel dentro del editor 2D.
        func point(_ x: Double, _ y: Double) -> CGPoint {
            let size = 16 * canvas.zoom
            return CGPoint(x: (canvas.bounds.width - size) / 2 + (x + 0.5) * canvas.zoom, y: (canvas.bounds.height - size) / 2 + (y + 0.5) * canvas.zoom)
        }
        d.drag(canvas, [point(10, 10), point(14, 10)])
        SelfTest.expect((10...14).allSatisfy { d.editor.project.textures[0].bitmap[$0, 10] == Pixel(255, 0, 0, 255) }, "pinta directo sobre la textura")
        d.editor.secondaryColor = Pixel(0, 0, 255, 255)
        d.drag(canvas, [point(12, 12)], button: .right)
        SelfTest.expect(d.editor.project.textures[0].bitmap[12, 12] == Pixel(0, 0, 255, 255), "el botón derecho usa el color secundario")
        d.drag(canvas, [point(10, 10)], flags: .option)
        SelfTest.expect(d.editor.color == Pixel(255, 0, 0, 255), "⌥ clic toma el color")
        d.key("m", code: 46)
        d.drag(canvas, [point(0, 0), point(3, 3)])
        SelfTest.expect(d.editor.mask?.count == 16, "selección de 4×4: \(d.editor.mask?.count ?? 0)")
        d.key("", code: 51)
        SelfTest.expect(d.editor.project.textures[0].bitmap[1, 1].w == 0 && d.editor.project.textures[0].bitmap[5, 5].w == 255, "Retroceso borra solo lo seleccionado")
        d.editor.setMask(nil)
        d.key("g", code: 5)
        d.click(canvas, point(1, 1))
        SelfTest.expect(d.editor.project.textures[0].bitmap[3, 3] == d.editor.color && d.editor.project.textures[0].bitmap[4, 4] == .white, "el relleno respeta los bordes")
        for layout in PaintLayout.allCases {
            d.editor.paintLayout = layout
            d.settle(0.05)
            SelfTest.expect(d.viewport.isHiddenOrHasHiddenAncestor == (layout == .texture) && d.canvas.isHiddenOrHasHiddenAncestor == (layout == .model), "disposición \(layout)")
        }
    }

    private static func uv(_ renderer: Renderer) {
        let d = Driver(cubeProject(texture: true), renderer), id = d.editor.project.root[0]
        d.editor.select(id)
        d.settle()
        let canvas = d.canvas
        canvas.fit()
        SelfTest.expect(d.editor.uvFaces.count == 6, "muestra las seis caras")
        func point(_ u: Double, _ v: Double) -> CGPoint {
            let size = 16 * canvas.zoom
            return CGPoint(x: (canvas.bounds.width - size) / 2 + u * canvas.zoom, y: (canvas.bounds.height - size) / 2 + v * canvas.zoom)
        }
        d.click(canvas, point(4, 4))
        SelfTest.expect(d.editor.uvSelection.count == 4, "un clic elige una cara")
        d.drag(canvas, [point(4, 4), point(9, 7)])
        let moved = d.editor.project[id]!.cube!.faces.filter { $0.uv == V4(5, 3, 13, 11) }
        SelfTest.expect(moved.count == 1, "arrastrar mueve la cara 5, 3: \(d.editor.project[id]!.cube!.faces.map(\.uv))")
        d.editor.document.select { $0.nodes = [id] }
        d.editor.uvSelection = []
        // Con “mover textura con UV”, el dibujo acompaña a la cara.
        let marked = Driver(cubeProject(texture: true), renderer), node = marked.editor.project.root[0]
        marked.editor.document.perform("marca") { project, _ in
            for side in Side.allCases where side != .north { project.edit(node) { $0.cube![side].uv = V4(8, 8, 16, 16) } }
            project.textures[0].bitmap[2, 3] = Pixel(255, 0, 0, 255)
        }
        marked.editor.select(node)
        marked.editor.movesTextureWithUV = true
        marked.canvas.fit()
        marked.click(marked.canvas, point(4, 4))
        marked.drag(marked.canvas, [point(4, 4), point(12, 4)])
        SelfTest.expect(marked.editor.project.textures[0].bitmap[10, 3] == Pixel(255, 0, 0, 255) && marked.editor.project.textures[0].bitmap[2, 3].w == 0, "la textura se mueve con la cara")
        d.editor.perform("uv_smart")
        d.editor.perform("uv_pack")
        SelfTest.expect(UVTools.overlapping(d.editor.project, UVTools.allFaces(d.editor.project, [id])).isEmpty || d.editor.statusText.contains("agranda"), "acomodar no superpone, o avisa que no entra: \(d.editor.statusText)")
    }

    private static func animation(_ renderer: Renderer) {
        var project = Project()
        var group = Node(.group, name: "brazo")
        group.origin = V3(0, 4, 0)
        project.add(group)
        var cube = Node(.cube)
        cube.cube!.to = V3(8, 8, 8)
        project.add(cube, parent: group.id)
        let d = Driver(project, renderer)
        d.editor.document.mode = .animate
        d.settle()
        d.editor.perform("add_animation")
        d.editor.select(group.id)
        d.key("r", code: 15)
        d.key("q", code: 12)
        SelfTest.expect(d.editor.document.activeAnimation?.animators.first?.keyframes.count == 1, "Q agrega un keyframe")
        d.editor.document.time = 1
        if let gizmo = d.editor.currentGizmo() {
            let view = d.viewport, size = gizmo.size(d.editor.camera, viewHeight: Double(view.bounds.height)), base = atan2(d.editor.camera.eye.x - gizmo.position.x, d.editor.camera.eye.z - gizmo.position.z)
            func ring(_ angle: Double) -> CGPoint { d.screen(gizmo.position + V3(sin(base + angle), 0, cos(base + angle)) * size) }
            d.drag(view, [ring(0), ring(radians(45))])
        }
        let keyframes = d.editor.document.activeAnimation?.animators.first?.keyframes(.rotation) ?? []
        SelfTest.expect(keyframes.count == 2 && abs((keyframes.last?.pre(Molang.Context()).y ?? 0) - 45) < 3, "girar en el visor crea un keyframe: \(keyframes.last?.pre(Molang.Context()) ?? .zero)")
        SelfTest.near(d.editor.project[group.id]!.rotation, .zero, "animar no cambia la pose de reposo")
        d.editor.document.time = 0.5
        SelfTest.near(d.editor.pose!.offsets[group.id]!.rotation.y, (keyframes.last?.pre(Molang.Context()).y ?? 0) / 2, "a mitad de camino, la mitad del giro", tolerance: 1e-3)
        // Animar en espejo repite el giro en el lado contrario.
        var pair = Project()
        for name in ["pierna_left", "pierna_right"] { pair.add(Node(.group, name: name)) }
        pair.animations = [Animation()]
        let mirror = Editor(document: Document(project: pair))
        mirror.document.mode = .animate
        mirror.mirrorAnimating = true
        mirror.document.perform("espejo") { project, _ in mirror.setKeyframe(&project, node: project.root[0], .rotation, value: V3(10, 20, 30)) }
        SelfTest.near(mirror.project.animations[0].animator(pair.root[1])?.keyframes.first?.pre(Molang.Context()) ?? .zero, V3(10, -20, -30), "animar en espejo")
        d.editor.play()
        d.settle(0.25)
        SelfTest.expect(d.editor.isPlaying && d.editor.document.time > 0.6, "se reproduce: \(d.editor.document.time)")
        d.editor.stop()
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blockpixel-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func export(_ renderer: Renderer) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let d = Driver(cubeProject(texture: true), renderer), document = d.editor.document
        SelfTest.expect(Shortcuts.shared["export"].contains(KeyCombo("e", .control)) && Shortcuts.shared["export"].contains(KeyCombo("e", .command)), "exportar con ⌃E y ⌘E")
        for id in ["gltf", "fbx", "obj", "stl", "collada"] {
            guard let format = Exporters.format(id) else { SelfTest.expect(false, "existe el formato \(id)"); continue }
            var options = ExportMemory.shared.options(id, d.editor.project)
            if id == "gltf" { options["encoding"] = "binary" }
            let url = folder.appendingPathComponent("mi modelo").appendingPathExtension(format.fileExtension(options))
            // La primera vez el archivo ya existe y es ajeno: tiene que preguntar.
            try Data("ajeno".utf8).write(to: url)
            let result = try format.export(d.editor.project, options, "mi modelo")
            SelfTest.expect(FileFlow.unexpectedFiles(result, at: url, d.editor) == [url], "\(id): pregunta la primera vez")
            try FileFlow.write(result, format, options, to: url, d.editor)
            // La segunda ya no pregunta y recuerda todo.
            SelfTest.expect(FileFlow.unexpectedFiles(result, at: url, d.editor).isEmpty, "\(id): no pregunta la segunda vez")
            let entry = FileFlow.lastExport(d.editor)
            SelfTest.expect(entry?.format == id && entry?.path == url.path, "\(id): recuerda formato, nombre y carpeta")
            SelfTest.expect(ExportMemory.shared.options(id, d.editor.project).text == options.text, "\(id): recuerda las opciones")
            let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            d.settle(0.02)
            FileFlow.exportAgain(d.editor)
            let after = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            SelfTest.expect(before != after, "\(id): exportar de nuevo reescribe el archivo")
        }
        SelfTest.expect(!document.canUndo, "exportar no ensucia el historial")
        // Las opciones viajan dentro del .bbmodel.
        let loaded = try BBModel.load(BBModel.save(document.project))
        SelfTest.expect(loaded.exportOptions["gltf"]?["encoding"]?.string == "binary", "las opciones se guardan en el modelo")
    }

    /// Recorre la hoja de exportación solo con el teclado, dos veces.
    private static func exportSheet(_ renderer: Renderer) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let d = Driver(cubeProject(texture: true), renderer), window = d.window.window!
        window.orderFrontRegardless()
        d.editor.document.url = folder.appendingPathComponent("casa.bbmodel")
        func pressReturn() {
            guard let sheet = window.attachedSheet else { return }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                                         characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            if !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
            d.settle(0.35)
        }
        for round in 1...2 {
            d.key("e", code: 14, .control)
            d.settle(0.5)
            SelfTest.expect(window.attachedSheet != nil, "vuelta \(round): ⌃E abre la hoja")
            pressReturn()
            SelfTest.expect(window.attachedSheet != nil, "vuelta \(round): el primer Intro pasa al destino")
            pressReturn()
            SelfTest.expect(window.attachedSheet == nil, "vuelta \(round): el segundo Intro exporta y cierra")
            let path = FileFlow.lastExport(d.editor)?.path ?? ""
            SelfTest.expect(FileManager.default.fileExists(atPath: path) && path.contains("/casa."), "vuelta \(round): el archivo usa el nombre del modelo: \(path)")
        }
        window.orderOut(nil)
    }

    private static func files(_ renderer: Renderer) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let d = Driver(cubeProject(texture: true), renderer), id = d.editor.project.textures[0].id
        d.editor.document.url = folder.appendingPathComponent("casa.bbmodel")
        SelfTest.expect(FileFlow.save(d.editor), "guardar no pregunta nada")
        SelfTest.expect(!d.editor.document.isModified, "queda sin cambios pendientes")
        TextureFlow.moveToProjectFolder([id], d.editor)
        let image = folder.appendingPathComponent("textures/t.png")
        SelfTest.expect(FileManager.default.fileExists(atPath: image.path), "mover a la carpeta del proyecto escribe el PNG")
        SelfTest.expect(TextureStore.displayPath(of: d.editor.project.textures[0], modelFolder: folder) == "textures/t.png", "muestra la ruta corta")
        d.editor.editTexture("pintar") { $0.bitmap[3, 3] = .black }
        SelfTest.expect(TextureStore.status(of: d.editor.project.textures[0]) == .modified, "avisa que hay cambios")
        FileFlow.save(d.editor)
        SelfTest.expect(Bitmap(data: try Data(contentsOf: image))?[3, 3] == .black, "guardar el modelo guarda también la textura")
        // Editar la imagen en otra aplicación la actualiza al volver.
        TextureFlow.checkExternalChanges(d.editor)
        var edited = d.editor.project.textures[0].bitmap
        edited[0, 0] = Pixel(0, 255, 0, 255)
        try edited.pngData.write(to: image)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: image.path)
        TextureFlow.checkExternalChanges(d.editor)
        SelfTest.expect(d.editor.project.textures[0].bitmap[0, 0] == Pixel(0, 255, 0, 255), "recarga la imagen editada fuera")
        let loaded = try BBModel.load(Data(contentsOf: d.editor.document.url!), folder: folder)
        SelfTest.expect(TextureStore.file(of: loaded.textures[0])?.lastPathComponent == "t.png", "al reabrir sigue enlazada a su archivo")
        d.editor.document.mode = .edit
        d.editor.select(d.editor.project.root[0])
        var project = d.editor.project
        let template = TextureTemplate.make(&project, nodes: project.ordered, density: 1, margin: 1, powerOfTwo: true)
        SelfTest.expect(template.width >= 16 && template.bitmap.pixels.contains { $0.w > 0 }, "plantilla de textura \(template.width) × \(template.height)")
    }
}

extension JSONObject { var text: String { JSON.object(self).text() } }

extension Editor {
    /// Ejecuta una acción por su nombre, como desde un menú.
    func perform(_ id: String) { Actions.run(id, self) }
}
