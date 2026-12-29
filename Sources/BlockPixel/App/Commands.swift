import AppKit
import simd

extension Spline {
    /// Quita manijas y vuelve a unir los tramos que quedaban a sus lados.
    mutating func removeHandles(_ removed: Set<Int>) {
        guard handles.count - removed.count >= 2 else { return }
        for index in removed.sorted(by: >) {
            let incoming = curves.firstIndex { $0.end == index }, outgoing = curves.firstIndex { $0.start == index }
            if let incoming, let outgoing { curves[incoming].end = curves[outgoing].end }
            if let outgoing { curves.remove(at: outgoing) } else if let incoming { curves.remove(at: incoming) }
            handles.remove(at: index)
            for i in curves.indices {
                if curves[i].start > index { curves[i].start -= 1 }
                if curves[i].end > index { curves[i].end -= 1 }
            }
        }
    }

    /// Agrega una manija a continuación de un extremo y devuelve su índice.
    mutating func extend(from index: Int) -> Int {
        let handle = handles[index], atStart = !curves.contains { $0.end == index } && curves.contains { $0.start == index }
        let direction = (atStart ? handle[0] - handle[1] : handle[2] - handle[1])
        let step = direction.normalizedOrZero * max(4, direction.length * 3)
        var new = handle
        new.key = shortKey(8)
        new.control1 = SplinePoint(position: handle[0] + step)
        new.joint = SplinePoint(position: handle[1] + step)
        new.control2 = SplinePoint(position: handle[2] + step)
        if atStart {
            handles.insert(new, at: 0)
            for i in curves.indices { curves[i].start += 1; curves[i].end += 1 }
            curves.insert(SplineCurve(start: 0, end: index + 1), at: 0)
            return 0
        }
        handles.append(new)
        curves.append(SplineCurve(start: index, end: handles.count - 1))
        return handles.count - 1
    }

    /// Divide un tramo por la mitad sin cambiar su forma (De Casteljau).
    mutating func divide(curve index: Int, at t: Double = 0.5) -> Int {
        let curve = curves[index], a = handles[curve.start], b = handles[curve.end]
        func mix(_ p: V3, _ q: V3) -> V3 { p + (q - p) * t }
        let p01 = mix(a[1], a[2]), p12 = mix(a[2], b[0]), p23 = mix(b[0], b[1]), p012 = mix(p01, p12), p123 = mix(p12, p23)
        handles[curve.start][2] = p01
        handles[curve.end][0] = p23
        let position = curve.start + 1
        handles.insert(SplineHandle(control1: SplinePoint(position: p012), joint: SplinePoint(position: mix(p012, p123)), control2: SplinePoint(position: p123),
                                    tilt: lerp(a.tilt, b.tilt, t), size: lerp(a.size, b.size, t)), at: position)
        for i in curves.indices {
            if curves[i].start >= position { curves[i].start += 1 }
            if curves[i].end >= position { curves[i].end += 1 }
        }
        let end = curves[index].end
        curves[index].end = position
        curves.insert(SplineCurve(start: position, end: end), at: index + 1)
        return position
    }
}

enum ModelCommands {
    /// Grupo donde va un elemento nuevo: el seleccionado, o el padre del seleccionado.
    static func insertionParent(_ editor: Editor) -> NodeID? {
        guard let node = editor.activeNode else { return nil }
        if node.kind == .group || node.kind == .armature { return node.id }
        return node.kind == .armatureBone ? editor.project.armature(of: node.id) : node.parent
    }

    /// Pregunta el tamaño, salvo que el ajuste esté apagado.
    static func addCube(_ editor: Editor) {
        if Settings.shared.bool("add_cube_dialog") { Prompts.addCube(editor) } else { add(.cube, editor) }
    }

    /// Esquina baja de un cubo nuevo: centrado en X y Z, siempre sobre líneas de la rejilla.
    static func corner(_ size: V3, at base: V3) -> V3 {
        func half(_ v: Double) -> Double { v.truncatingRemainder(dividingBy: 1) == 0 ? (v / 2).rounded(.down) : v / 2 }
        return base - V3(half(size.x), 0, half(size.z))
    }

    static func insertCube(_ project: inout Project, _ selection: inout Selection, size: V3, asMesh: Bool, parent: NodeID?) {
        let settings = Settings.shared, texture = selection.texture.map(TextureRef.id) ?? .unset, area = project.uvSize(for: texture)
        var node = Node(.cube, name: project.uniqueName("cube", kind: asMesh ? .mesh : .cube))
        let base = parent.flatMap { project[$0] }.flatMap { $0.kind == .group ? $0.origin : nil } ?? .zero
        node.origin = base
        if settings.bool("inherit_parent_color"), let color = parent.flatMap({ project[$0]?.color }) { node.color = color }
        node.cube!.from = corner(size, at: base)
        node.cube!.to = node.cube!.from + size
        node.cube!.boxUV = project.boxUV && !asMesh
        node.cube!.autoUV = settings.bool("autouv") ? 1 : 0
        for side in Side.allCases { node.cube![side].texture = texture }
        node.cube!.applyAutoUV(uvSize: { _ in area })
        project.add(node, parent: parent)
        if let parent { project.edit(parent) { $0.isOpen = true } }
        selection.nodes = asMesh ? project.convertToMesh([node.id]) : [node.id]
        selection.mesh = [:]
    }

    static func add(_ kind: NodeKind, _ editor: Editor, configure: ((inout Node) -> Void)? = nil) {
        let settings = Settings.shared
        var created: NodeID?
        editor.document.perform(Actions.title("add_\(kind.rawValue)")) { project, selection in
            var parent = insertionParent(editor)
            if kind == .armature, let id = parent, project.armature(of: id) != nil { parent = nil }
            // Dentro de un armature solo tienen sentido huesos, mallas y controles.
            if let id = parent, project.armature(of: id) != nil, ![.mesh, .nullObject, .locator].contains(kind) { parent = nil }
            var node = Node(kind, name: project.uniqueName(kind.rawValue, kind: kind))
            let base = parent.flatMap { project[$0] }.flatMap { $0.kind == .group ? $0.origin : nil } ?? .zero
            node.origin = base
            if settings.bool("inherit_parent_color"), let color = parent.flatMap({ project[$0]?.color }) { node.color = color }
            let size = settings.double("default_cube_size"), texture = selection.texture.map(TextureRef.id) ?? .unset
            if node.cube != nil {
                node.cube!.from = corner(V3(size, size, size), at: base)
                node.cube!.to = node.cube!.from + V3(size, size, size)
                node.cube!.boxUV = project.boxUV
                node.cube!.autoUV = settings.bool("autouv") ? 1 : 0
                for side in Side.allCases { node.cube![side].texture = texture }
                let area = project.uvSize(for: texture)
                node.cube!.applyAutoUV(uvSize: { _ in area })
            }
            if node.box != nil { node.box = CollisionBox(from: base - V3(size / 2, 0, size / 2), to: base + V3(size / 2, size, size / 2)) }
            if node.spline != nil { node.spline!.texture = texture }
            if node.billboard != nil { node.billboard!.face.texture = texture }
            configure?(&node)
            project.add(node, parent: parent)
            if let parent { project.edit(parent) { $0.isOpen = true } }
            if kind == .armature {
                let bone = Node(.armatureBone, name: project.uniqueName("bone", kind: .armatureBone))
                project.add(bone, parent: node.id)
                project.edit(node.id) { $0.isOpen = true }
                selection.nodes = [bone.id]
            } else {
                selection.nodes = [node.id]
            }
            created = node.id
        }
        if settings.bool("create_rename"), created != nil { Prompts.rename(editor) }
    }

    static func addMesh(_ options: ShapeOptions, _ editor: Editor) {
        add(.mesh, editor) { node in
            var mesh = Mesh.shape(options)
            let texture = editor.selection.texture.map(TextureRef.id) ?? .unset
            for i in mesh.faces.indices { mesh.faces[i].texture = texture }
            mesh.smooth = [.sphere, .icosphere, .torus].contains(options.kind) && options.sides > 16
            node.mesh = mesh
            node.name = editor.project.uniqueName(options.kind.rawValue, kind: .mesh)
        }
    }

    static func addBone(_ editor: Editor) {
        guard let node = editor.activeNode else { return }
        editor.document.perform(Actions.title("add_armature_bone")) { project, selection in
            var bone = Node(.armatureBone, name: project.uniqueName("bone", kind: .armatureBone))
            bone.color = node.color
            if let parent = node.bone {
                bone.origin = V3(0, parent.length, 0)
                bone.bone!.length = parent.length
                bone.bone!.width = parent.width
                bone.bone!.connected = true
            }
            project.add(bone, parent: node.id)
            project.edit(node.id) { $0.isOpen = true }
            selection.nodes = [bone.id]
        }
    }

    /// Centro alrededor del que se gira: el pivote del activo o el centro de la selección.
    private static func pivot(_ editor: Editor) -> V3 {
        let ids = editor.document.topSelection
        if ids.count == 1 { return editor.project.worldMatrix(ids[0]).translation }
        return roundTo(editor.project.worldBounds(editor.document.selectedElements).center, 4)
    }

    static func quarterTurn(_ editor: Editor, axis: Int, clockwise: Bool) {
        let center = pivot(editor)
        editor.performOnParts(tr("Girar 90°", "Rotate 90°")) { project, selection in
            if Actions.hasPart(editor) {
                let turn = Quat(angle: clockwise ? -.pi / 2 : .pi / 2, axis: .unit(axis))
                transformParts(&project, selection) { $0 + turn.act($1 - $0) }
            } else {
                project.quarterTurn(editor.document.topSelection, axis: axis, clockwise: clockwise, pivot: center)
            }
        }
    }

    static func flip(_ editor: Editor, axis: Int, inPlace: Bool) {
        let ids = editor.document.topSelection
        editor.performOnParts(Actions.title("flip_\(["x", "y", "z"][axis])")) { project, selection in
            if Actions.hasPart(editor) {
                transformParts(&project, selection) { center, p in var p = p; p[axis] = 2 * center[axis] - p[axis]; return p }
                return
            }
            for id in ids {
                let box = project.worldBounds([id] + project.subtree(id)), local = project.parentMatrix(id).inverse.point(box.center)
                let base = project[id]?.parent.flatMap { project[$0]?.origin } ?? .zero
                project.flip([id], axis: axis, center: inPlace ? local[axis] + base[axis] : 0, rename: axis == 0 && !inPlace)
            }
        }
    }

    /// Aplica una función (centro, punto) a las partes elegidas, en el mundo. Los cubos ya llegan convertidos.
    private static func transformParts(_ project: inout Project, _ selection: Selection, _ body: (V3, V3) -> V3) {
        for id in selection.nodes {
            guard project[id]?.mesh != nil, let part = selection.mesh[id], !part.isEmpty else { continue }
            let matrix = project.worldMatrix(id), inverse = matrix.inverse
            project.edit(id) { node in
                let chosen = node.mesh!.affectedVertices(part)
                var box = AABB()
                for i in chosen { box.add(matrix.point(node.mesh!.points[i])) }
                for i in chosen { node.mesh!.points[i] = roundTo(inverse.point(body(box.center, matrix.point(node.mesh!.points[i]))), 6) }
            }
        }
    }

    static func center(_ editor: Editor, axes: [Int]) {
        editor.document.perform(Actions.title("center_x")) { project, _ in project.center(editor.document.topSelection, axes: axes) }
    }

    /// Mueve con las flechas, en la dirección que se ve en pantalla.
    static func nudge(_ editor: Editor, _ direction: V3) {
        let step = editor.moveStep(NSEvent.modifierFlags)
        var delta = direction
        if direction.y == 0 {
            // Redondea la vista al cuarto de vuelta más cercano.
            let quarter = (editor.camera.yaw / 90).rounded() * 90
            delta = Quat(angle: radians(quarter), axis: .unitY).act(direction)
        }
        delta = roundTo(delta, 0) * step
        if editor.awaitsPart {
            editor.status(tr("Elige una parte para moverla, o pasa a Objeto para mover el elemento entero", "Pick a part to move it, or switch to Object to move the whole element"))
            return
        }
        let before = editor.project
        editor.document.perform(tr("Mover", "Move")) { project, selection in
            if editor.partValues != nil { editor.moveParts(&project, &selection, by: delta) } else { project.translate(editor.document.topSelection, by: delta) }
        }
        editor.announceConversion(from: before)
    }

    static func toggle(_ editor: Editor, _ path: WritableKeyPath<Node, Bool>, _ name: String) {
        guard let value = editor.activeNode?[keyPath: path] else { return }
        editor.document.perform(name) { project, selection in for id in selection.nodes { project.edit(id) { $0[keyPath: path] = !value } } }
    }

    static func isolate(_ editor: Editor) {
        editor.document.perform(Actions.title("hide_everything_except_selection")) { project, selection in
            let kept = Set(selection.nodes.flatMap(project.subtree))
            let others = project.ordered.filter { id in !kept.contains(id) && !kept.contains { project.isDescendant($0, of: id) } }
            // Si ya está aislado, vuelve a mostrar todo.
            let restore = others.allSatisfy { project[$0]?.visible == false }
            for id in others { project.edit(id) { $0.visible = restore } }
        }
    }

    static func extendSpline(_ editor: Editor) {
        editor.document.perform(Actions.title("extrude_spline_selection")) { project, selection in
            for id in editor.editedSplines {
                let index = selection.spline[id]?.map(\.handle).max() ?? project[id]!.spline!.handles.count - 1
                project.edit(id) { selection.spline[id] = [SplinePointID(handle: $0.spline!.extend(from: index), part: 1)] }
            }
        }
    }

    static func divideSpline(_ editor: Editor) {
        editor.document.perform(Actions.title("divide_spline_curve")) { project, selection in
            for id in editor.editedSplines {
                let chosen = Set(selection.spline[id]?.map(\.handle) ?? [])
                project.edit(id) { node in
                    for i in node.spline!.curves.indices.reversed() {
                        let curve = node.spline!.curves[i]
                        if chosen.isEmpty || (chosen.contains(curve.start) && chosen.contains(curve.end)) { _ = node.spline!.divide(curve: i) }
                    }
                }
                selection.spline[id] = []
            }
        }
    }
}

// MARK: - Portapapeles

enum Clipboard {
    /// El del sistema. Con una carpeta de pruebas usa uno propio, para no pisar lo que la persona tenga copiado.
    nonisolated(unsafe) static let board: NSPasteboard = ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil ? .general : .withUniqueName()
    nonisolated(unsafe) private static var nodes: [[Node]] = []
    nonisolated(unsafe) private static var mesh: Mesh?
    nonisolated(unsafe) private static var keyframes: [(animator: String, name: String, keyframe: Keyframe)] = []
    /// Dónde estaba lo copiado, para pegar los píxeles en el mismo sitio.
    nonisolated(unsafe) private static var pixelOrigin: PixelPoint?
    nonisolated(unsafe) private static var pixelChange = -1

    static func setKeyframes(_ list: [(animator: String, name: String, keyframe: Keyframe)]) { keyframes = list }

    static func copy(_ editor: Editor) {
        switch editor.mode {
        case .paint:
            guard var texture = editor.activeTexture else { return }
            let mask = editor.mask ?? PixelMask(width: texture.width, height: texture.height, filled: true)
            // De una pieza suelta se copia solo ella, sin lo que tiene debajo.
            guard let piece = editor.floatingPixels?.piece(width: texture.width, height: texture.height) ?? texture.extract(mask, erase: false) else { return }
            board.clearContents()
            board.setData(piece.image.pngData, forType: .png)
            pixelOrigin = piece.origin
            pixelChange = board.changeCount
        case .animate:
            guard let animation = editor.document.activeAnimation else { return }
            keyframes = animation.animators.flatMap { animator in
                animator.keyframes.filter { editor.selection.keyframes.contains($0.id) }.map { (animator.id, animator.name, $0) }
            }
        case .edit:
            if Actions.hasSurface(editor), let id = (editor.editedMeshes + editor.editedCubes).first, var source = editor.project.editMesh(id),
               let part = editor.selection.sides[id].map({ source.selecting(sides: $0) }) ?? editor.selection.mesh[id] {
                mesh = source.split(part.withFaces(source).faces)
                nodes = []
            } else {
                nodes = editor.document.topSelection.map { id in editor.project.subtree(id).compactMap { editor.project[$0] } }
                mesh = nil
            }
        }
    }

    static func paste(_ editor: Editor) {
        let name = Actions.title("paste")
        switch editor.mode {
        case .paint:
            guard let texture = editor.activeTexture, let data = board.data(forType: .png) ?? board.data(forType: .tiff),
                  let image = Bitmap(data: data) else {
                editor.status(tr("No hay ninguna imagen copiada", "There is no copied image"))
                return
            }
            // Lo copiado acá vuelve a su lugar si se ve; lo demás va al centro de lo que se está mirando.
            let whole = PixelRect(x: 0, y: 0, width: texture.width, height: texture.height), seen = editor.canvas?.visiblePixels ?? whole
            var center = PixelBox(seen.isEmpty ? whole : seen).center
            if pixelChange == board.changeCount, let origin = pixelOrigin {
                let place = PixelRect(x: origin.x, y: origin.y, width: image.width, height: image.height)
                if !place.intersection(seen).isEmpty { center = PixelBox(place).center }
            }
            editor.insertPixels(image, name, center: center)
        case .animate:
            guard let index = editor.document.animationIndex, let start = keyframes.map(\.keyframe.time).min() else { return }
            editor.document.perform(name, .animation) { project, selection in
                selection.keyframes = []
                // Si se copió un solo hueso, se pega en el que esté seleccionado.
                let single = Set(keyframes.map(\.animator)).count == 1
                for item in keyframes {
                    let target = single ? selection.animator ?? item.animator : item.animator
                    guard let node = project[target] else { continue }
                    var copy = item.keyframe
                    copy.id = newUUID()
                    copy.time = project.animations[index].snap(editor.document.time + item.keyframe.time - start)
                    let animator = project.animations[index].animatorIndex(for: node)
                    project.animations[index].animators[animator].keyframes.removeAll { $0.channel == copy.channel && abs($0.time - copy.time) < 1e-4 }
                    project.animations[index].animators[animator].keyframes.append(copy)
                    project.animations[index].length = max(project.animations[index].length, copy.time)
                    selection.keyframes.insert(copy.id)
                }
            }
        case .edit:
            if let mesh, let id = (editor.editedMeshes + editor.editedCubes).last ?? (editor.meshMode == .object ? nil : editor.selection.nodes.last { editor.project.editMesh($0) != nil }) {
                editor.performOnParts(name, [id]) { project, selection in
                    project.edit(id) { node in
                        let start = node.mesh!.points.count
                        node.mesh!.append(mesh, matrix: .identity)
                        selection.mesh[id] = node.mesh!.completed(Set(start..<node.mesh!.points.count))
                    }
                }
                return
            }
            guard !nodes.isEmpty else { return }
            editor.document.perform(name) { project, selection in
                let parent = ModelCommands.insertionParent(editor)
                selection.nodes = nodes.compactMap { tree in
                    // Un grupo copiado no se pega dentro de sí mismo.
                    let inside = tree.contains { $0.id == parent }
                    return project.insert(copying: tree, parent: inside ? project[tree[0].id]?.parent : parent)
                }
            }
        }
    }
}

// MARK: - Animación

enum AnimationOps {
    static func add(_ editor: Editor) {
        editor.document.perform(Actions.title("add_animation"), .animation) { project, selection in
            var animation = Animation()
            let used = Set(project.animations.map(\.name))
            var number = 1
            while used.contains("animation\(number == 1 ? "" : "\(number)")") { number += 1 }
            animation.name = "animation\(number == 1 ? "" : "\(number)")"
            animation.snapping = Settings.shared.double("animation_snap")
            animation.length = 1
            project.animations.append(animation)
            selection.animation = animation.id
        }
        editor.document.time = 0
    }

    /// Modifica los keyframes seleccionados de la animación activa.
    static func editKeyframes(_ editor: Editor, _ name: String, _ body: @escaping (inout Keyframe) -> Void) {
        guard let index = editor.document.animationIndex else { return }
        editor.document.perform(name, .animation) { project, selection in
            for a in project.animations[index].animators.indices {
                for k in project.animations[index].animators[a].keyframes.indices where selection.keyframes.contains(project.animations[index].animators[a].keyframes[k].id) {
                    body(&project.animations[index].animators[a].keyframes[k])
                }
            }
        }
    }

    static func deleteKeyframes(_ editor: Editor) {
        guard let index = editor.document.animationIndex else { return }
        guard !editor.selection.keyframes.isEmpty else { return }
        editor.document.perform(Actions.title("delete"), .animation) { project, selection in
            for a in project.animations[index].animators.indices {
                project.animations[index].animators[a].keyframes.removeAll { selection.keyframes.contains($0.id) }
            }
            selection.keyframes = []
        }
    }

    static func addKeyframe(_ editor: Editor, _ channel: Channel, reset: Bool = false) {
        guard let id = editor.selection.animator ?? editor.selection.nodes.last(where: { editor.project[$0]?.kind.canAnimate == true }) else { return }
        let value = reset ? V3(repeating: channel.rest) : editor.channelValue(id, channel)
        editor.document.perform(Actions.title("add_keyframe"), .animation) { project, _ in editor.setKeyframe(&project, node: id, channel, value: value, creates: true) }
    }

    /// Salta al keyframe anterior o siguiente del hueso activo.
    static func jump(_ editor: Editor, forward: Bool) {
        guard let animation = editor.document.activeAnimation else { return }
        let source = animation.animators.filter { editor.selection.animator == nil || $0.id == editor.selection.animator }
        let times = source.flatMap(\.keyframes).map(\.time)
        let target = forward ? times.filter { $0 > editor.document.time + 1e-4 }.min() : times.filter { $0 < editor.document.time - 1e-4 }.max()
        if let target { editor.document.time = target }
    }

    static func step(_ editor: Editor, _ frames: Int) {
        guard let animation = editor.document.activeAnimation else { return }
        editor.document.time = animation.snap(editor.document.time + Double(frames) / animation.snapping)
    }

    static func reverse(_ editor: Editor) {
        guard let animation = editor.document.activeAnimation else { return }
        let times = animation.animators.flatMap(\.keyframes).filter { editor.selection.keyframes.contains($0.id) }.map(\.time)
        guard let low = times.min(), let high = times.max() else { return }
        editKeyframes(editor, Actions.title("reverse_keyframes")) { keyframe in
            keyframe.time = roundTo(low + high - keyframe.time, 4)
            keyframe.points.reverse()
            (keyframe.leftTime, keyframe.rightTime) = (-keyframe.rightTime, -keyframe.leftTime)
            (keyframe.leftValue, keyframe.rightValue) = (keyframe.rightValue, keyframe.leftValue)
        }
    }

    /// Copia las poses al lado contrario: intercambia izquierda y derecha y espeja los valores.
    static func flip(_ editor: Editor) {
        guard let index = editor.document.animationIndex else { return }
        editor.document.perform(Actions.title("flip_animation"), .animation) { project, _ in
            let names = Dictionary(project.ordered.compactMap { project[$0] }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            var animation = project.animations[index]
            for a in animation.animators.indices {
                if let node = project[animation.animators[a].id], let twin = names[Project.mirroredName(node.name)] {
                    animation.animators[a].id = twin.id
                    animation.animators[a].name = twin.name
                }
                for k in animation.animators[a].keyframes.indices {
                    let channel = animation.animators[a].keyframes[k].channel
                    let axes = channel == .rotation ? [1, 2] : channel == .position ? [0] : []
                    for axis in axes {
                        for p in animation.animators[a].keyframes[k].points.indices {
                            animation.animators[a].keyframes[k].points[p].values[axis] = animation.animators[a].keyframes[k].points[p].values[axis].inverted
                        }
                        animation.animators[a].keyframes[k].leftValue[axis] *= -1
                        animation.animators[a].keyframes[k].rightValue[axis] *= -1
                    }
                }
            }
            project.animations[index] = animation
        }
    }

    /// Quita los keyframes que no cambian la curva.
    static func optimize(_ editor: Editor, tolerance: Double = 0.01) {
        guard let index = editor.document.animationIndex else { return }
        editor.document.perform(Actions.title("optimize_animation"), .animation) { project, _ in
            let context = Molang.Context(length: project.animations[index].length)
            for a in project.animations[index].animators.indices {
                for channel in [Channel.rotation, .position, .scale] {
                    let list = project.animations[index].animators[a].keyframes(channel)
                    guard list.count > 2 else { continue }
                    var kept = [list[0]]
                    for i in 1..<(list.count - 1) {
                        let before = kept[kept.count - 1], current = list[i], after = list[i + 1]
                        let simple = [before, current, after].allSatisfy { $0.interpolation == .linear && $0.points.count == 1 && $0.points[0].values.allSatisfy { if case .number = $0 { return true }; return false } }
                        let t = (current.time - before.time) / max(after.time - before.time, 1e-9)
                        let expected = before.pre(context) + (after.pre(context) - before.pre(context)) * t
                        if !simple || (expected - current.pre(context)).length > tolerance { kept.append(current) }
                    }
                    kept.append(list[list.count - 1])
                    let ids = Set(kept.map(\.id))
                    project.animations[index].animators[a].keyframes.removeAll { $0.channel == channel && !ids.contains($0.id) }
                }
            }
        }
    }

    /// Deja el modelo en la pose actual.
    static func bakePose(_ editor: Editor) {
        guard let animation = editor.document.activeAnimation else { return }
        let time = editor.document.time
        editor.document.perform(Actions.title("bake_animation_into_model")) { project, _ in
            let pose = project.pose(animation: animation, time: time), source = project
            for id in source.ordered {
                guard let offset = pose.offsets[id], let node = source[id] else { continue }
                project.shift(id, by: offset.position)
                let rotation = pose.rotations[id].map(node.angles) ?? node.rotation + offset.rotation
                project.edit(id) { $0.rotation = roundTo(rotation, 4) }
            }
        }
    }
}

extension Actions {
    static func registerAnimation() {
        let ready: (Editor) -> Bool = { $0.mode == .animate && $0.document.activeAnimation != nil }
        let chosen: (Editor) -> Bool = { $0.mode == .animate && !$0.selection.keyframes.isEmpty }
        add("add_animation", "animation", "plus", enabled: inAnimate) { AnimationOps.add($0) }
        add("play_animation", "animation", "play.fill", keys: [KeyCombo("space")], enabled: ready) { $0.play() }
        add("jump_to_timeline_start", "animation", "backward.end.fill", keys: [KeyCombo("home")], enabled: ready) { $0.document.time = 0 }
        add("jump_to_timeline_end", "animation", "forward.end.fill", keys: [KeyCombo("end")], enabled: ready) { $0.document.time = $0.document.activeAnimation?.length ?? 0 }
        add("timeline_frame_back", "animation", "backward.frame.fill", keys: [KeyCombo(",")], enabled: ready) { AnimationOps.step($0, -1) }
        add("timeline_frame_forth", "animation", "forward.frame.fill", keys: [KeyCombo(".")], enabled: ready) { AnimationOps.step($0, 1) }
        add("previous_keyframe", "animation", enabled: ready) { AnimationOps.jump($0, forward: false) }
        add("next_keyframe", "animation", enabled: ready) { AnimationOps.jump($0, forward: true) }
        add("set_animation_end", "animation", keys: [KeyCombo("end", .command)], enabled: ready) { editor in
            guard let index = editor.document.animationIndex else { return }
            editor.document.perform(title("set_animation_end"), .animation) { project, _ in project.animations[index].length = max(editor.document.time, project.animations[index].lastKeyframeTime) }
        }
        add("add_keyframe", "animation", "diamond.fill", keys: [KeyCombo("q")], enabled: ready) { editor in
            AnimationOps.addKeyframe(editor, editor.tool == .move ? .position : editor.tool == .resize ? .scale : .rotation)
        }
        for channel in [Channel.rotation, .position, .scale] {
            add("add_keyframe_\(channel.rawValue)", "animation", title: ("Agregar keyframe: \(channel.title)", "Add keyframe: \(channel.title)"), enabled: ready) {
                AnimationOps.addKeyframe($0, channel)
            }
        }
        for (id, delta, key) in [("move_keyframe_back", -1.0, "left"), ("move_keyframe_forth", 1.0, "right")] {
            add(id, "animation", keys: [KeyCombo(key)], enabled: chosen) { editor in
                guard let animation = editor.document.activeAnimation else { return }
                AnimationOps.editKeyframes(editor, title(id)) { $0.time = animation.snap($0.time + delta / animation.snapping) }
            }
        }
        for interpolation in Interpolation.allCases {
            add("interpolation_\(interpolation.rawValue)", "animation", title: ("Interpolación: \(interpolation.title)", "Interpolation: \(interpolation.title)"), enabled: chosen) { editor in
                AnimationOps.editKeyframes(editor, title("keyframe_interpolation")) { $0.interpolation = interpolation }
            }
        }
        add("reverse_keyframes", "animation", "arrow.left.arrow.right", enabled: chosen) { AnimationOps.reverse($0) }
        add("reset_keyframe", "animation", enabled: chosen) { editor in
            AnimationOps.editKeyframes(editor, title("reset_keyframe")) { if $0.channel.isTransform { $0.points = [DataPoint(V3(repeating: $0.channel.rest))] } }
        }
        add("round_keyframe_values", "animation", enabled: chosen) { editor in
            AnimationOps.editKeyframes(editor, title("round_keyframe_values")) { keyframe in
                for p in keyframe.points.indices { keyframe.points[p].values = keyframe.points[p].values.map { if case .number(let value) = $0 { return .number(value.rounded()) }; return $0 } }
            }
        }
        add("resolve_keyframe_expressions", "animation", enabled: chosen) { editor in
            let length = editor.document.activeAnimation?.length ?? 0
            AnimationOps.editKeyframes(editor, title("resolve_keyframe_expressions")) { keyframe in
                let context = Molang.Context(time: keyframe.time, length: length)
                for p in keyframe.points.indices { keyframe.points[p].values = keyframe.points[p].values.map { .number(roundTo($0.value(context), 4)) } }
            }
        }
        add("flip_animation", "animation", "arrow.left.and.right", enabled: ready) { AnimationOps.flip($0) }
        add("optimize_animation", "animation", enabled: ready) { AnimationOps.optimize($0) }
        add("bake_ik_animation", "animation", enabled: ready) { editor in
            guard let index = editor.document.animationIndex else { return }
            let rate = Settings.shared.double("animation_sample_rate")
            editor.document.perform(title("bake_ik_animation"), .animation) { project, _ in project.animations[index] = project.bakingIK(project.animations[index], rate: rate) }
        }
        add("bake_animation_into_model", "animation", enabled: ready) { AnimationOps.bakePose($0) }
        add("change_animation_speed", "animation", "speedometer", enabled: ready) { Prompts.animationSpeed($0) }
        add("add_marker", "animation", "bookmark", keys: [KeyCombo("m", .command)], enabled: ready) { editor in
            guard let index = editor.document.animationIndex else { return }
            editor.document.perform(title("add_marker"), .animation) { project, _ in
                let time = editor.document.time
                if let old = project.animations[index].markers.firstIndex(where: { abs($0.time - time) < 1e-3 }) { project.animations[index].markers.remove(at: old) }
                else { project.animations[index].markers.append(TimelineMarker(time: time)) }
            }
        }
        add("timeline_graph_editor", "animation", "point.topleft.down.to.point.bottomright.curvepath", keys: [KeyCombo("f3")], enabled: inAnimate, checked: { $0.showsGraph }) { $0.showsGraph.toggle() }
        add("load_animation_file", "animation", "square.and.arrow.down", enabled: inAnimate) { FileFlow.importAnimations($0) }
        add("export_animation_file", "animation", "square.and.arrow.up", enabled: ready) { FileFlow.exportAnimations($0) }
    }
}
