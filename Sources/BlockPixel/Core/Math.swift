import Foundation
import simd

typealias V2 = SIMD2<Double>
typealias V3 = SIMD3<Double>
typealias V4 = SIMD4<Double>
typealias M4 = simd_double4x4
typealias Quat = simd_quatd

extension Int {
    /// Entero más cercano que se puede representar. Un archivo dañado puede traer infinitos o números enormes, y
    /// convertirlos directamente cierra el programa.
    init(saturating value: Double) { self = value.isNaN ? 0 : Int(Swift.min(Swift.max(value, -9e15), 9e15)) }
}

@inline(__always) func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T { min(max(value, low), high) }
@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
@inline(__always) func degrees(_ radians: Double) -> Double { radians * 180 / .pi }

/// Redondea a `digits` decimales; evita ruido como 0.30000000000000004 en los archivos.
func roundTo(_ value: Double, _ digits: Int) -> Double {
    let factor = pow(10, Double(digits))
    let result = (value * factor).rounded() / factor
    return result == 0 ? 0 : result
}

func roundTo(_ value: V3, _ digits: Int) -> V3 {
    V3(roundTo(value.x, digits), roundTo(value.y, digits), roundTo(value.z, digits))
}

func roundTo(_ value: V2, _ digits: Int) -> V2 { V2(roundTo(value.x, digits), roundTo(value.y, digits)) }

/// Lleva un ángulo en grados al rango (-180, 180].
func trimDegrees(_ value: Double) -> Double {
    var result = value.truncatingRemainder(dividingBy: 360)
    if result > 180 { result -= 360 } else if result <= -180 { result += 360 }
    return result
}

extension SIMD3 where Scalar == Double {
    static let unitX = V3(1, 0, 0)
    static let unitY = V3(0, 1, 0)
    static let unitZ = V3(0, 0, 1)

    static func unit(_ axis: Int) -> V3 {
        var result = V3.zero
        result[axis] = 1
        return result
    }

    var length: Double { simd_length(self) }
    var float: SIMD3<Float> { SIMD3<Float>(self) }
    var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }

    /// Normaliza sin producir NaN con vectores nulos.
    var normalizedOrZero: V3 {
        let size = simd_length(self)
        return size > 1e-12 ? self / size : .zero
    }
}

extension SIMD2 where Scalar == Double {
    var length: Double { simd_length(self) }
    var float: SIMD2<Float> { SIMD2<Float>(self) }
    var perpendicular: V2 { V2(-y, x) }

    func rotated(_ radians: Double) -> V2 {
        let (s, c) = (sin(radians), cos(radians))
        return V2(x * c - y * s, x * s + y * c)
    }
}

/// Área con signo por dos del triángulo abc.
func cross2(_ a: V2, _ b: V2, _ c: V2) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }

// MARK: - Matrices

extension simd_double4x4 {
    static let identity = matrix_identity_double4x4

    init(translation t: V3) {
        self = .identity
        columns.3 = V4(t, 1)
    }

    init(scale s: V3) { self.init(diagonal: V4(s, 1)) }

    init(rotation q: Quat) { self.init(q) }

    /// Ángulos en grados con orden ZYX (Rz·Ry·Rx), el que usa Blockbench.
    init(eulerZYX e: V3) { self.init(Quat(eulerZYX: e)) }

    static func trs(_ t: V3, _ rotationDegrees: V3, _ s: V3 = V3(1, 1, 1)) -> M4 {
        var result = M4(eulerZYX: rotationDegrees)
        result.columns.0 *= s.x
        result.columns.1 *= s.y
        result.columns.2 *= s.z
        result.columns.3 = V4(t, 1)
        return result
    }

    var translation: V3 { V3(columns.3.x, columns.3.y, columns.3.z) }

    var scale: V3 {
        V3(simd_length(columns.0.xyz), simd_length(columns.1.xyz), simd_length(columns.2.xyz))
    }

    /// Rotación sin escala. Una escala negativa se trata como espejo en X.
    var rotation: Quat {
        var s = scale
        if determinant < 0 { s.x = -s.x }
        let safe = V3(s.x == 0 ? 1 : s.x, s.y == 0 ? 1 : s.y, s.z == 0 ? 1 : s.z)
        return Quat(simd_double3x3(columns.0.xyz / safe.x, columns.1.xyz / safe.y, columns.2.xyz / safe.z)).normalized
    }

    func point(_ p: V3) -> V3 { (self * V4(p, 1)).xyz }
    func direction(_ d: V3) -> V3 { (self * V4(d, 0)).xyz }

    /// Proyecta un punto dividiendo por w.
    func project(_ p: V3) -> V4 {
        let r = self * V4(p, 1)
        return V4(r.xyz / (r.w == 0 ? 1e-12 : r.w), r.w)
    }

    var float: simd_float4x4 {
        simd_float4x4(SIMD4<Float>(columns.0), SIMD4<Float>(columns.1), SIMD4<Float>(columns.2), SIMD4<Float>(columns.3))
    }

    /// Matriz para normales, segura con escalas no uniformes.
    var normalMatrix: M4 {
        var linear = self
        linear.columns.3 = V4(0, 0, 0, 1)
        return abs(linear.determinant) < 1e-18 ? linear : linear.inverse.transpose
    }

    static func lookAt(eye: V3, target: V3, up: V3) -> M4 {
        let z = (eye - target).normalizedOrZero
        var x = simd_cross(up, z)
        if simd_length(x) < 1e-9 { x = simd_cross(abs(z.y) > 0.9 ? V3.unitZ : V3.unitY, z) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        return M4(columns: (V4(x.x, y.x, z.x, 0), V4(x.y, y.y, z.y, 0), V4(x.z, y.z, z.z, 0),
                            V4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
    }

    /// Profundidad 0…1, como espera Metal.
    static func perspective(fovY: Double, aspect: Double, near: Double, far: Double) -> M4 {
        let f = 1 / tan(fovY / 2)
        return M4(columns: (V4(f / aspect, 0, 0, 0), V4(0, f, 0, 0),
                            V4(0, 0, far / (near - far), -1), V4(0, 0, near * far / (near - far), 0)))
    }

    static func orthographic(halfWidth w: Double, halfHeight h: Double, near: Double, far: Double) -> M4 {
        M4(columns: (V4(1 / w, 0, 0, 0), V4(0, 1 / h, 0, 0),
                     V4(0, 0, 1 / (near - far), 0), V4(0, 0, near / (near - far), 1)))
    }
}

extension SIMD4 {
    var xyz: SIMD3<Scalar> { SIMD3(x, y, z) }
}

extension simd_quatd {
    static let identity = Quat(ix: 0, iy: 0, iz: 0, r: 1)

    init(eulerZYX e: V3) {
        let x = Quat(angle: radians(e.x), axis: .unitX)
        let y = Quat(angle: radians(e.y), axis: .unitY)
        let z = Quat(angle: radians(e.z), axis: .unitZ)
        self = z * y * x
    }

    /// Grados en orden ZYX, con el mismo criterio que THREE.Euler.
    var eulerZYX: V3 {
        let m = simd_double3x3(self)
        let m31 = m.columns.0.z
        let y = asin(clamp(-m31, -1, 1))
        if abs(m31) < 0.9999999 {
            return V3(degrees(atan2(m.columns.1.z, m.columns.2.z)), degrees(y), degrees(atan2(m.columns.0.y, m.columns.0.x)))
        }
        return V3(0, degrees(y), degrees(atan2(-m.columns.1.x, m.columns.1.y)))
    }

    /// Orden XYZ (Rx·Ry·Rz), el de las mallas y splines.
    init(eulerXYZ e: V3) {
        self = Quat(angle: radians(e.x), axis: .unitX) * Quat(angle: radians(e.y), axis: .unitY) * Quat(angle: radians(e.z), axis: .unitZ)
    }

    var eulerXYZ: V3 {
        let m = simd_double3x3(self), m13 = m.columns.2.x, y = asin(clamp(m13, -1, 1))
        if abs(m13) < 0.9999999 { return V3(degrees(atan2(-m.columns.2.y, m.columns.2.z)), degrees(y), degrees(atan2(-m.columns.1.x, m.columns.0.x))) }
        return V3(degrees(atan2(m.columns.1.z, m.columns.1.y)), degrees(y), 0)
    }

    func eulerZYX(near reference: V3) -> V3 { Quat.nearest(eulerZYX, reference) }
    func eulerXYZ(near reference: V3) -> V3 { Quat.nearest(eulerXYZ, reference) }

    /// De los ángulos que dan la misma rotación, los más cercanos a `reference`. Evita saltos al pasar de 90° en Y.
    private static func nearest(_ first: V3, _ reference: V3) -> V3 {
        let options = [first, V3(first.x + 180, 180 - first.y, first.z + 180)].map { value -> V3 in
            var value = value
            for axis in 0..<3 { value[axis] = reference[axis] + trimDegrees(value[axis] - reference[axis]) }
            return value
        }
        return (options[0] - reference).length <= (options[1] - reference).length + 1e-6 ? options[0] : options[1]
    }

    /// Rotación más corta que lleva `a` sobre `b`, también si son opuestos.
    init(shortestFrom a: V3, to b: V3) {
        let from = a.normalizedOrZero, to = b.normalizedOrZero
        let dot = simd_dot(from, to)
        if dot > 0.9999999 {
            self = .identity
        } else if dot < -0.9999999 {
            let helper = abs(from.x) < 0.9 ? V3.unitX : V3.unitY
            self = Quat(angle: .pi, axis: simd_normalize(simd_cross(from, helper)))
        } else {
            let axis = simd_cross(from, to)
            self = Quat(real: 1 + dot, imag: axis).normalized
        }
    }
}

// MARK: - Geometría

struct AABB {
    var low = V3(repeating: .infinity)
    var high = V3(repeating: -.infinity)

    var isEmpty: Bool { low.x > high.x }
    var center: V3 { isEmpty ? .zero : (low + high) / 2 }
    var size: V3 { isEmpty ? .zero : high - low }
    var radius: Double { size.length / 2 }

    mutating func add(_ point: V3) {
        low = simd_min(low, point)
        high = simd_max(high, point)
    }

    mutating func add(_ other: AABB) {
        guard !other.isEmpty else { return }
        add(other.low)
        add(other.high)
    }
}

struct Ray {
    var origin: V3
    var direction: V3

    func at(_ t: Double) -> V3 { origin + direction * t }

    func transformed(by matrix: M4) -> Ray {
        Ray(origin: matrix.point(origin), direction: matrix.direction(direction))
    }

    /// Distancia y baricéntricas (u hacia b, v hacia c). No descarta caras traseras.
    func hit(_ a: V3, _ b: V3, _ c: V3) -> (t: Double, u: Double, v: Double, back: Bool)? {
        let e1 = b - a, e2 = c - a
        let p = simd_cross(direction, e2)
        let det = simd_dot(e1, p)
        if abs(det) < 1e-14 { return nil }
        let inv = 1 / det
        let s = origin - a
        let u = simd_dot(s, p) * inv
        if u < -1e-9 || u > 1 + 1e-9 { return nil }
        let q = simd_cross(s, e1)
        let v = simd_dot(direction, q) * inv
        if v < -1e-9 || u + v > 1 + 1e-9 { return nil }
        let t = simd_dot(e2, q) * inv
        return t > 1e-9 ? (t, u, v, det < 0) : nil
    }

    func hitPlane(point: V3, normal: V3) -> V3? {
        let d = simd_dot(direction, normal)
        if abs(d) < 1e-10 { return nil }
        let t = simd_dot(point - origin, normal) / d
        return t > 0 ? at(t) : nil
    }

    /// Parámetro sobre la recta (punto, eje) más cercano a este rayo.
    func closestParameter(onLine point: V3, axis: V3) -> Double? {
        let w = origin - point
        let a = simd_dot(direction, direction), b = simd_dot(direction, axis), c = simd_dot(axis, axis)
        let d = simd_dot(direction, w), e = simd_dot(axis, w)
        let denominator = a * c - b * b
        if abs(denominator) < 1e-10 * a * c { return nil }
        return (a * e - b * d) / denominator
    }

    func intersects(_ box: AABB) -> Bool {
        var near = 0.0, far = Double.infinity
        for axis in 0..<3 {
            if abs(direction[axis]) < 1e-14 {
                if origin[axis] < box.low[axis] || origin[axis] > box.high[axis] { return false }
                continue
            }
            let inv = 1 / direction[axis]
            var t0 = (box.low[axis] - origin[axis]) * inv, t1 = (box.high[axis] - origin[axis]) * inv
            if t0 > t1 { swap(&t0, &t1) }
            near = max(near, t0)
            far = min(far, t1)
            if near > far { return false }
        }
        return true
    }
}

// MARK: - Identificadores

func newUUID() -> String { UUID().uuidString.lowercased() }

/// Clave corta para vértices y caras, con el mismo alfabeto que Blockbench.
func shortKey(_ length: Int = 4, avoiding used: (String) -> Bool = { _ in false }) -> String {
    let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    var attempts = 0
    while true {
        let size = length + attempts / 64
        let key = String((0..<size).map { _ in alphabet.randomElement()! })
        if !used(key) { return key }
        attempts += 1
    }
}
