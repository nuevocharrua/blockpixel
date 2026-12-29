import AppKit
import simd

/// Cuchillo, corte en bucle, extruir e insertar: herramientas que se usan directamente sobre el modelo.
extension ViewportView {
    struct LoopTarget {
        var id: NodeID
        var edge: Edge
        /// Dónde pasa el corte a lo largo de la arista, de 0 a 1.
        var place: Double
        var lines: [(V3, V3)] = []
        var points: [V3] = []
    }

    struct KnifeHover {
        var target: KnifePath.Target
        /// Lo que cortaría el tramo hasta aquí; nil si desde el último punto no se puede llegar.
        var cuts: KnifePath.Cuts?
    }

    /// En mallas enormes la vista previa en cada movimiento costaría demasiado: ahí se calcula solo al hacer clic.
    private func isHuge(_ id: NodeID) -> Bool { (editor.project[id]?.mesh?.points.count ?? 0) > 6000 }

    /// Cara de la malla que se tocó; en un cubo, la que le corresponde al lado.
    private func meshFace(_ hit: Hit, _ mesh: Mesh) -> Int? {
        let face = editor.project[hit.node]?.cube != nil ? Side(rawValue: hit.geometry.face).flatMap { mesh.selecting(sides: [$0]).faces.first } : hit.geometry.face
        return face.flatMap { mesh.faces.indices.contains($0) ? $0 : nil }
    }

    /// Lugar de una arista más cercano al puntero: en la rejilla, y al medio cuando está cerca o con ⌥.
    private func place(on edge: Edge, of mesh: Mesh, _ matrix: M4, _ point: CGPoint, _ flags: NSEvent.ModifierFlags) -> Double {
        let a = matrix.point(mesh.points[edge.a]), b = matrix.point(mesh.points[edge.b]), length = (b - a).length
        guard length > 1e-9, !flags.contains(.option), let t = camera.ray(at: point, in: bounds.size).closestParameter(onLine: a, axis: b - a) else { return 0.5 }
        if let p = camera.screen(a + (b - a) * clamp(t, 0, 1), in: bounds.size), let middle = camera.screen((a + b) / 2, in: bounds.size), hypot(p.x - middle.x, p.y - middle.y) < 6 { return 0.5 }
        let step = editor.moveStep(flags) / length
        return clamp(step < 1 ? (t / step).rounded() * step : t, 0, 1)
    }

    private func label(_ place: Double, _ length: Double) -> String {
        if place < 1e-6 || place > 1 - 1e-6 { return tr("vértice", "vertex") }
        let text = "\(JSON.format(roundTo(place * length, 2))) | \(JSON.format(roundTo((1 - place) * length, 2)))"
        return abs(place - 0.5) < 1e-6 ? tr("mitad  ", "middle  ") + text : text
    }

    // MARK: Cuchillo

    /// Qué toca el puntero: un punto ya marcado, un vértice, una arista o el interior de una cara, en ese orden.
    func knifeTarget(_ point: CGPoint, _ flags: NSEvent.ModifierFlags) -> KnifePath.Target {
        let project = editor.project, only = editor.knife.targets.first?.id
        for old in editor.knife.targets {
            if let p = camera.screen(old.world, in: bounds.size), hypot(p.x - point.x, p.y - point.y) < 9, isVisible(old.world) { return old }
        }
        let free = KnifePath.Target(world: camera.ray(at: point, in: bounds.size).at(max(1, camera.distance) + (camera.isOrthographic ? 4000 : 0)))
        let hit = pick(point)
        // Lo que tapa a otro elemento manda: no se corta lo que está detrás.
        if let hit, let only, hit.node != only { return free }
        let sources = only.map { [$0] } ?? partSources(point)
        if let (id, part) = pickPart(point, mode: .vertex, among: sources, tolerance: 9), case .vertex(let i) = part {
            return .init(id: id, point: .vertex(i), world: project.worldMatrix(id).point(project.editMesh(id)!.points[i]), label: tr("vértice", "vertex"))
        }
        if let (id, part) = pickPart(point, mode: .edge, among: sources, tolerance: 9), case .edge(let edge) = part {
            let mesh = project.editMesh(id)!, matrix = project.worldMatrix(id), t = place(on: edge, of: mesh, matrix, point, flags)
            let spot: Mesh.KnifePoint = t < 1e-6 ? .vertex(edge.a) : t > 1 - 1e-6 ? .vertex(edge.b) : .edge(edge, t)
            return .init(id: id, point: spot, world: matrix.point(mesh.position(spot)), label: label(t, (matrix.point(mesh.points[edge.b]) - matrix.point(mesh.points[edge.a])).length))
        }
        guard let hit, hasParts(hit.node), !project.isLocked(hit.node), let mesh = project.editMesh(hit.node), let face = meshFace(hit, mesh) else { return free }
        let matrix = project.worldMatrix(hit.node), local = matrix.inverse.point(hit.world), spot = flags.contains(.option) ? mesh.center(mesh.faces[face]) : snapped(local, face, mesh, editor.moveStep(flags))
        return .init(id: hit.node, point: .face(face, spot), world: matrix.point(spot), label: flags.contains(.option) ? tr("centro", "center") : "")
    }

    /// Lleva un punto de una cara a la rejilla sin sacarlo de su plano ni de la cara.
    private func snapped(_ point: V3, _ face: Int, _ mesh: Mesh, _ step: Double) -> V3 {
        let n = mesh.normal(mesh.faces[face]), corners = mesh.faces[face].vertices.map { mesh.points[$0] }
        let main = (0..<3).max { abs(n[$0]) < abs(n[$1]) }!
        var result = point
        for axis in 0..<3 where axis != main { result[axis] = (point[axis] / step).rounded() * step }
        result[main] = point[main] - (0..<3).filter { $0 != main }.reduce(0.0) { $0 + n[$1] * (result[$1] - point[$1]) } / n[main]
        let isInside = corners.indices.allSatisfy { simd_dot(simd_cross(corners[($0 + 1) % corners.count] - corners[$0], result - corners[$0]), n) > 1e-6 }
        return isInside ? result : point
    }

    /// Tramos que cortaría una línea entre dos puntos de la pantalla, por elemento.
    private func stretch(from a: KnifePath.Target, to b: KnifePath.Target) -> KnifePath.Cuts {
        guard let pa = camera.screen(a.world, in: bounds.size), let pb = camera.screen(b.world, in: bounds.size) else { return [:] }
        let project = editor.project
        guard let id = a.id ?? b.id else {
            // De afuera a afuera: lo seleccionado o, si la línea no lo toca, lo primero que cruza.
            let chosen = stretch(from: a, to: b, pa, pb, editor.selection.nodes.filter { hasParts($0) && !project.isLocked($0) })
            if !chosen.isEmpty { return chosen }
            for step in 1..<48 {
                let t = CGFloat(step) / 48
                if let node = pick(CGPoint(x: pa.x + (pb.x - pa.x) * t, y: pa.y + (pb.y - pa.y) * t))?.node, hasParts(node), !project.isLocked(node) { return stretch(from: a, to: b, pa, pb, [node]) }
            }
            return [:]
        }
        return stretch(from: a, to: b, pa, pb, [id])
    }

    private func stretch(from a: KnifePath.Target, to b: KnifePath.Target, _ pa: CGPoint, _ pb: CGPoint, _ ids: [NodeID]) -> KnifePath.Cuts {
        let project = editor.project, size = bounds.size
        let ra = camera.ray(at: pa, in: size), rb = camera.ray(at: pb, in: size), normal = simd_cross(ra.direction, rb.at(1) - ra.origin).normalizedOrZero
        let dx = Double(pb.x - pa.x), dy = Double(pb.y - pa.y), length = dx * dx + dy * dy
        var result: KnifePath.Cuts = [:]
        for id in ids {
            guard let mesh = project.editMesh(id) else { continue }
            let start = a.id == id ? a.point : nil, end = b.id == id ? b.point : nil
            if let start, let end, mesh.sharedFace(start, end) != nil { result[id] = [.init(from: start, to: end)]; continue }
            var line: [Mesh.KnifeCut] = []
            if normal != .zero, length > 1 {
                let matrix = project.worldMatrix(id), eye = camera.eye, forward = camera.forward, flat = camera.isOrthographic
                var world = mesh
                world.points = mesh.points.map(matrix.point)
                line = world.slice(from: start.map { ($0, a.world) }, to: end.map { ($0, b.world) }, normal: normal, through: ra.origin,
                                   isFront: { simd_dot(world.areaNormal($0), flat ? forward : world.points[$0.vertex(0)] - eye) < 0 },
                                   along: { [camera] in camera.screen($0, in: size).map { (Double($0.x - pa.x) * dx + Double($0.y - pa.y) * dy) / length } },
                                   isVisible: { [self] in isVisible($0) })
            }
            // Si los puntos no se ven a la vez, por ejemplo tras girar la vista, el corte rodea el modelo por la superficie.
            if let start, let end, line.first?.from != start || line.last?.to != end, let around = mesh.path(from: start, to: end) { line = around }
            if !line.isEmpty { result[id] = line }
        }
        return result
    }

    func hoverKnife(_ point: CGPoint, _ flags: NSEvent.ModifierFlags) {
        if !editor.knife.isEmpty, editor.knife.revision != editor.document.revision { editor.knife = KnifePath() }
        hoveredCage = pick(point).map(\.node).flatMap { hasParts($0) && !editor.project.isLocked($0) && !isHuge($0) ? $0 : nil }
        if let id = hoveredCage ?? editor.knife.targets.first?.id, isHuge(id) { knifeHover = nil; needsDisplay = true; return }
        let target = knifeTarget(point, flags), start: KnifePath.Target?
        if case .knife(let pressed) = drag, dragged { start = pressed } else { start = target.id == nil ? nil : editor.knife.targets.last }
        var cuts: KnifePath.Cuts? = [:]
        if let start, (start.world - target.world).length > 1e-6 {
            let found = stretch(from: start, to: target)
            cuts = found.isEmpty ? nil : found
        }
        knifeHover = KnifeHover(target: target, cuts: cuts)
        editor.measurement = target.label.isEmpty ? nil : Measurement(parts: [.init(value: target.label)], anchor: target.world)
        needsDisplay = true
    }

    /// Un clic marca un punto. Repetir el último, volver al primero o hacer clic afuera terminan el corte.
    func clickKnife(_ target: KnifePath.Target) {
        var path = editor.knife
        if path.isEmpty || path.revision != editor.document.revision { path = KnifePath(revision: editor.document.revision) }
        guard target.id != nil else {
            if path.isEmpty { editor.status(tr("Haz clic sobre el modelo, o arrastra una línea que lo cruce", "Click on the model, or drag a line across it")) }
            else if path.stretches.isEmpty { editor.knife = KnifePath() }
            else { editor.finishKnife() }
            return
        }
        guard let last = path.targets.last else {
            path.targets = [target]
            editor.knife = path
            return
        }
        if last.point == target.point { if !path.stretches.isEmpty { editor.finishKnife() }; return }
        let cuts = stretch(from: last, to: target)
        guard !cuts.isEmpty else {
            editor.status(tr("Desde el último punto no se llega hasta ahí: marca uno intermedio", "Can't reach that from the last point: mark one in between"))
            return
        }
        let closes = path.targets.count > 2 && path.targets[0].point == target.point
        path.targets.append(target)
        path.stretches.append(cuts)
        editor.knife = path
        if closes { editor.finishKnife() }
    }

    /// Arrastrar corta de una pasada, como una tijera. Con un corte empezado, agrega el tramo.
    func dragKnife(from start: KnifePath.Target, to end: KnifePath.Target) {
        guard editor.knife.isEmpty else {
            if start.id != nil { clickKnife(start) }
            if end.id != nil, !editor.knife.isEmpty { clickKnife(end) }
            return
        }
        let cuts = stretch(from: start, to: end)
        guard !cuts.isEmpty else {
            editor.status(tr("La línea no cruza ninguna cara a la vista", "The line doesn't cross any visible face"))
            return
        }
        editor.cut(cuts)
    }

    func drawKnife(_ overlay: inout Overlay) {
        guard editor.tool == .knife, editor.mode == .edit else { return }
        let path = editor.knife, dark = Pixel(18, 14, 28, 235)
        func draw(_ cuts: KnifePath.Cuts, _ color: Pixel, dots: Bool) {
            for (id, list) in cuts {
                guard let mesh = editor.project.editMesh(id) else { continue }
                let matrix = editor.project.worldMatrix(id)
                for cut in list {
                    let a = matrix.point(mesh.position(cut.from)), b = matrix.point(mesh.position(cut.to))
                    overlay.front.line(a, b, dark, width: 5)
                    overlay.front.line(a, b, color, width: 2.6)
                    if dots { for p in [a, b] { overlay.front.point(p, color, size: 6) } }
                }
            }
        }
        func dot(_ target: KnifePath.Target, _ size: Double) {
            var color = Pixel.white
            switch target.point { case .vertex: color = Palette.outline; case .edge: color = Palette.axisY; default: break }
            overlay.front.point(target.world, dark, size: size + 5)
            overlay.front.point(target.world, color, size: size)
        }
        draw(path.cuts, Palette.highlight, dots: false)
        if let hover = knifeHover {
            var start = hover.target.id == nil ? nil : path.targets.last
            if case .knife(let pressed) = drag, dragged { start = pressed }
            if let cuts = hover.cuts { draw(cuts, Palette.highlight, dots: true) }
            // La línea completa se insinúa; en rojo cuando por ahí no se puede cortar.
            if let start { overlay.front.line(start.world, hover.target.world, hover.cuts == nil ? Palette.axisX : Pixel(255, 255, 255, 90), width: hover.cuts == nil ? 2.4 : 1.2) }
            if hover.target.id != nil {
                if case .edge(let edge, _) = hover.target.point, let id = hover.target.id, let mesh = editor.project.editMesh(id), edge.b < mesh.points.count {
                    let matrix = editor.project.worldMatrix(id)
                    overlay.front.line(matrix.point(mesh.points[edge.a]), matrix.point(mesh.points[edge.b]), Palette.axisY.alpha(200), width: 2.6)
                }
                dot(hover.target, 9)
            }
        }
        for target in path.targets where target.id != nil { dot(target, 8) }
    }

    // MARK: Corte en bucle

    /// Corte que pasaría por donde está el puntero. Con `locked` se desliza sobre la misma arista.
    func loopTarget(_ point: CGPoint, _ flags: NSEvent.ModifierFlags, locked: LoopTarget? = nil) -> LoopTarget? {
        var id = locked?.id, edge = locked?.edge
        if locked == nil, let (node, part) = pickPart(point, mode: .edge, among: partSources(point)) ?? nearestPart(point, mode: .edge), case .edge(let found) = part { (id, edge) = (node, found) }
        guard let id, let edge, let mesh = editor.project.editMesh(id), edge.b < mesh.points.count else { return nil }
        let matrix = editor.project.worldMatrix(id), length = (matrix.point(mesh.points[edge.b]) - matrix.point(mesh.points[edge.a])).length
        // En el borde mismo no habría corte: se queda a un paso de la rejilla.
        let margin = min(0.25, editor.moveStep(flags) / max(length, 1e-9))
        var target = LoopTarget(id: id, edge: edge, place: clamp(place(on: edge, of: mesh, matrix, point, flags), margin, 1 - margin))
        guard !isHuge(id) else { return target }
        var copy = mesh
        let part = copy.loopCut(edge, cuts: editor.loopCuts, offset: target.place)
        target.lines = part.edges.map { (matrix.point(copy.points[$0.a]), matrix.point(copy.points[$0.b])) }
        target.points = part.vertices.map { matrix.point(copy.points[$0]) }
        return target
    }

    func hoverLoop(_ point: CGPoint, _ flags: NSEvent.ModifierFlags, locked: LoopTarget? = nil) {
        loopHover = loopTarget(point, flags, locked: locked)
        hoveredCage = loopHover.flatMap { isHuge($0.id) ? nil : $0.id }
        editor.measurement = nil
        if editor.loopCuts == 1, let loopHover, let mesh = editor.project.editMesh(loopHover.id) {
            let matrix = editor.project.worldMatrix(loopHover.id), a = matrix.point(mesh.points[loopHover.edge.a]), b = matrix.point(mesh.points[loopHover.edge.b])
            editor.measurement = Measurement(parts: [.init(value: label(loopHover.place, (b - a).length))], anchor: a + (b - a) * loopHover.place)
        }
        needsDisplay = true
    }

    func drawLoop(_ overlay: inout Overlay) {
        guard editor.tool == .loopCut, editor.mode == .edit, let loopHover, let mesh = editor.project.editMesh(loopHover.id), loopHover.edge.b < mesh.points.count else { return }
        let matrix = editor.project.worldMatrix(loopHover.id)
        overlay.front.line(matrix.point(mesh.points[loopHover.edge.a]), matrix.point(mesh.points[loopHover.edge.b]), Palette.axisY.alpha(200), width: 2.6)
        for (a, b) in loopHover.lines {
            overlay.depth.line(a, b, Pixel(18, 14, 28, 235), width: 6)
            overlay.depth.line(a, b, Palette.highlight, width: 3)
            overlay.front.line(a, b, Palette.highlight.alpha(110), width: 1.6)
        }
        for point in loopHover.points { overlay.depth.point(point, Palette.highlight, size: 7) }
    }

    // MARK: Extruir e insertar

    private func isChosen(_ id: NodeID, _ part: MeshPart) -> Bool {
        guard editor.selection.nodes.contains(id) else { return false }
        switch part {
        case .side(let side): return editor.selection.sides[id]?.contains(side) == true
        case .vertex(let i): return editor.selection.mesh[id]?.vertices.contains(i) == true
        case .edge(let edge): return editor.selection.mesh[id]?.edges.contains(edge) == true
        case .face(let i): return editor.selection.mesh[id]?.faces.contains(i) == true
        }
    }

    /// Empieza a extruir o insertar desde la parte tocada; si no estaba elegida, la elige.
    func beginOperation(_ point: CGPoint, _ event: NSEvent) -> Bool {
        guard editor.tool == .extrude || editor.tool == .inset, event.modifierFlags.intersection([.shift, .command]).isEmpty, let (id, part) = pickAnyPart(point) else { return false }
        let wasChosen = isChosen(id, part)
        if !wasChosen { click(point, event) }
        guard Actions.hasPart(editor) else { return !wasChosen }
        drag = .operation(OperationDrag(editor: editor, isInset: editor.tool == .inset, point: point, camera: camera, size: bounds.size), wasChosen: wasChosen)
        return true
    }

    /// Flecha en la cara bajo el puntero: muestra hacia dónde va a salir.
    func drawOperation(_ overlay: inout Overlay) {
        guard editor.mode == .edit, editor.tool == .extrude, drag == nil, let hoveredPart, let mesh = editor.project.editMesh(hoveredPart.id) else { return }
        let face: Int?
        switch hoveredPart.part { case .face(let i): face = i; case .side(let side): face = mesh.selecting(sides: [side]).faces.first; default: face = nil }
        guard let face, mesh.faces.indices.contains(face) else { return }
        let matrix = editor.project.worldMatrix(hoveredPart.id), center = matrix.point(mesh.center(mesh.faces[face]))
        let normal = matrix.normalMatrix.direction(mesh.normal(mesh.faces[face])).normalizedOrZero, unit = camera.worldSize(perPointAt: center, viewHeight: Double(bounds.height))
        overlay.front.line(center, center + normal * unit * 46, Palette.highlight, width: 3.5)
        overlay.front.point(center + normal * unit * 46, Palette.highlight, size: 13)
        overlay.front.point(center, Palette.highlight, size: 7)
    }

    // MARK: Teclas

    /// Teclas de la herramienta en uso, antes que los atajos: terminar, retroceder o cancelar.
    func handleToolKey(_ event: NSEvent) -> Bool {
        guard editor.mode == .edit, !editor.isPrompting else { return false }
        let command = event.modifierFlags.contains(.command), isReturn = event.keyCode == 36 || event.keyCode == 76
        if editor.tool == .knife, !editor.knife.isEmpty {
            switch event.keyCode {
            case 53: editor.knife = KnifePath()
            case 36, 76: if editor.knife.stretches.isEmpty { editor.status(tr("Falta al menos otro punto para cortar", "At least one more point is needed to cut")) } else { editor.finishKnife() }
            case 51, 117: editor.knife.removeLast()
            case 6 where command && !event.modifierFlags.contains(.shift): editor.knife.removeLast()
            default: return false
            }
            knifeHover = nil
            editor.measurement = nil
            needsDisplay = true
            return true
        }
        guard isReturn, !command, drag == nil, Actions.hasPart(editor) else { return false }
        switch editor.tool {
        case .extrude: Prompts.extrude(editor)
        case .inset where Actions.hasSurface(editor): Prompts.inset(editor)
        case .loopCut: Prompts.loopCut(editor)
        default: return false
        }
        return true
    }
}

/// Arrastre de extruir o insertar: muestra el resultado y al soltar queda como una sola operación ajustable.
final class OperationDrag {
    private let editor: Editor
    private let isInset: Bool
    private let base: (project: Project, selection: Selection)
    private let body: (inout Project, inout Selection, [String: JSON]) -> Void
    private let startPoint: CGPoint
    private let startRay: Ray
    private let center: V3
    /// Hacia dónde avanza una unidad; nil si las partes salen para lados opuestos.
    private let axis: V3?
    private(set) var amount = 0.0

    init(editor: Editor, isInset: Bool, point: CGPoint, camera: Camera, size: CGSize) {
        (self.editor, self.isInset, startPoint) = (editor, isInset, point)
        startRay = camera.ray(at: point, in: size)
        base = (editor.project, editor.selection)
        let body = isInset ? Prompts.insetBody() : Prompts.extrudeBody(editor)
        self.body = body
        /// Centro de lo elegido después de aplicar la operación con esa distancia.
        func middle(_ distance: Double?) -> V3 {
            var project = editor.project, selection = editor.selection
            if let distance, !isInset { body(&project, &selection, ["extend": .number(distance)]) } else { Editor.meshed(&project, &selection) }
            var sum = V3.zero, count = 0.0
            for id in selection.nodes {
                guard let mesh = project[id]?.mesh, let part = selection.mesh[id] else { continue }
                let matrix = project.worldMatrix(id)
                for i in mesh.affectedVertices(part) { sum += matrix.point(mesh.points[i]); count += 1 }
            }
            return sum / max(1, count)
        }
        center = middle(nil)
        let advance = isInset ? V3.zero : middle(1) - center
        axis = advance.length > 0.05 ? advance : nil
        editor.document.begin(Prompts.title(isInset ? "inset_mesh_selection" : "extrude_mesh_selection"))
    }

    func update(to point: CGPoint, flags: NSEvent.ModifierFlags, camera: Camera, size: CGSize) {
        let unit = camera.worldSize(perPointAt: center, viewHeight: Double(size.height)), dx = Double(point.x - startPoint.x), dy = Double(point.y - startPoint.y)
        var value = isInset ? hypot(dx, dy) * unit : -dy * unit
        // De frente a la cámara la dirección no se puede seguir en pantalla: ahí manda el movimiento vertical.
        if let axis, abs(simd_dot(startRay.direction.normalizedOrZero, axis.normalizedOrZero)) < 0.96,
           let from = startRay.closestParameter(onLine: center, axis: axis), let to = camera.ray(at: point, in: size).closestParameter(onLine: center, axis: axis) { value = to - from }
        let step = editor.moveStep(flags)
        amount = roundTo((value / step).rounded() * step, 6)
        editor.document.update([.nodes, .selection]) { [self] project, selection in
            (project, selection) = base
            if amount != 0 { body(&project, &selection, [isInset ? "amount" : "extend": .number(amount)]) }
        }
        let tip = axis.map { center + $0 * amount } ?? center
        editor.measurement = Measurement(parts: [.init(value: isInset ? JSON.format(amount) : Measurement.signed(amount))], anchor: tip, origin: isInset || axis == nil ? nil : center)
    }

    func finish() {
        cancel()
        guard amount != 0 else { return }
        if isInset { Prompts.inset(editor, amount: amount) } else { Prompts.extrude(editor, distance: amount) }
    }

    func cancel() {
        editor.measurement = nil
        editor.document.cancel()
    }
}
