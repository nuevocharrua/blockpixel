import AppKit

/// Una orden de la aplicación: aparece en los menús, tiene atajo configurable y se puede buscar.
struct Action {
    let id: String
    let category: String
    let title: () -> String
    var symbol: String?
    var enabled: (Editor) -> Bool = { _ in true }
    var checked: ((Editor) -> Bool)?
    let run: (Editor) -> Void
}

enum Actions {
    nonisolated(unsafe) private(set) static var all: [Action] = []
    nonisolated(unsafe) private(set) static var byID: [String: Action] = [:]

    static func run(_ id: String, _ editor: Editor) {
        guard let action = byID[id], !editor.isPrompting else { NSSound.beep(); return }
        guard action.enabled(editor) else { if !explain(action, editor) { NSSound.beep() }; return }
        action.run(editor)
    }

    private static func explain(_ action: Action, _ editor: Editor) -> Bool {
        guard action.category == "mesh", editor.mode == .edit, !hasPart(editor) else { return false }
        let name = action.title().replacingOccurrences(of: "…", with: "")
        editor.status(editor.meshMode == .object ? tr("\(name): primero pasa a Vértice, Arista o Cara y elige una parte", "\(name): switch to Vertex, Edge or Face first, and pick a part")
            : tr("\(name): primero elige una parte del modelo", "\(name): pick a part of the model first"))
        return true
    }

    static func title(_ id: String) -> String { byID[id]?.title() ?? id }

    /// Atajo para mostrar en botones y ayudas.
    static func hint(_ id: String) -> String {
        guard let combo = Shortcuts.shared[id].first else { return title(id) }
        return "\(title(id))  \(combo.display)"
    }

    /// Ejecuta la acción del atajo. Si varias lo comparten gana la primera disponible.
    static func handle(_ event: NSEvent, _ editor: Editor) -> Bool {
        guard !editor.isPrompting, let combo = KeyCombo(event: event) else { return false }
        for action in all where Shortcuts.shared[action.id].contains(combo) && action.enabled(editor) {
            action.run(editor)
            return true
        }
        // Una orden de malla sin nada elegido explica qué le falta, en lugar de solo sonar.
        if let action = all.first(where: { $0.category == "mesh" && Shortcuts.shared[$0.id].contains(combo) }), explain(action, editor) { return true }
        return false
    }

    static func register() {
        guard all.isEmpty else { return }
        registerFile()
        registerEdit()
        registerModel()
        registerMesh()
        registerTexture()
        registerUV()
        registerAnimation()
        registerView()
        registerTools()
        registerMore()
        for i in all.indices { if let symbol = Symbols.byAction[all[i].id] { all[i].symbol = symbol } }
        byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }

    /// Registra una acción. Sin `title` usa el nombre que tiene en Blockbench.
    static func add(_ id: String, _ category: String, _ symbol: String? = nil, keys: [KeyCombo] = [], title: (Phrase, Phrase)? = nil,
                    enabled: @escaping (Editor) -> Bool = { _ in true }, checked: ((Editor) -> Bool)? = nil, run: @escaping (Editor) -> Void) {
        let name: () -> String = title.map { pair in { tr(pair.0, pair.1) } } ?? { tl("action.\(id)").replacingOccurrences(of: "...", with: "…") }
        all.append(Action(id: id, category: category, title: name, symbol: symbol, enabled: enabled, checked: checked, run: run))
        Shortcuts.shared.register(id, keys)
    }

    /// Registra una acción ya armada, con un título que depende de otra cosa.
    static func append(_ action: Action, keys: [KeyCombo]) {
        all.append(action)
        Shortcuts.shared.register(action.id, keys)
    }

    /// Interruptor ligado a un setting.
    static func toggle(_ id: String, _ category: String, setting: String, keys: [KeyCombo] = [], enabled: @escaping (Editor) -> Bool = { _ in true }) {
        all.append(Action(id: id, category: category, title: { tl("settings.\(setting)") }, enabled: enabled,
                          checked: { _ in Settings.shared.bool(setting) }, run: { _ in Settings.shared.toggle(setting) }))
        Shortcuts.shared.register(id, keys)
    }

    // MARK: Condiciones

    static func inEdit(_ editor: Editor) -> Bool { editor.mode == .edit }
    static func inPaint(_ editor: Editor) -> Bool { editor.mode == .paint }
    static func inAnimate(_ editor: Editor) -> Bool { editor.mode == .animate }
    static func hasNodes(_ editor: Editor) -> Bool { !editor.selection.nodes.isEmpty }
    static func canModel(_ editor: Editor) -> Bool { editor.mode == .edit && !editor.selection.nodes.isEmpty }
    static func hasTexture(_ editor: Editor) -> Bool { editor.activeTexture != nil }
    static func hasMeshPart(_ editor: Editor) -> Bool { editor.editedMeshes.contains { !(editor.selection.mesh[$0]?.isEmpty ?? true) } }
    /// Partes de malla, o lados de un cubo que se convertirá al usarlos.
    static func hasPart(_ editor: Editor) -> Bool { hasMeshPart(editor) || !editor.editedCubes.isEmpty }
    static func hasSurface(_ editor: Editor) -> Bool { hasFaces(editor) || !editor.editedCubes.isEmpty }
    static func hasFaces(_ editor: Editor) -> Bool {
        editor.editedMeshes.contains { id in
            guard let part = editor.selection.mesh[id], let mesh = editor.project.editMesh(id) else { return false }
            return !part.faces.isEmpty || !mesh.completed(part.vertices).faces.isEmpty
        }
    }

    // MARK: Archivo

    private static func registerFile() {
        add("new_project", "file", "doc.badge.plus", keys: [KeyCombo("n", .command)], title: ("Nuevo modelo…", "New model…")) { _ in AppDelegate.shared.newDocument() }
        add("open_model", "file", "folder", keys: [KeyCombo("o", .command)], title: ("Abrir…", "Open…")) { FileFlow.openPanel($0) }
        add("save_project", "file", "square.and.arrow.down", keys: [KeyCombo("s", .command)], title: ("Guardar", "Save")) { FileFlow.save($0) }
        add("save_project_as", "file", keys: [KeyCombo("s", [.command, .shift])], title: ("Guardar como…", "Save as…")) { FileFlow.saveAs($0) }
        add("save_project_incremental", "file", keys: [KeyCombo("s", [.shift, .option])]) { FileFlow.saveIncremental($0) }
        // ⌘E es lo natural en macOS y ⌃E lo que se pidió: funcionan los dos.
        add("export", "file", "square.and.arrow.up", keys: [KeyCombo("e", .command), KeyCombo("e", .control)], title: ("Exportar…", "Export…")) { FileFlow.export($0) }
        add("export_again", "file", keys: [KeyCombo("e", [.command, .option])], title: ("Exportar de nuevo sin preguntar", "Export again without asking"),
            enabled: { FileFlow.lastExport($0) != nil }) { FileFlow.exportAgain($0) }
        add("import_project", "file", "square.and.arrow.down.on.square", title: ("Importar modelo u OBJ…", "Import model or OBJ…")) { FileFlow.importPanel($0) }
        add("add_reference_image", "file", "photo.on.rectangle") { FileFlow.addReference($0) }
        add("close_project", "file", keys: [KeyCombo("w", .command)], title: ("Cerrar", "Close")) { $0.window?.performClose(nil) }
        add("view_backups", "file", "clock.arrow.circlepath") { _ in FileFlow.showBackups() }
        add("screenshot_model", "file", "camera", keys: [KeyCombo("p", .command)]) { FileFlow.screenshot($0) }
        add("record_model_gif", "file", "record.circle") { FileFlow.recordGIF($0) }
        add("settings_window", "file", "gearshape", keys: [KeyCombo(",", .command)], title: ("Ajustes…", "Settings…")) { _ in SettingsWindow.show() }
        add("keybindings_window", "file", "keyboard", title: ("Atajos de teclado…", "Keyboard shortcuts…")) { _ in SettingsWindow.show(tab: .shortcuts) }
        add("action_control", "file", "magnifyingglass", keys: [KeyCombo("p", [.command, .shift])], title: ("Buscar acción…", "Find action…")) { CommandPalette.show($0) }
    }

    // MARK: Edición

    private static func registerEdit() {
        add("undo", "edit", "arrow.uturn.backward", keys: [KeyCombo("z", .command)], enabled: { $0.document.canUndo || $0.document.isEditing || TextEditing.isActive }) { editor in
            if !TextEditing.hasUndo || !TextEditing.send("undo:") { editor.document.undo() }
        }
        add("redo", "edit", "arrow.uturn.forward", keys: [KeyCombo("z", [.command, .shift]), KeyCombo("y", .command)],
            enabled: { $0.document.canRedo || TextEditing.isActive }) { editor in if !TextEditing.send("redo:") { editor.document.redo() } }
        add("edit_history", "edit", "clock") { HistoryWindow.show($0) }
        add("cut", "edit", "scissors", keys: [KeyCombo("x", .command)]) { editor in if !TextEditing.send("cut:") { Clipboard.copy(editor); deleteSelection(editor) } }
        add("copy", "edit", "doc.on.doc", keys: [KeyCombo("c", .command)]) { editor in if !TextEditing.send("copy:") { Clipboard.copy(editor) } }
        add("paste", "edit", "doc.on.clipboard", keys: [KeyCombo("v", .command)]) { editor in if !TextEditing.send("paste:") { Clipboard.paste(editor) } }
        add("duplicate", "edit", "plus.square.on.square", keys: [KeyCombo("d", .command)], enabled: { canModel($0) || (inPaint($0) && $0.mask != nil) }) { editor in
            if editor.mode == .paint { PixelCommands.duplicate(editor); return }
            editor.document.perform(title("duplicate")) { project, selection in selection.nodes = project.duplicate(editor.document.topSelection) }
        }
        add("delete", "edit", "trash", keys: [KeyCombo("delete"), KeyCombo("backspace")]) { deleteSelection($0) }
        add("rename", "edit", "pencil", keys: [KeyCombo("f2")], enabled: hasNodes) { Prompts.rename($0) }
        add("select_all", "edit", keys: [KeyCombo("a", .command)]) { editor in if !TextEditing.send("selectAll:") { editor.selectAll() } }
        add("unselect_all", "edit", keys: [KeyCombo("a", [.command, .shift])]) { $0.selectNone() }
        add("invert_selection", "edit", keys: [KeyCombo("i", .command)]) { $0.invertSelection() }
        add("find_replace", "edit", "text.magnifyingglass") { Prompts.findReplace($0) }
        for (mode, key) in zip(Mode.allCases, ["1", "2", "3"]) {
            all.append(Action(id: "mode_\(mode.rawValue)", category: "edit", title: { tr("Modo ", "Mode: ") + mode.title }, symbol: mode.symbol,
                              checked: { $0.mode == mode }, run: { $0.document.mode = mode }))
            Shortcuts.shared.register("mode_\(mode.rawValue)", [KeyCombo(key, .command)])
        }
    }

    static func deleteSelection(_ editor: Editor) {
        let name = title("delete")
        if editor.mode == .paint {
            guard let mask = editor.mask else { return }
            if let piece = editor.floatingPixels {
                // Lo que estaba debajo de la pieza vuelve a verse.
                editor.document.begin(name)
                editor.document.update(.textures) { project, _ in
                    guard let index = project.textureIndex(piece.texture) else { return }
                    piece.remove(from: &project.textures[index])
                    project.textures[index].isSaved = false
                }
                editor.setMask(nil)
                editor.document.commit()
                return
            }
            editor.editTexture(name) { $0.adjust(mask: mask) { _, _, _ in .clear } }
            return
        }
        if editor.mode == .animate { AnimationOps.deleteKeyframes(editor); return }
        // Desde la lista de elementos se borra el elemento; en el visor, lo que esté elegido.
        let fromList = editor.window?.firstResponder is NSOutlineView
        if !fromList, !editor.editedCubes.isEmpty || hasMeshPart(editor) {
            let parts = Dictionary(uniqueKeysWithValues: editor.editedMeshes.map { ($0, editor.chosenPart($0)) }), cubes = editor.editedCubes
            let before = editor.project
            editor.document.perform(name) { project, selection in
                // A un cubo se le quita la cara sin convertirlo; se puede volver a mostrar desde Caras.
                for id in cubes {
                    project.edit(id) { node in for side in selection.sides[id] ?? [] { node.cube![side].texture = .none } }
                    if project[id]!.cube!.faces.allSatisfy({ $0.texture == .none }) { project.remove(id); selection.nodes.removeAll { $0 == id } }
                }
                selection.sides = [:]
                Editor.meshed(&project, &selection)
                for (id, part) in parts where !part.isEmpty {
                    project.edit(id) { $0.mesh!.delete(part) }
                    if project[id]!.mesh!.faces.isEmpty { project.remove(id); selection.nodes.removeAll { $0 == id } }
                }
                selection.mesh = [:]
            }
            editor.announceConversion(from: before)
            return
        }
        if let id = editor.editedSplines.first(where: { !(editor.selection.spline[$0]?.isEmpty ?? true) }) {
            editor.document.perform(name) { project, selection in
                project.edit(id) { $0.spline!.removeHandles(Set(selection.spline[id]!.map(\.handle))) }
                selection.spline = [:]
            }
            return
        }
        if !fromList, editor.awaitsPart {
            editor.status(tr("Elige una parte para borrarla, o pasa a Objeto para borrar el elemento entero", "Pick a part to delete it, or switch to Object to delete the whole element"))
            return
        }
        guard !editor.selection.nodes.isEmpty else { return }
        editor.document.perform(name) { project, selection in
            for id in selection.nodes { project.remove(id) }
            selection.nodes = []
        }
    }

    // MARK: Modelo

    private static func registerModel() {
        let kinds: [(String, NodeKind, String, [KeyCombo])] = [
            ("add_cube", .cube, "cube", [KeyCombo("n", .control)]), ("add_group", .group, "folder.badge.plus", [KeyCombo("g", .command)]),
            ("add_spline", .spline, NodeKind.spline.symbol, []), ("add_billboard", .billboard, NodeKind.billboard.symbol, []),
            ("add_locator", .locator, "scope", []), ("add_null_object", .nullObject, "circle.dashed", []),
            ("add_bounding_box", .boundingBox, "cube.transparent", []), ("add_armature", .armature, "figure.stand", []),
        ]
        for (id, kind, symbol, keys) in kinds {
            add(id, "model", symbol, keys: keys, title: kind == .cube ? ("Agregar cubo…", "Add cube…") : nil,
                enabled: inEdit) { editor in kind == .cube ? ModelCommands.addCube(editor) : ModelCommands.add(kind, editor) }
        }
        add("add_mesh", "model", "diamond", title: ("Agregar malla…", "Add mesh…"), enabled: inEdit) { Prompts.addMesh($0) }
        add("add_armature_bone", "model", "line.diagonal", keys: [KeyCombo("e", .shift)], enabled: { editor in
            editor.mode == .edit && editor.activeNode.map { $0.kind == .armature || $0.kind == .armatureBone } ?? false
        }) { ModelCommands.addBone($0) }
        add("group_elements", "model", "folder", keys: [KeyCombo("g", [.command, .shift])], enabled: canModel) { editor in
            editor.document.perform(title("group_elements")) { project, selection in
                if let group = project.group(editor.document.topSelection) { selection.nodes = [group] }
            }
        }
        add("resolve_group", "model", "folder.badge.minus", enabled: { $0.mode == .edit && $0.activeNode?.kind == .group }) { editor in
            editor.document.perform(title("resolve_group")) { project, selection in selection.nodes = selection.nodes.flatMap { project.ungroup($0) } }
        }
        for (axis, name) in ["x", "y", "z"].enumerated() {
            let upper = name.uppercased()
            let letter = name.uppercased()
            add("rotate_\(name)_cw", "model", "rotate.right", title: ("Girar 90° en \(letter)", "Rotate 90° on \(letter)"), enabled: canModel) { ModelCommands.quarterTurn($0, axis: axis, clockwise: true) }
            add("rotate_\(name)_ccw", "model", "rotate.left", title: ("Girar −90° en \(letter)", "Rotate −90° on \(letter)"), enabled: canModel) { ModelCommands.quarterTurn($0, axis: axis, clockwise: false) }
            add("flip_\(name)", "model", "arrow.left.and.right.righttriangle.left.righttriangle.right", title: ("Voltear en \(letter)", "Flip on \(letter)"), enabled: canModel) { ModelCommands.flip($0, axis: axis, inPlace: false) }
            add("flip_in_place_\(name)", "model", title: ("Voltear \(upper) en su lugar", "Flip \(upper) in place"), enabled: canModel) {
                ModelCommands.flip($0, axis: axis, inPlace: true)
            }
            add("center_\(name)", "model", "align.horizontal.center", title: ("Centrar en \(letter)", "Center on \(letter)"), enabled: canModel) { ModelCommands.center($0, axes: [axis]) }
        }
        add("center_lateral", "model", enabled: canModel) { ModelCommands.center($0, axes: [0, 2]) }
        add("origin_to_geometry", "model", "scope", enabled: canModel) { editor in
            editor.document.perform(title("origin_to_geometry")) { project, _ in for id in editor.selection.nodes { project.originToGeometry(id) } }
        }
        add("scale", "model", "arrow.up.left.and.arrow.down.right", enabled: inEdit) { Prompts.scale($0) }
        add("convert_to_mesh", "model", "diamond", enabled: { editor in canModel(editor) && editor.selectedNodes.contains { $0.cube != nil || $0.spline != nil } }) { editor in
            editor.document.perform(title("convert_to_mesh")) { project, selection in selection.nodes = project.convertToMesh(editor.document.selectedElements) }
        }
        add("merge_meshes", "model", "square.on.square.dashed", enabled: { editor in canModel(editor) && editor.selectedNodes.filter { $0.mesh != nil }.count > 1 }) { editor in
            editor.document.perform(title("merge_meshes")) { project, selection in if let id = project.mergeMeshes(selection.nodes) { selection.nodes = [id] } }
        }
        add("apply_mesh_rotation", "model", enabled: { editor in canModel(editor) && editor.selectedNodes.contains { $0.mesh != nil || $0.spline != nil } }) { editor in
            editor.document.perform(title("apply_mesh_rotation")) { project, _ in for id in editor.selection.nodes { project.applyRotation(id) } }
        }
        add("remove_blank_faces", "model", enabled: canModel) { editor in
            editor.document.perform(title("remove_blank_faces")) { project, _ in project.removeBlankFaces(editor.document.selectedElements) }
        }
        add("mirror_modeling", "model", "arrow.left.and.right.righttriangle.left.righttriangle.right", enabled: inEdit, checked: { $0.mirrorModeling }) { $0.mirrorModeling.toggle() }
        add("apply_mirror_modeling", "model", enabled: canModel) { editor in
            editor.document.perform(title("apply_mirror_modeling")) { project, _ in project.applyMirror(editor.document.topSelection) }
        }
        add("randomize_marker_colors", "model", "paintpalette", enabled: canModel) { editor in
            editor.document.perform(title("randomize_marker_colors")) { project, _ in
                for id in editor.selection.nodes.flatMap(project.subtree) { project.edit(id) { $0.color = Int.random(in: 0..<MarkerColor.all.count) } }
            }
        }
        add("calculate_vertex_weights", "model", "figure.arms.open", enabled: { editor in
            editor.mode == .edit && editor.activeNode.flatMap { editor.project.armature(of: $0.id) } != nil
        }) { editor in
            guard let id = editor.activeNode.flatMap({ editor.project.armature(of: $0.id) }) else { return }
            editor.document.perform(title("calculate_vertex_weights")) { project, _ in project.calculateWeights(armature: id) }
        }
        add("toggle_visibility", "model", "eye", keys: [KeyCombo("h")], enabled: { $0.mode != .paint && hasNodes($0) }) { ModelCommands.toggle($0, \.visible, title("toggle_visibility")) }
        add("toggle_locked", "model", "lock", enabled: hasNodes) { ModelCommands.toggle($0, \.locked, title("toggle_locked")) }
        add("toggle_export", "model", "square.and.arrow.up", enabled: hasNodes) { ModelCommands.toggle($0, \.exports, title("toggle_export")) }
        add("hide_everything_except_selection", "model", keys: [KeyCombo("i")], enabled: canModel) { ModelCommands.isolate($0) }
        add("select_parent", "model", "arrow.up.left.square", keys: [KeyCombo("[")], title: ("Seleccionar el grupo que lo contiene", "Select parent group"),
            enabled: { $0.mode != .paint && $0.activeNode?.parent != nil }) { editor in editor.select(editor.activeNode?.parent) }
        add("sort_outliner", "model") { editor in
            editor.document.perform(title("sort_outliner")) { project, _ in project.sortByName() }
        }
        add("add_to_collection", "model", enabled: { hasNodes($0) && !$0.project.collections.isEmpty }) { editor in
            editor.document.perform(title("add_to_collection")) { project, selection in
                let last = project.collections.count - 1
                project.collections[last].children += selection.nodes.filter { !project.collections[last].children.contains($0) }
            }
        }
        add("create_collection", "model", "square.stack.3d.up", keys: [KeyCombo("l", .command)], enabled: hasNodes) { editor in
            editor.document.perform(title("create_collection")) { project, selection in
                var item = Collection()
                item.name = tr("Colección", "Collection") + " \(project.collections.count + 1)"
                item.children = selection.nodes
                project.collections.append(item)
            }
        }
        let moves: [(String, String, V3)] = [("move_up", "up", V3(0, 0, -1)), ("move_down", "down", V3(0, 0, 1)), ("move_left", "left", V3(-1, 0, 0)),
                                             ("move_right", "right", V3(1, 0, 0)), ("move_forth", "pageup", V3(0, 1, 0)), ("move_back", "pagedown", V3(0, -1, 0))]
        for (id, key, direction) in moves {
            add(id, "model", keys: [KeyCombo(key), KeyCombo(key, .shift), KeyCombo(key, .command)], enabled: canModel) { ModelCommands.nudge($0, direction) }
        }
    }

    // MARK: Malla

    /// Acción sobre las partes elegidas de cada malla en edición.
    private static func meshAction(_ id: String, _ symbol: String? = nil, keys: [KeyCombo] = [], title pair: (Phrase, Phrase)? = nil,
                                   enabled: @escaping (Editor) -> Bool = hasPart, _ body: @escaping (inout Mesh, MeshSelection) -> MeshSelection) {
        add(id, "mesh", symbol, keys: keys, title: pair, enabled: enabled) { editor in
            editor.performOnParts(title(id)) { project, selection in
                for node in selection.nodes where project[node]?.mesh != nil {
                    guard let part = selection.mesh[node], !part.isEmpty else { continue }
                    project.edit(node) { selection.mesh[node] = body(&$0.mesh!, part) }
                }
            }
        }
    }

    private static func registerMesh() {
        for (mode, key) in zip(MeshMode.allCases, ["1", "2", "3", "4"]) {
            all.append(Action(id: "selection_mode_\(mode.rawValue)", category: "mesh", title: { tr("Seleccionar: ", "Select: ") + mode.title }, symbol: mode.symbol,
                              enabled: inEdit, checked: { $0.meshMode == mode }, run: { $0.meshMode = mode }))
            Shortcuts.shared.register("selection_mode_\(mode.rawValue)", [KeyCombo(key)])
        }
        add("extrude_mesh_selection", "mesh", "arrow.up.to.line", keys: [KeyCombo("e", .shift)], enabled: hasPart) { Prompts.extrude($0) }
        add("extrude_individual", "mesh", title: ("Extruir caras por separado", "Extrude faces individually"), enabled: hasSurface) { Prompts.extrude($0, individual: true) }
        add("inset_mesh_selection", "mesh", "square.inset.filled", keys: [KeyCombo("i", .shift)], enabled: hasSurface) { Prompts.inset($0) }
        add("solidify_mesh_selection", "mesh", "square.3.layers.3d", enabled: hasSurface) { Prompts.solidify($0) }
        add("loop_cut", "mesh", "square.split.2x1", keys: [KeyCombo("r", .shift)], enabled: hasPart) { Prompts.loopCut($0) }
        meshAction("dissolve_edges", "eraser.line.dashed") { mesh, part in
            mesh.dissolve(part.edges.isEmpty ? mesh.completed(part.vertices).edges : part.edges)
            return MeshSelection()
        }
        add("create_face", "mesh", "square.badge.plus", keys: [KeyCombo("f", .shift)], enabled: hasPart) { editor in
            editor.performOnParts(title("create_face")) { project, selection in
                for id in selection.nodes where project[id]?.mesh != nil {
                    guard let part = selection.mesh[id] else { continue }
                    let viewer = project.worldMatrix(id).inverse.point(editor.camera.eye), texture = selection.texture.map(TextureRef.id) ?? .unset
                    project.edit(id) { node in _ = node.mesh!.createFace(node.mesh!.affectedVertices(part), texture: texture, viewer: viewer) }
                }
            }
        }
        meshAction("invert_face", "arrow.left.arrow.right", enabled: hasSurface) { mesh, part in
            for i in part.withFaces(mesh).faces { mesh.faces[i].invert() }
            return part
        }
        meshAction("switch_face_crease", enabled: hasSurface) { mesh, part in mesh.switchCrease(part.withFaces(mesh).faces); return part }
        meshAction("merge_vertices", "arrow.triangle.merge", keys: [KeyCombo("m", .shift)]) { mesh, part in mesh.merge(mesh.affectedVertices(part)) }
        meshAction("merge_by_distance", title: ("Unir vértices cercanos", "Merge by distance")) { mesh, part in
            mesh.merge(mesh.affectedVertices(part), distance: Settings.shared.double("vertex_merge_distance"))
        }
        add("split_mesh", "mesh", "square.on.square", enabled: hasSurface) { editor in
            editor.performOnParts(title("split_mesh")) { project, selection in
                for id in selection.nodes where project[id]?.mesh != nil {
                    guard let part = selection.mesh[id], let source = project[id] else { continue }
                    var piece = Node(.mesh, name: source.name)
                    (piece.origin, piece.rotation, piece.color) = (source.origin, source.rotation, source.color)
                    project.edit(id) { piece.mesh = $0.mesh!.split(part.withFaces($0.mesh!).faces) }
                    project.add(piece, parent: source.parent)
                    selection.nodes = [piece.id]
                }
                selection.mesh = [:]
            }
        }
        meshAction("fix_non_planar", title: ("Dividir caras no planas", "Split non-planar faces")) { mesh, part in mesh.splitNonPlanar(); return part }
        for (id, pair, body) in [
            ("select_linked", ("Seleccionar conectado", "Select linked"), { (mesh: Mesh, part: MeshSelection) in mesh.linked(mesh.affectedVertices(part)) }),
            ("grow_selection", ("Agrandar selección", "Grow selection"), { mesh, part in mesh.grow(part) }),
            ("shrink_selection", ("Achicar selección", "Shrink selection"), { mesh, part in mesh.grow(part, shrink: true) }),
        ] as [(String, (Phrase, Phrase), (Mesh, MeshSelection) -> MeshSelection)] {
            let keys = ["select_linked": [KeyCombo("l")], "grow_selection": [KeyCombo("num+")], "shrink_selection": [KeyCombo("num-")]][id]!
            add(id, "mesh", keys: keys, title: pair, enabled: hasPart) { editor in
                editor.document.select { selection in
                    // En un cubo todas las caras se tocan: conectar o agrandar toma las seis, y achicar suelta las del borde.
                    for cube in editor.editedCubes { selection.sides[cube] = id == "shrink_selection" ? (selection.sides[cube]!.count == 6 ? Set(Side.allCases) : []) : Set(Side.allCases) }
                    for node in editor.editedMeshes { if let part = selection.mesh[node], let mesh = editor.project.editMesh(node) { selection.mesh[node] = body(mesh, part) } }
                }
            }
        }
        add("proportional_editing", "mesh", "circle.dotted", keys: [KeyCombo("o")], enabled: inEdit, checked: { $0.proportional }) { $0.proportional.toggle() }
        add("shade_smooth", "mesh", "circle.lefthalf.filled", title: ("Sombreado suave", "Smooth shading"), enabled: { editor in
            editor.mode == .edit && editor.selectedNodes.contains { $0.mesh != nil || $0.spline != nil }
        }, checked: { $0.activeNode?.mesh?.smooth ?? $0.activeNode?.spline?.smooth ?? false }) { editor in
            let smooth = !(editor.activeNode?.mesh?.smooth ?? editor.activeNode?.spline?.smooth ?? false)
            editor.document.perform(title("shade_smooth")) { project, _ in
                for id in editor.selection.nodes { project.edit(id) { $0.mesh?.smooth = smooth; $0.spline?.smooth = smooth } }
            }
        }
        add("extrude_spline_selection", "mesh", keys: [KeyCombo("e", .shift)], enabled: { !$0.editedSplines.isEmpty }) { ModelCommands.extendSpline($0) }
        add("divide_spline_curve", "mesh", enabled: { !$0.editedSplines.isEmpty }) { ModelCommands.divideSpline($0) }
    }

    // MARK: Vista

    private static func registerView() {
        let views: [(Camera.Preset, String)] = [(.initial, "num0"), (.south, "num1"), (.east, "num3"), (.top, "num7"), (.north, "num1"), (.west, "num3"), (.bottom, "num7")]
        for (preset, key) in views {
            // Como en Godot: 1, 3 y 7 del teclado numérico, y con ⌥ la vista contraria.
            let opposite = [.north, .west, .bottom].contains(preset)
            add("camera_\(preset.rawValue)", "view", keys: [KeyCombo(key, opposite ? .option : [])], title: preset.titles) { $0.setView(preset) }
        }
        for mode in SplitView.allCases {
            all.append(Action(id: "split_screen_\(mode.rawValue)", category: "view", title: { tl("action.split_screen") + ": " + mode.title }, checked: { $0.splitView == mode }, run: { $0.splitView = mode }))
            Shortcuts.shared.register("split_screen_\(mode.rawValue)", mode == .quad ? [KeyCombo("4", [.command, .option])] : mode == .single ? [KeyCombo("1", [.command, .option])] : [KeyCombo("2", [.command, .option])])
        }
        add("toggle_camera_projection", "view", "perspective", keys: [KeyCombo("num5")], checked: { $0.camera.isOrthographic }) { $0.camera.isOrthographic.toggle() }
        add("focus_on_selection", "view", "viewfinder", keys: [KeyCombo("f"), KeyCombo("num.")]) { $0.focusSelection() }
        for mode in ViewMode.allCases {
            all.append(Action(id: "view_mode_\(mode.id)", category: "view", title: { mode.title }, checked: { $0.viewMode == mode }, run: { $0.viewMode = mode }))
            Shortcuts.shared.register("view_mode_\(mode.id)", [])
        }
        add("view_mode", "view", keys: [KeyCombo("z")], title: ("Siguiente modo de vista", "Next view mode")) { editor in
            let order: [ViewMode] = [.textured, .solid, .wireframe, .uv, .normals, .material]
            editor.viewMode = order[((order.firstIndex(of: editor.viewMode) ?? -1) + 1) % order.count]
        }
        toggle("toggle_shading", "view", setting: "shading")
        toggle("toggle_all_grids", "view", setting: "grids")
        toggle("preview_checkerboard", "view", setting: "preview_checkerboard", keys: [KeyCombo("t")], enabled: inEdit)
        toggle("toggle_ground_plane", "view", setting: "ground_plane")
        toggle("toggle_motion_trails", "view", setting: "motion_trails")
        toggle("pixel_grid", "view", setting: "pixel_grid", keys: [KeyCombo("g")], enabled: inEdit)
        toggle("painting_grid", "view", setting: "painting_grid", keys: [KeyCombo("'")], enabled: inPaint)
        toggle("seethrough_outline", "view", setting: "seethrough_outline")
        add("toggle_back_faces", "view", "circle.dotted.and.circle", title: ("Caras vistas desde atrás", "Faces seen from behind"), checked: { _ in Settings.shared.bool("back_faces") }) { _ in Settings.shared.toggle("back_faces") }
        for layout in PaintLayout.allCases {
            all.append(Action(id: "paint_layout_\(layout.rawValue)", category: "view", title: { tr("Pintar en: ", "Paint on: ") + layout.title }, symbol: layout.symbol,
                              enabled: inPaint, checked: { $0.paintLayout == layout }, run: { $0.paintLayout = layout }))
            Shortcuts.shared.register("paint_layout_\(layout.rawValue)", [])
        }
        add("cycle_paint_layout", "view", keys: [KeyCombo("tab")], title: ("Cambiar entre modelo y textura", "Switch model / texture"), enabled: inPaint) { editor in
            let all = PaintLayout.allCases
            editor.paintLayout = all[(all.firstIndex(of: editor.paintLayout)! + 1) % all.count]
        }
        add("toggle_uv_editor", "view", "square.grid.3x3", keys: [KeyCombo("u", [.command, .shift])], title: ("Mostrar editor UV", "Show UV editor"), enabled: inEdit, checked: { $0.showsUV }) { $0.showsUV.toggle() }
        add("toggle_sidebars", "view", "sidebar.squares.left", keys: [KeyCombo("b", .command)]) { ($0.window?.windowController as? EditorWindow)?.toggleSidebars() }
        add("zoom_canvas_fit", "view", keys: [KeyCombo("0", .command)], title: ("Ajustar textura a la vista", "Fit texture to view")) { $0.canvas?.fit() }
    }

    // MARK: Herramientas

    private static func registerTools() {
        let keys: [Tool: [KeyCombo]] = [
            .move: [KeyCombo("v"), KeyCombo("w")], .resize: [KeyCombo("s")], .rotate: [KeyCombo("r")], .pivot: [KeyCombo("p")], .stretch: [KeyCombo("s", .option)],
            .vertexSnap: [KeyCombo("x")], .knife: [KeyCombo("k")], .extrude: [KeyCombo("e")], .inset: [KeyCombo("n")], .loopCut: [KeyCombo("c")], .pencil: [KeyCombo("b")], .eraser: [KeyCombo("e")], .spray: [KeyCombo("b", .shift)], .fill: [KeyCombo("g")],
            .picker: [KeyCombo("i")], .shape: [KeyCombo("u")], .gradient: [KeyCombo("g", .shift)], .select: [KeyCombo("m")], .moveLayer: [KeyCombo("v")], .pan: [KeyCombo("h")],
        ]
        for tool in Tool.allCases {
            all.append(Action(id: tool.rawValue, category: "tools", title: { tool.title }, symbol: tool.symbol, enabled: { Tool.available($0.mode).contains(tool) },
                              checked: { $0.tool == tool }, run: { $0.use(tool) }))
            Shortcuts.shared.register(tool.rawValue, keys[tool] ?? [])
        }
        add("swap_tools", "tools", keys: [KeyCombo("space")], enabled: inEdit) { $0.swapTools() }
        for space in TransformSpace.allCases {
            all.append(Action(id: "transform_space_\(space.rawValue)", category: "tools", title: { tr("Ejes: ", "Axes: ") + space.title }, enabled: { $0.mode != .paint },
                              checked: { $0.space == space }, run: { $0.space = space }))
            Shortcuts.shared.register("transform_space_\(space.rawValue)", [])
        }
        add("toggle_transform_space", "tools", keys: [KeyCombo("t", .shift)], title: ("Alternar ejes globales y locales", "Toggle global / local axes"),
            enabled: { $0.mode != .paint }) { $0.space = $0.space == .global ? .local : .global }
    }
}

extension MeshSelection {
    /// Agrega las caras cuyos vértices ya están todos elegidos.
    func withFaces(_ mesh: Mesh) -> MeshSelection {
        guard faces.isEmpty else { return self }
        var result = self
        result.faces = mesh.completed(mesh.affectedVertices(self)).faces
        return result
    }
}

extension Editor {
    var selectedNodes: [Node] { selection.nodes.compactMap { project[$0] } }
    var activeNode: Node? { document.activeNode }
}

/// Mientras se escribe en un campo, copiar, pegar y deshacer actúan sobre el texto.
enum TextEditing {
    static var isActive: Bool { NSApp.keyWindow?.firstResponder is NSText }

    /// Hay algo escrito en el campo que se puede deshacer. Si no, deshacer es del modelo.
    static var hasUndo: Bool { (NSApp.keyWindow?.firstResponder as? NSText)?.undoManager?.canUndo == true }

    /// Cortar, copiar, pegar, seleccionar todo y deshacer dentro de un campo de texto.
    static func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased(), let text = event.window?.firstResponder as? NSText else { return false }
        switch (key, flags) {
        case ("x", .command): text.cut(nil)
        case ("c", .command): text.copy(nil)
        case ("v", .command): text.paste(nil)
        case ("a", .command): text.selectAll(nil)
        case ("z", .command): text.undoManager?.undo()
        case ("z", _): text.undoManager?.redo()
        default: return false
        }
        return true
    }

    static func send(_ selector: String) -> Bool {
        guard isActive else { return false }
        return NSApp.sendAction(Selector(selector), to: nil, from: nil)
    }
}
