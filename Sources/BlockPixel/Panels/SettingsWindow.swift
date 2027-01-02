import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ventana de ajustes nativa, con los atajos en su propia pestaña.
struct SettingsWindow: View {
    enum Tab { case settings, shortcuts }

    nonisolated(unsafe) private static var window: NSWindow?

    static func show(tab: Tab = .settings) {
        window?.close()
        let new = NSWindow(contentViewController: NSHostingController(rootView: SettingsWindow(tab: tab)))
        new.title = tr("Ajustes", "Settings")
        new.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        new.setContentSize(NSSize(width: 760, height: 560))
        new.isReleasedWhenClosed = false
        new.center()
        new.makeKeyAndOrderFront(nil)
        window = new
    }

    @State var tab: Tab

    var body: some View {
        TabView(selection: $tab) {
            SettingsPage().tabItem { Label(tr("Ajustes", "Settings"), systemImage: "gearshape") }.tag(Tab.settings)
            ShortcutsPage().tabItem { Label(tr("Atajos", "Shortcuts"), systemImage: "keyboard") }.tag(Tab.shortcuts)
        }
        .padding(12)
    }
}

private struct SettingsPage: View {
    @State private var category = "general"
    @State private var query = ""
    @State private var refresh = 0

    private var definitions: [SettingDefinition] {
        guard !query.isEmpty else { return Settings.all.filter { $0.category == category } }
        return Settings.all.filter { (Settings.title($0) + Settings.detail($0) + $0.id).localizedCaseInsensitiveContains(query) }
    }

    /// No es un ajuste guardado, pero se busca y se ve como los demás.
    private var showsDefaultApp: Bool { query.isEmpty ? category == "general" : DefaultAppRow.title.localizedCaseInsensitiveContains(query) }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                TextField(tr("Buscar", "Search"), text: $query).textFieldStyle(.roundedBorder)
                List(Settings.categories, id: \.self, selection: Binding(get: { category }, set: { category = $0 ?? category; query = "" })) { Text(Settings.categoryTitle($0)) }
                    .listStyle(.sidebar)
                HStack {
                    Button(tr("Importar…", "Import…"), action: load)
                    Button(tr("Exportar…", "Export…"), action: save)
                }
                .controlSize(.small)
            }
            .frame(minWidth: 180, idealWidth: 190, maxWidth: 240)
            Form {
                if showsDefaultApp { DefaultAppRow() }
                ForEach(definitions, id: \.id) { definition in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            FieldRow(field: FormField(id: definition.id, title: Settings.title(definition), kind: kind(definition), value: definition.fallback),
                                     value: Binding(get: { Settings.shared[definition.id] }, set: { Settings.shared.set(definition.id, $0); refresh += 1 }))
                            if !Settings.shared.isDefault(definition.id) {
                                Button { Settings.shared.reset(definition.id); refresh += 1 } label: { Image(systemName: "arrow.uturn.backward") }
                                    .buttonStyle(.borderless).help(tr("Volver al valor de fábrica", "Restore default"))
                            }
                        }
                        let detail = Settings.detail(definition)
                        if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .formStyle(.grouped)
            .id(category + "\(refresh)")
        }
    }

    private func kind(_ definition: SettingDefinition) -> FormField.Kind {
        switch definition.kind {
        case .toggle: return .toggle
        case .number(let low, let high, let step): return .number(min: low, max: high, step: step)
        case .text: return .text
        case .choice(let options): return .choice(options.map { ($0, Settings.choiceTitle(definition, $0)) })
        }
    }

    private func save() { FilePrompt.save(Settings.shared.exportData(), name: "BlockPixel.settings.json") }

    private func load() {
        guard let data = FilePrompt.open() else { return }
        do { try Settings.shared.importData(data); refresh += 1 } catch { FileFlow.alert(tr("El archivo no es válido", "The file is not valid"), error.localizedDescription) }
    }
}

/// Abrir los .bbmodel de Finder con BlockPixel.
struct DefaultAppRow: View {
    @State private var isOn = DefaultApp.isActive
    @State private var detail = DefaultApp.detail
    /// Mientras macOS espera la respuesta a su pregunta.
    @State private var isWaiting = false

    static var title: String { tr("Abrir los archivos .bbmodel con BlockPixel", "Open .bbmodel files with BlockPixel") }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(DefaultAppRow.title, isOn: Binding(get: { isOn }, set: change)).disabled(isWaiting || !DefaultApp.canChange)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        // También se puede cambiar desde Finder mientras esta ventana está abierta.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if !isWaiting { refresh() } }
    }

    private func refresh() { (isOn, detail) = (DefaultApp.isActive, DefaultApp.detail) }

    private func change(_ new: Bool) {
        (isOn, isWaiting) = (new, true)
        DefaultApp.set(new) { error in
            isWaiting = false
            refresh()
            if error == nil, isOn != new { detail = DefaultApp.declined }
            if let error { FileFlow.alert(tr("macOS no permitió el cambio", "macOS did not allow the change"), error.localizedDescription) }
        }
    }
}

private struct ShortcutsPage: View {
    @State private var query = ""
    @State private var recording: String?
    @State private var refresh = 0

    private var actions: [Action] {
        query.isEmpty ? Actions.all : Actions.all.filter { ($0.title() + $0.id + Shortcuts.shared[$0.id].map(\.display).joined()).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack {
            HStack {
                TextField(tr("Buscar por nombre o tecla", "Search by name or key"), text: $query).textFieldStyle(.roundedBorder)
                Button(tr("Importar…", "Import…")) {
                    guard let data = FilePrompt.open() else { return }
                    do { try Shortcuts.shared.importData(data); refresh += 1 } catch { FileFlow.alert(tr("El archivo no es válido", "The file is not valid"), error.localizedDescription) }
                }
                Button(tr("Exportar…", "Export…")) { FilePrompt.save(Shortcuts.shared.exportData(), name: "BlockPixel.keymap.json") }
                Button(tr("Restaurar todos", "Reset all")) { Shortcuts.shared.resetAll(); refresh += 1 }
            }
            List(actions, id: \.id) { action in
                HStack {
                    Image(systemName: action.symbol ?? "circle.fill").opacity(action.symbol == nil ? 0 : 1).frame(width: 22).foregroundStyle(.secondary)
                    Text(action.title())
                    Spacer()
                    if let clash = clash(action) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(tr("También lo usa: \(clash)", "Also used by: \(clash)"))
                    }
                    ForEach(Shortcuts.shared[action.id], id: \.text) { combo in
                        HStack(spacing: 3) {
                            Text(combo.display).monospaced()
                            Button { remove(combo, action) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 2).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                    ShortcutRecorder(isRecording: recording == action.id, start: { recording = action.id }, stop: { combo in
                        recording = nil
                        if let combo { Shortcuts.shared.set(action.id, Shortcuts.shared[action.id].filter { $0 != combo } + [combo]); refresh += 1 }
                    })
                    if !Shortcuts.shared.isDefault(action.id) {
                        Button { Shortcuts.shared.set(action.id, nil); refresh += 1 } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.borderless)
                    }
                }
            }
            .id(refresh)
        }
    }

    private func remove(_ combo: KeyCombo, _ action: Action) {
        Shortcuts.shared.set(action.id, Shortcuts.shared[action.id].filter { $0 != combo })
        refresh += 1
    }

    /// Otra acción de la misma categoría con el mismo atajo; entre modos distintos no molesta.
    private func clash(_ action: Action) -> String? {
        for combo in Shortcuts.shared[action.id] {
            if let other = Shortcuts.shared.actions(for: combo).first(where: { $0 != action.id && Actions.byID[$0]?.category == action.category && action.category != "tools" }) { return Actions.title(other) }
        }
        return nil
    }
}

/// Botón que captura la próxima combinación de teclas.
private struct ShortcutRecorder: View {
    let isRecording: Bool
    let start: () -> Void
    let stop: (KeyCombo?) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? tr("Aprieta las teclas…", "Press keys…") : "+") {
            start()
            ShortcutRecorder.active = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
                if let monitor { NSEvent.removeMonitor(monitor) }
                ShortcutRecorder.active = false
                stop(event.type == .keyDown && event.keyCode != 53 ? KeyCombo(event: event) : nil)
                return event.type == .keyDown ? nil : event
            }
        }
        .controlSize(.small)
        .tint(isRecording ? .accentColor : nil)
    }

    /// Mientras graba, el resto de los atajos no se ejecuta.
    nonisolated(unsafe) static var active = false
}

enum ShortcutCapture { static var isActive: Bool { ShortcutRecorder.active } }

enum FilePrompt {
    static func save(_ data: Data, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { FileFlow.alert(tr("No se pudo guardar", "Could not save"), error.localizedDescription) }
    }

    static func open(types: [String] = []) -> Data? {
        let panel = NSOpenPanel()
        if !types.isEmpty { panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) } }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? Data(contentsOf: url)
    }
}
