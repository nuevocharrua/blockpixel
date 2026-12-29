import AppKit

/// Barra de menús de macOS, armada a partir de las acciones registradas.
enum Menus {
    private indirect enum Entry {
        case action(String)
        case separator
        case submenu(String, String, [Entry])
        case recents
    }

    private final class Target: NSObject, NSMenuDelegate, NSMenuItemValidation {
        @objc func runAction(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String else { return }
            if let editor = AppDelegate.shared.active { Actions.run(id, editor) }
            else if ["new_project", "open_model", "settings_window", "keybindings_window", "view_backups"].contains(id) {
                // Sin ventanas abiertas siguen funcionando las acciones que no dependen de un modelo.
                switch id {
                case "new_project": AppDelegate.shared.newDocument()
                case "open_model": FileFlow.openPanel(nil)
                case "view_backups": FileFlow.showBackups()
                default: SettingsWindow.show(tab: id == "keybindings_window" ? .shortcuts : .settings)
                }
            }
        }

        @objc func openRecent(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { FileFlow.openModel(url) } }
        @objc func clearRecents(_ sender: NSMenuItem) { Recents.clear() }

        func validateMenuItem(_ item: NSMenuItem) -> Bool {
            guard let id = item.representedObject as? String, let action = Actions.byID[id] else { return true }
            guard let editor = AppDelegate.shared.active else { return ["new_project", "open_model", "settings_window", "keybindings_window", "view_backups"].contains(id) }
            item.state = action.checked?(editor) == true ? .on : .off
            if id == "undo" || id == "redo" {
                let step = id == "undo" ? editor.document.undoSteps.last : editor.document.redoSteps.last
                item.title = action.title() + (step.map { " " + $0.name.lowercased() } ?? "")
            }
            return !editor.isPrompting && action.enabled(editor)
        }

        /// Las teclas las reparte la aplicación; el menú solo las muestra.
        func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard menu.identifier?.rawValue == "recents" else { return }
            menu.removeAllItems()
            for url in Recents.urls {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent), keyEquivalent: "")
                (item.target, item.representedObject, item.toolTip) = (self, url, url.path)
                item.image = NSWorkspace.shared.icon(forFile: url.path)
                item.image?.size = NSSize(width: 16, height: 16)
                menu.addItem(item)
            }
            if menu.items.isEmpty { menu.addItem(withTitle: tr("Nada todavía", "Nothing yet"), action: nil, keyEquivalent: "") } else {
                menu.addItem(.separator())
                let item = NSMenuItem(title: tr("Vaciar lista", "Clear list"), action: #selector(clearRecents), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }
    }

    nonisolated(unsafe) private static let target = Target()
    /// Órdenes que un menú nombra y no existen; las pruebas exigen que esté vacío.
    nonisolated(unsafe) private(set) static var missing = Set<String>()

    /// Dentro de un submenú sobra repetir su nombre: “Pantalla dividida: Simple” queda en “Simple”.
    private static func short(_ title: String) -> String {
        guard let cut = title.range(of: ": ") else { return title }
        let rest = title[cut.upperBound...]
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    private static func build(_ title: String, _ entries: [Entry], symbols: Bool = true, isNested: Bool = false, for editor: Editor? = nil) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.delegate = target
        for entry in entries {
            switch entry {
            case .separator: menu.addItem(.separator())
            case .submenu(let name, let symbol, let list):
                let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                if symbols { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                item.submenu = build(name, list, symbols: symbols, isNested: true, for: editor)
                menu.addItem(item)
            case .recents:
                let item = NSMenuItem(title: tr("Abrir reciente", "Open Recent"), action: nil, keyEquivalent: ""), list = NSMenu(title: item.title)
                item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
                list.identifier = NSUserInterfaceItemIdentifier("recents")
                list.delegate = target
                item.submenu = list
                menu.addItem(item)
            case .action(let id):
                guard let action = Actions.byID[id] else { missing.insert(id); continue }
                // En los menús del botón derecho sobra lo que no se aplica a lo elegido, salvo lo de siempre.
                if let editor, !action.enabled(editor), !["copy", "paste", "duplicate", "delete"].contains(id) { continue }
                let item = NSMenuItem(title: isNested ? short(action.title()) : action.title(), action: #selector(Target.runAction), keyEquivalent: "")
                (item.target, item.representedObject) = (target, id)
                if let combo = Shortcuts.shared[id].first, let key = combo.menuKey {
                    item.keyEquivalent = key
                    item.keyEquivalentModifierMask = combo.modifiers
                }
                if symbols, let symbol = action.symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                menu.addItem(item)
            }
        }
        guard editor != nil else { return menu }
        // Al quitar opciones pueden quedar submenús vacíos y separadores sueltos.
        for item in menu.items where item.submenu?.items.isEmpty == true { menu.removeItem(item) }
        for item in menu.items where item.isSeparatorItem {
            let i = menu.index(of: item)
            if i == 0 || i == menu.numberOfItems - 1 || menu.items[i - 1].isSeparatorItem { menu.removeItem(item) }
        }
        return menu
    }

    private static func list(_ ids: String...) -> [Entry] { ids.map { $0 == "-" ? .separator : .action($0) } }

    static func main() -> NSMenu {
        let bar = NSMenu()
        func add(_ menu: NSMenu) { let item = NSMenuItem(); item.submenu = menu; bar.addItem(item) }

        let app = NSMenu(title: "BlockPixel")
        app.addItem(withTitle: tr("Acerca de BlockPixel", "About BlockPixel"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        for item in build("", list("settings_window", "keybindings_window"), symbols: false).items { item.menu?.removeItem(item); app.addItem(item) }
        app.addItem(.separator())
        let services = NSMenuItem(title: tr("Servicios", "Services"), action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        app.addItem(services)
        app.addItem(.separator())
        app.addItem(withTitle: tr("Ocultar BlockPixel", "Hide BlockPixel"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: tr("Ocultar otros", "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: tr("Mostrar todo", "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: tr("Salir de BlockPixel", "Quit BlockPixel"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(app)

        add(build(tr("Archivo", "File"), list("new_project", "open_model") + [.recents] + list("-", "close_project", "save_project", "save_project_as", "save_project_incremental", "duplicate_project", "-",
            "export", "export_again", "import_project", "-") + [
            .submenu(tr("Imágenes de referencia", "Reference images"), "photo.on.rectangle", list("add_reference_image", "reference_image_from_clipboard", "-", "toggle_all_reference_images")),
            .submenu(tr("Capturar", "Capture"), "camera", list("screenshot_model", "record_model_gif")),
        ] + list("-", "project_window", "validator_window", "open_model_folder", "view_backups")))
        add(build(tr("Edición", "Edit"), list("undo", "redo", "edit_history", "-", "cut", "copy", "paste", "duplicate", "delete", "rename", "-", "select_all", "unselect_all", "invert_selection", "select_window", "-", "find_replace", "action_control")))
        add(build(tr("Modelo", "Model"), [
            .submenu(tr("Agregar", "Add"), "plus", list("add_cube", "add_mesh", "add_group", "add_spline", "add_billboard", "-", "add_armature", "add_armature_bone", "-", "add_locator", "add_null_object", "add_bounding_box")),
            .submenu(tr("Organizar", "Organize"), "list.bullet.indent", list("group_elements", "resolve_group", "select_parent", "-", "create_collection", "add_to_collection", "-", "collapse_groups", "unfold_groups", "sort_outliner", "randomize_marker_colors")),
            .submenu(tr("Visibilidad", "Visibility"), "eye", list("toggle_visibility", "hide_everything_except_selection", "-", "toggle_locked", "unlock_everything", "-", "toggle_export")),
            .separator,
            .submenu(tr("Girar", "Rotate"), "rotate.right", list("rotate_x_cw", "rotate_x_ccw", "rotate_y_cw", "rotate_y_ccw", "rotate_z_cw", "rotate_z_ccw")),
            .submenu(tr("Voltear", "Flip"), "arrow.left.and.right.righttriangle.left.righttriangle.right", list("flip_x", "flip_y", "flip_z", "-", "flip_in_place_x", "flip_in_place_y", "flip_in_place_z")),
            .submenu(tr("Centrar", "Center"), "scope", list("center_lateral", "-", "center_x", "center_y", "center_z")),
            .submenu(tr("Desplazar", "Nudge"), "arrow.up.and.down.and.arrow.left.and.right", list("move_up", "move_down", "move_left", "move_right", "move_forth", "move_back")),
        ] + list("scale", "origin_to_geometry", "-", "mirror_modeling", "apply_mirror_modeling", "-", "convert_to_mesh", "merge_meshes", "apply_mesh_rotation", "remove_blank_faces", "calculate_vertex_weights")))
        add(build(tr("Malla", "Mesh"), [
            .submenu(tr("Elegir por", "Select by"), "cursorarrow.rays", list("selection_mode_object", "selection_mode_vertex", "selection_mode_edge", "selection_mode_face")),
        ] + list("select_linked", "grow_selection", "shrink_selection", "proportional_editing", "-",
            "extrude_mesh_selection", "extrude_individual", "inset_mesh_selection", "solidify_mesh_selection", "loop_cut", "knife_tool", "-") + [
            .submenu(tr("Vértices y aristas", "Vertices and edges"), "point.topleft.down.to.point.bottomright.curvepath", list("merge_vertices", "merge_by_distance", "dissolve_edges", "-", "set_vertex_weights")),
            .submenu(tr("Caras", "Faces"), "square.fill", list("create_face", "invert_face", "switch_face_crease", "fix_non_planar", "-", "shade_smooth")),
            .submenu("Spline", "scribble.variable", list("extrude_spline_selection", "divide_spline_curve", "split_spline", "merge_splines")),
        ] + list("-", "split_mesh")))
        add(build(tr("Textura", "Texture"), list("create_texture", "import_texture", "apply_texture_to_elements", "insert_pixel_text", "-", "save_textures", "manage_textures", "export_texture_copy", "-") + [
            .submenu(tr("Ajustar", "Adjust"), "slider.horizontal.3", list("adjust_brightness_contrast", "adjust_saturation_hue", "adjust_curves", "adjust_opacity", "invert_colors", "-", "limit_to_palette", "replace_color", "-", "outline_outside", "outline_inside")),
            .submenu(tr("Transformar", "Transform"), "crop.rotate", list("resize_texture", "crop_texture_to_selection", "-", "flip_texture_x", "flip_texture_y", "rotate_texture_cw", "rotate_texture_ccw", "-", "wrap_texture_half")),
            .submenu(tr("Capas", "Layers"), "square.3.layers.3d", list("create_empty_layer", "import_layer", "duplicate_layer", "merge_layer_down", "-", "create_layer_group", "resolve_layer_group", "-", "layer_to_texture_size", "crop_layer_to_selection", "-", "enable_texture_layers", "disable_texture_layers", "split_rgb_into_layers", "split_alpha_into_layer")),
            .submenu(tr("Pincel y selección", "Brush and selection"), "paintbrush.pointed", list("swap_colors", "brush_bigger", "brush_smaller", "brush_from_selection", "-", "pixel_perfect_drawing", "mirror_painting", "symmetry_x", "symmetry_y", "-", "image_tiled_view", "image_onion_skin_view")),
            .submenu(tr("Píxeles elegidos", "Selected pixels"), "rectangle.dashed", SelectionShape.allCases.map { .action("pixel_selection_\($0.rawValue)") } + list("select_painted_pixels", "expand_texture_selection", "shrink_texture_selection", "-", "fill_pixels", "stroke_pixels", "-",
                     "nudge_pixels_left", "nudge_pixels_right", "nudge_pixels_up", "nudge_pixels_down", "drop_pixels")),
            .submenu("Material", "circle.hexagongrid", list("create_material", "create_texture_group", "-", "generate_pbr_map", "generate_normal_map")),
        ] + list("-", "append_to_template", "clear_unused_texture_space", "extrude_texture", "animated_textures")))
        add(build("UV", uvEntries()))
        add(build(tr("Animación", "Animation"), list("add_animation", "load_animation_file", "export_animation_file", "-", "play_animation", "add_keyframe", "add_marker", "-") + [
            .submenu(tr("Ir a", "Go to"), "arrow.right.to.line", list("jump_to_timeline_start", "jump_to_timeline_end", "-", "timeline_frame_back", "timeline_frame_forth", "-", "previous_keyframe", "next_keyframe")),
            .submenu(tr("Reproducción", "Playback"), "play.circle", list("looped_animation_playback", "set_timeline_range_start", "set_timeline_range_end", "disable_timeline_range", "set_animation_end", "-", "animation_onion_skin", "mirror_animating")),
            .separator,
            .submenu(tr("Agregar keyframe de", "Add keyframe for"), "plus.diamond", list("add_keyframe_rotation", "add_keyframe_position", "add_keyframe_scale", "-", "keyframe_column_create")),
            .submenu(tr("Seleccionar keyframes", "Select keyframes"), "cursorarrow.rays", list("keyframe_column_select", "keyframe_select_before_playhead", "keyframe_select_after_playhead", "-", "select_effect_animator")),
            .submenu(tr("Editar keyframes", "Edit keyframes"), "diamond", list("move_keyframe_back", "move_keyframe_forth", "move_graph_keyframes_up", "move_graph_keyframes_down", "-", "reverse_keyframes", "reset_keyframe", "round_keyframe_values", "resolve_keyframe_expressions")),
            .submenu(tr("Interpolación", "Interpolation"), "point.topleft.down.to.point.bottomright.curvepath", Interpolation.allCases.map { .action("interpolation_\($0.rawValue)") } + list("-", "reset_keyframe_handles")),
            .separator,
            .submenu("Presets", "star", list("save_animation_preset", "apply_animation_preset")),
            .submenu(tr("Toda la animación", "Whole animation"), "film", list("flip_animation", "merge_animation", "retarget_animators", "change_animation_speed", "optimize_animation", "-", "bake_ik_animation", "bake_animation_into_model")),
        ] + list("copy_animation_pose", "timeline_graph_editor")))
        add(build(tr("Vista", "View"), list("mode_edit", "mode_paint", "mode_animate", "-") + [
            .submenu(tr("Modo de vista", "View mode"), "circle.lefthalf.filled", ViewMode.allCases.map { .action("view_mode_\($0.id)") } + list("-", "view_mode")),
            .submenu(tr("Cámara", "Camera"), "video", list("camera_initial", "-", "camera_north", "camera_south", "camera_east", "camera_west", "camera_top", "camera_bottom", "-", "toggle_camera_projection")),
            .submenu(tl("action.split_screen"), "square.split.2x2", SplitView.allCases.map { .action("split_screen_\($0.rawValue)") }),
            .submenu(tr("Pintar en", "Paint on"), "rectangle.split.2x1", PaintLayout.allCases.map { .action("paint_layout_\($0.rawValue)") } + list("-", "cycle_paint_layout")),
            .submenu(tr("Ejes del manipulador", "Gizmo axes"), "move.3d", TransformSpace.allCases.map { .action("transform_space_\($0.rawValue)") }),
            .submenu(tr("Mostrar", "Show"), "eye", list("toggle_all_grids", "pixel_grid", "painting_grid", "toggle_ground_plane", "-", "toggle_shading", "toggle_back_faces", "seethrough_outline", "toggle_motion_trails", "preview_checkerboard")),
        ] + list("-", "focus_on_selection", "zoom_canvas_fit", "-", "toggle_uv_editor", "toggle_sidebars")))

        let window = NSMenu(title: tr("Ventana", "Window"))
        window.addItem(withTitle: tr("Minimizar", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
        window.addItem(withTitle: tr("Zoom", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        add(window)
        let help = NSMenu(title: tr("Ayuda", "Help"))
        NSApp.helpMenu = help
        add(help)
        return bar
    }

    private static func uvEntries() -> [Entry] {
        let groups: [(String, String, [String])] = [
            (tr("Acomodar islas", "Pack islands"), "square.grid.2x2", ["uv_pack", "uv_pack_texture", "uv_pack_fill", "-", "uv_average_scale", "uv_minimize_stretch"]),
            (tr("Enderezar y ajustar", "Straighten and fit"), "ruler", ["uv_straighten", "uv_align_rotation", "-", "uv_snap", "uv_snap_islands", "-", "uv_fit", "uv_maximize"]),
            (tr("Unir y separar", "Join and split"), "link", ["uv_stitch", "uv_split", "-", "uv_weld", "merge_uv_vertices", "connect_uv_faces", "-", "uv_seams_from_islands", "uv_sharp_seams"]),
            (tr("Caras de cubo", "Cube faces"), "cube", ["uv_auto", "uv_rel_auto", "uv_turn_mapping", "-", "uv_apply_all", "uv_cycle", "uv_cycle_invert", "-", "uv_transparent", "uv_reset"]),
            (tr("Seleccionar", "Select"), "cursorarrow.rays", Actions.all.filter { $0.id.hasPrefix("uv_select") }.map(\.id)),
        ]
        let direct = ["uv_rotate_left", "uv_rotate_right", "uv_mirror_x", "uv_mirror_y", "-", "move_texture_with_uv"]
        let placed = Set(groups.flatMap(\.2) + direct), rest = Actions.all.filter { $0.category == "uv" && !placed.contains($0.id) }.map(\.id)
        func entries(_ ids: [String]) -> [Entry] { ids.map { $0 == "-" ? .separator : .action($0) } }
        return [.submenu(tr("Desplegar", "Unwrap"), "square.grid.3x3.square", Actions.all.filter { $0.category == "unwrap" }.map { .action($0.id) })]
            + groups.map { .submenu($0.0, $0.1, entries($0.2)) }
            + [.submenu(tr("Alinear", "Align"), "align.horizontal.left", Actions.all.filter { $0.category == "uv_align" }.map { .action($0.id) }), .separator]
            + entries(direct) + (rest.isEmpty ? [] : [.separator]) + entries(rest)
    }

    /// Menú del botón derecho en el visor: primero lo que se puede hacer con lo que hay debajo.
    static func context(_ editor: Editor) -> NSMenu {
        let add = Entry.submenu(tr("Agregar", "Add"), "plus", list("add_cube", "add_mesh", "add_group", "add_spline", "add_billboard", "-", "add_armature", "add_locator", "add_null_object"))
        switch editor.mode {
        case .paint: return pixels(editor)
        case .animate: return build("", list("add_keyframe_rotation", "add_keyframe_position", "add_keyframe_scale", "-", "copy", "paste", "delete", "-", "play_animation", "copy_animation_pose", "focus_on_selection"))
        case .edit:
            if !editor.editedMeshes.isEmpty || !editor.editedCubes.isEmpty {
                return build("", list("extrude_mesh_selection", "inset_mesh_selection", "loop_cut", "knife_tool", "-") + [
                    .submenu(tr("Vértices y aristas", "Vertices and edges"), "point.topleft.down.to.point.bottomright.curvepath", list("merge_vertices", "merge_by_distance", "dissolve_edges")),
                    .submenu(tr("Caras", "Faces"), "square.fill", list("create_face", "invert_face", "solidify_mesh_selection", "extrude_individual", "shade_smooth")),
                ] + list("split_mesh", "uv_unwrap", "-", "select_linked", "grow_selection", "shrink_selection", "-", "copy", "paste", "delete", "focus_on_selection"), for: editor)
            }
            if editor.selection.nodes.isEmpty { return build("", [add] + list("-", "paste", "select_all", "-", "focus_on_selection")) }
            return build("", list("copy", "paste", "duplicate", "delete", "rename", "-") + [add,
                .submenu(tr("Girar", "Rotate"), "rotate.right", list("rotate_x_cw", "rotate_x_ccw", "rotate_y_cw", "rotate_y_ccw", "rotate_z_cw", "rotate_z_ccw")),
                .submenu(tr("Voltear", "Flip"), "arrow.left.and.right.righttriangle.left.righttriangle.right", list("flip_x", "flip_y", "flip_z")),
            ] + list("group_elements", "resolve_group", "convert_to_mesh", "merge_meshes", "add_armature_bone", "-", "apply_texture_to_elements", "origin_to_geometry", "-",
                     "toggle_visibility", "toggle_locked", "hide_everything_except_selection", "focus_on_selection"), for: editor)
        }
    }

    /// Botón derecho sobre la textura con la herramienta de selección: lo que se puede hacer con lo elegido.
    static func pixels(_ editor: Editor) -> NSMenu {
        build("", list("cut", "copy", "paste", "duplicate", "delete", "-", "flip_texture_x", "flip_texture_y", "rotate_texture_cw", "rotate_texture_ccw", "-", "fill_pixels", "stroke_pixels", "insert_pixel_text", "-",
                       "brush_from_selection", "crop_texture_to_selection", "-", "select_all", "unselect_all", "invert_selection", "select_painted_pixels", "drop_pixels"), for: editor)
    }

    static func menu(_ ids: [String]) -> NSMenu { build("", ids.map { $0 == "-" ? .separator : .action($0) }) }
}
