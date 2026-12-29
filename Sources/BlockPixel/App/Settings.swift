import Foundation

struct SettingDefinition {
    enum Kind {
        case toggle
        case number(min: Double, max: Double, step: Double)
        case text
        case choice([String])
    }

    let id: String
    let category: String
    let kind: Kind
    let fallback: JSON
    /// Título y descripción de los settings que no existen en Blockbench.
    var title: String?
    var detail: String?
    var choiceTitles: [String: String] = [:]
}

/// Preferencias de la aplicación. Se guardan en Application Support/BlockPixel/settings.json.
final class Settings {
    nonisolated(unsafe) static let shared = Settings(folder: AppFolders.support)

    static let categories = ["general", "interface", "preview", "controls", "edit", "paint", "grid", "snapping", "defaults", "textures",
                             "application", "export"]

    private let url: URL
    private var values: [String: JSON] = [:]
    private var observers: [(owner: () -> AnyObject?, body: (String) -> Void)] = []

    init(folder: URL) {
        url = folder.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url), let object = try? JSON.parse(data).object else { return }
        for (key, value) in object.pairs { values[key] = value }
    }

    // MARK: Acceso

    subscript(id: String) -> JSON { values[id] ?? Settings.byID[id]?.fallback ?? .null }

    func bool(_ id: String) -> Bool { self[id].bool ?? false }
    func double(_ id: String) -> Double { self[id].double ?? 0 }
    func int(_ id: String) -> Int { Int(double(id)) }
    func string(_ id: String) -> String { self[id].string ?? "" }

    func set(_ id: String, _ value: JSON) {
        var value = value
        if let definition = Settings.byID[id] {
            switch definition.kind {
            case .number(let low, let high, _):
                guard let number = value.double, number.isFinite else { return }
                value = .number(clamp(number, low, high))
            case .choice(let options):
                guard let text = value.string, options.contains(text) else { return }
            case .toggle: guard value.bool != nil else { return }
            case .text: guard value.string != nil else { return }
            }
        }
        values[id] = value
        save()
        observers.removeAll { $0.owner() == nil }
        for observer in observers { observer.body(id) }
    }

    func toggle(_ id: String) { set(id, .bool(!bool(id))) }
    func reset(_ id: String) { if let fallback = Settings.byID[id]?.fallback { set(id, fallback) } }
    func isDefault(_ id: String) -> Bool { values[id].map { $0.text() == Settings.byID[id]?.fallback.text() } ?? true }

    func observe(_ owner: AnyObject, _ body: @escaping (String) -> Void) {
        observers.append(({ [weak owner] in owner }, body))
    }

    private var object: JSON {
        var object = JSONObject()
        for key in values.keys.sorted() { object[key] = values[key] }
        return .object(object)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? object.data(indent: "\t").write(to: url, options: .atomic)
    }

    func exportData() -> Data { object.data(indent: "\t") }

    /// Importa valores; ignora los que no reconoce o no son válidos.
    func importData(_ data: Data) throws {
        guard let object = try JSON.parse(data).object else { return }
        for (key, value) in object.pairs where Settings.byID[key] != nil {
            // Los archivos .bbsettings de Blockbench envuelven cada valor en un objeto.
            set(key, value["value"] ?? value)
        }
    }

    static func title(_ definition: SettingDefinition) -> String { definition.title ?? tl("settings.\(definition.id)") }
    static func detail(_ definition: SettingDefinition) -> String { definition.detail ?? (Language.lookup("settings.\(definition.id).desc") ?? "").replacingOccurrences(of: "Blockbench", with: "BlockPixel") }

    static func choiceTitle(_ definition: SettingDefinition, _ option: String) -> String {
        if let title = definition.choiceTitles[option] { return title }
        if definition.id == "default_keyframe_interpolation" { return Interpolation(rawValue: option)?.title ?? option }
        return Language.lookup("settings.\(definition.id).\(option)") ?? option
    }

    static func categoryTitle(_ id: String) -> String { id == "textures" ? tr("Texturas", "Textures") : tl("settings.category.\(id)") }

    // MARK: Definiciones

    nonisolated(unsafe) static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    nonisolated(unsafe) static let all: [SettingDefinition] = {
        var list: [SettingDefinition] = []
        var category = ""
        func toggle(_ id: String, _ value: Bool, _ title: String? = nil, _ detail: String? = nil) {
            list.append(SettingDefinition(id: id, category: category, kind: .toggle, fallback: .bool(value), title: title, detail: detail))
        }
        func number(_ id: String, _ value: Double, _ low: Double, _ high: Double, step: Double = 1, _ title: String? = nil, _ detail: String? = nil) {
            list.append(SettingDefinition(id: id, category: category, kind: .number(min: low, max: high, step: step), fallback: .number(value),
                                          title: title, detail: detail))
        }
        func text(_ id: String, _ value: String) {
            list.append(SettingDefinition(id: id, category: category, kind: .text, fallback: .string(value)))
        }
        func choice(_ id: String, _ value: String, _ options: [String], _ title: String? = nil, _ detail: String? = nil, titles: [String: String] = [:]) {
            list.append(SettingDefinition(id: id, category: category, kind: .choice(options), fallback: .string(value), title: title, detail: detail,
                                          choiceTitles: titles))
        }

        category = "general"
        choice("language", Language.systemDefault, Language.names.map(\.id), nil, tr("Se aplica al volver a abrir la app.", "Applies the next time you open the app."), titles: Dictionary(uniqueKeysWithValues: Language.names.map { ($0.id, $0.name) }))
        number("recovery_save_interval", 30, 0, 3600)
        toggle("new_project_dialog", true, tr("Pedir los datos al crear un modelo", "Ask for details when creating a model"), tr("Nombre, modo y tamaño UV, y densidad de píxel.", "Name, UV mode and size, and pixel density."))

        category = "interface"
        choice("appearance", "system", ["system", "light", "dark"], tr("Apariencia", "Appearance"), tr("Clara, oscura o la misma que macOS.", "Light, dark or the same as macOS."),
               titles: ["system": tr("Como el sistema", "Same as system"), "light": tr("Clara", "Light"), "dark": tr("Oscura", "Dark")])
        choice("accent_color", "blockpixel", ["blockpixel", "system"], tr("Color de acento", "Accent color"), tr("El de cada modo de BlockPixel, o el elegido en macOS.", "The one of each BlockPixel mode, or the one chosen in macOS."),
               titles: ["blockpixel": "BlockPixel", "system": tr("El del sistema", "System")])
        toggle("hide_tab_bar", false)
        toggle("status_bar_modifier_keys", true)
        number("origin_size", 10, 2, 40)
        number("control_size", 10, 2, 40)
        toggle("motion_trails", true)
        toggle("seethrough_outline", false)
        toggle("back_faces", true, tr("Mostrar las caras vistas desde atrás", "Show faces seen from behind"),
               tr("Al editar, aparecen punteadas y se pueden elegir. Al pintar, animar y exportar no cambia nada.", "While editing they appear dotted and can be picked. Painting, animating and exporting are not affected."))
        toggle("outliner_colors", true)
        toggle("preview_checkerboard", false)
        toggle("uv_checkerboard", true)
        choice("display_uv", "selected_elements", ["selected_faces", "selected_elements", "all_elements"])
        toggle("timecode_frame_number", false)
        toggle("only_selected_bezier_handles", false)

        category = "preview"
        number("brightness", 50, 0, 400)
        toggle("shading", true)
        toggle("antialiasing", true)
        number("fov", 45, 1, 120)
        number("camera_near_plane", 1, 0.01, 100, step: 0.1)
        number("maximum_zoom_distance", 4000, 16, 100_000)
        choice("render_sides", "auto", ["auto", "front", "double"])
        toggle("constant_outlines", false)
        choice("tone_mapping", "none", ["none", "linear", "reinhard", "cineon", "aces_filmic", "agx", "neutral"])
        number("fps_limit", 144, 10, 1024)
        toggle("background_rendering", true)
        toggle("flipbook_textures_in_animation", true)
        number("volume", 80, 0, 200)
        toggle("audio_scrubbing", true)

        category = "controls"
        choice("navigation_style", "godot", ["godot", "blockbench", "blender", "maya"],
               tr("Navegación 3D", "3D navigation"),
               tr("Qué botones orbitan, desplazan y acercan la vista. Cada uno se puede cambiar en Atajos.",
                  "Which buttons orbit, pan and zoom the view. Each one can be changed in Shortcuts."),
               titles: ["godot": "Godot", "blockbench": "Blockbench", "blender": "Blender", "maya": "Maya"])
        choice("trackpad_scroll", "orbit", ["orbit", "pan", "zoom"],
               tr("Dos dedos en el trackpad", "Two fingers on the trackpad"),
               tr("Con Mayúsculas desplaza y con Comando acerca. Pellizcar siempre acerca.",
                  "Shift pans and Command zooms. Pinching always zooms."),
               titles: ["orbit": tr("Orbitar", "Orbit"), "pan": tr("Desplazar", "Pan"), "zoom": tr("Acercar", "Zoom")])
        toggle("emulate_middle_button", false, tr("Emular botón central con Opción", "Emulate middle button with Option"),
               tr("Opción + clic izquierdo actúa como el botón central, para usar el trackpad.",
                  "Option + left click acts as the middle button, for trackpads."))
        number("freelook_speed", 100, 1, 2000, tr("Velocidad al volar", "Freelook speed"),
               tr("Al mantener el botón derecho, WASD mueve la cámara. La rueda cambia la velocidad.",
                  "Holding the right button, WASD moves the camera. The wheel changes the speed."))
        toggle("invert_orbit_y", false, tr("Invertir órbita vertical", "Invert vertical orbit"))
        number("viewport_rotate_speed", 100, 10, 1000)
        number("viewport_zoom_speed", 100, 10, 1000)
        number("editor_2d_zoom_speed", 100, 10, 1000)
        toggle("double_click_switch_tools", true)
        toggle("canvas_unselect", true)
        number("selection_tolerance", 10, 1, 50)

        category = "edit"
        toggle("add_cube_dialog", true, tr("Pedir el tamaño al agregar un cubo", "Ask for the size when adding a cube"), tr("Apagado, usa el tamaño de cubo por defecto.", "When off, the default cube size is used."))
        toggle("undo_selections", false)
        number("undo_limit", 256, 1, 100_000)
        toggle("highlight_cubes", true)
        toggle("outliner_reveal_on_select", true)
        toggle("local_position_values", false)
        toggle("transform_cube_from_center", false)
        number("vertex_merge_distance", 0.1, 0, 1000, step: 0.01)
        toggle("stretch_linked", true)
        toggle("auto_keyframe", true)
        toggle("detect_flipbook_textures", true)

        category = "paint"
        choice("color_picker_style", "box", ["box", "wheel"])
        toggle("brush_cursor_2d", true)
        toggle("brush_cursor_3d", true)
        toggle("outlines_in_paint_mode", true)
        toggle("move_with_selection_tool", true)
        toggle("pick_color_opacity", false)
        toggle("pick_combined_color", false)
        toggle("color_picker_tool_switch", true)
        toggle("paint_through_transparency", true)
        toggle("paint_side_restrict", true)
        choice("opacity_range", "255", ["255", "100"])
        toggle("limit_brush_opacity_per_stroke", true)
        toggle("paint_with_stylus_only", false)
        choice("brush_opacity_modifier", "none", ["pressure", "tilt", "none"])
        choice("brush_size_modifier", "none", ["pressure", "tilt", "none"])
        choice("right_click_paint", "secondary", ["secondary", "eraser", "picker"],
               tr("Clic derecho al pintar", "Right click when painting"),
               tr("Qué hace el botón derecho sobre la textura, como en Aseprite.", "What the right button does on the texture, as in Aseprite."),
               titles: ["secondary": tr("Color secundario", "Secondary color"), "eraser": tr("Borrar", "Erase"),
                        "picker": tr("Tomar color", "Pick color")])

        category = "grid"
        toggle("grids", true)
        toggle("base_grid", true)
        toggle("large_grid", true)
        toggle("full_grid", false)
        toggle("large_box", false)
        number("large_grid_size", 3, 0, 2000)
        toggle("pixel_grid", false)
        toggle("painting_grid", true)
        number("image_editor_grid_size", 16, 1, 1024)
        toggle("ground_plane", false)
        toggle("ground_plane_double_side", false)

        category = "snapping"
        number("edit_size", 16, 1, 8192)
        number("shift_size", 64, 1, 8192)
        number("ctrl_size", 160, 1, 8192)
        number("ctrl_shift_size", 640, 1, 8192)
        toggle("negative_size", false)
        toggle("nearest_rectangle_select", false)

        category = "defaults"
        number("default_cube_size", 16, 0, 32)
        toggle("autouv", true)
        toggle("inherit_parent_color", false)
        toggle("create_rename", false)
        number("animation_snap", 24, 1, 500)
        choice("default_keyframe_interpolation", "linear", ["linear", "catmullrom", "bezier", "step"])
        toggle("uniform_keyframe", true)

        category = "textures"
        choice("new_texture_location", "embedded", ["embedded", "folder"],
               tr("Texturas nuevas", "New textures"),
               tr("Dónde se guardan al crearlas. Se puede cambiar cuando quieras en el panel Texturas.",
                  "Where they are stored when created. You can change it any time in the Textures panel."),
               titles: ["embedded": tr("Dentro del modelo", "Inside the model"), "folder": tr("En la carpeta de texturas", "In the textures folder")])
        toggle("trash_moved_textures", false, tr("Quitar el archivo anterior al mover", "Remove the old file when moving"),
               tr("Al cambiar una textura de lugar, el archivo anterior va a la Papelera.",
                  "When a texture changes place, the old file goes to the Trash."))
        toggle("reload_changed_textures", true, tr("Recargar texturas editadas fuera", "Reload textures edited elsewhere"),
               tr("Si guardas la imagen en otra aplicación, se actualiza sola mientras no tenga cambios aquí.",
                  "If you save the image in another app it updates by itself, unless it has changes here."))

        category = "application"
        number("recent_projects", 32, 0, 256)
        number("backup_interval", 10, 0, 1440)
        number("backup_retain", 30, 0, 3650)

        category = "export"
        choice("json_indentation", "tabs", ["tabs", "spaces_4", "spaces_2"])
        toggle("final_newline", false)
        toggle("minifiedout", false)
        choice("export_asset_paths", "relative", ["relative", "absolute", "both", "none"])
        toggle("embed_textures", true)
        toggle("minify_bbmodel", true)
        toggle("export_groups", true)
        choice("obj_face_export_mode", "both", ["both", "tris", "quads"])
        number("animation_sample_rate", 24, 1, 640)
        number("model_export_scale", 16, 0.0001, 4096, step: 0.1)
        text("credit", "Made with BlockPixel")
        return list
    }()
}

enum AppFolders {
    /// Carpeta de datos. `BLOCKPIXEL_HOME` permite aislar las pruebas de los datos reales.
    static let support: URL = {
        if let custom = ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] { return URL(fileURLWithPath: custom, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BlockPixel", isDirectory: true)
    }()

    static var backups: URL { support.appendingPathComponent("backups", isDirectory: true) }
}
