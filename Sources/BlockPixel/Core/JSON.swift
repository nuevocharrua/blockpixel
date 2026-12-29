import Foundation

/// Objeto JSON que conserva el orden de las claves, para que un .bbmodel
/// abierto y guardado quede igual que el que escribe Blockbench.
struct JSONObject: ExpressibleByDictionaryLiteral {
    private(set) var keys: [String] = []
    private var storage: [String: JSON] = [:]

    init() {}

    init(dictionaryLiteral elements: (String, JSON)...) {
        for (key, value) in elements { self[key] = value }
    }

    var isEmpty: Bool { keys.isEmpty }
    var count: Int { keys.count }

    subscript(key: String) -> JSON? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    var pairs: [(key: String, value: JSON)] { keys.map { ($0, storage[$0]!) } }

    /// Agrega las claves que falten sin pisar las existentes.
    mutating func fillMissing(from other: JSONObject) {
        for (key, value) in other.pairs where storage[key] == nil { self[key] = value }
    }
}

enum JSON {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object(JSONObject)
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        var object = JSONObject()
        for (key, value) in elements { object[key] = value }
        self = .object(object)
    }

    init(_ value: Int) { self = .number(Double(value)) }
    init(_ value: V2) { self = .array([.number(value.x), .number(value.y)]) }
    init(_ value: V3) { self = .array([.number(value.x), .number(value.y), .number(value.z)]) }
    init(_ value: [Double]) { self = .array(value.map(JSON.number)) }
    init(_ value: [String]) { self = .array(value.map(JSON.string)) }
}

extension JSON {
    var isNull: Bool { if case .null = self { return true } else { return false } }

    var bool: Bool? { if case .bool(let value) = self { return value } else { return nil } }

    /// Acepta números y también texto numérico: los keyframes guardan ambos.
    /// Un modelo real no pasa de mil millones; más que eso, o un infinito, es un archivo dañado.
    var double: Double? {
        let value: Double?
        switch self {
        case .number(let number): value = number
        case .string(let text): value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: value = nil
        }
        return value.flatMap { $0.isFinite ? clamp($0, -1e9, 1e9) : nil }
    }

    var int: Int? {
        double.map { Int($0) }
    }

    var string: String? { if case .string(let value) = self { return value } else { return nil } }

    /// Texto de una expresión: los números se escriben como los escribe JavaScript.
    var expression: String? {
        switch self {
        case .string(let value): return value
        case .number(let value): return JSON.format(value)
        default: return nil
        }
    }

    var array: [JSON]? { if case .array(let value) = self { return value } else { return nil } }
    var object: JSONObject? { if case .object(let value) = self { return value } else { return nil } }

    var v2: V2? {
        guard let list = array, list.count >= 2, let x = list[0].double, let y = list[1].double else { return nil }
        return V2(x, y)
    }

    var v3: V3? {
        guard let list = array, list.count >= 3,
              let x = list[0].double, let y = list[1].double, let z = list[2].double else { return nil }
        return V3(x, y, z)
    }

    var doubles: [Double]? { array?.compactMap(\.double) }
    var strings: [String]? { array?.compactMap(\.string) }

    subscript(key: String) -> JSON? { object?[key] }

    subscript(index: Int) -> JSON? {
        guard let list = array, list.indices.contains(index) else { return nil }
        return list[index]
    }
}

// MARK: - Lectura

struct JSONError: LocalizedError {
    let message: String
    let offset: Int
    var errorDescription: String? { tr("JSON no válido en el byte \(offset): \(message)", "Invalid JSON at byte \(offset): \(message)") }
}

extension JSON {
    static func parse(_ data: Data) throws -> JSON {
        // El cero final permite usar strtod sin salirse del búfer.
        var bytes = [UInt8](data)
        bytes.append(0)
        return try bytes.withUnsafeBufferPointer { buffer in
            var parser = Parser(bytes: buffer, end: buffer.count - 1)
            if parser.end >= 3, buffer[0] == 0xEF, buffer[1] == 0xBB, buffer[2] == 0xBF { parser.position = 3 }
            let value = try parser.value(depth: 0)
            parser.skipSpace()
            guard parser.position == parser.end else { throw parser.error(tr("sobra contenido al final", "extra content at the end")) }
            return value
        }
    }

    static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

    private struct Parser {
        let bytes: UnsafeBufferPointer<UInt8>
        let end: Int
        var position = 0

        init(bytes: UnsafeBufferPointer<UInt8>, end: Int) {
            self.bytes = bytes
            self.end = end
        }

        func error(_ message: String) -> JSONError { JSONError(message: message, offset: position) }

        mutating func skipSpace() {
            while position < end {
                switch bytes[position] {
                case 0x20, 0x09, 0x0A, 0x0D: position += 1
                default: return
                }
            }
        }

        mutating func value(depth: Int) throws -> JSON {
            guard depth < 512 else { throw error(tr("demasiados niveles anidados", "too many nested levels")) }
            skipSpace()
            guard position < end else { throw error(tr("fin inesperado", "unexpected end")) }
            switch bytes[position] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return try number()
            }
        }

        mutating func literal(_ text: StaticString) throws {
            let length = text.utf8CodeUnitCount
            guard position + length <= end,
                  memcmp(bytes.baseAddress! + position, text.utf8Start, length) == 0 else {
                throw error(tr("valor desconocido", "unknown value"))
            }
            position += length
        }

        mutating func number() throws -> JSON {
            let first = bytes[position]
            guard first == UInt8(ascii: "-") || (first >= 0x30 && first <= 0x39) else { throw error(tr("valor desconocido", "unknown value")) }
            let start = UnsafeRawPointer(bytes.baseAddress! + position).assumingMemoryBound(to: CChar.self)
            var stop: UnsafeMutablePointer<CChar>?
            let result = strtod(start, &stop)
            let length = stop.map { UnsafePointer($0) - start } ?? 0
            guard length > 0, position + length <= end else { throw error(tr("número no válido", "invalid number")) }
            position += length
            return .number(result)
        }

        mutating func string() throws -> String {
            position += 1
            let start = position
            // Camino rápido: las texturas en base64 no llevan escapes.
            while position < end, bytes[position] != 0x22, bytes[position] != 0x5C { position += 1 }
            guard position < end else { throw error(tr("texto sin cerrar", "unterminated string")) }
            if bytes[position] == 0x22 {
                let slice = UnsafeBufferPointer(rebasing: bytes[start..<position])
                position += 1
                return String(decoding: slice, as: UTF8.self)
            }
            var output = Array(bytes[start..<position])
            while position < end {
                let byte = bytes[position]
                position += 1
                if byte == 0x22 { return String(decoding: output, as: UTF8.self) }
                guard byte == 0x5C else { output.append(byte); continue }
                guard position < end else { break }
                let escape = bytes[position]
                position += 1
                switch escape {
                case UInt8(ascii: "n"): output.append(0x0A)
                case UInt8(ascii: "t"): output.append(0x09)
                case UInt8(ascii: "r"): output.append(0x0D)
                case UInt8(ascii: "b"): output.append(0x08)
                case UInt8(ascii: "f"): output.append(0x0C)
                case UInt8(ascii: "u"):
                    var code = UInt32(try hex4())
                    if (0xD800..<0xDC00).contains(code), position + 1 < end,
                       bytes[position] == 0x5C, bytes[position + 1] == UInt8(ascii: "u") {
                        let mark = position
                        position += 2
                        let low = UInt32(try hex4())
                        if (0xDC00..<0xE000).contains(low) {
                            code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                        } else {
                            position = mark
                        }
                    }
                    let scalar = Unicode.Scalar(code) ?? "\u{FFFD}"
                    output.append(contentsOf: Array(String(Character(scalar)).utf8))
                default: output.append(escape)
                }
            }
            throw error(tr("texto sin cerrar", "unterminated string"))
        }

        mutating func hex4() throws -> UInt16 {
            guard position + 4 <= end,
                  let text = String(bytes: bytes[position..<position + 4], encoding: .ascii),
                  let code = UInt16(text, radix: 16) else { throw error(tr("escape unicode no válido", "invalid unicode escape")) }
            position += 4
            return code
        }

        mutating func array(depth: Int) throws -> JSON {
            position += 1
            var list: [JSON] = []
            skipSpace()
            if position < end, bytes[position] == UInt8(ascii: "]") { position += 1; return .array(list) }
            while true {
                list.append(try value(depth: depth + 1))
                skipSpace()
                guard position < end else { throw error(tr("lista sin cerrar", "unterminated list")) }
                let byte = bytes[position]
                position += 1
                if byte == UInt8(ascii: "]") { return .array(list) }
                guard byte == UInt8(ascii: ",") else { throw error(tr("se esperaba una coma", "a comma was expected")) }
            }
        }

        mutating func object(depth: Int) throws -> JSON {
            position += 1
            var result = JSONObject()
            skipSpace()
            if position < end, bytes[position] == UInt8(ascii: "}") { position += 1; return .object(result) }
            while true {
                skipSpace()
                guard position < end, bytes[position] == 0x22 else { throw error(tr("se esperaba una clave", "a key was expected")) }
                let key = try string()
                skipSpace()
                guard position < end, bytes[position] == UInt8(ascii: ":") else { throw error(tr("se esperaban dos puntos", "a colon was expected")) }
                position += 1
                result[key] = try value(depth: depth + 1)
                skipSpace()
                guard position < end else { throw error(tr("objeto sin cerrar", "unterminated object")) }
                let byte = bytes[position]
                position += 1
                if byte == UInt8(ascii: "}") { return .object(result) }
                guard byte == UInt8(ascii: ",") else { throw error(tr("se esperaba una coma", "a comma was expected")) }
            }
        }
    }
}

// MARK: - Escritura

extension JSON {
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }

    /// `indent` nil escribe todo en una línea; con texto, usa esa sangría por nivel.
    func data(indent: String? = nil) -> Data {
        var output: [UInt8] = []
        output.reserveCapacity(4096)
        write(to: &output, indent: indent.map { Array($0.utf8) }, level: 0)
        return Data(output)
    }

    func text(indent: String? = nil) -> String { String(decoding: data(indent: indent), as: UTF8.self) }

    private func write(to output: inout [UInt8], indent: [UInt8]?, level: Int) {
        func newLine(_ level: Int) {
            guard let indent else { return }
            output.append(0x0A)
            for _ in 0..<level { output.append(contentsOf: indent) }
        }
        switch self {
        case .null: output.append(contentsOf: Array("null".utf8))
        case .bool(let value): output.append(contentsOf: Array((value ? "true" : "false").utf8))
        case .number(let value): output.append(contentsOf: Array(JSON.format(value).utf8))
        case .string(let value): JSON.writeString(value, to: &output)
        case .array(let list):
            // Las listas de valores simples van en una línea, como en Blockbench.
            let nested = list.contains { if case .object = $0 { return true }; if case .array = $0 { return true }; return false }
            output.append(UInt8(ascii: "["))
            for (index, item) in list.enumerated() {
                if index > 0 {
                    output.append(UInt8(ascii: ","))
                    if indent != nil, !nested { output.append(0x20) }
                }
                if nested { newLine(level + 1) }
                item.write(to: &output, indent: indent, level: level + 1)
            }
            if nested { newLine(level) }
            output.append(UInt8(ascii: "]"))
        case .object(let object):
            output.append(UInt8(ascii: "{"))
            for (index, pair) in object.pairs.enumerated() {
                if index > 0 { output.append(UInt8(ascii: ",")) }
                newLine(level + 1)
                JSON.writeString(pair.key, to: &output)
                output.append(UInt8(ascii: ":"))
                if indent != nil { output.append(0x20) }
                pair.value.write(to: &output, indent: indent, level: level + 1)
            }
            if !object.isEmpty { newLine(level) }
            output.append(UInt8(ascii: "}"))
        }
    }

    private static func writeString(_ value: String, to output: inout [UInt8]) {
        output.append(0x22)
        for byte in value.utf8 {
            switch byte {
            case 0x22: output.append(0x5C); output.append(0x22)
            case 0x5C: output.append(0x5C); output.append(0x5C)
            case 0x0A: output.append(0x5C); output.append(UInt8(ascii: "n"))
            case 0x0D: output.append(0x5C); output.append(UInt8(ascii: "r"))
            case 0x09: output.append(0x5C); output.append(UInt8(ascii: "t"))
            case 0x00..<0x20: output.append(contentsOf: Array(String(format: "\\u%04x", byte).utf8))
            default: output.append(byte)
            }
        }
        output.append(0x22)
    }
}
