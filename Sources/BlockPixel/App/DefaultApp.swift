import AppKit
import UniformTypeIdentifiers

/// Con qué aplicación abre Finder los .bbmodel. Lo decide y lo guarda macOS, no los ajustes de BlockPixel.
enum DefaultApp {
    struct App: Equatable {
        let id: String
        let name: String
        let url: URL

        init(id: String, name: String, url: URL) { (self.id, self.name, self.url) = (id, name, url) }

        init?(_ url: URL?) {
            guard let url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
            self.init(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), url: url)
        }
    }

    /// Lo que se le pregunta y se le pide a macOS; las pruebas ponen uno de mentira.
    struct System {
        var current: () -> App?
        /// La aplicación a la que se vuelve al apagarlo.
        var original: () -> App?
        var assign: (App, @escaping (Error?) -> Void) -> Void
    }

    static let blockbench = "blockbench"
    static var this: App { App(id: Bundle.main.bundleIdentifier ?? "app.blockpixel.BlockPixel", name: "BlockPixel", url: Bundle.main.bundleURL) }

    /// Con una carpeta de pruebas no toca la configuración de la Mac.
    nonisolated(unsafe) static var system: System = ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil ? real : simulated()

    static var isActive: Bool { system.current()?.id == this.id }

    /// Se puede encender siempre, y apagar si hay a quién devolvérselos.
    static var canChange: Bool { !isActive || system.original() != nil }

    static var detail: String {
        guard isActive else {
            return system.current().map { tr("Ahora un doble clic en Finder los abre con \($0.name). macOS te pide confirmar el cambio.", "Double-clicking them in Finder now opens \($0.name). macOS asks you to confirm the change.") }
                ?? tr("Ahora ninguna aplicación los abre con un doble clic en Finder.", "No app opens them when double-clicked in Finder now.")
        }
        return system.original().map { tr("Un doble clic en Finder los abre aquí. Al apagarlo vuelven a \($0.name).", "Double-clicking them in Finder opens them here. Turn it off to go back to \($0.name).") }
            ?? tr("Un doble clic en Finder los abre aquí. Para cambiarlo, usa Obtener información en Finder.", "Double-clicking them in Finder opens them here. To change it, use Get Info in Finder.")
    }

    /// macOS pregunta antes de cambiarlo y, si la persona dice que no, responde igual que si lo hubiera cambiado.
    static var declined: String {
        tr("macOS no lo cambió. Vuelve a intentarlo y acepta su pregunta, o hazlo en Finder: elige un .bbmodel, ⌘I, Abrir con, Cambiar todo.",
           "macOS didn't change it. Try again and accept its question, or do it in Finder: select a .bbmodel, ⌘I, Open with, Change All.")
    }

    /// `done` se llama en el hilo principal, cuando macOS ya respondió.
    static func set(_ isOn: Bool, done: @escaping (Error?) -> Void) {
        guard isOn != isActive, let app = isOn ? this : system.original() else { done(nil); return }
        system.assign(app) { error in DispatchQueue.main.async { done(error) } }
    }

    private static var type: UTType { UTType(filenameExtension: "bbmodel") ?? UTType("net.blockbench.bbmodel") ?? .json }

    private static let real = System(
        current: { App(NSWorkspace.shared.urlForApplication(toOpen: type)) },
        original: { App(NSWorkspace.shared.urlForApplication(withBundleIdentifier: blockbench)) },
        assign: { app, done in NSWorkspace.shared.setDefaultApplication(at: app.url, toOpen: type) { done($0) } }
    )

    static func simulated(installed: Bool = true, fails: Bool = false, declines: Bool = false) -> System {
        let other = App(id: blockbench, name: "Blockbench", url: URL(fileURLWithPath: "/Applications/Blockbench.app"))
        var current: App? = installed ? other : nil
        return System(current: { current }, original: { installed ? other : nil }, assign: { app, done in
            if !fails, !declines { current = app }
            done(fails ? CocoaError(.fileWriteNoPermission) : nil)
        })
    }
}
