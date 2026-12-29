import Foundation
import simd

/// Wavefront OBJ con su .mtl y las imágenes. No guarda jerarquía ni animaciones: todo va en coordenadas del mundo.
enum OBJExport {
    static var format: ExportFormat {
        ExportFormat(id: "obj", title: "OBJ", fileExtension: { _ in "obj" }, export: { project, _, name in
            let scene = ExportScene(project, scale: nil)
            return ExportResult(main: model(scene, name), extras: [ExportFile(name: "\(name).mtl", data: materials(scene))] + scene.images)
        })
    }

    private static func number(_ value: Double) -> String { JSON.format(roundTo(value, 8)) }
    private static func line(_ text: String) -> String { text.components(separatedBy: .newlines).joined(separator: " ") }
    /// Muchos lectores cortan el nombre del material en el primer espacio.
    private static func materialName(_ material: ExportMaterial) -> String {
        material.name.components(separatedBy: .whitespacesAndNewlines).joined(separator: "_")
    }

    private static func model(_ scene: ExportScene, _ name: String) -> Data {
        let mode = Settings.shared.string("obj_face_export_mode")
        var output = "# \(Exporters.credit)\nmtllib \(line(name)).mtl\n"
        var pointBase = 1, cornerBase = 1, normalBase = 1
        for item in scene.items {
            guard let mesh = scene.meshes[item.node.id] else { continue }
            output += "\no \(line(item.name))\n"
            for point in mesh.points {
                let p = item.world.point(point) / scene.scale
                output += "v \(number(p.x)) \(number(p.y)) \(number(p.z))\n"
            }
            for uv in mesh.uvs { output += "vt \(number(uv.x)) \(number(1 - uv.y))\n" }
            // Las normales se repiten mucho: se escribe cada una una vez.
            let matrix = item.world.normalMatrix
            var known: [V3: Int] = [:], indices: [Int] = []
            for normal in mesh.normals {
                if let index = known[normal] { indices.append(index); continue }
                let n = matrix.direction(normal).normalizedOrZero
                output += "vn \(number(n.x)) \(number(n.y)) \(number(n.z))\n"
                indices.append(known.count)
                known[normal] = known.count
            }
            var current: Int?
            for face in mesh.faces {
                if face.material != current {
                    output += "usemtl \(materialName(scene.materials[face.material]))\n"
                    current = face.material
                }
                var polygons = [Array(face.corners)]
                if mode == "tris" {
                    let list = ExportMesh.triangles(face.corners)
                    polygons = stride(from: 0, to: list.count, by: 3).map { Array(list[$0..<$0 + 3]) }
                } else if mode == "quads", face.corners.count == 3 {
                    polygons[0].append(face.corners.lowerBound)
                }
                for polygon in polygons {
                    output += "f " + polygon.map { "\(pointBase + mesh.corners[$0])/\(cornerBase + $0)/\(normalBase + indices[$0])" }.joined(separator: " ") + "\n"
                }
            }
            pointBase += mesh.points.count
            cornerBase += mesh.corners.count
            normalBase += known.count
        }
        return Data(output.utf8)
    }

    private static func materials(_ scene: ExportScene) -> Data {
        var output = "# \(Exporters.credit)\n"
        for material in scene.materials {
            output += "\nnewmtl \(materialName(material))\nKd 1 1 1\nKs 0 0 0\nd 1\nillum 1\n"
            guard material.texture != nil else { continue }
            output += "map_Kd \(material.fileName)\n"
            if material.alpha != .opaque { output += "map_d \(material.fileName)\n" }
        }
        return Data(output.utf8)
    }
}
