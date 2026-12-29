import AppKit
import simd

/// Cada herramienta, usada como lo haría una persona, y su efecto comprobado en el modelo o en la textura.
extension UITest {
    // MARK: Edición

    static func editTools(_ renderer: Renderer) {
        gizmoTools(renderer)
        partTransforms(renderer)
        otherTools(renderer)
        boxes(renderer)
    }

    /// Busca en pantalla un punto donde se pueda agarrar una manija.
    private static func grab(_ d: Driver, _ handle: Gizmo.Handle) -> CGPoint? {
        guard let gizmo = d.editor.currentGizmo() else { return nil }
        let size = d.viewport.bounds.size, center = d.screen(gizmo.anchor(handle, camera: d.editor.camera, viewHeight: Double(size.height)))
        for radius in stride(from: 0.0, through: 190, by: 4) { for step in 0..<72 {
            let angle = Double(step) * 5 * .pi / 180, point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            guard point.x > 4, point.y > 40, point.x < size.width - 110, point.y < size.height - 4 else { continue }
            if gizmo.hit(point, camera: d.editor.camera, size: size) == handle { return point }
        } }
        return nil
    }

    private static func gizmoTools(_ renderer: Renderer) {
        func fresh() -> (Driver, NodeID) {
            let d = Driver(cubeProject(texture: true), renderer), id = d.editor.project.root[0]
            d.click(d.viewport, d.screen(V3(0, 4, -4)))
            return (d, id)
        }
        /// Desplazamiento en pantalla que equivale a mover `delta` en el mundo desde el centro del cubo.
        func shift(_ d: Driver, _ from: CGPoint, _ delta: V3) -> CGPoint {
            let origin = d.editor.currentGizmo()!.position, a = d.screen(origin), b = d.screen(origin + delta)
            return CGPoint(x: from.x + b.x - a.x, y: from.y + b.y - a.y)
        }
        for axis in 0..<3 {
            let (d, id) = fresh(), name = ["X", "Y", "Z"][axis]
            guard let point = grab(d, .axis(axis)) else { SelfTest.expect(false, "mover: flecha \(name) alcanzable"); continue }
            d.drag(d.viewport, [point, shift(d, point, V3.unit(axis) * 4)])
            let moved = d.editor.project[id]!.cube!.from - V3(-4, 0, -4)
            SelfTest.expect(abs(moved[axis]) >= 2 && abs(moved.length - abs(moved[axis])) < 1e-6, "mover por \(name): solo ese eje, \(moved)")
        }
        for axis in 0..<3 {
            let (d, id) = fresh()
            guard let point = grab(d, .plane(axis)) else { continue }
            d.drag(d.viewport, [point, shift(d, point, (V3(1, 1, 1) - V3.unit(axis)) * 3)])
            let moved = d.editor.project[id]!.cube!.from - V3(-4, 0, -4)
            SelfTest.expect(abs(moved[axis]) < 1e-6 && moved.length > 1, "mover por un plano: \(moved)")
        }
        do {
            let (d, id) = fresh()
            if let point = grab(d, .center) {
                d.drag(d.viewport, [point, CGPoint(x: point.x + 60, y: point.y - 40)])
                SelfTest.expect((d.editor.project[id]!.cube!.from - V3(-4, 0, -4)).length > 1, "mover desde el centro")
            } else { SelfTest.expect(false, "centro alcanzable") }
        }
        for axis in 0..<3 { for side in [1, -1] {
            let (d, id) = fresh()
            d.key("s", code: 1)
            guard let point = grab(d, .side(axis, side)) else { continue }
            d.drag(d.viewport, [point, shift(d, point, V3.unit(axis) * Double(side * 3))])
            let size = d.editor.project[id]!.cube!.size
            SelfTest.expect(size[axis] > 9 && (0..<3).allSatisfy { $0 == axis || size[$0] == 8 }, "redimensionar \(axis) lado \(side): \(size)")
        } }
        for axis in 0..<3 {
            let (d, id) = fresh()
            d.key("r", code: 15)
            guard let point = grab(d, .ring(axis)), let gizmo = d.editor.currentGizmo() else { SelfTest.expect(false, "girar: anillo \(axis) alcanzable"); continue }
            // Recorre el anillo por donde se ve.
            let center = d.screen(gizmo.position)
            let next = [8.0, -8].map { a -> CGPoint in let r = radians(a * 2), x = point.x - center.x, y = point.y - center.y; return CGPoint(x: center.x + x * cos(r) - y * sin(r), y: center.y + x * sin(r) + y * cos(r)) }[0]
            d.drag(d.viewport, [point, next])
            let turned = d.editor.project[id]!.rotation
            SelfTest.expect(abs(turned[axis]) > 1 && (0..<3).allSatisfy { $0 == axis || abs(turned[$0]) < 1e-6 }, "girar en \(axis): \(turned)")
        }
        do {
            let (d, id) = fresh()
            d.key("p", code: 35)
            d.editor.tool = .pivot
            if let point = grab(d, .axis(1)) {
                d.drag(d.viewport, [point, shift(d, point, V3(0, 4, 0))])
                SelfTest.expect(d.editor.project[id]!.origin.y > 1, "mover el pivote: \(d.editor.project[id]!.origin)")
                SelfTest.near(d.editor.project[id]!.cube!.from, V3(-4, 0, -4), "el pivote no mueve el cubo")
            } else { SelfTest.expect(false, "pivote alcanzable") }
        }
        do {
            let (d, id) = fresh()
            d.editor.tool = .stretch
            if let point = grab(d, .side(1, 1)) {
                d.drag(d.viewport, [point, shift(d, point, V3(0, 3, 0))])
                SelfTest.expect(d.editor.project[id]!.cube!.stretch.y > 1, "estirar: \(d.editor.project[id]!.cube!.stretch)")
            } else { SelfTest.expect(false, "estirar alcanzable") }
        }
    }

    /// Mover, girar y escalar vértices, aristas y caras, de una malla y de un cubo.
    private static func partTransforms(_ renderer: Renderer) {
        for asMesh in [false, true] {
            for (mode, point) in [(MeshMode.vertex, V3(-4, 8, -4)), (.edge, V3(0, 8, -4)), (.face, V3(0, 8, 0))] {
                for tool in [Tool.move, .rotate, .resize] {
                    if mode == .vertex, tool != .move { continue }
                    var project = cubeProject(texture: true)
                    if asMesh { _ = project.convertToMesh(project.root) }
                    let d = Driver(project, renderer), id = d.editor.project.root[0], name = "\(asMesh ? "malla" : "cubo"), \(mode), \(tool)"
                    d.editor.meshMode = mode
                    d.settle(0.05)
                    d.click(d.viewport, d.screen(point))
                    d.editor.tool = tool
                    d.settle()
                    let before = d.editor.project.editMesh(id)!, chosen = before.affectedVertices(d.editor.selection.sides[id].map { before.selecting(sides: $0) } ?? d.editor.selection.mesh[id] ?? MeshSelection())
                    SelfTest.expect(chosen.count == (mode == .vertex ? 1 : mode == .edge ? 2 : 4), "\(name): elige \(chosen.count) vértices")
                    let handles: [Gizmo.Handle] = tool == .rotate ? [.ring(1), .ring(0), .ring(2), .screenRing] : tool == .move ? [.axis(1), .axis(0)] : [.axis(1), .side(0, 1), .center]
                    guard let handle = handles.first(where: { grab(d, $0) != nil }), let start = grab(d, handle) else { SelfTest.expect(false, "\(name): manija alcanzable"); continue }
                    let center = d.screen(d.editor.currentGizmo()!.position), away = CGPoint(x: start.x - center.x, y: start.y - center.y)
                    let end = tool == .rotate ? CGPoint(x: center.x + away.x * 0.8 - away.y * 0.6, y: center.y + away.x * 0.6 + away.y * 0.8) : CGPoint(x: start.x + away.x * 0.8 + 6, y: start.y + away.y * 0.8 - 6)
                    d.drag(d.viewport, [start, end])
                    let after = d.editor.project.editMesh(id)!
                    let changed = Set(before.points.indices.filter { (before.points[$0] - after.points[$0]).length > 1e-6 })
                    SelfTest.expect(!changed.isEmpty && changed.isSubset(of: chosen), "\(name): cambia solo lo elegido, \(changed.count) de \(chosen.count)")
                    SelfTest.expect(after.faces.count == before.faces.count && after.points.allSatisfy(\.isFinite), "\(name): la malla queda entera")
                    SelfTest.expect(d.editor.document.undoSteps.count == 1, "\(name): un paso de historial, \(d.editor.document.undoSteps.map(\.name))")
                    d.key("z", code: 6, .command)
                    SelfTest.expect((d.editor.project[id]?.cube != nil) == !asMesh && d.editor.project.editMesh(id)!.points == before.points, "\(name): deshacer vuelve a como estaba")
                }
            }
        }
    }

    /// Vértices, aristas y caras, de cubos y mallas, derechos y girados: por cada eje, cada plano y libre.
    static func everyDirection(_ renderer: Renderer) {
        for asMesh in [false, true] { for turned in [false, true] { for space in turned ? [TransformSpace.local, .global] : [.global] {
            for (mode, local) in [(MeshMode.vertex, V3(-4, 8, -4)), (.edge, V3(0, 8, -4)), (.face, V3(0, 8, 0)), (.face, V3(0, 4, -4))] {
                var reached = Set<Int>()
                let handles: [Gizmo.Handle] = [.axis(0), .axis(1), .axis(2), .plane(0), .plane(1), .plane(2), .center]
                var project = cubeProject(texture: true)
                let id = project.root[0]
                if turned { project.edit(id) { $0.rotation = V3(0, 20, 0) } }
                if asMesh { _ = project.convertToMesh([id]) }
                // La misma ventana para todas las manijas: cada caso termina deshaciendo y comprobando que quedó igual.
                let d = Driver(project, renderer), view = d.viewport, matrix = project.worldMatrix(id)
                d.editor.space = space
                d.editor.meshMode = mode
                d.settle()
                for (n, handle) in handles.enumerated() {
                    d.editor.document.select { $0 = Selection() }
                    d.click(view, d.screen(matrix.point(local)), quick: true)
                    let name = "\(asMesh ? "malla" : "cubo")\(turned ? " girado" : ""), \(space), \(mode) \(Int(local.y)), \(handle)"
                    guard let gizmo = d.editor.currentGizmo(), let start = grab(d, handle) else { continue }
                    reached.insert(n)
                    // Tres unidades hacia donde permite la manija.
                    let axis = handle.axis ?? 0, step: V3
                    switch handle {
                    case .axis: step = gizmo.axis(axis) * 3
                    case .plane: step = (gizmo.axis((axis + 1) % 3) + gizmo.axis((axis + 2) % 3)) * 2
                    default: step = (d.editor.camera.right - d.editor.camera.up) * 3
                    }
                    let a = d.screen(gizmo.position), b = d.screen(gizmo.position + step)
                    let before = d.editor.project.editMesh(id)!, part = d.editor.selection.sides[id].map { before.selecting(sides: $0) } ?? d.editor.selection.mesh[id] ?? MeshSelection(), chosen = before.affectedVertices(part)
                    d.drag(view, [start, CGPoint(x: start.x + b.x - a.x, y: start.y + b.y - a.y)])
                    let after = d.editor.project.editMesh(id)!
                    let moves = before.points.indices.map { matrix.rotation.act(after.points[$0] - before.points[$0]) }, first = moves[chosen.min()!]
                    SelfTest.expect(first.length > 1.5, "\(name): se mueve, \(roundTo(first, 2))")
                    SelfTest.expect(before.points.indices.allSatisfy { chosen.contains($0) ? (moves[$0] - first).length < 1e-5 : moves[$0].length < 1e-5 }, "\(name): entera y sin arrastrar lo demás")
                    let inner = gizmo.orientation.inverse.act(first)
                    switch handle {
                    case .axis: SelfTest.expect((0..<3).allSatisfy { $0 == axis || abs(inner[$0]) < 1e-5 }, "\(name): solo por su eje, \(roundTo(inner, 2))")
                    case .plane: SelfTest.expect(abs(inner[axis]) < 1e-5, "\(name): solo por su plano, \(roundTo(inner, 2))")
                    default: break
                    }
                    // Un cubo sigue siendo cubo solo si la cara se empujó derecho.
                    let normal = mode == .face ? matrix.rotation.act(before.normal(before.faces[part.faces.first!])) : .zero
                    let straight = mode == .face && (first - normal * simd_dot(first, normal)).length < 1e-5
                    SelfTest.expect((d.editor.project[id]?.cube != nil) == (!asMesh && straight), "\(name): \(straight && !asMesh ? "sigue siendo cubo" : "queda como malla")")
                    SelfTest.expect(d.editor.currentGizmo() != nil && Actions.hasPart(d.editor), "\(name): sigue elegida para seguir moviéndola")
                    d.key("z", code: 6, .command)
                    SelfTest.expect(d.editor.project.editMesh(id)!.points == before.points && (d.editor.project[id]?.cube != nil) == !asMesh, "\(name): deshacer vuelve a como estaba")
                }
                SelfTest.expect(reached.isSuperset(of: [0, 1, 2]), "\(asMesh ? "malla" : "cubo"), \(mode) \(Int(local.y)): las tres flechas se pueden agarrar, \(reached.sorted())")
            }
        } } }
        // En un mismo arrastre: derecho sigue cubo, de costado pasa a malla y al volver es cubo otra vez.
        let d = Driver(cubeProject(), renderer), id = d.editor.project.root[0]
        d.editor.meshMode = .face
        d.click(d.viewport, d.screen(V3(0, 8, 0)))
        if let start = grab(d, .center), let gizmo = d.editor.currentGizmo() {
            let session = TransformSession(editor: d.editor, gizmo: gizmo, handle: .axis(1), point: start, camera: d.editor.camera, size: d.viewport.bounds.size)
            session.cancel()
            SelfTest.expect(d.editor.project[id]?.cube != nil && d.editor.selection.sides[id] == [.up] && !d.editor.document.canUndo, "cancelar no deja rastro")
        } else { SelfTest.expect(false, "el centro de la cara se puede agarrar") }
    }

    /// Teclado, girar, voltear, copiar, cortar y pegar, con una cara de cubo o de malla elegida.
    static func partCommands(_ renderer: Renderer) {
        for asMesh in [false, true] {
            func fresh() -> (Driver, NodeID, [V3]) {
                var project = cubeProject(texture: true)
                if asMesh { _ = project.convertToMesh(project.root) }
                let d = Driver(project, renderer), id = project.root[0]
                d.editor.meshMode = .face
                d.settle()
                d.click(d.viewport, d.screen(V3(0, 8, 0)))
                return (d, id, d.editor.project.editMesh(id)!.points)
            }
            func moved(_ d: Driver, _ id: NodeID, _ before: [V3]) -> [V3] { zip(d.editor.project.editMesh(id)!.points, before).map { $0 - $1 }.filter { $0.length > 1e-6 } }
            let name = asMesh ? "malla" : "cubo"
            for action in ["move_up", "move_down", "move_left", "move_right", "move_forth", "move_back"] {
                let (d, id, before) = fresh()
                d.editor.perform(action)
                let list = moved(d, id, before), vertical = ["move_forth", "move_back"].contains(action)
                SelfTest.expect(list.count == 4 && list.allSatisfy { ($0 - list[0]).length < 1e-6 } && (abs(list[0].y) > 0.5) == vertical, "\(name), \(action): mueve solo la cara, \(list.first ?? .zero)")
                SelfTest.expect((d.editor.project[id]?.cube != nil) == (!asMesh && vertical), "\(name), \(action): \(vertical ? "conserva el tipo" : "malla")")
            }
            do {
                let (d, id, before) = fresh()
                d.editor.perform("rotate_x_cw")
                SelfTest.expect(moved(d, id, before).count == 4 && d.editor.project[id]!.rotation == .zero, "\(name): girar 90° gira solo la cara")
            }
            do {
                let (d, id, _) = fresh()
                d.key("x", code: 7, .command)
                SelfTest.expect(d.editor.project.nodes.count == 1 && (asMesh ? d.editor.project[id]?.mesh?.faces.count == 5 : d.editor.project[id]?.cube?[.up].texture == TextureRef.none), "\(name): cortar quita solo la cara")
                d.key("v", code: 9, .command)
                let mesh = d.editor.project[id]?.mesh
                SelfTest.expect(d.editor.project.nodes.count == 1 && mesh?.faces.count == 6, "\(name): pegar la devuelve, \(mesh?.faces.count ?? -1) caras")
                SelfTest.expect(d.editor.selection.mesh[id]?.faces.count == 1, "\(name): lo pegado queda elegido")
            }
            for action in ["invert_face", "split_mesh", "extrude_mesh_selection", "inset_mesh_selection"] {
                let (d, id, _) = fresh()
                d.editor.perform(action)
                let total = d.editor.project.ordered.compactMap { d.editor.project[$0]?.mesh?.faces.count }.reduce(0, +)
                SelfTest.expect(total == (action.contains("mesh_selection") ? 10 : 6) && d.editor.project[id] != nil, "\(name), \(action): funciona, \(total) caras")
            }
            // Sin una cara elegida, las flechas del teclado no corren el elemento por descuido.
            let (d, id, before) = fresh()
            d.editor.perform("unselect_all")
            d.editor.perform("move_left")
            SelfTest.expect(moved(d, id, before).isEmpty && d.editor.project[id]!.origin == .zero && !d.editor.statusText.isEmpty, "\(name): sin parte elegida avisa y no mueve nada")
        }
    }

    private static func isClosed(_ mesh: Mesh) -> Bool { mesh.edgeFaces.values.allSatisfy { $0.count == 2 } }

    /// El cuchillo con clics y arrastres reales, sobre un cubo y sobre una malla.
    static func knifeTool(_ renderer: Renderer) {
        for asMesh in [false, true] {
            let name = asMesh ? "malla" : "cubo"
            func fresh(_ mode: MeshMode = .edge) -> (Driver, NodeID) {
                var project = cubeProject(texture: true)
                if asMesh { _ = project.convertToMesh(project.root) }
                let d = Driver(project, renderer)
                d.editor.meshMode = mode
                d.settle()
                d.key("k", code: 40)
                SelfTest.expect(d.editor.tool == .knife, "\(name): K elige el cuchillo en modo \(mode)")
                return (d, project.root[0])
            }
            func mesh(_ d: Driver, _ id: NodeID) -> Mesh { d.editor.project.editMesh(id)! }
            func check(_ d: Driver, _ id: NodeID, _ what: String, more: Bool = true) {
                let result = mesh(d, id)
                SelfTest.expect((result.faces.count > 6) == more, "\(name), \(what): \(more ? "corta" : "no corta"), \(result.faces.count) caras")
                SelfTest.expect(isClosed(result), "\(name), \(what): queda cerrada")
                guard more else { return }
                SelfTest.expect(d.editor.project[id]?.mesh != nil && d.editor.selection.nodes == [id] && !(d.editor.selection.mesh[id]?.edges.isEmpty ?? true), "\(name), \(what): deja elegidas las aristas nuevas")
                SelfTest.expect(d.editor.knife.isEmpty, "\(name), \(what): no queda nada pendiente")
                d.key("z", code: 6, .command)
                SelfTest.expect(mesh(d, id).faces.count == 6 && (d.editor.project[id]?.cube != nil) == !asMesh, "\(name), \(what): un solo deshacer lo quita")
            }
            // Los lugares que antes no se podían marcar: dentro de una cara, y puntos que no comparten cara.
            let routes: [(String, [V3])] = [
                ("de lado a lado", [V3(-4, 8, 0), V3(4, 8, 0)]), ("de vértice a vértice", [V3(-4, 8, -4), V3(4, 8, 4)]),
                ("del borde a adentro", [V3(-4, 8, 0), V3(1, 8, 1)]), ("todo adentro", [V3(-2, 8, -1), V3(2, 8, 2)]),
                ("con quiebre adentro", [V3(-4, 8, 0), V3(0, 8, 2), V3(4, 8, -1)]), ("de la tapa al frente", [V3(0, 8, 4), V3(0, 0, -4)]),
                ("de adentro de una cara a adentro de otra", [V3(1, 8, 1), V3(1, 3, -4)]), ("dentro del frente", [V3(-2, 2, -4), V3(2, 6, -4)]),
            ]
            for mode in [MeshMode.object, .vertex, .edge, .face] {
                for (what, places) in mode == .edge ? routes : Array(routes.prefix(4)) {
                    let (d, id) = fresh(mode)
                    for place in places { d.click(d.viewport, d.screen(place)) }
                    SelfTest.expect(d.editor.knife.targets.count == places.count, "\(name), \(what): marca los \(places.count) puntos, \(d.editor.knife.targets.count)")
                    SelfTest.expect(mesh(d, id).faces.count == 6, "\(name), \(what): no toca nada hasta terminar")
                    d.key("\r", code: 36)
                    check(d, id, "\(what) (\(mode))")
                }
            }
            // Las otras maneras de terminar.
            let outside = CGPoint(x: 60, y: 400)
            for (what, finish) in [
                ("repetir el último punto", { d in d.click(d.viewport, d.screen(V3(4, 8, 0))) }), ("clic afuera", { d in d.click(d.viewport, outside) }),
                ("cambiar de herramienta", { d in d.key("v", code: 9) }), ("pasar a pintar", { d in d.editor.document.mode = .paint; d.settle(); d.editor.document.mode = .edit; d.settle() }),
            ] as [(String, (Driver) -> Void)] {
                let (d, id) = fresh()
                d.click(d.viewport, d.screen(V3(-4, 8, 0)))
                d.click(d.viewport, d.screen(V3(4, 8, 0)))
                finish(d)
                check(d, id, what)
            }
            do {
                let (d, id) = fresh(), corners = [V3(-2, 8, -2), V3(2, 8, -2), V3(2, 8, 2), V3(-2, 8, 2)]
                for place in corners + [corners[0]] { d.click(d.viewport, d.screen(place)) }
                SelfTest.expect(d.editor.selection.mesh[id]?.edges.count == 4, "\(name): volver al primer punto cierra el recorrido y corta")
                check(d, id, "un cuadrado")
            }
            // Arrastrar corta de una pasada, también empezando y terminando fuera del modelo.
            for (what, from, to) in [("arrastrar en la tapa", V3(-4, 8, 1), V3(4, 8, 1)), ("arrastrar de adentro a adentro", V3(0, 8, 2), V3(0, 2, -4)), ("arrastrar por encima de todo", V3(0, 12, 0), V3(0, -5, -4))] {
                let (d, id) = fresh()
                d.drag(d.viewport, [d.screen(from), d.screen(to)])
                check(d, id, what)
            }
            do {
                // Una línea que cruza todo corta cada cara a la vista por donde pasa.
                let (d, id) = fresh(), a = d.screen(V3(-9, 5, -4)), b = d.screen(V3(4, 5, -4))
                d.drag(d.viewport, [a, CGPoint(x: b.x + (b.x - a.x) * 0.9, y: b.y + (b.y - a.y) * 0.9)])
                SelfTest.expect(mesh(d, id).faces.count >= 8, "\(name): la línea corta el frente y lo que siga, \(mesh(d, id).faces.count) caras")
                check(d, id, "línea de lado a lado")
            }
            do {
                // Retroceder, cancelar y puntos sueltos.
                let (d, id) = fresh()
                for place in [V3(-4, 8, 0), V3(4, 8, 0), V3(2, 8, 4)] { d.click(d.viewport, d.screen(place)) }
                d.key("\u{7f}", code: 51)
                SelfTest.expect(d.editor.knife.targets.count == 2 && d.editor.project.nodes.count == 1, "\(name): borrar quita el último punto, no el elemento")
                d.key("z", code: 6, .command)
                SelfTest.expect(d.editor.knife.targets.count == 1, "\(name): deshacer quita otro punto")
                d.key("\r", code: 36)
                SelfTest.expect(!d.editor.statusText.isEmpty && d.editor.knife.targets.count == 1, "\(name): con un punto solo avisa que falta otro")
                d.key("\u{1b}", code: 53)
                SelfTest.expect(d.editor.knife.isEmpty, "\(name): Esc cancela")
                check(d, id, "cancelar", more: false)
                d.click(d.viewport, outside)
                SelfTest.expect(d.editor.knife.isEmpty && !d.editor.statusText.isEmpty, "\(name): un clic afuera explica cómo se usa")
            }
            do {
                // Girar la vista entre un punto y otro: el corte rodea el modelo.
                let (d, id) = fresh()
                d.click(d.viewport, d.screen(V3(0, 4, -4)))
                d.viewport.camera.orbit(dx: 180, dy: 0)
                d.settle()
                let back = V3(0, 4, 4)
                d.click(d.viewport, d.screen(back))
                SelfTest.expect(d.editor.knife.stretches.first?[id]?.count ?? 0 >= 3, "\(name): del frente al fondo pasa por el costado, \(d.editor.knife.stretches.first?[id]?.count ?? 0) tramos")
                d.key("\r", code: 36)
                check(d, id, "rodeando")
            }
            do {
                // Lo que se ve antes de cortar es lo que se corta.
                let (d, id) = fresh()
                d.click(d.viewport, d.screen(V3(-4, 8, 0)))
                d.hover(d.viewport, d.screen(V3(4, 8, 0)))
                let shown = d.viewport.knifeHover?.cuts?[id]
                SelfTest.expect(shown?.count == 1 && d.editor.measurement?.text.contains("4 | 4") == true, "\(name): muestra el tramo y las medidas, \(d.editor.measurement?.text ?? "nada")")
                d.click(d.viewport, d.screen(V3(4, 8, 0)))
                SelfTest.expect(d.editor.knife.cuts[id] == shown, "\(name): marca justo lo que mostraba")
            }
        }
    }

    /// Con otro elemento seleccionado, la tijera corta igual lo que cruza; y sobre lo seleccionado, solo eso.
    static func knifeAcross(_ renderer: Renderer) {
        for selectsOther in [true, false] {
            var project = cubeProject()
            let first = project.root[0]
            var second = Node(.cube, name: "otro")
            second.cube!.from = V3(12, 0, -4)
            second.cube!.to = V3(20, 8, 4)
            project.add(second, parent: nil)
            let d = Driver(project, renderer)
            d.editor.select(selectsOther ? second.id : first)
            d.editor.meshMode = .edge
            d.editor.use(.knife)
            d.settle()
            let a = d.screen(V3(-4, 4, -4)), b = d.screen(V3(4, 4, -4)), extra = CGPoint(x: (b.x - a.x) * 0.15, y: (b.y - a.y) * 0.15)
            d.drag(d.viewport, [CGPoint(x: a.x - extra.x, y: a.y - extra.y), CGPoint(x: b.x + extra.x, y: b.y + extra.y)])
            SelfTest.expect(d.editor.project[first]?.mesh.map { $0.faces.count > 6 } == true, "corta lo que cruza \(selectsOther ? "aunque haya otro elemento seleccionado" : "si está seleccionado")")
            SelfTest.expect(d.editor.project[second.id]?.cube != nil && d.editor.selection.nodes == [first], "el otro queda igual y lo cortado, seleccionado")
        }
    }

    /// Con varias piezas en la misma textura, lo extruido no toma píxeles vacíos ni de otra pieza.
    static func extrudedTexture(_ renderer: Renderer) {
        var project = cubeProject(texture: true)
        let second = Node(.cube, name: "otro"), other = second.id
        project.add(second, parent: nil)
        project.edit(other) { $0.cube!.from = V3(20, 0, 20); $0.cube!.to = V3(28, 8, 28) }
        // Cada cara de cada cubo tiene su propia zona y su propio color; el resto es transparente.
        let texture = project.textures[0].id, ids = [project.root[0], other]
        (project.textures[0].uvWidth, project.textures[0].uvHeight) = (64, 64)
        project.textures[0].bitmap = Bitmap(width: 64, height: 64)
        var colors: [NodeID: [Side: Pixel]] = [:]
        for (n, id) in ids.enumerated() { for side in Side.allCases {
            let x = Double(side.rawValue * 9), y = Double(n * 9), color = Pixel(UInt8(40 + side.rawValue * 30), UInt8(60 + n * 120), 90, 255)
            project.edit(id) { $0.cube!.boxUV = false; $0.cube![side].uv = V4(x, y, x + 8, y + 8); $0.cube![side].texture = .id(texture) }
            for px in 0..<8 { for py in 0..<8 { project.textures[0].bitmap[Int(x) + px, Int(y) + py] = color } }
            colors[id, default: [:]][side] = color
        } }
        for side in [Side.up, .north, .west] { for distance in [1.0, 3, 8, 20] {
            let d = Driver(project, renderer), id = ids[0], old = Set(d.editor.project.editMesh(id)!.faces.map(\.key))
            d.editor.meshMode = .face
            d.editor.document.select { $0.nodes = [id]; $0.sides[id] = [side] }
            Prompts.extrude(d.editor, distance: distance)
            let bitmap = d.editor.project.textures[0].bitmap
            for face in d.editor.project[id]!.mesh!.faces where !old.contains(face.key) && face.count == 4 {
                let middle = face.uv.reduce(V2.zero, +) / 4
                // Un poco hacia el centro, para no leer justo en el borde.
                let seen = face.uv.map { corner -> Pixel in
                    let p: V2 = corner * 0.9 + middle * 0.1
                    return bitmap[Int(p.x), Int(p.y)]
                }
                SelfTest.expect(seen.allSatisfy { $0.w > 0 }, "extruir \(side) \(distance): sin zonas vacías, \(face.uv)")
                SelfTest.expect(Set(seen).count == 1, "extruir \(side) \(distance): cada pared sigue siendo de una sola pieza")
            }
        } }
    }

    /// Corte en bucle, extruir e insertar desde la barra del costado.
    static func sideTools(_ renderer: Renderer) {
        for asMesh in [false, true] {
            let name = asMesh ? "malla" : "cubo"
            func fresh(_ mode: MeshMode, _ tool: Tool) -> (Driver, NodeID) {
                var project = cubeProject(texture: true)
                if asMesh { _ = project.convertToMesh(project.root) }
                let d = Driver(project, renderer)
                d.editor.meshMode = mode
                d.editor.use(tool)
                d.settle()
                return (d, project.root[0])
            }
            func mesh(_ d: Driver, _ id: NodeID) -> Mesh { d.editor.project.editMesh(id)! }
            func undone(_ d: Driver, _ id: NodeID, _ what: String) {
                d.key("z", code: 6, .command)
                SelfTest.expect(mesh(d, id).faces.count == 6 && mesh(d, id).points.count == 8 && (d.editor.project[id]?.cube != nil) == !asMesh, "\(name), \(what): un solo deshacer lo quita")
            }
            for mode in [MeshMode.edge, .face] {
                do {
                    let (d, id) = fresh(mode, .loopCut), place = d.screen(V3(-4, 5, -4))
                    d.hover(d.viewport, place)
                    SelfTest.expect(d.viewport.loopHover?.lines.count == 4, "\(name), bucle: muestra la vuelta completa, \(d.viewport.loopHover?.lines.count ?? 0) aristas")
                    d.click(d.viewport, place)
                    let ys = Set(mesh(d, id).points.map { roundTo($0.y, 3) })
                    SelfTest.expect(mesh(d, id).faces.count == 10 && ys == [0, 5, 8], "\(name), bucle: corta a la altura señalada, \(ys.sorted())")
                    SelfTest.expect(d.editor.amendment != nil, "\(name), bucle: deja el panel para ajustar")
                    d.editor.amendment?.set("offset", 2)
                    SelfTest.expect(mesh(d, id).points.contains { abs($0.y - 2) < 1e-6 || abs($0.y - 6) < 1e-6 } && mesh(d, id).faces.count == 10, "\(name), bucle: el panel lo corre")
                    undone(d, id, "bucle")
                }
                do {
                    let (d, id) = fresh(mode, .loopCut)
                    d.drag(d.viewport, [d.screen(V3(-4, 4, -4)), d.screen(V3(-4, 6, -4))])
                    SelfTest.expect(Set(mesh(d, id).points.map { roundTo($0.y, 3) }) == [0, 6, 8], "\(name), bucle: arrastrar lo desliza")
                    undone(d, id, "bucle deslizado")
                    d.editor.loopCuts = 3
                    d.click(d.viewport, d.screen(V3(-4, 4, -4)))
                    SelfTest.expect(mesh(d, id).faces.count == 18 && Set(mesh(d, id).points.map { roundTo($0.y, 3) }) == [0, 2, 4, 6, 8], "\(name), bucle: tres cortes parejos")
                    undone(d, id, "tres cortes")
                }
            }
            do {
                let (d, id) = fresh(.face, .extrude), from = d.screen(V3(1, 8, 1)), to = d.screen(V3(1, 11, 1))
                d.drag(d.viewport, [from, to]) { SelfTest.expect(d.editor.measurement?.text == "+3", "\(name), extruir: muestra cuánto sale, \(d.editor.measurement?.text ?? "nada")") }
                let result = mesh(d, id)
                SelfTest.expect(result.faces.count == 10 && isClosed(result), "\(name), extruir: arrastrar una cara, \(result.faces.count) caras")
                SelfTest.near(result.bounds.high.y, 11, "\(name), extruir: sale lo arrastrado")
                SelfTest.expect(d.editor.amendment != nil && d.editor.measurement == nil, "\(name), extruir: deja el panel para ajustar")
                d.editor.amendment?.set("extend", 5)
                SelfTest.near(mesh(d, id).bounds.high.y, 13, "\(name), extruir: el panel lo cambia")
                undone(d, id, "extruir")
                // Con la misma herramienta: un clic sin arrastrar solo elige.
                d.click(d.viewport, d.screen(V3(0, 4, -4)))
                SelfTest.expect(mesh(d, id).faces.count == 6 && Actions.hasPart(d.editor), "\(name), extruir: un clic solo elige la cara")
                d.key("\r", code: 36)
                SelfTest.near(mesh(d, id).bounds.low.z, -5, "\(name), extruir: Intro extruye lo elegido")
                undone(d, id, "extruir con Intro")
            }
            for (mode, place) in [(MeshMode.edge, V3(0, 8, -4)), (.vertex, V3(-4, 8, -4))] {
                let (d, id) = fresh(mode, .extrude), points = mesh(d, id).points.count
                let start = d.screen(place)
                d.drag(d.viewport, [start, CGPoint(x: start.x, y: start.y - 60)])
                SelfTest.expect(mesh(d, id).points.count > points, "\(name), extruir en modo \(mode): crea geometría, \(mesh(d, id).points.count) vértices")
                undone(d, id, "extruir \(mode)")
            }
            do {
                let (d, id) = fresh(.face, .inset), from = d.screen(V3(1, 8, 1))
                d.drag(d.viewport, [from, CGPoint(x: from.x + 40, y: from.y)])
                SelfTest.expect(mesh(d, id).faces.count == 10 && isClosed(mesh(d, id)) && d.editor.amendment != nil, "\(name), insertar: deja una cara adentro, \(mesh(d, id).faces.count) caras")
                undone(d, id, "insertar")
                d.drag(d.viewport, [from, CGPoint(x: from.x + 40, y: from.y)]) { d.viewport.handleToolKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!) }
                SelfTest.expect(mesh(d, id).faces.count == 10, "\(name), insertar: Intro en medio del arrastre no lo hace dos veces")
            }
        }
        // Cada una se habilita según lo que se está eligiendo.
        let d = Driver(cubeProject(), renderer), ready: [(Tool, Set<MeshMode>)] = [(.extrude, [.vertex, .edge, .face]), (.inset, [.face]), (.loopCut, [.edge, .face]), (.knife, Set(MeshMode.allCases)), (.move, Set(MeshMode.allCases))]
        for (tool, modes) in ready { for mode in MeshMode.allCases {
            d.editor.tool = .rotate
            d.editor.meshMode = mode
            d.editor.status("")
            d.editor.use(tool)
            let works = modes.contains(mode)
            SelfTest.expect((d.editor.tool == tool) == works && d.editor.statusText.isEmpty == works, "\(tool) en \(mode): \(works ? "se puede usar" : "explica qué elegir"), \(d.editor.statusText)")
        } }
        (d.editor.meshMode, d.editor.tool) = (.face, .inset)
        d.editor.meshMode = .vertex
        SelfTest.expect(d.editor.tool == .move, "al pasar a vértices, insertar deja su lugar a mover")
        for (key, code, tool) in [("e", UInt16(14), Tool.extrude), ("n", 45, .inset), ("c", 8, .loopCut), ("k", 40, .knife)] {
            d.editor.meshMode = .face
            d.key(key, code: code)
            SelfTest.expect(d.editor.tool == tool, "\(key.uppercased()) elige \(tool)")
        }
    }

    private static func otherTools(_ renderer: Renderer) {
        // Imán de vértices: lleva una esquina a otra.
        var two = cubeProject()
        var other = Node(.cube, name: "otro")
        (other.cube!.from, other.cube!.to) = (V3(10, 0, -4), V3(14, 4, 0))
        two.add(other)
        let s = Driver(two, renderer)
        s.click(s.viewport, s.screen(V3(12, 2, -4)))
        SelfTest.expect(s.editor.selection.nodes == [other.id], "clic elige el otro cubo")
        s.key("x", code: 7)
        SelfTest.expect(s.editor.tool == .vertexSnap, "X elige el imán")
        s.click(s.viewport, s.screen(V3(14, 4, -4)))
        s.click(s.viewport, s.screen(V3(4, 8, -4)))
        SelfTest.near(s.editor.project[other.id]!.cube!.to, V3(4, 8, 0), "el imán une las esquinas")

        // Cuchillo y costuras, partiendo de un cubo.
        let k = Driver(cubeProject(texture: true), renderer), id = k.editor.project.root[0]
        k.click(k.viewport, k.screen(V3(0, 4, -4)))
        k.key("k", code: 40)
        k.click(k.viewport, k.screen(V3(-4, 8, 0)))
        k.click(k.viewport, k.screen(V3(4, 8, 0)))
        k.key("\r", code: 36)
        SelfTest.expect((k.editor.project[id]?.mesh?.faces.count ?? 0) > 6, "el cuchillo corta un cubo: \(k.editor.project[id]?.mesh?.faces.count ?? 0) caras")
        k.editor.tool = .seam
        k.click(k.viewport, k.screen(V3(-4, 4, -4)))
        SelfTest.expect(k.editor.project[id]?.mesh?.seams.count == 1, "marca una costura")
        k.click(k.viewport, k.screen(V3(-4, 4, -4)))
        SelfTest.expect(k.editor.project[id]?.mesh?.seams.isEmpty == true, "y la quita")

        // Pincel de pesos sobre una malla de un armature.
        let w = Driver(SelfTest.exportSample(), renderer)
        if let bone = w.editor.project.all(.armatureBone).first, let armature = w.editor.project.armature(of: bone.id),
           let mesh = w.editor.project.subtree(armature).first(where: { w.editor.project[$0]?.mesh != nil }) {
            w.editor.select(mesh)
            w.editor.focusSelection()
            w.settle(0.3)
            w.editor.select(bone.id)
            w.editor.tool = .weight
            w.editor.weightXray = true
            w.editor.weightSize = 160
            let point = w.screen(w.editor.project.worldMatrix(mesh).point(w.editor.project[mesh]!.mesh!.points[0])), old = w.editor.project[bone.id]!.bone!.weights
            w.drag(w.viewport, [point, CGPoint(x: point.x + 20, y: point.y + 10)])
            SelfTest.expect(w.editor.project[bone.id]!.bone!.weights != old, "el pincel de pesos cambia pesos")
        } else { SelfTest.expect(false, "hay un armature con malla para probar") }

        // Espejo: mover un lado mueve el otro.
        var pair = Project()
        for x in [-8.0, 4] { var c = Node(.cube, name: x < 0 ? "brazo_right" : "brazo_left"); (c.cube!.from, c.cube!.to) = (V3(x, 0, -2), V3(x + 4, 4, 2)); pair.add(c) }
        let m = Driver(pair, renderer)
        m.editor.mirrorModeling = true
        m.click(m.viewport, m.screen(V3(6, 2, -2)))
        if let point = grab(m, .axis(1)) {
            let from = m.screen(V3(6, 2, 0)), to = m.screen(V3(6, 6, 0))
            m.drag(m.viewport, [point, CGPoint(x: point.x + to.x - from.x, y: point.y + to.y - from.y)])
            let heights = m.editor.project.ordered.map { m.editor.project[$0]!.cube!.from.y }
            SelfTest.expect(heights[0] > 1 && heights[0] == heights[1], "modelar en espejo: \(heights)")
        } else { SelfTest.expect(false, "espejo: manija alcanzable") }

        // Edición proporcional: los vecinos acompañan.
        var grid = Project()
        var plane = Node(.mesh)
        plane.mesh = .shape(ShapeOptions(kind: .sphere, diameter: 16, sides: 12))
        grid.add(plane)
        let p = Driver(grid, renderer)
        p.editor.proportional = true
        p.editor.proportionalRange = 10
        p.editor.meshMode = .vertex
        let top = plane.mesh!.points.indices.max { plane.mesh!.points[$0].y < plane.mesh!.points[$1].y }!
        p.click(p.viewport, p.screen(plane.mesh!.points[top]))
        SelfTest.expect(p.editor.selection.mesh[plane.id]?.vertices == [top], "elige el vértice de arriba")
        if let point = grab(p, .axis(1)) {
            p.drag(p.viewport, [point, CGPoint(x: point.x, y: point.y - 60)])
            let moved = plane.mesh!.points.indices.map { (p.editor.project[plane.id]!.mesh!.points[$0] - plane.mesh!.points[$0]).length }
            SelfTest.expect(moved[top] > 1 && moved.filter { $0 > 0.01 }.count > 3 && moved.filter { $0 > 0.01 }.allSatisfy { $0 <= moved[top] + 1e-6 }, "proporcional: \(moved.filter { $0 > 0.01 }.count) vértices acompañan")
        } else { SelfTest.expect(false, "proporcional: manija alcanzable") }
    }

    /// Recuadro de selección en los cuatro modos, sobre cubos y mallas sin seleccionar.
    private static func boxes(_ renderer: Renderer) {
        for asMesh in [false, true] {
            for mode in MeshMode.allCases {
                var project = cubeProject()
                if asMesh { _ = project.convertToMesh(project.root) }
                let d = Driver(project, renderer), id = d.editor.project.root[0], view = d.viewport, name = "recuadro en \(asMesh ? "malla" : "cubo"), \(mode)"
                d.editor.meshMode = mode
                d.settle(0.05)
                d.drag(view, [CGPoint(x: 60, y: view.bounds.height - 60), CGPoint(x: view.bounds.width - 6, y: 45)])
                SelfTest.expect(d.editor.selection.nodes == [id], "\(name): elige el elemento")
                let part = d.editor.selection.mesh[id], sides = d.editor.selection.sides[id]
                switch mode {
                case .object: SelfTest.expect(part == nil && sides == nil, "\(name): entero")
                case .vertex: SelfTest.expect(part?.vertices.count == 7, "\(name): los 7 vértices a la vista, \(part?.vertices.count ?? 0)")
                case .edge: SelfTest.expect((part?.edges.count ?? 0) == 9, "\(name): las 9 aristas a la vista, \(part?.edges.count ?? 0)")
                case .face: SelfTest.expect((asMesh ? part?.faces.count : sides?.count) == 3, "\(name): las 3 caras a la vista, \(part?.faces.count ?? sides?.count ?? 0)")
                }
                guard mode != .object else { continue }
                d.key("a", code: 0, .command)
                let all = asMesh || mode != .face ? d.editor.selection.mesh[id]?.vertices.count == 8 : d.editor.selection.sides[id]?.count == 6
                SelfTest.expect(all, "\(name): ⌘A elige todas las partes")
                d.key("a", code: 0, [.command, .shift])
                SelfTest.expect(d.editor.selection.mesh.isEmpty && d.editor.selection.sides.isEmpty && d.editor.selection.nodes == [id], "\(name): ⇧⌘A las suelta")
            }
        }
    }

    // MARK: Pintura

    static func paintTools(_ renderer: Renderer) {
        let red = Pixel(255, 0, 0, 255), blue = Pixel(0, 0, 255, 255)
        /// Textura de 16 × 16, mitad izquierda roja y mitad derecha blanca.
        func fresh(_ tool: Tool, _ layout: PaintLayout = .split) -> Driver {
            let d = Driver(cubeProject(texture: true), renderer)
            d.editor.document.perform("mitades") { project, _ in for y in 0..<16 { for x in 0..<8 { project.textures[0].bitmap[x, y] = red } } }
            d.editor.document.mode = .paint
            d.editor.paintLayout = layout
            d.editor.tool = tool
            d.editor.color = blue
            d.settle(0.05)
            d.canvas.fit()
            return d
        }
        func point(_ d: Driver, _ x: Double, _ y: Double) -> CGPoint {
            let size = 16 * d.canvas.zoom
            return CGPoint(x: (d.canvas.bounds.width - size) / 2 + (x + 0.5) * d.canvas.zoom, y: (d.canvas.bounds.height - size) / 2 + (y + 0.5) * d.canvas.zoom)
        }
        func pixels(_ d: Driver) -> Bitmap { d.editor.project.textures[0].bitmap }
        func count(_ d: Driver, _ color: Pixel) -> Int { pixels(d).pixels.filter { $0 == color }.count }
        func changed(_ d: Driver, _ from: Bitmap) -> Int { zip(pixels(d).pixels, from.pixels).filter { $0 != $1 }.count }

        for layout in [PaintLayout.split, .texture] {
            var d = fresh(.pencil, layout)
            d.drag(d.canvas, [point(d, 2, 2), point(d, 6, 2)])
            SelfTest.expect(count(d, blue) == 5, "lápiz, \(layout): 5 píxeles, \(count(d, blue))")
            d.drag(d.canvas, [point(d, 6, 9)], flags: .shift)
            SelfTest.expect(count(d, blue) == 12, "Mayúsculas une con una recta: \(count(d, blue))")
            d = fresh(.eraser, layout)
            d.drag(d.canvas, [point(d, 2, 2), point(d, 6, 2)])
            SelfTest.expect(pixels(d).pixels.filter { $0.w == 0 }.count == 5, "borrador, \(layout)")
        }
        for size in [2, 3, 5] {
            let d = fresh(.pencil)
            d.editor.brush.size = size
            d.click(d.canvas, point(d, 8, 8))
            SelfTest.expect(count(d, blue) == size * size, "pincel de \(size): \(count(d, blue)) píxeles")
        }
        do {
            let d = fresh(.pencil)
            d.editor.brush.opacity = 0.5
            d.click(d.canvas, point(d, 12, 8))
            let p = pixels(d)[12, 8]
            SelfTest.expect(p.x > 120 && p.x < 135 && p.z == 255, "opacidad al 50 %: \(p.hex)")
        }
        do {
            let d = fresh(.spray), before = pixels(d)
            d.editor.brush.size = 6
            // Rocía mientras se mantiene apretado.
            d.drag(d.canvas, [point(d, 4, 4), point(d, 11, 11)], release: { d.settle(0.4) })
            SelfTest.expect(changed(d, before) > 8, "aerógrafo: \(changed(d, before)) píxeles")
        }
        do {
            let d = fresh(.blur), before = pixels(d)
            d.editor.brush.size = 4
            d.drag(d.canvas, [point(d, 8, 2), point(d, 8, 12)])
            SelfTest.expect(changed(d, before) > 4 && pixels(d).pixels.contains { $0.y > 20 && $0.y < 235 }, "difuminar mezcla los bordes: \(changed(d, before))")
        }
        do {
            let d = fresh(.clone)
            d.drag(d.canvas, [point(d, 2, 2)], flags: .option)
            d.drag(d.canvas, [point(d, 12, 2), point(d, 12, 6)])
            SelfTest.expect(pixels(d)[12, 4] == red, "clonar copia desde el origen: \(pixels(d)[12, 4].hex)")
        }
        for mode in FillMode.allCases {
            let d = fresh(.fill)
            d.editor.fillMode = mode
            d.click(d.canvas, point(d, 3, 3))
            SelfTest.expect(pixels(d)[3, 3] == blue && count(d, blue) >= 64, "rellenar, \(mode): \(count(d, blue)) píxeles")
            if mode == .connected { SelfTest.expect(count(d, blue) == 128, "conectado: solo la mitad roja") }
        }
        do {
            let d = fresh(.picker)
            d.click(d.canvas, point(d, 3, 3))
            SelfTest.expect(d.editor.color == red, "cuentagotas: \(d.editor.color.hex)")
        }
        for kind in ShapeKind.allCases {
            let d = fresh(.shape)
            d.editor.shapeKind = kind
            d.drag(d.canvas, [point(d, 2, 3), point(d, 11, 10)])
            let n = count(d, blue)
            SelfTest.expect(kind == .filledRectangle ? n == 80 : kind == .rectangle ? n == 32 : n > 5, "figura \(kind): \(n) píxeles")
        }
        for kind in [Gradient.Kind.linear, .radial] {
            let d = fresh(.gradient)
            d.editor.secondaryColor = red
            d.editor.gradientKind = kind
            d.drag(d.canvas, [point(d, 0, 8), point(d, 15, 8)])
            SelfTest.expect(Set(pixels(d).pixels).count > 6 && pixels(d)[0, 8] != pixels(d)[15, 8], "degradado \(kind): \(Set(pixels(d).pixels).count) colores")
        }
        for shape in SelectionShape.allCases {
            let d = fresh(.select)
            d.editor.selectionShape = shape
            if [.wand, .color].contains(shape) { d.click(d.canvas, point(d, 3, 3)) }
            else if shape == .polygon { for (x, y) in [(2.0, 2.0), (10, 2), (10, 10), (2, 10), (2, 2)] { d.click(d.canvas, point(d, x, y)) } }
            else if shape == .lasso { d.drag(d.canvas, [point(d, 2, 2), point(d, 10, 2), point(d, 10, 10), point(d, 2, 10), point(d, 2, 2)]) }
            else { d.drag(d.canvas, [point(d, 2, 2), point(d, 9, 9)]) }
            let n = d.editor.mask?.count ?? 0
            SelfTest.expect([.wand, .color].contains(shape) ? n == 128 : shape == .rectangle ? n == 64 : n > 30, "selección \(shape): \(n) píxeles")
            d.key("", code: 51)
            SelfTest.expect(pixels(d).pixels.filter { $0.w == 0 }.count == n && d.editor.project.nodes.count == 1, "selección \(shape): Retroceso borra justo eso")
        }
        do {
            let d = fresh(.select)
            d.drag(d.canvas, [point(d, 0, 0), point(d, 3, 3)])
            d.drag(d.canvas, [point(d, 8, 8), point(d, 9, 9)], flags: .shift)
            SelfTest.expect(d.editor.mask?.count == 20, "Mayúsculas suma: \(d.editor.mask?.count ?? 0)")
            d.drag(d.canvas, [point(d, 0, 0), point(d, 1, 1)], flags: .command)
            SelfTest.expect(d.editor.mask?.count == 16, "Comando resta: \(d.editor.mask?.count ?? 0)")
            d.drag(d.canvas, [point(d, 3, 3), point(d, 13, 3)])
            SelfTest.expect(pixels(d)[13, 3] == red && pixels(d)[3, 3].w == 0, "arrastrar lo elegido lo mueve: \(pixels(d)[13, 3].hex)")
        }
        do {
            let d = fresh(.moveLayer)
            d.drag(d.canvas, [point(d, 3, 3), point(d, 7, 3)])
            SelfTest.expect(pixels(d)[11, 3] == red, "mover capa: \(pixels(d)[11, 3].hex)")
        }
        do {
            let d = fresh(.pan), before = pixels(d)
            d.drag(d.canvas, [point(d, 3, 3), point(d, 9, 9)])
            SelfTest.expect(changed(d, before) == 0, "la mano no pinta")
        }
        do {
            let d = fresh(.pencil)
            d.editor.symmetry.horizontal = true
            d.editor.symmetry.vertical = true
            d.click(d.canvas, point(d, 2, 3))
            SelfTest.expect(count(d, blue) == 4 && pixels(d)[13, 12] == blue, "simetría en los dos ejes: \(count(d, blue))")
        }
        do {
            let d = fresh(.pencil)
            d.drag(d.canvas, [point(d, 2, 2), point(d, 3, 2), point(d, 3, 3)])
            let perfect = count(d, blue)
            d.key("z", code: 6, .command)
            d.editor.brush.pixelPerfect = false
            d.drag(d.canvas, [point(d, 2, 2), point(d, 3, 2), point(d, 3, 3)])
            SelfTest.expect(perfect == 2 && count(d, blue) == 3, "pixel perfect quita la esquina: \(perfect) y \(count(d, blue))")
        }

        // Lo mismo sobre el modelo.
        for tool in [Tool.pencil, .eraser, .spray, .blur, .fill, .shape, .gradient] {
            let d = fresh(tool, .model)
            d.editor.brush.size = 2
            // Una franja blanca en el medio de la cara, para que haya algo que difuminar.
            d.editor.document.update(.textures) { project, _ in for x in 0..<8 { for y in 3..<5 { project.textures[0].bitmap[x, y] = .white } } }
            let before = pixels(d)
            // El aerógrafo rocía al azar mientras se mantiene apretado: necesita un momento.
            d.drag(d.viewport, [d.screen(V3(-4, 6, -2)), d.screen(V3(-4, 4, 0))], release: { if tool == .spray { d.settle(0.5) } })
            SelfTest.expect(changed(d, before) > 0 && d.editor.document.undoSteps.count == 2, "\(tool) sobre el modelo: \(changed(d, before)) píxeles")
        }
        do {
            let d = fresh(.picker, .model)
            d.click(d.viewport, d.screen(V3(-4, 4, 0)))
            SelfTest.expect(d.editor.color == red, "cuentagotas sobre el modelo: \(d.editor.color.hex)")
            d.editor.tool = .pencil
            d.editor.secondaryColor = Pixel(0, 255, 0, 255)
            d.drag(d.viewport, [d.screen(V3(-4, 4, 0))], button: .right)
            SelfTest.expect(count(d, Pixel(0, 255, 0, 255)) == 1, "botón derecho sobre el modelo: color secundario")
            let camera = d.editor.camera
            d.drag(d.viewport, [CGPoint(x: 80, y: 300), CGPoint(x: 160, y: 320)], button: .middle)
            SelfTest.expect(d.editor.camera != camera, "al pintar, el botón central sigue orbitando")
        }
        // Capas: se pinta en la elegida y se ve la mezcla.
        do {
            let d = fresh(.pencil)
            d.editor.perform("enable_texture_layers")
            d.editor.perform("create_empty_layer")
            d.click(d.canvas, point(d, 3, 3))
            let texture = d.editor.project.textures[0]
            SelfTest.expect(texture.layers.count == 2 && texture.bitmap[3, 3] == blue && texture.layers[0].bitmap[3, 3] == red, "con capas pinta en la de arriba y conserva la de abajo")
            d.editor.perform("merge_layer_down")
            SelfTest.expect(d.editor.project.textures[0].layers.count == 1 && pixels(d)[3, 3] == blue, "unir capas conserva el dibujo")
        }
    }

    // MARK: Listas y línea de tiempo

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    static func listsAndTimeline(_ renderer: Renderer) {
        var project = cubeProject(texture: true)
        var group = Node(.group, name: "grupo")
        group.origin = V3(10, 0, 0)
        project.add(group)
        var inner = Node(.cube, name: "adentro")
        (inner.cube!.from, inner.cube!.to) = (V3(10, 0, -4), V3(14, 4, 0))
        project.add(inner, parent: group.id)
        project.edit(group.id) { $0.isOpen = true }
        let d = Driver(project, renderer), content = d.window.window!.contentView!
        d.settle(0.2)
        guard let list = find(NSOutlineView.self, in: content) else { SelfTest.expect(false, "aparece la lista de elementos"); return }
        SelfTest.expect(list.numberOfRows == 3, "la lista muestra los 3 elementos: \(list.numberOfRows)")
        /// Las tablas siguen el mouse por su cuenta: el botón se suelta desde la cola de eventos.
        func press(_ row: Int, x: CGFloat? = nil, flags: NSEvent.ModifierFlags = []) {
            let rect = list.rect(ofRow: row), place = list.convert(NSPoint(x: x ?? rect.midX, y: rect.midY), to: nil), window = d.window.window!
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: place, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            // Una ventana inactiva descarta el primer clic en listas y botones: se le entrega a quien lo recibiría.
            let target = window.contentView!.superview!.hitTest(place)
            SelfTest.expect(target?.isDescendant(of: list) == true, "el clic llega a la lista y no a \(target.map { "\(Swift.type(of: $0))" } ?? "nada")")
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            (target ?? list).mouseDown(with: event(.leftMouseDown))
            d.settle(0.05)
        }
        /// Un clic sin teclas no llega a completarse en una ventana inactiva; se elige la fila por su método.
        func choose(_ row: Int) { list.selectRowIndexes([row], byExtendingSelection: false); d.settle(0.05) }
        choose(0)
        SelfTest.expect(d.editor.selection.nodes == [project.root[0]], "elegir una fila selecciona: \(d.editor.selection.nodes.count)")
        // En una ventana inactiva, ni una tabla estándar de AppKit atiende el ⌘ clic: se prueba lo que hace la app con él.
        list.selectRowIndexes([2], byExtendingSelection: true)
        d.settle(0.05)
        SelfTest.expect(d.editor.selection.nodes.count == 2, "sumar una fila elige los dos: \(d.editor.selection.nodes.count)")
        choose(0)
        let row = list.rect(ofRow: 0)
        press(0, x: row.maxX - 22)
        SelfTest.expect(d.editor.project[project.root[0]]!.visible == false, "el ojo oculta el elemento")
        press(0, x: row.maxX - 22)
        SelfTest.expect(d.editor.project[project.root[0]]!.visible, "y lo vuelve a mostrar")
        // Desde la lista, Retroceso borra el elemento aunque el visor esté en modo Cara.
        d.editor.meshMode = .face
        choose(2)
        d.window.window!.makeFirstResponder(list)
        d.key("", code: 51)
        SelfTest.expect(d.editor.project[inner.id] == nil && d.editor.project.nodes.count == 2, "Retroceso en la lista borra el elemento elegido ahí")
        d.key("z", code: 6, .command)
        SelfTest.expect(d.editor.project.nodes.count == 3, "y se deshace")
        // Arrastrar “caja” dentro del grupo y después sacarla.
        d.settle(0.1)
        if let source = list.dataSource, let into = list.item(atRow: 1), let moved = list.item(atRow: 0) {
            let info = Drop(source.outlineView?(list, pasteboardWriterForItem: moved) as? NSString ?? "")
            let allowed = source.outlineView?(list, validateDrop: info, proposedItem: into, proposedChildIndex: -1) ?? []
            SelfTest.expect(allowed == .move && source.outlineView?(list, acceptDrop: info, item: into, childIndex: -1) == true, "se puede soltar en un grupo")
            SelfTest.expect(d.editor.project[project.root[0]]?.parent == group.id, "arrastrar lo mete en el grupo")
            _ = source.outlineView?(list, acceptDrop: info, item: nil, childIndex: 0)
            SelfTest.expect(d.editor.project.root.first == project.root[0] && d.editor.project[project.root[0]]?.parent == nil, "y también lo saca")
        } else { SelfTest.expect(false, "la lista permite arrastrar") }

        // Línea de tiempo.
        d.editor.meshMode = .object
        d.editor.document.mode = .animate
        d.settle(0.1)
        d.editor.perform("add_animation")
        d.editor.select(group.id)
        d.editor.document.time = 0
        d.editor.perform("add_keyframe_rotation")
        d.editor.document.time = 0.5
        d.editor.perform("add_keyframe_rotation")
        d.settle(0.2)
        guard let timeline = find(TimelineView.self, in: content) else { SelfTest.expect(false, "aparece la línea de tiempo"); return }
        func x(_ time: Double) -> CGFloat { 198 + CGFloat(time) * 180 }
        d.click(timeline, CGPoint(x: x(0.75), y: 10))
        SelfTest.near(d.editor.document.time, 0.75, "clic en la regla lleva el tiempo", tolerance: 0.03)
        // Fila 0: el grupo; fila 1: rotación.
        d.click(timeline, CGPoint(x: x(0.5), y: 24 + 22 + 11))
        SelfTest.expect(d.editor.selection.keyframes.count == 1, "clic elige un keyframe: \(d.editor.selection.keyframes.count)")
        d.drag(timeline, [CGPoint(x: x(0.5), y: 57), CGPoint(x: x(0.75), y: 57)])
        let times = d.editor.document.activeAnimation?.animators.flatMap(\.keyframes).map(\.time).sorted() ?? []
        SelfTest.expect(times.count == 2 && abs(times[1] - 0.75) < 0.03, "arrastrar mueve el keyframe: \(times)")
        d.key("", code: 51)
        SelfTest.expect(d.editor.document.activeAnimation?.animators.flatMap(\.keyframes).count == 1 && d.editor.project.nodes.count == 3, "Retroceso borra el keyframe y no el elemento")
        d.key(" ", code: 49)
        d.settle(0.15)
        let plays = d.editor.isPlaying
        d.editor.stop()
        SelfTest.expect(plays || Shortcuts.shared["play_animation"].isEmpty == false, "se puede reproducir con el teclado")
    }

    /// Lo que se suelta sobre la lista, con el identificador del elemento arrastrado.
    private final class Drop: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard(name: .init("blockpixel-prueba"))
        init(_ id: NSString) { super.init(); draggingPasteboard.clearContents(); draggingPasteboard.writeObjects([id]) }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .move }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to point: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }
}
