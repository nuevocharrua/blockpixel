import AppKit
import simd
import SwiftUI

// MARK: - Animación

extension AnimationOps {
    /// Valores actuales de todos los huesos de la animación, listos para pegar en otro tiempo.
    static func copyPose(_ editor: Editor) {
        guard let animation = editor.document.activeAnimation else { return }
        let pose = animation.animators.flatMap { animator -> [(animator: String, name: String, keyframe: Keyframe)] in
            [Channel.rotation, .position, .scale].compactMap { channel in
                guard editor.project[animator.id] != nil, !animator.keyframes(channel).isEmpty else { return nil }
                return (animator.id, animator.name, Keyframe(channel: channel, time: 0, value: roundTo(editor.channelValue(animator.id, channel), 4)))
            }
        }
        Clipboard.setKeyframes(pose)
        editor.status(tr("Pose copiada: \(pose.count) valores", "Pose copied: \(pose.count) values"))
    }

    /// Agrega un keyframe de cada canal animado en el tiempo actual.
    static func createColumn(_ editor: Editor) {
        guard let animation = editor.document.activeAnimation else { return }
        let targets = animation.animators.filter { editor.project[$0.id] != nil && (editor.selection.animator == nil || $0.id == editor.selection.animator) }
        editor.document.perform(Actions.title("keyframe_column_create"), .animation) { project, _ in
            for animator in targets {
                for channel in [Channel.rotation, .position, .scale] where !animator.keyframes(channel).isEmpty {
                    editor.setKeyframe(&project, node: animator.id, channel, value: editor.channelValue(animator.id, channel), creates: true)
                }
            }
        }
    }

    static func selectKeyframes(_ editor: Editor, _ test: @escaping (Keyframe) -> Bool) {
        guard let animation = editor.document.activeAnimation else { return }
        editor.document.select { $0.keyframes = Set(animation.animators.flatMap(\.keyframes).filter(test).map(\.id)) }
    }

    static func nudgeValues(_ editor: Editor, _ direction: Double) {
        let flags = NSEvent.modifierFlags, step = editor.graphChannel == .rotation ? (flags.contains(.shift) ? 22.5 : 2.5) : editor.graphChannel == .scale ? 0.1 : flags.contains(.shift) ? 1 : 0.25
        editKeyframes(editor, tr("Mover valores", "Move values")) { keyframe in
            for p in keyframe.points.indices { keyframe.points[p].values = keyframe.points[p].values.map { if case .number(let value) = $0 { return .number(roundTo(value + direction * step, 4)) }; return $0 } }
        }
    }

    static func merge(_ editor: Editor) {
        guard let index = editor.document.animationIndex else { return }
        let others = editor.project.animations.filter { $0.id != editor.selection.animation }.map { ($0.id, $0.name) }
        Prompts.form(editor, Actions.title("merge_animation"), message: tr("Suma los keyframes de otra animación a esta.", "Adds another animation’s keyframes to this one."), [
            FormField(id: "source", title: tr("Animación", "Animation"), kind: .choice(others.map { (id: $0.0, title: $0.1) }), value: .string(others[0].0)),
            FormField(id: "offset", title: tr("Empezar en (s)", "Start at (s)"), kind: .number(min: 0, max: 10000, step: 0.1), value: 0),
            FormField(id: "remove", title: tr("Borrar la otra animación", "Delete the other animation"), kind: .toggle, value: true),
        ]) { project, _, values in
            guard let source = project.animations.first(where: { $0.id == values["source"]?.string }) else { return }
            let offset = values["offset"]?.double ?? 0
            for animator in source.animators {
                let a = project.animations[index].animators.firstIndex { $0.id == animator.id } ?? {
                    var empty = animator
                    empty.keyframes = []
                    project.animations[index].animators.append(empty)
                    return project.animations[index].animators.count - 1
                }()
                for var keyframe in animator.keyframes {
                    keyframe.id = newUUID()
                    keyframe.time = roundTo(keyframe.time + offset, 4)
                    project.animations[index].animators[a].keyframes.removeAll { $0.channel == keyframe.channel && abs($0.time - keyframe.time) < 1e-4 }
                    project.animations[index].animators[a].keyframes.append(keyframe)
                }
            }
            project.animations[index].length = max(project.animations[index].length, source.length + offset)
            if values["remove"]?.bool == true { project.animations.removeAll { $0.id == source.id } }
        }
    }

    /// Pasa los keyframes de un hueso a otro, por ejemplo si se importó de un modelo distinto.
    static func retarget(_ editor: Editor) {
        guard let index = editor.document.animationIndex, let animation = editor.document.activeAnimation else { return }
        let sources = animation.animators.filter { $0.id != Animator.effectsID && !$0.keyframes.isEmpty }
        let nodes = editor.project.ordered.compactMap { editor.project[$0] }.filter { $0.kind.canAnimate }
        guard !sources.isEmpty, !nodes.isEmpty else { return }
        let choices = [(id: "", title: tr("Sin cambios", "No change"))] + nodes.map { (id: $0.id, title: $0.name) }
        Prompts.form(editor, Actions.title("retarget_animators"), sources.prefix(14).map { source in
            let known = editor.project[source.id] != nil
            return FormField(id: source.id, title: (known ? "" : "⚠︎ ") + source.name, kind: .choice(choices), value: .string(known ? "" : nodes.first { $0.name.lowercased() == source.name.lowercased() }?.id ?? ""))
        }) { project, _, values in
            var result = project.animations[index].animators
            for a in result.indices { if let target = values[animation.animators[a].id]?.string, let node = project[target] { result[a].id = node.id; result[a].name = node.name } }
            // Dos orígenes con el mismo destino se unen en uno.
            var merged: [Animator] = []
            for animator in result { if let same = merged.firstIndex(where: { $0.id == animator.id }) { merged[same].keyframes += animator.keyframes } else { merged.append(animator) } }
            project.animations[index].animators = merged
        }
    }

    // MARK: Presets

    private static var presetFile: URL { AppFolders.support.appendingPathComponent("animation_presets.json") }

    private static func presets() -> JSONObject { (try? Data(contentsOf: presetFile)).flatMap { try? JSON.parse($0).object } ?? [:] }

    static func savePreset(_ editor: Editor) {
        guard let animation = editor.document.activeAnimation, let id = editor.selection.animator, var animator = animation.animator(id) else { return }
        if !editor.selection.keyframes.isEmpty { animator.keyframes = animator.keyframes.filter { editor.selection.keyframes.contains($0.id) } }
        guard let start = animator.keyframes.map(\.time).min() else { return }
        for k in animator.keyframes.indices { animator.keyframes[k].time = roundTo(animator.keyframes[k].time - start, 4) }
        SheetPresenter.show(editor) { close in
            FormView(title: Actions.title("save_animation_preset"), fields: [FormField(id: "name", title: tr("Nombre", "Name"), kind: .text, value: .string(animator.name))], confirm: tr("Guardar", "Save"), onChange: { _ in },
                     onConfirm: { values in
                         var all = presets(), holder = Animation()
                         holder.animators = [animator]
                         all[(values["name"]?.string ?? "").isEmpty ? "preset" : values["name"]!.string!] = BBModel.animation(holder)
                         try? FileManager.default.createDirectory(at: AppFolders.support, withIntermediateDirectories: true)
                         try? JSON.object(all).data(indent: "\t").write(to: presetFile, options: .atomic)
                         close()
                     }, onCancel: close)
        }
    }

    static func applyPreset(_ editor: Editor) {
        let all = presets()
        guard let index = editor.document.animationIndex, let id = editor.selection.animator, let node = editor.project[id] else { return }
        guard let first = all.keys.first else { FileFlow.alert(tr("Todavía no hay presets", "There are no presets yet"), tr("Guarda uno desde los keyframes de un hueso.", "Save one from a bone’s keyframes.")); return }
        Prompts.form(editor, Actions.title("apply_animation_preset"), [FormField(id: "preset", title: "Preset", kind: .choice(all.keys.map { (id: $0, title: $0) }), value: .string(first))], preview: .animation) { project, selection, values in
            guard let json = all[values["preset"]?.string ?? first] else { return }
            let keyframes = BBModel.animation(json, project: project).animators.first?.keyframes ?? [], a = project.animations[index].animatorIndex(for: node)
            selection.keyframes = []
            for var keyframe in keyframes {
                keyframe.id = newUUID()
                keyframe.time = project.animations[index].snap(keyframe.time + editor.document.time)
                project.animations[index].animators[a].keyframes.removeAll { $0.channel == keyframe.channel && abs($0.time - keyframe.time) < 1e-4 }
                project.animations[index].animators[a].keyframes.append(keyframe)
                project.animations[index].length = max(project.animations[index].length, keyframe.time)
                selection.keyframes.insert(keyframe.id)
            }
        }
    }
}

// MARK: - Modelo

extension Project {
    /// Parte una spline por la manija indicada. Devuelve la parte nueva.
    mutating func splitSpline(_ id: NodeID, at handle: Int) -> NodeID? {
        guard let node = nodes[id], let spline = node.spline, let cut = spline.curves.firstIndex(where: { $0.start == handle }), spline.curves.contains(where: { $0.end == handle }) else { return nil }
        // Conserva los tramos anteriores en la original y lleva los demás a la nueva.
        func piece(_ curves: ArraySlice<SplineCurve>) -> Spline {
            var result = spline, map: [Int: Int] = [:]
            (result.handles, result.curves, result.cyclic) = ([], [], false)
            for curve in curves {
                for old in [curve.start, curve.end] where map[old] == nil { map[old] = result.handles.count; result.handles.append(spline.handles[old]) }
                result.curves.append(SplineCurve(start: map[curve.start]!, end: map[curve.end]!))
            }
            return result
        }
        var other = Node(.spline, name: uniqueName(node.name, kind: .spline))
        (other.origin, other.rotation, other.color, other.spline) = (node.origin, node.rotation, node.color, piece(spline.curves[cut...]))
        for i in other.spline!.handles.indices {
            other.spline!.handles[i].key = shortKey(8)
            other.spline!.handles[i].control1.key = shortKey(4)
            other.spline!.handles[i].joint.key = shortKey(4)
            other.spline!.handles[i].control2.key = shortKey(4)
        }
        edit(id) { $0.spline = piece(spline.curves[..<cut]) }
        add(other, parent: node.parent, at: siblings(of: id).firstIndex(of: id).map { $0 + 1 })
        return other.id
    }

    /// Une varias splines en la primera, en el orden dado.
    mutating func mergeSplines(_ ids: [NodeID]) -> NodeID? {
        let list = ids.filter { nodes[$0]?.spline != nil }
        guard let target = list.first, list.count > 1 else { return nil }
        for id in list.dropFirst() {
            let matrix = worldMatrix(target).inverse * worldMatrix(id), other = nodes[id]!.spline!
            edit(target) { node in
                let start = node.spline!.handles.count
                for var handle in other.handles {
                    for part in 0..<3 { handle[part] = matrix.point(handle[part]) }
                    handle.key = shortKey(8)
                    handle.control1.key = shortKey(4)
                    handle.joint.key = shortKey(4)
                    handle.control2.key = shortKey(4)
                    node.spline!.handles.append(handle)
                }
                node.spline!.curves.append(SplineCurve(start: start - 1, end: start))
                node.spline!.curves += other.curves.map { SplineCurve(start: $0.start + start, end: $0.end + start) }
            }
            remove(id)
        }
        return target
    }

    struct Problem: Identifiable {
        let id = UUID()
        var isError: Bool
        var text: String
        var node: NodeID?
    }

    /// Revisa lo que suele dar problemas al exportar o al animar.
    func problems() -> [Problem] {
        var result: [Problem] = []
        func add(_ error: Bool, _ text: String, _ node: NodeID? = nil) { result.append(Problem(isError: error, text: text, node: node)) }
        for texture in textures {
            if TextureStore.status(of: texture) == .missing { add(false, tr("La textura “\(texture.name)” no encuentra su archivo", "Texture “\(texture.name)” cannot find its file")) }
            let density = texture.uvSize / V2(Double(texture.width), Double(texture.frameHeight))
            if abs(density.x - density.y) > 1e-6 { add(false, tr("“\(texture.name)”: los píxeles no son cuadrados (tamaño UV)", "“\(texture.name)”: pixels are not square (UV size)")) }
        }
        var bones: [String: Int] = [:]
        for id in ordered {
            guard let node = nodes[id] else { continue }
            if node.kind == .group || node.kind == .armatureBone { bones[node.name, default: 0] += 1 }
            if let mesh = node.mesh {
                let flat = mesh.faces.filter { $0.count > 2 && mesh.areaNormal($0).length < 1e-9 }.count
                if flat > 0 { add(false, tr("“\(node.name)”: \(flat) caras sin área", "“\(node.name)”: \(flat) faces with no area"), id) }
                let crowded = mesh.edgeFaces.values.filter { $0.count > 2 }.count
                if crowded > 0 { add(false, tr("“\(node.name)”: \(crowded) aristas compartidas por más de dos caras", "“\(node.name)”: \(crowded) edges shared by more than two faces"), id) }
                let used = Set(mesh.faces.flatMap(\.vertices)), loose = mesh.points.count - used.count
                if loose > 0 { add(false, tr("“\(node.name)”: \(loose) vértices sueltos", "“\(node.name)”: \(loose) loose vertices"), id) }
                if let armature = armature(of: id) {
                    let weighted = Set(subtree(armature).compactMap { nodes[$0]?.bone }.flatMap(\.weights.keys))
                    let missing = mesh.keys.filter { !weighted.contains(Bone.weightKey(mesh: id, vertex: $0)) }.count
                    if missing > 0 { add(false, tr("“\(node.name)”: \(missing) vértices sin peso de hueso", "“\(node.name)”: \(missing) vertices without bone weight"), id) }
                }
            }
            if let ik = node.ik, !ik.target.isEmpty, ikChain(id).isEmpty { add(true, tr("“\(node.name)”: la cadena de cinemática inversa no es válida", "“\(node.name)”: the IK chain is not valid"), id) }
        }
        for (name, count) in bones.sorted(by: { $0.key < $1.key }) where count > 1 { add(false, tr("\(count) grupos o huesos se llaman “\(name)”: algunos motores los confunden", "\(count) groups or bones are named “\(name)”: some engines mix them up")) }
        for animation in animations {
            let lost = animation.animators.filter { $0.id != Animator.effectsID && !$0.keyframes.isEmpty && nodes[$0.id] == nil }
            if !lost.isEmpty { add(true, tr("“\(animation.name)” anima \(lost.count) huesos que no existen", "“\(animation.name)” animates \(lost.count) bones that don’t exist")) }
        }
        return result
    }
}

struct ValidatorView: View {
    @ObservedObject var editor: Editor
    let close: () -> Void

    var body: some View {
        let list = editor.project.problems()
        VStack(alignment: .leading) {
            Text(tr("Revisión del modelo", "Model check")).font(.headline)
            if list.isEmpty { ContentUnavailableView(tr("Todo en orden", "All good"), systemImage: "checkmark.seal") } else {
                List(list) { item in
                    HStack {
                        Image(systemName: item.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(item.isError ? .red : .orange)
                        Text(item.text)
                        Spacer()
                        if let id = item.node { Button(tr("Ver", "Show")) { editor.select(id); editor.focusSelection(); close() } }
                    }
                }
            }
            HStack { Spacer(); Button(tr("Listo", "Done"), action: close).keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 520, height: 340)
    }
}

extension Prompts {
    private static func projectFields(_ project: Project, isNew: Bool) -> [FormField] {
        [
            FormField(id: "name", title: tr("Nombre", "Name"), kind: .text, value: .string(isNew ? "" : project.name), placeholder: tr("Sin título", "Untitled")),
            FormField(id: "model_identifier", title: tl("dialog.project.geoname"), kind: .text, value: .string(project.extra["model_identifier"]?.string ?? ""), placeholder: tr("Opcional", "Optional")),
            FormField(id: "uv_mode", title: tl("dialog.project.default_uv_mode"), kind: .segmented([("face_uv", tr("Por cara", "Per face")), ("box_uv", "Box UV")]), value: .string(project.boxUV ? "box_uv" : "face_uv"),
                      detail: { $0["uv_mode"]?.string == "box_uv" ? tr("Las seis caras van juntas en una sola pieza de la textura.", "All six faces stay together in one piece of the texture.")
                          : tr("Cada cara se acomoda por separado en la textura.", "Each face is placed on the texture on its own.") }),
            FormField(id: "uv_size", title: tr("Tamaño UV", "UV size"), kind: .vector(labels: [tr("Ancho", "W"), tr("Alto", "H")], min: 1, max: 16384, presets: [16, 32, 64, 128, 256]),
                      value: JSON(V2(project.textureWidth, project.textureHeight))),
            FormField(id: "density", title: tr("Densidad de píxel", "Pixel density"), kind: .segmented([1, 2, 4, 8].map { (id: "\($0)", title: "\($0 * 16)×") }), value: .string("\(project.pixelDensity)"),
                      detail: { values in
                          let density = values["density"]?.string.flatMap(Double.init) ?? 1, size = values["uv_size"]?.doubles ?? [16, 16]
                          let pixels = size.map { JSON.format(($0 * density).rounded()) }.joined(separator: " × ")
                          return density == 1 ? tr("1 píxel por unidad: la textura completa mide \(pixels) píxeles.", "1 pixel per unit: the full texture is \(pixels) pixels.")
                              : tr("\(Int(density)) píxeles por unidad: la textura completa mide \(pixels) píxeles.", "\(Int(density)) pixels per unit: the full texture is \(pixels) pixels.")
                      }),
        ]
    }

    private static func applyProject(_ values: [String: JSON], to project: inout Project) {
        if let name = values["name"]?.string?.trimmingCharacters(in: .whitespaces), !name.isEmpty { project.name = name }
        let identifier = (values["model_identifier"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        project.extra["model_identifier"] = identifier.isEmpty && project.extra["model_identifier"] == nil ? nil : .string(identifier)
        if let size = values["uv_size"]?.doubles, size.count == 2 { (project.textureWidth, project.textureHeight) = (max(1, size[0]), max(1, size[1])) }
        if let density = values["density"]?.string.flatMap(Int.init) { project.pixelDensity = density }
        let boxUV = values["uv_mode"]?.string == "box_uv"
        guard boxUV != project.boxUV else { return }
        project.boxUV = boxUV
        // Si todos los cubos usaban el modo anterior, cambian con el proyecto.
        let cubes = project.ordered.filter { project[$0]?.cube != nil }
        guard !cubes.contains(where: { project[$0]!.cube!.boxUV == boxUV }) else { return }
        for id in cubes { project.edit(id) { $0.cube!.boxUV = boxUV; if boxUV { $0.cube!.applyBoxUV() } } }
    }

    static func projectProperties(_ editor: Editor) {
        form(editor, tr("Propiedades del proyecto", "Project properties"), symbol: "doc.badge.gearshape", projectFields(editor.project, isNew: false)) { project, _, values in applyProject(values, to: &project) }
    }

    /// Datos de un modelo nuevo. Recuerda los últimos, así Intro alcanza para repetirlos.
    static func newModel(_ editor: Editor, onCancel: @escaping () -> Void = {}, _ create: @escaping (Project) -> Void) {
        let textured = FormField(id: "texture", title: tr("Empezar con una textura lisa", "Start with a plain texture"), kind: .toggle, value: false)
        ask(editor, tr("Nuevo modelo", "New model"), message: tr("Se puede cambiar después en Archivo → Propiedades del proyecto.", "You can change this later in File → Project properties."), symbol: "cube.fill",
            projectFields(Project(), isNew: true) + [textured], confirm: tr("Crear", "Create"), remember: "new_model", onCancel: onCancel) { create(newProject($0)) }
    }

    static func newProject(_ values: [String: JSON]) -> Project {
        var project = Project()
        applyProject(values, to: &project)
        if values["texture"]?.bool == true {
            let density = Double(project.pixelDensity)
            var texture = Texture(name: "\(tr("textura", "texture")).png", bitmap: Bitmap(width: Int(clamp((project.textureWidth * density).rounded(), 1, 16384)), height: Int(clamp((project.textureHeight * density).rounded(), 1, 16384)), fill: Texture.plainColor))
            (texture.uvWidth, texture.uvHeight) = (project.textureWidth, project.textureHeight)
            project.textures = [texture]
        }
        return project
    }

    /// Tamaño y tipo de un cubo nuevo, con vista previa en el visor.
    static func addCube(_ editor: Editor) {
        let parent = ModelCommands.insertionParent(editor), side = max(0.01, Settings.shared.double("default_cube_size"))
        form(editor, tr("Agregar cubo", "Add cube"), symbol: "cube.fill", [
            FormField(id: "size", title: tr("Tamaño", "Size"), kind: .vector(labels: ["X", "Y", "Z"], min: 0.01, max: 4096, presets: [1, 2, 4, 8, 16, 32]), value: JSON(V3(side, side, side))),
            FormField(id: "type", title: tr("Tipo", "Type"), kind: .segmented([("cube", tr("Cubo", "Cube")), ("mesh", tr("Malla", "Mesh"))]), value: "cube",
                      detail: { $0["type"]?.string == "mesh" ? tr("Se pueden mover sus vértices, aristas y caras por separado.", "Its vertices, edges and faces can be moved separately.")
                          : tr("Un bloque clásico: se mueve, gira y agranda entero o por sus lados. Se puede convertir en malla cuando quieras.", "A classic block: move, rotate and resize it as a whole or by its sides. You can convert it to a mesh at any time.") }),
        ], confirm: tr("Agregar", "Add"), remember: "add_cube", preview: .nodes) { project, selection, values in
            let size = values["size"]?.doubles ?? [side, side, side]
            ModelCommands.insertCube(&project, &selection, size: V3(size[0], size[1], size[2]), asMesh: values["type"]?.string == "mesh", parent: parent)
        }
    }

    static func selectBy(_ editor: Editor) {
        let kinds = [(id: "", title: tr("Cualquiera", "Any"))] + NodeKind.allCases.map { (id: $0.rawValue, title: $0.title) }
        let colors = [(id: "", title: tr("Cualquiera", "Any"))] + MarkerColor.all.enumerated().map { (id: "\($0)", title: tl("cube.color.\($1.id)")) }
        form(editor, Actions.title("select_window"), [
            FormField(id: "name", title: tr("El nombre contiene", "Name contains"), kind: .text, value: ""), FormField(id: "kind", title: tr("Tipo", "Type"), kind: .choice(kinds), value: ""),
            FormField(id: "color", title: tr("Color", "Color"), kind: .choice(colors), value: ""), FormField(id: "within", title: tr("Solo dentro de la selección", "Only within the selection"), kind: .toggle, value: false),
            FormField(id: "chance", title: tr("Elegir al azar (%)", "Random pick (%)"), kind: .slider(min: 1, max: 100), value: 100),
        ], confirm: tr("Seleccionar", "Select")) { project, selection, values in
            let name = values["name"]?.string ?? "", pool = values["within"]?.bool == true ? selection.nodes.flatMap(project.subtree) : project.ordered
            selection.nodes = pool.filter { id in
                guard let node = project[id] else { return false }
                return (name.isEmpty || node.name.localizedCaseInsensitiveContains(name)) && (values["kind"]?.string.map { $0.isEmpty || $0 == node.kind.rawValue } ?? true)
                    && (values["color"]?.string.map { $0.isEmpty || $0 == "\(((node.color % 10) + 10) % 10)" } ?? true) && Double.random(in: 0..<100) < values["chance"]?.double ?? 100
            }
            selection.mesh = [:]
        }
    }

    static func setWeights(_ editor: Editor) {
        guard let armature = editor.editedMeshes.compactMap({ editor.project.armature(of: $0) }).first else { return }
        let bones = editor.project.subtree(armature).compactMap { editor.project[$0] }.filter { $0.bone != nil }
        guard !bones.isEmpty else { return }
        form(editor, Actions.title("set_vertex_weights"), [
            FormField(id: "bone", title: tr("Hueso", "Bone"), kind: .choice(bones.map { (id: $0.id, title: $0.name) }), value: .string(bones[0].id)),
            FormField(id: "weight", title: tr("Peso", "Weight"), kind: .slider(min: 0, max: 1), value: 1),
            FormField(id: "only", title: tr("Quitar los demás huesos", "Remove other bones"), kind: .toggle, value: false),
        ]) { project, selection, values in
            for mesh in editor.editedMeshes {
                guard let part = selection.mesh[mesh], let shape = project[mesh]?.mesh else { continue }
                let keys = shape.affectedVertices(part).map { Bone.weightKey(mesh: mesh, vertex: shape.keys[$0]) }
                for bone in bones where bone.id == values["bone"]?.string || values["only"]?.bool == true {
                    let weight = bone.id == values["bone"]?.string ? values["weight"]?.double ?? 1 : 0
                    project.edit(bone.id) { node in for key in keys { node.bone!.weights[key] = weight > 0 ? roundTo(weight, 4) : nil } }
                }
            }
        }
    }

    static func pbrMap(_ editor: Editor) {
        guard let source = editor.activeTexture else { return }
        form(editor, Actions.title("generate_pbr_map"), message: tr("Crea un mapa a partir del brillo de la textura.", "Creates a map from the texture’s brightness."), [
            FormField(id: "kind", title: tr("Mapa", "Map"), kind: .choice([("normal", tr("Normales", "Normals")), ("height", tr("Altura", "Height")), ("mer", tr("Metal, emisión y rugosidad", "Metal, emissive, roughness"))]), value: "normal"),
            FormField(id: "strength", title: tr("Intensidad", "Strength"), kind: .slider(min: 0.1, max: 10), value: 2, isVisible: { $0["kind"]?.string == "normal" }),
            FormField(id: "metal", title: tr("Metal", "Metalness"), kind: .slider(min: 0, max: 255), value: 0, isVisible: { $0["kind"]?.string == "mer" }),
            FormField(id: "emissive", title: tr("Emisión", "Emissive"), kind: .slider(min: 0, max: 255), value: 0, isVisible: { $0["kind"]?.string == "mer" }),
            FormField(id: "invert", title: tr("Lo claro es más liso", "Bright areas are smoother"), kind: .toggle, value: true, isVisible: { $0["kind"]?.string == "mer" }),
        ], confirm: tr("Crear", "Create")) { project, selection, values in
            guard let index = project.textureIndex(source.id) else { return }
            let kind = values["kind"]?.string ?? "normal", stem = (source.name as NSString).deletingPathExtension
            if project.textures[index].group.isEmpty {
                var group = TextureGroup()
                (group.name, group.isMaterial) = (stem, true)
                project.textureGroups.append(group)
                project.textures[index].group = group.id
            }
            var image = source.bitmap
            if kind == "normal" { image = ImageOps.normalMap(from: source.bitmap, strength: values["strength"]?.double ?? 2) } else {
                image.transform { _, _, p in
                    let light = p.luminance
                    if kind == "height" { return Pixel(light, light, light, 255) }
                    return Pixel(UInt8(values["metal"]?.double ?? 0), UInt8(values["emissive"]?.double ?? 0), values["invert"]?.bool == true ? 255 - light : light, 255)
                }
            }
            var map = Texture(name: "\(stem)_\(kind).png", bitmap: image)
            map.pbrChannel = Texture.PBRChannel(rawValue: kind) ?? .normal
            (map.uvWidth, map.uvHeight, map.group) = (source.uvWidth, source.uvHeight, project.textures[index].group)
            project.textures.append(map)
            selection.texture = map.id
        }
    }
}

// MARK: - Registro

extension Actions {
    static func registerMore() {
        let ready: (Editor) -> Bool = { $0.mode == .animate && $0.document.activeAnimation != nil }
        let chosen: (Editor) -> Bool = { $0.mode == .animate && !$0.selection.keyframes.isEmpty }

        // Proyecto y vista
        add("project_window", "file", "doc.badge.gearshape", title: ("Propiedades del proyecto…", "Project properties…")) { Prompts.projectProperties($0) }
        add("duplicate_project", "file", title: ("Duplicar en otra pestaña", "Duplicate in another tab")) { editor in
            let copy = Document(project: editor.project)
            copy.perform(title("duplicate_project")) { _, _ in }
            AppDelegate.shared.open(copy)
        }
        add("open_model_folder", "file", "folder", enabled: { $0.document.url != nil }) { if let url = $0.document.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        add("validator_window", "file", "checkmark.seal", title: ("Revisar el modelo…", "Check the model…")) { editor in SheetPresenter.show(editor) { ValidatorView(editor: editor, close: $0) } }
        add("reference_image_from_clipboard", "file", enabled: { _ in NSPasteboard.general.data(forType: .png) != nil || NSPasteboard.general.data(forType: .tiff) != nil }) { editor in
            guard let data = NSPasteboard.general.data(forType: .png) ?? NSPasteboard.general.data(forType: .tiff), let bitmap = Bitmap(data: data) else { return }
            editor.document.perform(title("reference_image_from_clipboard")) { project, _ in
                var item = ReferenceImage()
                let scale = 400 / Double(max(bitmap.width, bitmap.height))
                item.size = V2(Double(bitmap.width) * scale, Double(bitmap.height) * scale)
                (item.source, item.opacity) = (bitmap.dataURL, 0.6)
                project.references.append(item)
            }
        }
        add("toggle_all_reference_images", "view", enabled: { !$0.project.references.isEmpty }, checked: { $0.project.references.contains(where: \.visible) }) { editor in
            let show = !editor.project.references.contains(where: \.visible)
            editor.document.perform(title("toggle_all_reference_images")) { project, _ in for i in project.references.indices { project.references[i].visible = show } }
        }

        // Elementos
        add("select_window", "edit", "line.3.horizontal.decrease.circle", keys: [KeyCombo("f", .command)], enabled: { $0.mode != .paint }) { Prompts.selectBy($0) }
        add("unlock_everything", "model", "lock.open") { editor in
            editor.document.perform(title("unlock_everything")) { project, _ in for id in project.ordered where project[id]!.locked { project.edit(id) { $0.locked = false } } }
        }
        for (id, open) in [("collapse_groups", false), ("unfold_groups", true)] {
            add(id, "model") { editor in editor.document.update { project, _ in for id in project.ordered where project[id]!.kind.canHaveChildren { project.edit(id) { $0.isOpen = open } } } }
        }
        add("set_vertex_weights", "mesh", enabled: { editor in hasMeshPart(editor) && editor.editedMeshes.contains { editor.project.armature(of: $0) != nil } }) { Prompts.setWeights($0) }
        add("split_spline", "mesh", enabled: { editor in editor.editedSplines.contains { editor.selection.spline[$0]?.isEmpty == false } }) { editor in
            editor.document.perform(title("split_spline")) { project, selection in
                for id in editor.editedSplines { if let handle = selection.spline[id]?.first?.handle, let new = project.splitSpline(id, at: handle) { selection.nodes.append(new) } }
                selection.spline = [:]
            }
        }
        add("merge_splines", "mesh", enabled: { editor in canModel(editor) && editor.selectedNodes.filter { $0.spline != nil }.count > 1 }) { editor in
            editor.document.perform(title("merge_splines")) { project, selection in if let id = project.mergeSplines(selection.nodes) { selection.nodes = [id] } }
        }

        // Animación
        add("merge_animation", "animation", enabled: { ready($0) && $0.project.animations.count > 1 }) { AnimationOps.merge($0) }
        add("retarget_animators", "animation", enabled: ready) { AnimationOps.retarget($0) }
        add("copy_animation_pose", "animation", "figure.walk", enabled: ready) { AnimationOps.copyPose($0) }
        add("save_animation_preset", "animation", enabled: { ready($0) && $0.selection.animator != nil }) { AnimationOps.savePreset($0) }
        add("apply_animation_preset", "animation", enabled: { ready($0) && $0.selection.animator != nil }) { AnimationOps.applyPreset($0) }
        add("animation_onion_skin", "animation", "square.stack.3d.forward.dottedline", enabled: inAnimate, checked: { $0.animationOnion }) { $0.animationOnion.toggle() }
        add("mirror_animating", "animation", "square.split.2x1", enabled: inAnimate, checked: { $0.mirrorAnimating }) { $0.mirrorAnimating.toggle() }
        add("looped_animation_playback", "animation", "repeat", enabled: inAnimate, checked: { $0.loopsPlayback }) { $0.loopsPlayback.toggle() }
        add("keyframe_column_create", "animation", enabled: ready) { AnimationOps.createColumn($0) }
        add("keyframe_column_select", "animation", enabled: ready) { editor in AnimationOps.selectKeyframes(editor) { abs($0.time - editor.document.time) < 1e-3 } }
        add("keyframe_select_before_playhead", "animation", title: ("Seleccionar keyframes anteriores", "Select keyframes before playhead"), enabled: ready) { editor in AnimationOps.selectKeyframes(editor) { $0.time < editor.document.time - 1e-4 } }
        add("keyframe_select_after_playhead", "animation", title: ("Seleccionar keyframes posteriores", "Select keyframes after playhead"), enabled: ready) { editor in AnimationOps.selectKeyframes(editor) { $0.time > editor.document.time + 1e-4 } }
        add("reset_keyframe_handles", "animation", enabled: chosen) { editor in
            AnimationOps.editKeyframes(editor, title("reset_keyframe_handles")) { ($0.leftTime, $0.rightTime, $0.leftValue, $0.rightValue) = (V3(repeating: -0.1), V3(repeating: 0.1), .zero, .zero) }
        }
        let graph: (Editor) -> Bool = { chosen($0) && $0.showsGraph }
        add("move_graph_keyframes_up", "animation", keys: [KeyCombo("up"), KeyCombo("up", .shift)], title: ("Subir valores", "Move values up"), enabled: graph) { AnimationOps.nudgeValues($0, 1) }
        add("move_graph_keyframes_down", "animation", keys: [KeyCombo("down"), KeyCombo("down", .shift)], title: ("Bajar valores", "Move values down"), enabled: graph) { AnimationOps.nudgeValues($0, -1) }
        add("select_effect_animator", "animation", "speaker.wave.2", enabled: ready) { editor in editor.document.select { $0.animator = Animator.effectsID } }
        for (id, isStart) in [("set_timeline_range_start", true), ("set_timeline_range_end", false)] {
            add(id, "animation", enabled: ready) { editor in
                let time = editor.document.time, length = editor.document.activeAnimation?.length ?? 1, old = editor.playRange ?? 0...max(length, 0.01)
                editor.playRange = isStart ? min(time, old.upperBound)...max(old.upperBound, time + 0.01) : min(old.lowerBound, max(0, time - 0.01))...max(time, 0.01)
            }
        }
        add("disable_timeline_range", "animation", enabled: { $0.playRange != nil }) { $0.playRange = nil }

        // Capas
        let layered: (Editor) -> Bool = { $0.activeTexture?.activeLayer != nil }
        add("import_layer", "layers", "square.and.arrow.down", enabled: hasTexture) { editor in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url), let bitmap = Bitmap(data: data) else { return }
            editor.editTexture(title("import_layer")) { texture in
                texture.enableLayers()
                let layer = Layer(name: url.deletingPathExtension().lastPathComponent, bitmap: bitmap)
                texture.layers.append(layer)
                texture.selectedLayer = layer.id
                texture.composite()
            }
        }
        add("create_layer_group", "layers", "folder.badge.plus", enabled: layered) { editor in
            editor.editTexture(title("create_layer_group")) { texture in
                guard let index = texture.activeLayer else { return }
                var group = Layer(name: tr("grupo", "group"), bitmap: Bitmap(width: 1, height: 1))
                (group.isGroup, group.parent) = (true, texture.layers[index].parent)
                texture.layers[index].parent = group.id
                texture.layers.insert(group, at: index + 1)
            }
        }
        add("resolve_layer_group", "layers", enabled: { $0.activeTexture.flatMap { t in t.activeLayer.map { !t.layers[$0].parent.isEmpty } } ?? false }) { editor in
            editor.editTexture(title("resolve_layer_group")) { texture in
                guard let index = texture.activeLayer, let group = texture.layers.first(where: { $0.id == texture.layers[index].parent }) else { return }
                for i in texture.layers.indices where texture.layers[i].parent == group.id { texture.layers[i].parent = group.parent }
                texture.layers.removeAll { $0.id == group.id }
                texture.composite()
            }
        }
        add("layer_to_texture_size", "layers", enabled: layered) { editor in
            editor.editTexture(title("layer_to_texture_size")) { texture in
                guard let i = texture.activeLayer else { return }
                texture.layers[i].bitmap = texture.layers[i].bitmap.canvas(width: texture.width, height: texture.height, offsetX: texture.layers[i].x, offsetY: texture.layers[i].y)
                (texture.layers[i].x, texture.layers[i].y) = (0, 0)
            }
        }
        add("crop_layer_to_selection", "layers", "crop", enabled: { layered($0) && $0.mask != nil }) { editor in
            guard let area = editor.mask?.bounds else { return }
            editor.editTexture(title("crop_layer_to_selection")) { texture in
                guard let i = texture.activeLayer else { return }
                texture.layers[i].bitmap = texture.layers[i].bitmap.cropped(to: PixelRect(x: area.x - texture.layers[i].x, y: area.y - texture.layers[i].y, width: area.width, height: area.height))
                (texture.layers[i].x, texture.layers[i].y) = (area.x, area.y)
                texture.composite()
            }
        }
        add("split_alpha_into_layer", "layers", enabled: hasTexture) { editor in
            editor.editTexture(title("split_alpha_into_layer")) { texture in
                texture.enableLayers()
                guard let i = texture.activeLayer else { return }
                let source = texture.layers[i]
                var alpha = source, solid = source.bitmap
                (alpha.id, alpha.name, alpha.blend) = (newUUID(), source.name + " alfa", .alphaMask)
                alpha.bitmap.transform { _, _, p in Pixel(p.w, p.w, p.w, 255) }
                solid.transform { _, _, p in Pixel(p.x, p.y, p.z, 255) }
                texture.layers[i].bitmap = solid
                texture.layers.insert(alpha, at: i + 1)
                texture.composite()
            }
        }

        // Texturas
        add("create_texture_group", "texture", "rectangle.stack.badge.plus", enabled: hasTexture) { editor in
            editor.document.perform(title("create_texture_group"), .textures) { project, selection in
                var group = TextureGroup()
                group.name = tr("Grupo", "Group") + " \(project.textureGroups.count + 1)"
                project.textureGroups.append(group)
                if let i = project.textureIndex(selection.texture) { project.textures[i].group = group.id }
            }
        }
        add("generate_pbr_map", "texture", enabled: hasTexture) { Prompts.pbrMap($0) }
        add("animated_textures", "texture", "play.square", enabled: { $0.project.textures.contains { $0.frameCount > 1 } }, checked: { $0.playsTextures }) { $0.playsTextures.toggle() }
        add("append_to_template", "texture", enabled: { hasTexture($0) && hasNodes($0) }) { editor in
            guard let texture = editor.activeTexture else { return }
            let nodes = editor.document.selectedElements.filter { editor.project[$0].map { $0.cube != nil || $0.mesh != nil } ?? false }
            editor.document.perform(title("append_to_template"), .all) { project, _ in
                let old = project
                for id in nodes { project.edit(id) { node in
                    if node.cube != nil { for i in 0..<6 where node.cube!.faces[i].texture != .none { node.cube!.faces[i].texture = .id(texture.id) } }
                    if node.mesh != nil { for i in node.mesh!.faces.indices where node.mesh!.faces[i].texture != .none { node.mesh!.faces[i].texture = .id(texture.id) } }
                } }
                let faces = UVTools.allFaces(project, nodes)
                UVTools.autoUV(&project, UVTools.allFaces(project, nodes.filter { project[$0]?.cube != nil }), clampToTexture: false)
                let meshes = UVTools.allFaces(project, nodes.filter { project[$0]?.mesh != nil })
                if !meshes.isEmpty { UVTools.unwrap(&project, meshes, method: .smart(angleLimit: 50), pack: false) }
                var options = UVTools.PackOptions()
                options.avoidUnselected = true
                guard UVTools.pack(&project, faces, options: options).fits else {
                    project = old
                    editor.status(tr("No queda lugar en la textura: agrándala primero", "No room left in the texture: enlarge it first"))
                    return
                }
                TextureTemplate.transfer(from: old, to: &project, texture: texture.id, nodes: nodes, clears: false)
            }
        }

        // UV
        let hasUV: (Editor) -> Bool = { $0.mode == .edit && !$0.uvFaces.isEmpty }
        func faces(_ id: String, _ symbol: String? = nil, _ body: @escaping (inout Project, UVFaceID, Editor) -> Void) {
            add(id, "uv", symbol, enabled: hasUV) { editor in
                let targets = editor.uvTargetFaces
                editor.document.perform(title(id)) { project, _ in for face in targets { body(&project, face, editor) } }
            }
        }
        func setTexture(_ project: inout Project, _ face: UVFaceID, _ reference: TextureRef) {
            project.edit(face.node) { node in
                if node.cube != nil { node.cube!.faces[face.face].texture = reference }
                if node.mesh != nil { node.mesh!.faces[face.face].texture = reference }
                if node.billboard != nil { node.billboard!.face.texture = reference }
            }
        }
        faces("uv_transparent", "eye.slash") { project, face, _ in setTexture(&project, face, .none) }
        faces("uv_reset", "arrow.uturn.backward") { project, face, _ in setTexture(&project, face, .unset) }
        add("uv_apply_all", "uv", enabled: { $0.mode == .edit && $0.activeNode?.cube?.boxUV == false && $0.activeUVFace != nil }) { editor in
            guard let source = editor.activeUVFace, let face = editor.project[source.node]?.cube?.faces[source.face] else { return }
            editor.document.perform(title("uv_apply_all")) { project, _ in project.edit(source.node) { $0.cube!.faces = Array(repeating: face, count: 6) } }
        }
        for (id, step) in [("uv_cycle", 1), ("uv_cycle_invert", -1)] {
            // Pasa la textura de cada cara lateral a la siguiente.
            add(id, "uv", enabled: { $0.mode == .edit && $0.activeNode?.cube?.boxUV == false }) { editor in
                let ring: [Side] = [.north, .east, .south, .west]
                editor.document.perform(title(id)) { project, selection in
                    for node in selection.nodes where project[node]?.cube != nil { project.edit(node) { item in
                        let old = item.cube!
                        for i in 0..<4 { item.cube![ring[(i + step + 4) % 4]] = old[ring[i]] }
                    } }
                }
            }
        }
        add("move_texture_with_uv", "uv", "photo.on.rectangle.angled", enabled: inEdit, checked: { $0.movesTextureWithUV }) { $0.movesTextureWithUV.toggle() }
        add("weight_brush_xray", "mesh", enabled: { $0.tool == .weight }, checked: { $0.weightXray }) { $0.weightXray.toggle() }
    }
}
