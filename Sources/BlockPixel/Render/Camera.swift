import CoreGraphics
import Foundation
import simd

/// Cámara orbital con el comportamiento del editor de Godot: gira alrededor de un punto,
/// se desplaza con él y puede volar en primera persona.
struct Camera: Equatable {
    /// Punto alrededor del que orbita.
    var target = V3(0, 8, 0)
    var distance = 64.0
    /// Grados. Yaw 0 mira hacia -Z; pitch positivo mira desde arriba.
    var yaw = 215.0
    var pitch = 25.0
    var isOrthographic = false
    var fov = 45.0
    var near = 1.0

    enum Preset: String, CaseIterable {
        case initial, top, bottom, south, north, east, west

        /// Vista contraria, como al repetir el atajo con Mayúsculas en Godot.
        var opposite: Preset {
            switch self {
            case .top: return .bottom
            case .bottom: return .top
            case .south: return .north
            case .north: return .south
            case .east: return .west
            case .west: return .east
            case .initial: return .initial
            }
        }
    }

    var orientation: Quat {
        Quat(angle: radians(yaw), axis: .unitY) * Quat(angle: radians(-pitch), axis: .unitX)
    }

    /// Dirección hacia donde mira.
    var forward: V3 { orientation.act(V3(0, 0, -1)) }
    var right: V3 { orientation.act(.unitX) }
    var up: V3 { orientation.act(.unitY) }

    var eye: V3 {
        get { target - forward * distance }
        set { target = newValue + forward * distance }
    }

    var view: M4 {
        var matrix = M4(rotation: orientation)
        matrix.columns.3 = V4(eye, 1)
        return matrix.inverse
    }

    /// Alto visible del mundo a la distancia del punto de órbita.
    var visibleHeight: Double { 2 * distance * tan(radians(fov) / 2) }

    func projection(aspect: Double) -> M4 {
        let far = max(4000, distance * 8 + 2000)
        if isOrthographic {
            let half = visibleHeight / 2
            // El rango de profundidad va centrado para que no se recorte lo que queda detrás de la cámara.
            return .orthographic(halfWidth: half * aspect, halfHeight: half, near: -far, far: far)
        }
        // Acercarse a un detalle pequeño no debe recortarlo.
        return .perspective(fovY: radians(fov), aspect: aspect, near: min(near, max(0.01, distance * 0.05)), far: far)
    }

    func viewProjection(aspect: Double) -> M4 { projection(aspect: aspect) * view }

    /// Rayo por un punto de la vista. `point` va de arriba a la izquierda hacia abajo a la derecha.
    func ray(at point: CGPoint, in size: CGSize) -> Ray {
        let aspect = Double(size.width / max(size.height, 1))
        let x = Double(point.x / max(size.width, 1)) * 2 - 1, y = 1 - Double(point.y / max(size.height, 1)) * 2
        let half = tan(radians(fov) / 2)
        if isOrthographic {
            let offset = right * (x * half * distance * aspect) + up * (y * half * distance)
            return Ray(origin: eye + offset - forward * 4000, direction: forward)
        }
        return Ray(origin: eye, direction: (forward + right * (x * half * aspect) + up * (y * half)).normalizedOrZero)
    }

    /// Punto de la vista donde cae una posición; nil si queda detrás de la cámara.
    func screen(_ point: V3, in size: CGSize) -> CGPoint? {
        let p = viewProjection(aspect: Double(size.width / max(size.height, 1))).project(point)
        guard isOrthographic || p.w > 1e-6 else { return nil }
        return CGPoint(x: (p.x + 1) / 2 * size.width, y: (1 - p.y) / 2 * size.height)
    }

    /// Tamaño en el mundo de un punto de pantalla a la altura de `position`.
    func worldSize(perPointAt position: V3, viewHeight: Double) -> Double {
        let depth = isOrthographic ? distance : max(1e-3, simd_dot(position - eye, forward))
        return 2 * depth * tan(radians(fov) / 2) / max(viewHeight, 1)
    }

    // MARK: Movimientos

    mutating func orbit(dx: Double, dy: Double) {
        yaw = trimDegrees(yaw - dx)
        pitch = clamp(pitch + dy, -90, 90)
    }

    mutating func pan(dx: Double, dy: Double, viewHeight: Double) {
        let scale = visibleHeight / max(viewHeight, 1)
        target += (right * -dx + up * dy) * scale
    }

    /// `factor` menor que 1 acerca. Con `toward`, el punto bajo el cursor queda quieto.
    mutating func zoom(_ factor: Double, toward ray: Ray? = nil, limit: Double = 4000) {
        let next = clamp(distance * factor, 0.05, limit)
        if let ray {
            let anchor = ray.hitPlane(point: target, normal: forward) ?? target
            target = anchor + (target - anchor) * (next / distance)
        }
        distance = next
    }

    /// Mira alrededor sin mover la cámara.
    mutating func look(dx: Double, dy: Double) {
        let position = eye
        orbit(dx: dx, dy: dy)
        eye = position
    }

    mutating func fly(_ direction: V3) {
        target += right * direction.x + V3.unitY * direction.y + forward * direction.z
    }

    mutating func frame(_ box: AABB) {
        guard !box.isEmpty else { return }
        target = box.center
        distance = max(4, box.radius / sin(radians(fov) / 2) * 1.25)
    }

    mutating func set(_ preset: Preset) {
        switch preset {
        case .initial: (yaw, pitch) = (215, 25)
        case .top: (yaw, pitch) = (0, 90)
        case .bottom: (yaw, pitch) = (0, -90)
        case .south: (yaw, pitch) = (0, 0)
        case .north: (yaw, pitch) = (180, 0)
        case .east: (yaw, pitch) = (90, 0)
        case .west: (yaw, pitch) = (-90, 0)
        }
    }

    /// Transición suave entre dos vistas, por el camino más corto.
    static func interpolate(_ a: Camera, _ b: Camera, _ t: Double) -> Camera {
        let s = t * t * (3 - 2 * t)
        var result = b
        result.target = a.target + (b.target - a.target) * s
        result.distance = exp(lerp(log(a.distance), log(b.distance), s))
        result.yaw = a.yaw + trimDegrees(b.yaw - a.yaw) * s
        result.pitch = lerp(a.pitch, b.pitch, s)
        return result
    }
}
