import Foundation
import simd

/// Valor de un keyframe: número directo o expresión Molang.
enum KeyValue: Equatable {
    case number(Double)
    case expression(String)

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { self = .number(0) }
        else if let value = Double(trimmed), value.isFinite { self = .number(value) }
        else { self = .expression(text) }
    }

    init?(json: JSON?) {
        guard let text = json?.expression else { return nil }
        self.init(text)
    }

    var text: String {
        switch self {
        case .number(let value): return JSON.format(roundTo(value, 6))
        case .expression(let value): return value
        }
    }

    var json: JSON {
        switch self {
        case .number(let value): return .number(value)
        case .expression(let value): return .string(value)
        }
    }

    var inverted: KeyValue {
        switch self {
        case .number(let value): return .number(value == 0 ? 0 : -value)
        case .expression(let value): return .expression("-(\(value))")
        }
    }

    func value(_ context: Molang.Context) -> Double {
        switch self {
        case .number(let value): return value
        case .expression(let text): return Molang.evaluate(text, context)
        }
    }
}

enum Channel: String, CaseIterable {
    case rotation, position, scale, particle, sound, timeline

    var isTransform: Bool { self == .rotation || self == .position || self == .scale }

    var title: String {
        switch self {
        case .rotation: return tr("Rotación", "Rotation")
        case .position: return tr("Posición", "Position")
        case .scale: return tr("Escala", "Scale")
        case .particle: return tr("Partículas", "Particles")
        case .sound: return tr("Sonido", "Sound")
        case .timeline: return tr("Instrucciones", "Instructions")
        }
    }

    var rest: Double { self == .scale ? 1 : 0 }
}

enum Interpolation: String, CaseIterable {
    case linear, catmullrom, bezier, step

    var title: String {
        switch self {
        case .linear: return tr("Lineal", "Linear")
        case .catmullrom: return tr("Suave", "Smooth")
        case .bezier: return "Bézier"
        case .step: return tr("Escalón", "Step")
        }
    }
}

struct DataPoint: Equatable {
    var values: [KeyValue] = [.number(0), .number(0), .number(0)]
    var effect = ""
    var locator = ""
    var script = ""
    var file = ""
    var bindToActor = true

    init() {}
    init(_ value: V3) { values = [.number(value.x), .number(value.y), .number(value.z)] }

    func vector(_ context: Molang.Context) -> V3 {
        V3(values[0].value(context), values[1].value(context), values[2].value(context))
    }
}

struct Keyframe {
    var id = newUUID()
    var channel: Channel
    var time: Double
    var color = -1
    var uniform = true
    var interpolation = Interpolation.linear
    /// Uno, o dos si el valor salta (previo y posterior).
    var points: [DataPoint] = [DataPoint()]
    var bezierLinked = true
    var leftTime = V3(repeating: -0.1)
    var leftValue = V3.zero
    var rightTime = V3(repeating: 0.1)
    var rightValue = V3.zero

    init(channel: Channel, time: Double, value: V3? = nil) {
        self.channel = channel
        self.time = time
        points = [DataPoint(value ?? V3(repeating: channel.rest))]
    }

    func pre(_ context: Molang.Context) -> V3 { points[0].vector(context) }
    func post(_ context: Molang.Context) -> V3 { points[points.count - 1].vector(context) }
}

struct Animator {
    /// uuid del nodo, o "effects".
    var id: String
    var name = ""
    var type = "bone"
    var rotationGlobal = false
    var quaternion = false
    var keyframes: [Keyframe] = []
    var extra = JSONObject()

    static let effectsID = "effects"

    init(id: String, name: String = "", type: String = "bone") {
        (self.id, self.name, self.type) = (id, name, type)
    }

    func keyframes(_ channel: Channel) -> [Keyframe] {
        keyframes.filter { $0.channel == channel }.sorted { $0.time < $1.time }
    }

    /// Valor del canal en `time`, o nil si no tiene keyframes.
    func sample(_ channel: Channel, time: Double, loops: Bool, context: Molang.Context) -> V3? {
        let list = keyframes(channel)
        guard let first = list.first, let last = list.last else { return nil }
        let epsilon = 1.0 / 1200
        if let exact = list.first(where: { abs($0.time - time) < epsilon }) { return exact.pre(context) }
        if time < first.time { return first.pre(context) }
        if time > last.time { return last.post(context) }
        guard let next = list.firstIndex(where: { $0.time > time }), next > 0 else { return last.post(context) }
        let a = list[next - 1], b = list[next]
        if a.interpolation == .step { return a.post(context) }
        let t = (time - a.time) / (b.time - a.time)
        let from = a.post(context), to = b.pre(context)

        if channel == .rotation, quaternion {
            return simd_slerp(Quat(eulerZYX: from), Quat(eulerZYX: to), t).eulerZYX
        }
        if a.interpolation == .catmullrom || b.interpolation == .catmullrom {
            var before = next >= 2 ? list[next - 2] : nil
            var after = next + 1 < list.count ? list[next + 1] : nil
            if loops, list.count >= 3 {
                if before == nil { before = list[list.count - 2] }
                if after == nil { after = list[1] }
            }
            // Un keyframe con salto corta la curva y no toma en cuenta el vecino.
            let p0 = a.points.count == 1 ? before?.post(context) ?? from : from
            let p3 = b.points.count == 1 ? after?.pre(context) ?? to : to
            return Animator.catmullRom(p0, from, to, p3, t)
        }
        if a.interpolation == .bezier || b.interpolation == .bezier {
            var result = V3.zero
            for axis in 0..<3 { result[axis] = Animator.bezier(a, b, from[axis], to[axis], axis, time) }
            return result
        }
        return from + (to - from) * t
    }

    private static func catmullRom(_ p0: V3, _ p1: V3, _ p2: V3, _ p3: V3, _ t: Double) -> V3 {
        let v0 = (p2 - p0) * 0.5, v1 = (p3 - p1) * 0.5
        let t2 = t * t, t3 = t2 * t
        let delta: V3 = p2 - p1
        let cubic: V3 = (v0 + v1 - delta * 2) * t3
        let square: V3 = (delta * 3 - v0 * 2 - v1) * t2
        return cubic + square + v0 * t + p1
    }

    /// Busca en la curva el punto cuyo tiempo coincide; el tiempo siempre crece dentro del tramo.
    static func bezier(_ a: Keyframe, _ b: Keyframe, _ from: Double, _ to: Double, _ axis: Int, _ time: Double) -> Double {
        let gap = b.time - a.time
        guard gap > 0 else { return to }
        let outTime = a.interpolation == .bezier ? clamp(a.rightTime[axis], 0, gap) : 0
        let inTime = b.interpolation == .bezier ? clamp(b.leftTime[axis], -gap, 0) : 0
        let outValue = a.interpolation == .bezier ? a.rightValue[axis] : 0
        let inValue = b.interpolation == .bezier ? b.leftValue[axis] : 0
        func cubic(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ t: Double) -> Double {
            let s = 1 - t
            let ends: Double = s * s * s * p0 + t * t * t * p3
            let inner: Double = s * p1 + t * p2
            return ends + 3 * s * t * inner
        }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if cubic(a.time, a.time + outTime, b.time + inTime, b.time, middle) < time { low = middle } else { high = middle }
        }
        return cubic(from, from + outValue, to + inValue, to, (low + high) / 2)
    }
}

struct TimelineMarker {
    var time: Double
    var color = 0
}

struct Animation {
    enum Loop: String, CaseIterable {
        case once, hold, loop

        var title: String { self == .once ? tr("Una vez", "Once") : self == .hold ? tr("Mantener al final", "Hold at the end") : tr("En bucle", "Loop") }
    }

    var id = newUUID()
    var name = "animation"
    var loop = Loop.once
    var override = false
    var length = 0.0
    var snapping = 24.0
    var timeUpdate = ""
    var blendWeight = ""
    var startDelay = ""
    var loopDelay = ""
    var markers: [TimelineMarker] = []
    var animators: [Animator] = []
    var extra = JSONObject()

    func animator(_ id: String) -> Animator? { animators.first { $0.id == id } }

    /// Índice del animador de `node`, creándolo si no existe.
    mutating func animatorIndex(for node: Node) -> Int {
        if let index = animators.firstIndex(where: { $0.id == node.id }) { return index }
        animators.append(Animator(id: node.id, name: node.name, type: node.kind == .group ? "bone" : node.kind.rawValue))
        return animators.count - 1
    }

    /// Tiempo dentro de la animación: repite o se detiene al final según el modo.
    func localTime(_ time: Double) -> Double {
        guard length > 0 else { return time }
        switch loop {
        case .once: return time
        case .hold: return min(time, length)
        // El final exacto muestra el último cuadro y no vuelve al primero.
        case .loop: return (time - 0.001).truncatingRemainder(dividingBy: length) + 0.001
        }
    }

    var lastKeyframeTime: Double { animators.flatMap(\.keyframes).map(\.time).max() ?? 0 }

    func snap(_ time: Double) -> Double {
        let step = clamp(snapping, 1, 500)
        return max(0, roundTo((time * step).rounded() / step, 4))
    }
}

// MARK: - Molang

/// Evaluador de las expresiones de los keyframes. Los ángulos van en grados, como en Bedrock.
enum Molang {
    struct Context {
        var time = 0.0
        var length = 0.0
        var delta = 1.0 / 60
        var variables: [String: Double] = [:]
    }

    static func evaluate(_ text: String, _ context: Context) -> Double {
        var result = 0.0
        for statement in text.lowercased().split(separator: ";") {
            var parser = Parser(tokens: tokenize(statement), context: context)
            if parser.tokens.first == .name("return") { parser.position = 1 }
            result = parser.expression()
        }
        return result.isFinite ? result : 0
    }

    private enum Token: Equatable {
        case number(Double), name(String), op(String)
    }

    private static func tokenize(_ text: Substring) -> [Token] {
        var tokens: [Token] = []
        let c = Array(text)
        var i = 0
        while i < c.count {
            if c[i].isWhitespace { i += 1; continue }
            if c[i].isNumber || (c[i] == "." && i + 1 < c.count && c[i + 1].isNumber) {
                var j = i
                while j < c.count, c[j].isNumber || c[j] == "." { j += 1 }
                tokens.append(.number(Double(String(c[i..<j])) ?? 0))
                if j < c.count, c[j] == "f" { j += 1 }
                i = j
            } else if c[i].isLetter || c[i] == "_" {
                var j = i
                while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "." { j += 1 }
                tokens.append(.name(String(c[i..<j])))
                i = j
            } else {
                let pair = i + 1 < c.count ? String(c[i...i + 1]) : ""
                if ["==", "!=", "<=", ">=", "&&", "||", "??"].contains(pair) {
                    tokens.append(.op(pair))
                    i += 2
                } else {
                    tokens.append(.op(String(c[i])))
                    i += 1
                }
            }
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        let context: Context
        var position = 0
        var depth = 0

        mutating func take(_ symbols: [String]) -> String? {
            guard position < tokens.count, case .op(let symbol) = tokens[position], symbols.contains(symbol) else { return nil }
            position += 1
            return symbol
        }

        mutating func expression() -> Double {
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { return 0 }
            let value = binary(0)
            guard take(["?"]) != nil else { return value }
            let yes = expression()
            let no = take([":"]) != nil ? expression() : 0
            return value != 0 ? yes : no
        }

        static let levels = [["??"], ["||"], ["&&"], ["==", "!="], ["<", ">", "<=", ">="], ["+", "-"], ["*", "/", "%"]]

        mutating func binary(_ level: Int) -> Double {
            guard level < Parser.levels.count else { return unary() }
            var left = binary(level + 1)
            while let symbol = take(Parser.levels[level]) {
                let right = binary(level + 1)
                switch symbol {
                case "||": left = left != 0 || right != 0 ? 1 : 0
                case "&&": left = left != 0 && right != 0 ? 1 : 0
                case "==": left = left == right ? 1 : 0
                case "!=": left = left != right ? 1 : 0
                case "<": left = left < right ? 1 : 0
                case ">": left = left > right ? 1 : 0
                case "<=": left = left <= right ? 1 : 0
                case ">=": left = left >= right ? 1 : 0
                case "+": left += right
                case "-": left -= right
                case "*": left *= right
                case "/": left = right == 0 ? 0 : left / right
                case "%": left = right == 0 ? 0 : left.truncatingRemainder(dividingBy: right)
                default: break
                }
            }
            return left
        }

        mutating func unary() -> Double {
            if let symbol = take(["-", "+", "!"]) {
                let value = unary()
                return symbol == "-" ? -value : symbol == "!" ? (value == 0 ? 1 : 0) : value
            }
            guard position < tokens.count else { return 0 }
            let token = tokens[position]
            position += 1
            switch token {
            case .number(let value): return value
            case .name(let name):
                var arguments: [Double] = []
                if take(["("]) != nil {
                    while position < tokens.count, take([")"]) == nil {
                        let start = position
                        arguments.append(expression())
                        _ = take([","])
                        if position == start { position += 1 }
                    }
                }
                return call(name, arguments)
            case .op("("):
                let value = expression()
                _ = take([")"])
                return value
            case .op: return 0
            }
        }

        func call(_ name: String, _ a: [Double]) -> Double {
            func arg(_ i: Int) -> Double { i < a.count ? a[i] : 0 }
            switch name {
            case "true": return 1
            case "false": return 0
            case "query.anim_time", "q.anim_time", "query.life_time", "q.life_time", "time": return context.time
            case "query.delta_time", "q.delta_time": return context.delta
            case "query.anim_length", "q.anim_length": return context.length
            case "math.pi": return .pi
            case "math.sin": return sin(radians(arg(0)))
            case "math.cos": return cos(radians(arg(0)))
            case "math.asin": return degrees(asin(clamp(arg(0), -1, 1)))
            case "math.acos": return degrees(acos(clamp(arg(0), -1, 1)))
            case "math.atan": return degrees(atan(arg(0)))
            case "math.atan2": return degrees(atan2(arg(0), arg(1)))
            case "math.abs": return abs(arg(0))
            case "math.sqrt": return sqrt(max(0, arg(0)))
            case "math.exp": return exp(arg(0))
            case "math.ln": return arg(0) > 0 ? log(arg(0)) : 0
            case "math.pow": return pow(arg(0), arg(1))
            case "math.floor": return arg(0).rounded(.down)
            case "math.ceil": return arg(0).rounded(.up)
            case "math.round": return arg(0).rounded()
            case "math.trunc": return arg(0).rounded(.towardZero)
            case "math.sign": return arg(0) == 0 ? 0 : arg(0) > 0 ? 1 : -1
            case "math.min": return min(arg(0), arg(1))
            case "math.max": return max(arg(0), arg(1))
            case "math.mod": return arg(1) == 0 ? 0 : arg(0).truncatingRemainder(dividingBy: arg(1))
            case "math.clamp": return min(max(arg(0), arg(1)), arg(2))
            case "math.lerp": return lerp(arg(0), arg(1), arg(2))
            case "math.lerprotate": return arg(0) + trimDegrees(arg(1) - arg(0)) * arg(2)
            case "math.hermite_blend": return 3 * pow(arg(0), 2) - 2 * pow(arg(0), 3)
            case "math.random", "math.die_roll": return a.count > 1 ? (arg(0) + arg(1)) / 2 : 0.5
            default:
                let short = name.replacingOccurrences(of: "variable.", with: "v.").replacingOccurrences(of: "query.", with: "q.")
                return context.variables[short] ?? 0
            }
        }
    }
}
