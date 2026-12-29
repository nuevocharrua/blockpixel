import AppKit

/// Combinación de teclas, o botón del mouse con modificadores.
struct KeyCombo: Hashable {
    /// Carácter en minúscula, nombre de tecla especial ("space", "f5", "num1") o botón ("mouse_middle").
    var key: String
    var modifiers: NSEvent.ModifierFlags = []

    static let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        self.key = key
        self.modifiers = modifiers.intersection(KeyCombo.relevant)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }

    /// Nombres de las teclas sin carácter propio, por código físico.
    private static let special: [UInt16: String] = [
        49: "space", 36: "return", 76: "return", 53: "escape", 48: "tab", 51: "backspace", 117: "delete", 123: "left", 124: "right", 125: "down",
        126: "up", 115: "home", 119: "end", 116: "pageup", 121: "pagedown", 122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12", 82: "num0", 83: "num1", 84: "num2", 85: "num3", 86: "num4",
        87: "num5", 88: "num6", 89: "num7", 91: "num8", 92: "num9", 65: "num.", 67: "num*", 69: "num+", 75: "num/", 78: "num-",
    ]

    init?(event: NSEvent) {
        if let name = KeyCombo.special[event.keyCode] {
            self.init(name, event.modifierFlags)
            return
        }
        // Sin Mayúsculas, para que ⇧4 sea "4" y no "$" en cualquier distribución de teclado.
        guard let text = event.characters(byApplyingModifiers: [])?.lowercased(), text.count == 1, text != "\u{19}" else { return nil }
        self.init(text, event.modifierFlags)
    }

    init?(text: String) {
        var parts = text.components(separatedBy: "+")
        if text.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] } else if text == "+" { parts = ["+"] }
        // "num+" contiene el separador dentro del nombre.
        if parts.count >= 2, parts.last == "", parts[parts.count - 2] == "num" { parts = parts.dropLast(2) + ["num+"] }
        guard let key = parts.popLast(), !key.isEmpty else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "alt": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            default: return nil
            }
        }
        self.init(key, flags)
    }

    /// Forma estable para guardar en el archivo.
    var text: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("alt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        return (parts + [key]).joined(separator: "+")
    }

    var isMouse: Bool { key.hasPrefix("mouse_") }

    /// Forma legible, con los símbolos de macOS.
    var display: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        let names = ["space": tr("Espacio", "Space"), "return": "↩", "escape": "⎋", "tab": "⇥", "backspace": "⌫", "delete": "⌦", "left": "←",
                     "right": "→", "up": "↑", "down": "↓", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
                     "mouse_left": tr("Clic", "Click"), "mouse_right": tr("Clic derecho", "Right click"),
                     "mouse_middle": tr("Botón central", "Middle button")]
        if let name = names[key] { return result + name }
        if key.hasPrefix("num"), key.count == 4 { return result + tr("Num ", "Num ") + key.suffix(1) }
        return result + key.uppercased()
    }

    /// Tecla equivalente para los menús, o nil si un menú no puede mostrarla.
    var menuKey: String? {
        let codes: [String: Int] = ["left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey, "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey,
                                    "home": NSHomeFunctionKey, "end": NSEndFunctionKey, "pageup": NSPageUpFunctionKey, "pagedown": NSPageDownFunctionKey,
                                    "delete": NSDeleteFunctionKey]
        if let code = codes[key] { return String(UnicodeScalar(code)!) }
        if key.hasPrefix("f"), let number = Int(key.dropFirst()) { return String(UnicodeScalar(NSF1FunctionKey + number - 1)!) }
        switch key {
        case "space": return " "
        case "return": return "\r"
        case "backspace": return "\u{8}"
        case "tab": return "\t"
        case "escape": return "\u{1b}"
        default: return key.count == 1 ? key : nil
        }
    }
}

/// Atajos configurables. Solo se guardan los que difieren del valor de fábrica.
final class Shortcuts {
    nonisolated(unsafe) static let shared = Shortcuts(folder: AppFolders.support)

    private let url: URL
    private(set) var defaults: [String: [KeyCombo]] = [:]
    private var overrides: [String: [KeyCombo]] = [:]
    var onChange: (() -> Void)?

    init(folder: URL) {
        url = folder.appendingPathComponent("keymap.json")
        if let data = try? Data(contentsOf: url) { try? load(data) }
    }

    func register(_ id: String, _ combos: [KeyCombo]) { defaults[id] = combos }

    subscript(id: String) -> [KeyCombo] { overrides[id] ?? defaults[id] ?? [] }

    func isDefault(_ id: String) -> Bool { overrides[id] == nil }

    /// Cambia el atajo; nil vuelve al de fábrica y una lista vacía lo deja sin atajo.
    func set(_ id: String, _ combos: [KeyCombo]?) {
        overrides[id] = combos == defaults[id] ? nil : combos
        save()
        onChange?()
    }

    func resetAll() {
        overrides = [:]
        save()
        onChange?()
    }

    /// Acciones que usan la combinación. Puede haber varias en modos distintos.
    func actions(for combo: KeyCombo) -> [String] { defaults.keys.filter { self[$0].contains(combo) }.sorted() }

    private func load(_ data: Data) throws {
        overrides = [:]
        for (key, value) in try JSON.parse(data).object?.pairs ?? [] {
            overrides[key] = (value.strings ?? []).compactMap(KeyCombo.init(text:))
        }
    }

    func importData(_ data: Data) throws {
        try load(data)
        save()
        onChange?()
    }

    func exportData() -> Data {
        var object = JSONObject()
        for key in overrides.keys.sorted() { object[key] = JSON(overrides[key]!.map(\.text)) }
        return JSON.object(object).data(indent: "\t")
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? exportData().write(to: url, options: .atomic)
    }
}
