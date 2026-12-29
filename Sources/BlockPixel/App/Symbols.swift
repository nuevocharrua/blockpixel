import SwiftUI

/// Iconos de las órdenes que no traen uno propio. Las pruebas exigen que toda orden tenga icono y que exista.
enum Symbols {
    static let byAction: [String: String] = [
        // Archivo y edición
        "save_project_as": "square.and.arrow.down.on.square", "save_project_incremental": "plus.square.on.square", "export_again": "arrow.up.forward.square", "close_project": "xmark",
        "duplicate_project": "macwindow.on.rectangle", "reference_image_from_clipboard": "doc.on.clipboard", "toggle_all_reference_images": "eye",
        "select_all": "checkmark.square", "unselect_all": "square.dashed", "invert_selection": "circle.lefthalf.filled.inverse",
        // Modelo
        "flip_x": "x.square", "flip_y": "y.square", "flip_z": "z.square", "flip_in_place_x": "x.square.fill", "flip_in_place_y": "y.square.fill", "flip_in_place_z": "z.square.fill",
        "center_lateral": "scope", "center_x": "x.square", "center_y": "y.square", "center_z": "z.square", "apply_mesh_rotation": "checkmark.circle", "remove_blank_faces": "eraser",
        "apply_mirror_modeling": "arrow.left.and.right.righttriangle.left.righttriangle.right.fill", "hide_everything_except_selection": "eye.slash", "sort_outliner": "arrow.up.arrow.down",
        "add_to_collection": "rectangle.stack.badge.plus", "collapse_groups": "rectangle.compress.vertical", "unfold_groups": "rectangle.expand.vertical",
        "move_up": "arrow.up.forward", "move_down": "arrow.down.backward", "move_left": "arrow.left", "move_right": "arrow.right", "move_forth": "arrow.up", "move_back": "arrow.down",
        // Malla y splines
        "extrude_individual": "square.stack.3d.up", "switch_face_crease": "line.diagonal.arrow", "merge_by_distance": "arrow.down.right.and.arrow.up.left", "fix_non_planar": "square.split.diagonal",
        "select_linked": "point.3.connected.trianglepath.dotted", "grow_selection": "plus.viewfinder", "shrink_selection": "minus.magnifyingglass", "set_vertex_weights": "dumbbell",
        "extrude_spline_selection": "arrow.up.right", "divide_spline_curve": "plus.circle", "split_spline": "scissors", "merge_splines": "link", "weight_brush_xray": "eye.circle",
        // Textura
        "export_texture_copy": "doc.badge.arrow.up", "invert_colors": "circle.righthalf.filled", "limit_to_palette": "swatchpalette", "replace_color": "arrow.left.arrow.right.circle",
        "outline_outside": "square.dashed", "outline_inside": "square.inset.filled", "split_rgb_into_layers": "square.3.layers.3d", "split_alpha_into_layer": "square.3.layers.3d.top.filled",
        "clear_unused_texture_space": "eraser.line.dashed", "generate_normal_map": "mountain.2", "generate_pbr_map": "circle.hexagongrid", "append_to_template": "square.grid.3x1.folder.badge.plus",
        "expand_texture_selection": "arrow.up.left.and.arrow.down.right", "shrink_texture_selection": "arrow.down.right.and.arrow.up.left", "brush_bigger": "plus.circle", "brush_smaller": "minus.circle",
        "pixel_perfect_drawing": "scribble", "symmetry_x": "square.split.2x1", "symmetry_y": "square.split.1x2", "image_tiled_view": "square.grid.3x3", "image_onion_skin_view": "square.stack.3d.down.right",
        "disable_texture_layers": "square", "duplicate_layer": "plus.square.on.square", "resolve_layer_group": "folder.badge.minus", "layer_to_texture_size": "arrow.up.left.and.arrow.down.right.square",
        // UV
        "uv_unwrap": "scissors", "uv_unwrap_conformal": "circle.grid.cross", "uv_smart": "wand.and.stars", "uv_per_face": "square.grid.2x2", "uv_cube": "cube", "uv_cylinder": "cylinder", "uv_sphere": "globe",
        "uv_lightmap": "lightbulb", "uv_follow_quads": "arrow.turn.down.right", "uv_pack_texture": "photo.stack", "uv_pack_fill": "arrow.up.backward.and.arrow.down.forward.square", "uv_average_scale": "equal.square",
        "uv_minimize_stretch": "circle.lefthalf.filled", "uv_straighten": "ruler", "uv_align_rotation": "angle", "uv_stitch": "bandage", "uv_split": "rectangle.split.2x1", "uv_weld": "smallcircle.circle",
        "merge_uv_vertices": "arrow.triangle.merge", "connect_uv_faces": "link", "uv_seams_from_islands": "rectangle.dashed", "uv_sharp_seams": "triangle", "uv_snap_islands": "square.grid.3x3.topleft.filled",
        "uv_fit": "arrow.up.left.and.arrow.down.right.square", "uv_maximize": "arrow.up.left.and.down.right.magnifyingglass", "uv_auto": "sparkles", "uv_rel_auto": "sparkle", "uv_turn_mapping": "rotate.right",
        "uv_apply_all": "square.on.square", "uv_cycle": "arrow.triangle.2.circlepath", "uv_cycle_invert": "arrow.triangle.2.circlepath.circle",
        "uv_align_auto": "line.3.horizontal", "uv_align_left": "align.horizontal.left", "uv_align_center_x": "align.horizontal.center", "uv_align_right": "align.horizontal.right", "uv_align_top": "align.vertical.top",
        "uv_align_center_y": "align.vertical.center", "uv_align_bottom": "align.vertical.bottom", "uv_distribute_x": "distribute.horizontal.center", "uv_distribute_y": "distribute.vertical.center",
        "uv_select_overlapping": "square.on.square", "uv_select_flipped": "arrow.left.arrow.right.square", "uv_select_outside": "rectangle.portrait.and.arrow.right",
        // Animación
        "previous_keyframe": "backward.frame", "next_keyframe": "forward.frame", "set_animation_end": "arrow.right.to.line", "add_keyframe_rotation": "arrow.triangle.2.circlepath",
        "add_keyframe_position": "arrow.up.and.down.and.arrow.left.and.right", "add_keyframe_scale": "arrow.up.left.and.arrow.down.right", "move_keyframe_back": "arrow.left", "move_keyframe_forth": "arrow.right",
        "interpolation_linear": "line.diagonal", "interpolation_catmullrom": "scribble.variable", "interpolation_bezier": "point.topleft.down.to.point.bottomright.curvepath", "interpolation_step": "stairs",
        "reset_keyframe": "arrow.counterclockwise", "round_keyframe_values": "number", "resolve_keyframe_expressions": "function", "reset_keyframe_handles": "arrow.uturn.backward", "optimize_animation": "sparkles",
        "bake_ik_animation": "flame", "bake_animation_into_model": "checkmark.seal", "merge_animation": "arrow.triangle.merge", "retarget_animators": "arrow.triangle.swap", "save_animation_preset": "star",
        "apply_animation_preset": "star.fill", "keyframe_column_create": "plus.diamond", "keyframe_column_select": "rectangle.portrait", "keyframe_select_before_playhead": "arrow.left.to.line",
        "keyframe_select_after_playhead": "arrow.right.to.line", "move_graph_keyframes_up": "arrow.up", "move_graph_keyframes_down": "arrow.down", "set_timeline_range_start": "chevron.left.to.line",
        "set_timeline_range_end": "chevron.right.to.line", "disable_timeline_range": "xmark.circle",
        // Vista
        "camera_initial": "house", "camera_north": "n.square", "camera_south": "s.square", "camera_east": "e.square", "camera_west": "w.square", "camera_top": "arrow.up.square", "camera_bottom": "arrow.down.square",
        "split_screen_single": "square", "split_screen_double_horizontal": "square.split.2x1", "split_screen_quad": "square.split.2x2", "view_mode_textured": "photo", "view_mode_solid": "cube.fill",
        "view_mode_normal": "arrow.up.right.circle", "view_mode_uv": "checkerboard.rectangle", "view_mode_material": "circle.hexagongrid.fill", "view_mode_vertex_weight": "dumbbell", "view_mode_wireframe": "cube.transparent",
        "view_mode": "arrow.right.circle", "toggle_shading": "shadow", "toggle_all_grids": "grid", "pixel_grid": "squareshape.split.3x3", "painting_grid": "square.grid.3x3", "preview_checkerboard": "checkerboard.rectangle",
        "toggle_ground_plane": "square.3.layers.3d.bottom.filled", "toggle_motion_trails": "point.topleft.down.to.point.bottomright.curvepath", "seethrough_outline": "square.on.square.dashed",
        "cycle_paint_layout": "arrow.left.arrow.right", "zoom_canvas_fit": "arrow.up.left.and.arrow.down.right", "swap_tools": "arrow.2.squarepath", "transform_space_global": "globe", "transform_space_local": "cube",
        "transform_space_bone": "folder", "transform_space_normal": "arrow.up.to.line", "toggle_transform_space": "arrow.triangle.2.circlepath",
    ]
}

/// Entrada de menú con icono, para los menús escritos en SwiftUI.
struct MenuItem: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: String, _ symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) { (self.title, self.symbol, self.role, self.action) = (title, symbol, role, action) }

    /// Una orden registrada, con su nombre, su icono y su disponibilidad.
    @MainActor init(_ id: String, in editor: Editor) {
        self.init(Actions.title(id), Actions.byID[id]?.symbol ?? "circle") { Actions.run(id, editor) }
        isEnabled = Actions.byID[id]?.enabled(editor) ?? false
    }

    private var isEnabled = true

    var body: some View { Button(role: role, action: action) { Label(title, systemImage: symbol) }.labelStyle(.titleAndIcon).disabled(!isEnabled) }
}
