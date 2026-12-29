import AppKit
import simd

/// Manipulador 3D con la forma del de Godot: flechas, planos y anillos de tamaño fijo en pantalla.
struct Gizmo {
    enum Handle: Equatable {
        case axis(Int)
        case plane(Int)
        case ring(Int)
        /// Gira alrededor de la dirección de la vista.
        case screenRing
        /// Lado de la caja: eje y sentido.
        case side(Int, Int)
        case center

        var axis: Int? {
            switch self {
            case .axis(let axis), .plane(let axis), .ring(let axis), .side(let axis, _): return axis
            default: return nil
            }
        }
    }

    enum Kind { case move, rotate, scale }

    var kind: Kind
    var position: V3
    var orientation: Quat
    /// Caja en ejes del gizmo; al redimensionar las manijas quedan sobre sus lados.
    var extent: (low: V3, high: V3)?
    var uniform = false
    /// Mueve lados de cubo: derecho los empuja y de costado convierte el cubo en malla.
    var movesSides = false
    /// Color del punto central; el de selección cuando mueve vértices, aristas o caras.
    var centerColor = Pixel.white

    func axis(_ index: Int) -> V3 { orientation.act(.unit(index)) }

    /// Largo de las flechas en el mundo.
    func size(_ camera: Camera, viewHeight: Double) -> Double {
        camera.worldSize(perPointAt: position, viewHeight: viewHeight) * 9 * Settings.shared.double("control_size")
    }

    private func sidePosition(_ axis: Int, _ side: Int, _ size: Double) -> V3 {
        let gap = size * 0.28
        guard let extent else { return position + self.axis(axis) * (Double(side) * size) }
        let middle = (extent.low + extent.high) / 2
        var local = middle
        local[axis] = side > 0 ? extent.high[axis] + gap : extent.low[axis] - gap
        return position + orientation.act(local)
    }

    /// Dónde queda una manija, para poner la medida a su lado.
    func anchor(_ handle: Handle, camera: Camera, viewHeight: Double) -> V3 {
        let size = size(camera, viewHeight: viewHeight)
        if case .side(let axis, let side) = handle { return sidePosition(axis, side, size) }
        return position
    }

    // MARK: Dibujo

    func draw(_ overlay: inout Overlay, camera: Camera, viewHeight: Double, highlighted: Handle?) {
        let size = size(camera, viewHeight: viewHeight)
        func color(_ handle: Handle) -> Pixel { handle == highlighted ? Palette.highlight : Palette.axis(handle.axis ?? 0) }
        switch kind {
        case .move:
            for i in 0..<3 {
                let direction = axis(i), c = color(.axis(i))
                // Una flecha vista de punta no se puede arrastrar bien.
                guard abs(simd_dot(direction, viewDirection(camera))) < 0.985 else { continue }
                overlay.front.line(position + direction * size * 0.12, position + direction * size * 0.8, c, width: 3)
                overlay.front.cone(base: position + direction * size * 0.78, tip: position + direction * size, radius: size * 0.065, c)
            }
            for i in 0..<3 {
                let c = color(.plane(i)), corners = planeCorners(i, size)
                guard abs(simd_dot(axis(i), viewDirection(camera))) > 0.12 else { continue }
                overlay.front.quad(corners[0], corners[1], corners[2], corners[3], c.alpha(highlighted == .plane(i) ? 200 : 110))
                overlay.front.polyline(corners, c, width: 1.5, closed: true)
            }
            overlay.front.point(position, highlighted == .center ? Palette.highlight : centerColor, size: 12)
        case .rotate:
            let view = viewDirection(camera)
            for i in 0..<3 {
                let points = Overlay.circle(position, normal: axis(i), radius: size), c = color(.ring(i))
                for j in points.indices {
                    let a = points[j], b = points[(j + 1) % points.count]
                    // La mitad de atrás se ve tenue.
                    let front = simd_dot((a + b) / 2 - position, view) < size * 0.05
                    overlay.front.line(a, b, front ? c : c.alpha(45), width: front ? 3 : 1.2)
                }
            }
            overlay.front.circle(position, normal: view, radius: size * 1.14, highlighted == .screenRing ? Palette.highlight : Pixel(230, 230, 235, 150), width: 2)
        case .scale:
            for i in 0..<3 {
                for side in extent == nil ? [1] : [1, -1] {
                    let handle = Handle.side(i, side), c = color(handle), tip = sidePosition(i, side, size)
                    let start = extent == nil ? position : tip - axis(i) * (Double(side) * size * 0.28)
                    overlay.front.line(start, tip, c, width: 2.5)
                    let half = size * 0.05
                    overlay.front.solidBox(tip, axis(0) * half, axis(1) * half, axis(2) * half, c)
                }
            }
            if uniform { overlay.front.point(position, highlighted == .center ? Palette.highlight : centerColor, size: 13, round: false) }
        }
    }

    private func viewDirection(_ camera: Camera) -> V3 { camera.isOrthographic ? camera.forward : (position - camera.eye).normalizedOrZero }

    private func planeCorners(_ index: Int, _ size: Double) -> [V3] {
        let u = axis((index + 1) % 3), v = axis((index + 2) % 3), a = size * 0.24, b = size * 0.42
        return [position + u * a + v * a, position + u * b + v * a, position + u * b + v * b, position + u * a + v * b]
    }

    // MARK: Detección

    func hit(_ point: CGPoint, camera: Camera, size view: CGSize) -> Handle? {
        let size = size(camera, viewHeight: Double(view.height))
        func screen(_ p: V3) -> CGPoint? { camera.screen(p, in: view) }
        func distance(_ a: V3, _ b: V3) -> Double {
            guard let a = screen(a), let b = screen(b) else { return .infinity }
            return Gizmo.distance(point, a, b)
        }
        switch kind {
        case .move:
            if let center = screen(position), hypot(center.x - point.x, center.y - point.y) < 9 { return .center }
            for i in 0..<3 where abs(simd_dot(axis(i), viewDirection(camera))) > 0.12 {
                let corners = planeCorners(i, size).compactMap(screen)
                if corners.count == 4, Gizmo.contains(corners, point) { return .plane(i) }
            }
            let nearest = (0..<3).filter { abs(simd_dot(axis($0), viewDirection(camera))) < 0.985 }
                .map { ($0, distance(position + axis($0) * size * 0.12, position + axis($0) * size)) }.min { $0.1 < $1.1 }
            return nearest.flatMap { $0.1 < 9 ? .axis($0.0) : nil }
        case .rotate:
            let view = viewDirection(camera)
            var best: (Handle, Double)?
            for i in 0..<3 {
                let points = Overlay.circle(position, normal: axis(i), radius: size)
                for j in points.indices {
                    let a = points[j], b = points[(j + 1) % points.count]
                    guard simd_dot((a + b) / 2 - position, view) < size * 0.05 else { continue }
                    let d = distance(a, b)
                    if d < best?.1 ?? 8 { best = (.ring(i), d) }
                }
            }
            if let best { return best.0 }
            let outer = Overlay.circle(position, normal: view, radius: size * 1.14)
            return outer.indices.contains { distance(outer[$0], outer[($0 + 1) % outer.count]) < 7 } ? .screenRing : nil
        case .scale:
            if uniform, let center = screen(position), hypot(center.x - point.x, center.y - point.y) < 9 { return .center }
            var best: (Handle, Double)?
            for i in 0..<3 {
                for side in extent == nil ? [1] : [1, -1] {
                    let tip = sidePosition(i, side, size)
                    let start = extent == nil ? position + axis(i) * size * 0.15 : tip - axis(i) * (Double(side) * size * 0.28)
                    let d = distance(start, tip)
                    if d < best?.1 ?? 9 { best = (.side(i, side), d) }
                }
            }
            return best?.0
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let d = V2(Double(b.x - a.x), Double(b.y - a.y)), q = V2(Double(p.x - a.x), Double(p.y - a.y))
        let length = simd_dot(d, d)
        return (q - d * (length > 0 ? clamp(simd_dot(q, d) / length, 0, 1) : 0)).length
    }

    static func contains(_ polygon: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }

    // MARK: Arrastre

    /// Desplazamiento del arrastre desde `start` hasta `ray`, en el mundo.
    func translation(_ handle: Handle, from start: Ray, to ray: Ray, camera: Camera) -> V3? {
        switch handle {
        case .axis(let i), .side(let i, _):
            guard let a = start.closestParameter(onLine: position, axis: axis(i)), let b = ray.closestParameter(onLine: position, axis: axis(i)) else { return nil }
            return axis(i) * (b - a)
        case .plane(let i):
            guard let a = start.hitPlane(point: position, normal: axis(i)), let b = ray.hitPlane(point: position, normal: axis(i)) else { return nil }
            return b - a
        case .center:
            let normal = camera.forward
            guard let a = start.hitPlane(point: position, normal: normal), let b = ray.hitPlane(point: position, normal: normal) else { return nil }
            return b - a
        case .ring, .screenRing: return nil
        }
    }

    /// Ángulo en grados que recorre el arrastre alrededor del anillo.
    func angle(_ handle: Handle, from start: CGPoint, to point: CGPoint, camera: Camera, size view: CGSize) -> Double? {
        let normal = handle == .screenRing ? -viewDirection(camera) : axis(handle.axis ?? 0)
        let facing = simd_dot(normal, viewDirection(camera))
        if abs(facing) > 0.15 {
            guard let a = camera.ray(at: start, in: view).hitPlane(point: position, normal: normal),
                  let b = camera.ray(at: point, in: view).hitPlane(point: position, normal: normal) else { return nil }
            let u = a - position, v = b - position
            return degrees(atan2(simd_dot(simd_cross(u, v), normal), simd_dot(u, v)))
        }
        // Anillo casi de canto: usa el movimiento a lo largo de su proyección.
        let along = simd_cross(normal, viewDirection(camera)).normalizedOrZero
        guard let origin = camera.screen(position, in: view), let end = camera.screen(position + along, in: view) else { return nil }
        let direction = V2(Double(end.x - origin.x), Double(end.y - origin.y))
        guard direction.length > 1e-9 else { return nil }
        return simd_dot(V2(Double(point.x - start.x), Double(point.y - start.y)), direction / direction.length)
    }
}
