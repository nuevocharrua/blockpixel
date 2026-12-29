import Foundation
import simd

/// STL: solo triángulos en coordenadas del mundo, sin texturas. Como Blockbench, conserva
/// las unidades del modelo (una unidad suele leerse como un milímetro).
enum STLExport {
    static var format: ExportFormat {
        ExportFormat(id: "stl", title: "STL", options: [.encoding()], fileExtension: { _ in "stl" }, export: { project, options, name in
            let scene = ExportScene(project, scale: 1)
            var triangles: [[V3]] = []
            for item in scene.items {
                guard let mesh = scene.meshes[item.node.id] else { continue }
                let points = mesh.points.map(item.world.point)
                for face in mesh.faces {
                    let corners = ExportMesh.triangles(face.corners).map { points[mesh.corners[$0]] }
                    for i in stride(from: 0, to: corners.count, by: 3) { triangles.append(Array(corners[i..<i + 3])) }
                }
            }
            return ExportResult(main: options["encoding"]?.string == "binary" ? binary(triangles) : ascii(triangles, name))
        })
    }

    private static func normal(_ t: [V3]) -> V3 { simd_cross(t[1] - t[0], t[2] - t[0]).normalizedOrZero }

    private static func binary(_ triangles: [[V3]]) -> Data {
        // La cabecera no puede empezar con "solid": se confundiría con la variante de texto.
        let header = Array("STL \(Exporters.credit)".utf8.prefix(80))
        var data = Data(header + [UInt8](repeating: 0, count: 80 - header.count))
        data.append(little: UInt32(triangles.count))
        for triangle in triangles {
            for vector in [normal(triangle)] + triangle { for axis in 0..<3 { data.append(little: Float(vector[axis]).bitPattern) } }
            data.append(little: UInt16(0))
        }
        return data
    }

    private static func ascii(_ triangles: [[V3]], _ name: String) -> Data {
        func text(_ v: V3) -> String { "\(Float(v.x)) \(Float(v.y)) \(Float(v.z))" }
        let title = name.components(separatedBy: .newlines).joined(separator: " ")
        var output = "solid \(title)\n"
        for triangle in triangles {
            output += "\tfacet normal \(text(normal(triangle)))\n\t\touter loop\n"
            for point in triangle { output += "\t\t\tvertex \(text(point))\n" }
            output += "\t\tendloop\n\tendfacet\n"
        }
        return Data((output + "endsolid \(title)\n").utf8)
    }
}
