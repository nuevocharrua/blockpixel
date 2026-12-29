import Foundation

/// Textos de la interfaz. Las acciones y settings heredados usan las traducciones de
/// Blockbench (Resources/lang/<idioma>.json); lo propio de BlockPixel se escribe en español e inglés con `tr`, y los
/// demás idiomas están en Resources/lang/blockpixel_<idioma>.json.
enum Language {
    static let names: [(id: String, name: String)] = [
        ("es", "Español"), ("en", "English"), ("de", "Deutsch"), ("fr", "Français"), ("it", "Italiano"), ("pt", "Português"),
        ("pt_br", "Português (Brasil)"), ("nl", "Nederlands"), ("sv", "Svenska"), ("pl", "Polski"), ("cz", "Čeština"), ("ru", "Русский"),
        ("uk", "Українська"), ("tr", "Türkçe"), ("ar", "العربية"), ("ja", "日本語"), ("ko", "한국어"), ("zh", "中文"), ("zh_tw", "中文 (台灣)"),
        ("vi", "Tiếng Việt"), ("th", "ไทย"),
    ]

    nonisolated(unsafe) private(set) static var current = ""
    nonisolated(unsafe) private static var strings: [String: String] = [:]
    nonisolated(unsafe) private static var fallback: [String: String] = [:]

    /// Textos propios que no están en el archivo del idioma en uso. Las pruebas exigen que quede vacío.
    nonisolated(unsafe) private(set) static var missing = Set<String>()

    /// Código que usa macOS para cada idioma.
    static func systemCode(_ id: String) -> String { ["pt_br": "pt-BR", "zh": "zh-Hans", "zh_tw": "zh-Hant", "cz": "cs"][id] ?? id }

    /// Idioma del sistema si está disponible.
    static var systemDefault: String {
        // Se lee la preferencia general: la de la app puede estar cambiada por `matchSystemPanels`.
        let general = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        let preferred = (general ?? Locale.preferredLanguages).first?.lowercased() ?? "en"
        if preferred.hasPrefix("pt-br") { return "pt_br" }
        if preferred.hasPrefix("zh-hant") || preferred.hasPrefix("zh-tw") || preferred.hasPrefix("zh-hk") { return "zh_tw" }
        let code = String(preferred.prefix(2))
        return code == "cs" ? "cz" : names.contains { $0.id == code } ? code : "en"
    }

    /// El elegido en los ajustes, o el del sistema. Se lee directo del archivo porque los propios ajustes tienen textos que traducir.
    /// `BLOCKPIXEL_LANG` permite probar otro sin tocar los ajustes.
    static var preferred: String {
        let saved = (try? Data(contentsOf: AppFolders.support.appendingPathComponent("settings.json"))).flatMap { try? JSON.parse($0) }?.object?["language"]?.string
        return [ProcessInfo.processInfo.environment["BLOCKPIXEL_LANG"], saved].compactMap { $0 }.first { id in names.contains { $0.id == id } } ?? systemDefault
    }

    /// Los diálogos de macOS, como el de abrir archivos, salen en el mismo idioma que la app.
    static func matchSystemPanels() {
        // Una copia de prueba con la identidad de la app real no le cambia las preferencias.
        guard let id = Bundle.main.bundleIdentifier, ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil || id != "app.blockpixel.BlockPixel" else { return }
        if preferred == systemDefault { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([systemCode(preferred)], forKey: "AppleLanguages") }
    }

    static func load(_ id: String) {
        current = id
        fallback = read("en")
        // Los nombres propios corrigen traducciones de Blockbench que confunden o no coinciden con lo que hace la acción.
        strings = (id == "en" ? fallback : read(id)).merging(read("blockpixel_\(id)")) { $1 }
    }

    static func read(_ id: String) -> [String: String] {
        guard let url = resource("lang/\(id).json"), let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { $0 as? String }
    }

    #if DEBUG
    /// Textos heredados que se pidieron, para saber cuáles hace falta tener traducidos.
    nonisolated(unsafe) private(set) static var used = Set<String>()
    #endif

    static func lookup(_ key: String) -> String? {
        #if DEBUG
        used.insert(key)
        #endif
        if current.isEmpty { load(preferred) }
        guard let text = strings[key] ?? fallback[key], !text.isEmpty else { return nil }
        // Donde Blockbench habla de sí mismo, aquí habla la app.
        return text.replacingOccurrences(of: "Blockbench", with: "BlockPixel")
    }

    static func translate(_ phrase: Phrase) -> String {
        guard let found = strings[phrase.key], !found.isEmpty else { missing.insert(phrase.key); return phrase.text }
        guard !phrase.values.isEmpty else { return found }
        // De una sola pasada: un valor puede contener un “%” y no debe tomarse por otro hueco.
        var result = "", rest = Substring(found)
        while let mark = rest.firstIndex(of: "%") {
            result += rest[..<mark]
            let next = rest.index(after: mark)
            if next < rest.endIndex, let n = rest[next].wholeNumberValue, phrase.values.indices.contains(n) { result += phrase.values[n]; rest = rest[rest.index(after: next)...] }
            else { result += "%"; rest = rest[next...] }
        }
        return result + rest
    }

    /// Archivo de recursos: dentro de la app, o en la carpeta del proyecto al desarrollar.
    static func resource(_ path: String) -> URL? {
        var bases = [Bundle.main.resourceURL].compactMap { $0 }
        #if DEBUG
        // Solo al desarrollar: así la versión que se publica no lleva adentro la ruta de quien la compiló.
        bases.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources"))
        #endif
        for base in bases {
            let url = base.appendingPathComponent(path).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}

/// Texto con valores intercalados que recuerda dónde va cada uno: `"\(n) caras"` se traduce como `"%0 caras"`.
struct Phrase: ExpressibleByStringInterpolation {
    struct StringInterpolation: StringInterpolationProtocol {
        var key = "", text = "", values: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ literal: String) { key += literal; text += literal }
        mutating func appendInterpolation<T>(_ value: T) {
            key += "%\(values.count)"
            values.append("\(value)")
            text += values.last!
        }
    }

    let key: String
    let text: String
    let values: [String]

    init(stringLiteral value: String) { (key, text, values) = (value, value, []) }
    init(stringInterpolation item: StringInterpolation) { (key, text, values) = (item.key, item.text, item.values) }
}

/// Texto propio de BlockPixel. En los demás idiomas se busca por el inglés en `Resources/lang/blockpixel_<idioma>.json`.
/// Después de agregar o cambiar alguno, `scripts/lang.py` dice qué falta traducir.
func tr(_ spanish: Phrase, _ english: Phrase) -> String {
    if Language.current.isEmpty { Language.load(Language.preferred) }
    if Language.current == "es" { return spanish.text }
    return Language.current == "en" ? english.text : Language.translate(english)
}

/// Texto heredado de Blockbench; `%0`, `%1`… se reemplazan por los argumentos.
func tl(_ key: String, _ arguments: String...) -> String {
    var text = Language.lookup(key) ?? key
    for (i, argument) in arguments.enumerated() { text = text.replacingOccurrences(of: "%\(i)", with: argument) }
    return text
}
