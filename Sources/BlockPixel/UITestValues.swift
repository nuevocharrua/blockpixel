import AppKit
import simd
import SwiftUI

/// El panel de la derecha con una arista, un vértice o una cara elegidos: muestra y cambia sus valores.
extension UITest {
    /// Los campos numéricos del elemento, de arriba abajo: posición, tamaño, pivote y rotación.
    private static func fields(_ d: Driver) -> [NSTextField] {
        var found: [(NSTextField, CGRect)] = []
        func visit(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor { found.append((field, field.convert(field.bounds, to: nil))) }
            view.subviews.forEach(visit)
        }
        visit(d.window.window!.contentView!)
        guard let name = d.editor.activeNode?.name, let top = found.first(where: { $0.0.stringValue == name && $0.1.minX > d.window.window!.frame.width * 0.7 }) else { return [] }
        let below = found.filter { $0.1.midY < top.1.midY - 6 && $0.1.maxX <= top.1.maxX + 60 && $0.1.minX >= top.1.minX - 10 }
        return below.sorted { abs($0.1.midY - $1.1.midY) > 4 ? $0.1.midY > $1.1.midY : $0.1.minX < $1.1.minX }.map(\.0)
    }

    private static func shown(_ d: Driver, _ row: Int) -> V3? {
        d.settle(0.06)
        let list = fields(d)
        guard list.count >= row * 3 + 3 else { return nil }
        let numbers = (0..<3).compactMap { Double(list[row * 3 + $0].stringValue) }
        return numbers.count == 3 ? V3(numbers[0], numbers[1], numbers[2]) : nil
    }

    /// Escribe en un campo como una persona: lo elige, reemplaza el texto y, si se pide, aprieta Intro.
    private static func type(_ d: Driver, _ row: Int, _ axis: Int, _ text: String, enter: Bool = true) {
        d.settle(0.06)
        let list = fields(d), window = d.window.window!
        guard list.count > row * 3 + axis, window.makeFirstResponder(list[row * 3 + axis]), let editor = window.firstResponder as? NSTextView else { return SelfTest.expect(false, "el campo \(row), \(axis) acepta el teclado") }
        d.settle(0.03)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        d.settle(0.03)
        if enter { editor.insertNewline(nil) }
        d.settle(0.06)
    }

    static func partValues(_ renderer: Renderer) {
        for asMesh in [false, true] {
            let name = asMesh ? "malla" : "cubo"
            func fresh(_ mode: MeshMode, _ point: V3) -> (Driver, NodeID, [V3]) {
                var project = cubeProject(texture: true)
                if asMesh { _ = project.convertToMesh(project.root) }
                let d = Driver(project, renderer), id = project.root[0]
                d.editor.meshMode = mode
                d.settle()
                d.click(d.viewport, d.screen(point))
                return (d, id, d.editor.project.editMesh(id)!.points)
            }
            func moved(_ d: Driver, _ id: NodeID, _ before: [V3]) -> [V3] { zip(d.editor.project.editMesh(id)!.points, before).map { $0 - $1 }.filter { $0.length > 1e-6 } }

            for (mode, point, size) in [(MeshMode.vertex, V3(-4, 8, -4), V3.zero), (.edge, V3(0, 8, -4), V3(8, 0, 0)), (.face, V3(0, 8, 0), V3(8, 0, 8))] {
                let (d, id, before) = fresh(mode, point)
                SelfTest.near(shown(d, 0) ?? V3(repeating: .nan), point, "\(name), \(mode): el panel muestra dónde está lo elegido")
                SelfTest.near(shown(d, 1) ?? V3(repeating: .nan), size, "\(name), \(mode): y cuánto mide")
                for axis in 0..<3 {
                    let target = point[axis] + 2.5
                    type(d, 0, axis, JSON.format(target))
                    let list = moved(d, id, before)
                    SelfTest.expect(!list.isEmpty && list.allSatisfy { ($0 - V3.unit(axis) * 2.5).length < 1e-5 }, "\(name), \(mode): escribir en el eje \(axis) mueve solo eso, \(list.first ?? .zero)")
                    SelfTest.expect(list.count == [MeshMode.vertex: 1, .edge: 2, .face: 4][mode], "\(name), \(mode): mueve \(list.count) vértices")
                    SelfTest.expect(abs((shown(d, 0) ?? .zero)[axis] - target) < 1e-4, "\(name), \(mode): el panel queda con el valor escrito")
                    SelfTest.expect(d.editor.partValues != nil, "\(name), \(mode): sigue elegido")
                    SelfTest.expect((d.editor.project[id]?.cube != nil) == (!asMesh && mode == .face && axis == 1), "\(name), \(mode), eje \(axis): cubo o malla según corresponde")
                    SelfTest.expect(d.editor.document.undoSteps.count == 1, "\(name), \(mode): un solo paso de historial")
                    d.editor.document.undo()
                    SelfTest.expect(moved(d, id, before).isEmpty && (d.editor.project[id]?.cube != nil) == !asMesh, "\(name), \(mode): deshacer vuelve a como estaba")
                }
            }

            // Después de Intro el teclado vuelve al modelo; con Tab sigue en el campo de al lado.
            do {
                let (d, id, before) = fresh(.edge, V3(0, 8, -4)), window = d.window.window!
                type(d, 0, 1, "12")
                SelfTest.expect(!(window.firstResponder is NSText), "\(name): Intro suelta el campo")
                d.key("z", code: 6, .command)
                SelfTest.expect(moved(d, id, before).isEmpty, "\(name): y ⌘Z deshace lo escrito")
                window.makeFirstResponder(fields(d)[0])
                var trail: [Int] = []
                for value in ["1", "12", "-3"] {
                    d.settle(0.05)
                    guard let text = window.firstResponder as? NSTextView else { break }
                    text.selectAll(nil); text.insertText(value, replacementRange: text.selectedRange())
                    d.settle(0.05)
                    text.insertTab(nil)
                    d.settle(0.08)
                    trail.append(fields(d).firstIndex { $0.currentEditor() != nil && $0.currentEditor() === window.firstResponder } ?? -1)
                }
                SelfTest.expect(trail == [1, 2, 3], "\(name): Tab recorre X, Y, Z y sigue, \(trail)")
                SelfTest.near(d.editor.partValues?.center ?? .zero, V3(1, 12, -3), "\(name): y aplica cada valor")
            }

            // El tamaño estira desde el centro, y con cero queda todo en línea.
            do {
                let (d, id, _) = fresh(.edge, V3(0, 8, -4))
                type(d, 1, 0, "4")
                SelfTest.near(d.editor.partValues?.size ?? .zero, V3(4, 0, 0), "\(name): el tamaño escrito acorta la arista")
                SelfTest.near(d.editor.partValues?.center ?? .zero, V3(0, 8, -4), "\(name): sin correrla")
                let mesh = d.editor.project.editMesh(id)!
                SelfTest.near(mesh.bounds.size, V3(8, 8, 8), "\(name): el resto no cambia")
            }
            do {
                let (d, id, _) = fresh(.vertex, V3(-4, 8, -4))
                type(d, 0, 1, "11")
                d.click(d.viewport, d.screen(V3(4, 8, -4)), flags: .shift)
                SelfTest.near(shown(d, 0) ?? .zero, V3(0, 9.5, -4), "\(name): con dos vértices muestra el centro")
                SelfTest.near(shown(d, 1) ?? .zero, V3(8, 3, 0), "\(name): y la distancia entre ellos")
                type(d, 1, 1, "0")
                let points = d.editor.selectedPoints
                SelfTest.expect(points.count == 2 && points.allSatisfy { abs($0.y - 9.5) < 1e-5 }, "\(name): con tamaño cero quedan a la misma altura, \(points)")
                type(d, 0, 1, "8")
                SelfTest.expect(d.editor.selectedPoints.allSatisfy { abs($0.y - 8) < 1e-5 } && d.editor.project.editMesh(id)!.bounds.high.y == 8, "\(name): y se llevan juntos a otra")
            }

            // Mientras se arrastra, el panel acompaña.
            do {
                let (d, id, before) = fresh(.edge, V3(0, 8, -4))
                if let gizmo = d.editor.currentGizmo() {
                    let a = d.screen(gizmo.position), b = d.screen(gizmo.position + V3(0, 3, 0)), size = d.viewport.bounds.size
                    let session = TransformSession(editor: d.editor, gizmo: gizmo, handle: .axis(1), point: a, camera: d.editor.camera, size: size)
                    session.update(to: b, flags: [], camera: d.editor.camera, size: size)
                    SelfTest.near(shown(d, 0) ?? .zero, V3(0, 11, -4), "\(name): el panel cambia durante el arrastre")
                    session.finish()
                    SelfTest.expect(moved(d, id, before).count == 2, "\(name): y al soltar queda ahí")
                } else { SelfTest.expect(false, "\(name): la arista tiene flechas") }
            }

            // Un número a medio escribir no se le aplica a otra arista.
            do {
                let (d, id, before) = fresh(.edge, V3(0, 8, -4))
                type(d, 0, 1, "20", enter: false)
                d.click(d.viewport, d.screen(V3(4, 8, 0)))
                d.settle(0.1)
                let high = d.editor.project.editMesh(id)!.points.indices.filter { d.editor.project.editMesh(id)!.points[$0].y > 9 }
                SelfTest.expect(high.allSatisfy { abs(before[$0].z + 4) < 1e-6 }, "\(name): lo escrito es de la arista anterior, no de la nueva")
            }
            // Pasar por un valor con muchos decimales no lo redondea.
            do {
                let (d, _, _) = fresh(.edge, V3(0, 8, -4))
                d.editor.document.perform("prueba") { project, selection in d.editor.moveParts(&project, &selection, by: V3(0, 1.0 / 3, 0)) }
                let points = d.editor.selectedPoints, steps = d.editor.document.undoSteps.count
                d.settle(0.06)
                for axis in 0..<3 { d.window.window!.makeFirstResponder(fields(d)[axis]); d.settle(0.04) }
                d.window.window!.makeFirstResponder(d.viewport); d.settle(0.06)
                SelfTest.expect(d.editor.selectedPoints == points && d.editor.document.undoSteps.count == steps, "\(name): recorrer los campos sin escribir no cambia nada")
            }
            // Sin nada elegido, los valores son del elemento.
            do {
                let (d, _, _) = fresh(.edge, V3(0, 8, -4))
                d.editor.perform("unselect_all")
                SelfTest.expect(d.editor.partValues == nil, "\(name): sin una parte elegida no hay valores de parte")
                d.editor.meshMode = .object
                SelfTest.near(shown(d, 0) ?? V3(repeating: .nan), asMesh ? .zero : V3(-4, 0, -4), "\(name): en Objeto se ve la posición del elemento")
                SelfTest.near(shown(d, 1) ?? V3(repeating: .nan), V3(8, 8, 8), "\(name): y su tamaño")
                if asMesh {
                    type(d, 1, 0, "12")
                    SelfTest.near(d.editor.project[d.editor.project.root[0]]!.mesh!.bounds.size, V3(12, 8, 8), "malla: se puede cambiar el tamaño entero")
                }
            }
            // Las flechas del teclado y la simetría siguen la misma regla.
            do {
                let (d, id, before) = fresh(.vertex, V3(-4, 8, -4))
                d.editor.mirrorModeling = true
                type(d, 0, 0, "-6")
                let list = moved(d, id, before)
                SelfTest.expect(list.count == 2 && abs(list[0].x + list[1].x) < 1e-6, "\(name): con simetría se mueve también el del otro lado, \(list)")
                d.editor.mirrorModeling = false
            }
        }

        // Dos elementos corridos y girados: en Global, el mismo número es el mismo lugar.
        var project = cubeProject(texture: true)
        let a = project.root[0]
        _ = project.convertToMesh([a])
        var group = Node(.group, name: "grupo"); group.origin = V3(3, 1, 2); group.rotation = V3(0, 90, 0)
        project.add(group)
        var other = Node(.cube, name: "otro"); other.origin = V3(5, 2, 1); other.cube = Cube(); other.cube!.from = V3(20, 0, 0); other.cube!.to = V3(24, 6, 4)
        project.add(other, parent: group.id)
        let d = Driver(project, renderer)
        func pick(_ id: NodeID, _ vertex: Int) { d.editor.meshMode = .vertex; d.editor.document.select { $0 = Selection(); $0.nodes = [id]; $0.mesh[id] = MeshSelection(vertices: [vertex]) } }
        for (space, title) in [(TransformSpace.global, "Global"), (.local, "Local"), (.parent, "Grupo")] {
            d.editor.space = space
            for id in [a, other.id] {
                pick(id, 0)
                let world = d.editor.selectedPoints[0], values = d.editor.partValues!
                SelfTest.near(values.basis.point(values.center), world, "\(title): lo mostrado corresponde al lugar real")
                if space == .global { SelfTest.near(values.center, world, "Global: es el lugar en la rejilla") }
                if space == .local, id == other.id { SelfTest.near(values.center, d.editor.project.editMesh(id)!.points[0] + other.origin, "Local: son las coordenadas del propio cubo") }
                for axis in 0..<3 {
                    d.editor.document.perform("prueba") { project, selection in d.editor.placeParts(&project, &selection, values, axis: axis, at: 7.25) }
                    var expected = values.center; expected[axis] = 7.25
                    SelfTest.near(d.editor.partValues!.center, expected, "\(title), eje \(axis): llega al valor pedido sin tocar los otros")
                    d.editor.document.undo()
                    pick(id, 0)
                }
            }
        }
        d.editor.space = .global
    }

    /// La opción de abrir los .bbmodel con BlockPixel, con un macOS de mentira.
    static func defaultApp(_ renderer: Renderer) {
        defer { DefaultApp.system = DefaultApp.simulated() }
        func wait(_ on: Bool) -> Error? {
            var answer: Error??
            DefaultApp.set(on) { answer = .some($0) }
            let limit = Date().addingTimeInterval(2)
            while answer == nil, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            SelfTest.expect(answer != nil, "macOS responde")
            return answer ?? nil
        }
        DefaultApp.system = DefaultApp.simulated()
        SelfTest.expect(!DefaultApp.isActive && DefaultApp.canChange && DefaultApp.detail.contains("Blockbench"), "empieza en Blockbench y lo dice: \(DefaultApp.detail)")
        SelfTest.expect(wait(true) == nil && DefaultApp.isActive && DefaultApp.canChange, "encenderlo lo pasa a BlockPixel")
        SelfTest.expect(wait(false) == nil && !DefaultApp.isActive && DefaultApp.system.current()?.id == DefaultApp.blockbench, "apagarlo se lo devuelve a Blockbench")
        DefaultApp.system = DefaultApp.simulated(installed: false)
        SelfTest.expect(!DefaultApp.isActive && DefaultApp.canChange, "sin Blockbench se puede encender")
        SelfTest.expect(wait(true) == nil && DefaultApp.isActive && !DefaultApp.canChange, "y no se ofrece apagarlo, porque no hay a quién devolvérselos")
        DefaultApp.system = DefaultApp.simulated(fails: true)
        SelfTest.expect(wait(true) != nil && !DefaultApp.isActive, "si macOS no lo permite, avisa y queda como estaba")
        DefaultApp.system = DefaultApp.simulated(declines: true)
        SelfTest.expect(wait(true) == nil && !DefaultApp.isActive, "si la persona dice que no, sigue como estaba")

        // La fila, en una ventana de verdad.
        DefaultApp.system = DefaultApp.simulated()
        let window = NSWindow(contentViewController: NSHostingController(rootView: Form { DefaultAppRow() }.formStyle(.grouped).frame(width: 480, height: 120)))
        (window.alphaValue, window.ignoresMouseEvents) = (0, true)
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        func find(_ view: NSView) -> NSSwitch? { (view as? NSSwitch) ?? view.subviews.lazy.compactMap(find).first }
        if let toggle = window.contentView.flatMap(find) {
            SelfTest.expect(toggle.state == .off && toggle.isEnabled, "el interruptor empieza apagado")
            toggle.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            SelfTest.expect(DefaultApp.isActive && toggle.state == .on, "y al tocarlo cambia")
            DefaultApp.system = DefaultApp.simulated(declines: true)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            SelfTest.expect(toggle.state == .off, "si cambia por fuera, la fila se actualiza al volver")
            toggle.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            SelfTest.expect(toggle.state == .off && toggle.isEnabled, "y si se rechaza la pregunta, vuelve a apagado")
        } else { SelfTest.expect(false, "la fila tiene un interruptor") }
        window.orderOut(nil)

        if let folder = ProcessInfo.processInfo.environment["BLOCKPIXEL_SHOTS"] {
            DefaultApp.system = DefaultApp.simulated()
            let settings = NSWindow(contentViewController: NSHostingController(rootView: SettingsWindow(tab: .settings).frame(width: 760, height: 460)))
            settings.appearance = NSAppearance(named: .darkAqua)
            settings.alphaValue = 0
            settings.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            if let view = settings.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/ajustes-\(Language.current).png"))
            }
            settings.orderOut(nil)
        }
    }
}
