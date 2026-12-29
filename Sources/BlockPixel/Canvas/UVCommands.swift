import AppKit
import simd

/// Acciones del editor UV. Actúan sobre lo elegido en él, o sobre todo lo visible.
extension Actions {
    private static let hasUV: (Editor) -> Bool = { $0.mode == .edit && !$0.uvFaces.isEmpty }

    private static func uv(_ id: String, _ category: String = "uv", _ symbol: String? = nil, keys: [KeyCombo] = [], title pair: (Phrase, Phrase)? = nil,
                           _ body: @escaping (inout Project, Set<UVFaceID>, Editor) -> Void) {
        add(id, category, symbol, keys: keys, title: pair, enabled: hasUV) { editor in
            let faces = editor.uvTargetFaces
            editor.document.perform(title(id)) { project, _ in body(&project, faces, editor) }
        }
    }

    /// Esquinas elegidas si se trabaja con vértices o aristas; si no, las caras completas.
    private static func target(_ editor: Editor, _ faces: Set<UVFaceID>) -> UVTarget {
        [.vertex, .edge].contains(editor.uvMode) && !editor.uvSelection.isEmpty ? .corners(editor.uvSelection) : .faces(faces)
    }

    static func packOptions(_ editor: Editor) -> UVTools.PackOptions {
        var options = UVTools.PackOptions()
        options.avoidUnselected = !editor.uvSelection.isEmpty
        return options
    }

    /// Avisa cuando las islas no entran, con el tamaño que haría falta.
    private static func report(_ result: UVTools.PackResult, _ editor: Editor) {
        editor.status(result.fits ? tr("\(result.islands) islas · \(Int(result.coverage * 100)) % de la textura", "\(result.islands) islands · \(Int(result.coverage * 100))% of the texture")
            : tr("No entran: agranda la textura a \(Int(result.suggestedSize.x)) × \(Int(result.suggestedSize.y))", "They don’t fit: enlarge the texture to \(Int(result.suggestedSize.x)) × \(Int(result.suggestedSize.y))"))
    }

    static func registerUV() {
        // Desplegar
        let methods: [(String, (Phrase, Phrase), UVTools.Method, [KeyCombo])] = [
            ("uv_unwrap", ("Desplegar por costuras", "Unwrap along seams"), .angleBased, [KeyCombo("u")]),
            ("uv_unwrap_conformal", ("Desplegar (conforme)", "Unwrap (conformal)"), .conformal, []),
            ("uv_smart", ("Proyección inteligente", "Smart projection"), .smart(angleLimit: 66), []),
            ("uv_per_face", ("Cada cara por separado", "Each face separately"), .perFace, []),
            ("uv_cube", ("Proyección de cubo", "Cube projection"), .cube, []),
            ("uv_cylinder", ("Proyección de cilindro", "Cylinder projection"), .cylinder, []),
            ("uv_sphere", ("Proyección de esfera", "Sphere projection"), .sphere, []),
            ("uv_lightmap", ("Para mapa de luces", "Lightmap pack"), .lightmap, []),
        ]
        for (id, pair, method, keys) in methods {
            uv(id, "unwrap", "square.grid.3x3.square", keys: keys, title: pair) { project, faces, editor in
                UVTools.unwrap(&project, faces, method: method, texelDensity: 1, margin: 1, pack: true)
            }
        }
        uv("uv_project_from_view", "unwrap", "eye") { project, faces, editor in
            let size = editor.viewport?.bounds.size ?? CGSize(width: 1, height: 1)
            UVTools.projectFromView(&project, faces, camera: editor.camera, aspect: Double(size.width / max(size.height, 1)))
        }
        uv("uv_follow_quads", "unwrap", title: ("Seguir cuadriláteros activos", "Follow active quads")) { project, faces, editor in
            if let active = editor.activeUVFace { UVTools.followActiveQuads(&project, faces, active: active) }
        }

        // Acomodar
        uv("uv_pack", "uv", "square.grid.2x2", keys: [KeyCombo("p", [.command, .option])], title: ("Acomodar islas", "Pack islands")) { project, faces, editor in
            report(UVTools.pack(&project, faces, options: packOptions(editor)), editor)
        }
        uv("uv_pack_texture", title: ("Acomodar islas y mover la textura", "Pack islands and move the texture")) { project, faces, editor in
            guard let id = editor.selection.texture else { return }
            let old = project, nodes = project.ordered
            // Las caras que comparten píxeles siguen juntas para no duplicarlos.
            let all = UVTools.allFaces(project, nodes).filter { face in project.uses(face, texture: id) }
            var options = UVTools.PackOptions()
            options.mergeOverlapping = true
            let result = UVTools.pack(&project, all, options: options)
            report(result, editor)
            if result.fits { TextureTemplate.transfer(from: old, to: &project, texture: id, nodes: nodes, clears: true) } else { project = old }
        }
        uv("uv_pack_fill", title: ("Acomodar y llenar la textura", "Pack and fill the texture")) { project, faces, editor in
            var options = packOptions(editor)
            (options.scaleToFit, options.keepTexelDensity) = (true, false)
            report(UVTools.pack(&project, faces, options: options), editor)
        }
        uv("uv_average_scale", title: ("Igualar escala de las islas", "Average island scale")) { project, faces, _ in UVTools.averageScale(&project, faces) }
        uv("uv_minimize_stretch", title: ("Reducir estiramiento", "Minimize stretch")) { project, faces, editor in
            // Con vértices elegidos, esos quedan fijos.
            let pinned = editor.uvMode == .vertex ? editor.uvSelection : []
            UVTools.minimizeStretch(&project, pinned.isEmpty ? faces : Set(editor.uvFaces), pinned: pinned)
        }
        uv("uv_straighten", title: ("Enderezar", "Straighten")) { project, faces, editor in
            if case .corners(let corners) = target(editor, faces) { UVTools.straighten(&project, corners) } else { UVTools.straighten(&project, faces) }
        }
        uv("uv_align_rotation", title: ("Enderezar la rotación de las islas", "Align island rotation")) { project, faces, _ in UVTools.alignRotation(&project, faces) }
        uv("uv_stitch", title: ("Coser con las caras vecinas", "Stitch to neighbors")) { project, faces, editor in UVTools.stitch(&project, Set(editor.uvFaces), fixed: faces.first) }
        uv("uv_split", title: ("Separar en su propia isla", "Split into its own island")) { project, faces, _ in UVTools.split(&project, faces) }
        uv("uv_weld", title: ("Unir vértices UV cercanos", "Weld nearby UV vertices")) { project, faces, editor in UVTools.weld(&project, target(editor, faces), distance: 1) }
        uv("merge_uv_vertices") { project, _, editor in UVTools.mergeCorners(&project, editor.uvSelection) }
        uv("connect_uv_faces") { project, faces, editor in if let active = editor.activeUVFace { UVTools.connectFaces(&project, faces, active: active) } }
        uv("uv_seams_from_islands", title: ("Costuras desde las islas", "Seams from islands")) { project, faces, _ in UVTools.seamsFromIslands(&project, faces) }
        uv("uv_sharp_seams", title: ("Costuras en aristas marcadas", "Seams on sharp edges")) { project, faces, _ in UVTools.markSharpSeams(&project, faces, angle: 45) }

        // Transformar
        for (id, symbol, angle) in [("uv_rotate_left", "rotate.left", -90.0), ("uv_rotate_right", "rotate.right", 90)] {
            uv(id, "uv", symbol) { project, faces, editor in UVTools.rotate(&project, target(editor, faces), degrees: angle) }
        }
        uv("uv_mirror_x", "uv", "arrow.left.and.right") { project, faces, editor in UVTools.mirror(&project, target(editor, faces), .horizontal) }
        uv("uv_mirror_y", "uv", "arrow.up.and.down") { project, faces, editor in UVTools.mirror(&project, target(editor, faces), .vertical) }
        uv("uv_snap", "uv", "square.grid.3x3", title: ("Ajustar a los píxeles", "Snap to pixels")) { project, faces, editor in UVTools.snapToPixels(&project, target(editor, faces)) }
        uv("uv_snap_islands", title: ("Ajustar islas enteras a los píxeles", "Snap whole islands to pixels")) { project, faces, editor in UVTools.snapToPixels(&project, .faces(faces), wholeIslands: true) }
        uv("uv_fit", title: ("Estirar a toda la textura", "Stretch to the whole texture")) { project, faces, _ in UVTools.fitToTexture(&project, faces) }
        uv("uv_maximize") { project, faces, _ in UVTools.maximize(&project, faces) }
        uv("uv_auto") { project, faces, _ in UVTools.autoUV(&project, faces) }
        uv("uv_rel_auto") { project, faces, _ in UVTools.relativeAuto(&project, faces) }
        uv("uv_turn_mapping") { project, faces, _ in UVTools.turnMapping(&project, faces) }

        // Alinear
        let alignments: [(String, (Phrase, Phrase), UVTools.Alignment)] = [
            ("uv_align_auto", ("Alinear en una línea", "Align in a line"), .auto), ("uv_align_left", ("Alinear a la izquierda", "Align left"), .left),
            ("uv_align_center_x", ("Centrar en horizontal", "Center horizontally"), .centerX), ("uv_align_right", ("Alinear a la derecha", "Align right"), .right),
            ("uv_align_top", ("Alinear arriba", "Align top"), .top), ("uv_align_center_y", ("Centrar en vertical", "Center vertically"), .centerY), ("uv_align_bottom", ("Alinear abajo", "Align bottom"), .bottom),
        ]
        for (id, pair, alignment) in alignments { uv(id, "uv_align", title: pair) { project, faces, editor in UVTools.align(&project, target(editor, faces), alignment) } }
        uv("uv_distribute_x", "uv_align", title: ("Distribuir en horizontal", "Distribute horizontally")) { project, faces, _ in UVTools.distribute(&project, faces, .horizontal) }
        uv("uv_distribute_y", "uv_align", title: ("Distribuir en vertical", "Distribute vertically")) { project, faces, _ in UVTools.distribute(&project, faces, .vertical) }

        // Selección
        let finders: [(String, (Phrase, Phrase), (Project, Set<UVFaceID>) -> Set<UVFaceID>)] = [
            ("uv_select_overlapping", ("Seleccionar superpuestas", "Select overlapping"), { UVTools.overlapping($0, $1) }),
            ("uv_select_flipped", ("Seleccionar invertidas", "Select flipped"), { UVTools.flipped($0, $1) }),
            ("uv_select_outside", ("Seleccionar fuera de la textura", "Select out of bounds"), { UVTools.outOfBounds($0, $1) }),
        ]
        for (id, pair, find) in finders {
            add(id, "uv", title: pair, enabled: hasUV) { editor in
                let found = find(editor.project, Set(editor.uvFaces))
                editor.uvSelection = Set(found.flatMap { editor.uvContour($0).map(\.id) })
                editor.status(found.isEmpty ? tr("Ninguna cara", "No faces") : tr("\(found.count) caras", "\(found.count) faces"))
            }
        }
    }
}

extension Editor {
    /// Cara de referencia para las herramientas que copian de una a las demás.
    var activeUVFace: UVFaceID? {
        let faces = uvTargetFaces
        return faces.first { $0.node == selection.active } ?? faces.first
    }
}

extension Project {
    func uses(_ face: UVFaceID, texture id: String) -> Bool {
        guard let node = self[face.node] else { return false }
        if let mesh = node.mesh { return mesh.faces[face.face].texture == .id(id) }
        return (node.cube?.faces[face.face].texture ?? node.billboard?.face.texture) == .id(id)
    }
}
