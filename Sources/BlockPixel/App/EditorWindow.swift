import AppKit
import Combine
import SwiftUI

/// Ventana de un modelo. Varias ventanas se agrupan en pestañas nativas.
///
/// De izquierda a derecha: riel de herramientas, visor 3D, panel de textura y columna de elementos.
/// Arriba de todo, la barra contextual; abajo, la línea de tiempo cuando se anima.
final class EditorWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let editor: Editor
    private let grid: ViewGrid
    private let canvas: TextureCanvas
    private let dock: TextureDock
    private let columns = GapSplitView(), center = GapSplitView(), stage = GapSplitView()
    private let viewportPanel: PanelView, dockPanel: PanelView, timelinePanel: PanelView, right: NSView
    private let toast: NSView, amendment: NSView
    private var subscriptions = Set<AnyCancellable>()
    private var sidebarHidden = false
    /// Parte del ancho que usa el visor en cada modo, según lo dejó la persona.
    private var ratios: [Mode: CGFloat] = [.edit: 0.6, .paint: 0.5]
    private var placedMode: Mode?

    init(document: Document, renderer: Renderer) {
        editor = Editor(document: document)
        grid = ViewGrid(editor: editor, renderer: renderer)
        canvas = TextureCanvas(editor: editor, renderer: renderer)
        dock = TextureDock(editor: editor, canvas: canvas)
        viewportPanel = PanelView(grid)
        dockPanel = PanelView(dock)
        timelinePanel = PanelView(EditorWindow.host(TimelinePanel(editor: editor)))
        right = EditorWindow.host(RightColumn(editor: editor))
        toast = NSHostingView(rootView: ToastView(editor: editor))
        amendment = NSHostingView(rootView: AmendmentPanel(editor: editor))

        let window = ModelWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        // El panel cambia con la selección: así Tab siempre recorre los campos que se ven.
        window.autorecalculatesKeyViewLoop = true
        window.minSize = NSSize(width: 900, height: 560)
        window.backgroundColor = Theme.baseColor
        window.titlebarAppearsTransparent = true
        window.tabbingMode = Settings.shared.bool("hide_tab_bar") ? .disallowed : .preferred
        window.tabbingIdentifier = "BlockPixelEditor"
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName(ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil ? "BlockPixelEditor" : "")
        super.init(window: window)
        editor.window = window
        window.delegate = self
        buildLayout(window)
        buildToolbar(window)
        updateTitle()
        updateMode()

        document.observe(self) { [weak self] change in
            if !change.intersection([.file, .mode]).isEmpty { self?.updateTitle() }
            if change.contains(.mode) { self?.updateMode() }
            if change.contains(.textures) { self?.dock.update() }
        }
        editor.$splitView.dropFirst().sink { [weak self] value in self?.grid.arrange(value) }.store(in: &subscriptions)
        editor.$showsUV.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.updateMode() } }.store(in: &subscriptions)
        editor.$paintLayout.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.updateMode() } }.store(in: &subscriptions)
        editor.$refresh.sink { [weak self] _ in self?.updateTitle(); self?.window?.toolbar?.validateVisibleItems() }.store(in: &subscriptions)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Diseño

    /// El contenido se adapta al panel, no al revés.
    static func host(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        return host
    }

    private func buildLayout(_ window: NSWindow) {
        columns.isVertical = true
        center.isVertical = false
        stage.isVertical = true
        stage.addArrangedSubview(viewportPanel)
        stage.addArrangedSubview(dockPanel)
        center.addArrangedSubview(stage)
        center.addArrangedSubview(timelinePanel)
        center.setHoldingPriority(.defaultLow - 1, forSubviewAt: 0)

        let content = NSView(), main = NSView(), rail = PanelView(EditorWindow.host(ToolRail(editor: editor))), bar = PanelView(EditorWindow.host(ContextBar(editor: editor)))
        for view in [rail, bar, center] { view.translatesAutoresizingMaskIntoConstraints = false; main.addSubview(view) }
        columns.addArrangedSubview(main)
        columns.addArrangedSubview(right)
        columns.setHoldingPriority(.defaultLow - 1, forSubviewAt: 0)
        columns.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(columns)
        for view in [toast, amendment] { view.translatesAutoresizingMaskIntoConstraints = false; main.addSubview(view) }
        let gap = Theme.gap
        NSLayoutConstraint.activate([
            columns.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: gap), columns.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -gap),
            columns.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor), columns.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -gap),
            bar.leadingAnchor.constraint(equalTo: main.leadingAnchor), bar.trailingAnchor.constraint(equalTo: main.trailingAnchor), bar.topAnchor.constraint(equalTo: main.topAnchor), bar.heightAnchor.constraint(equalToConstant: 36),
            rail.leadingAnchor.constraint(equalTo: main.leadingAnchor), rail.widthAnchor.constraint(equalToConstant: 44), rail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: gap), rail.bottomAnchor.constraint(equalTo: main.bottomAnchor),
            center.leadingAnchor.constraint(equalTo: rail.trailingAnchor, constant: gap), center.trailingAnchor.constraint(equalTo: main.trailingAnchor), center.topAnchor.constraint(equalTo: rail.topAnchor), center.bottomAnchor.constraint(equalTo: main.bottomAnchor),
            right.widthAnchor.constraint(greaterThanOrEqualToConstant: 240), right.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            viewportPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 200), dockPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            timelinePanel.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            toast.centerXAnchor.constraint(equalTo: center.centerXAnchor), toast.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -34), toast.widthAnchor.constraint(lessThanOrEqualTo: center.widthAnchor),
            amendment.leadingAnchor.constraint(equalTo: viewportPanel.leadingAnchor, constant: 8), amendment.bottomAnchor.constraint(equalTo: viewportPanel.bottomAnchor, constant: -28),
        ])
        window.contentView = content
        window.center()
        // Se ubica antes de mostrarse, para que no salte al abrir.
        content.layoutSubtreeIfNeeded()
        columns.setPosition(columns.bounds.width - 280 - gap, ofDividerAt: 0)
        content.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [self] in window.makeFirstResponder(editor.viewport) }
    }

    private func updateMode() {
        let mode = editor.mode, paints = mode == .paint, layout = editor.paintLayout, unwraps = mode == .edit && editor.showsUV
        let hidesViewport = paints && layout == .texture, hidesDock = !(unwraps || (paints && layout != .model)), hidesTimeline = mode != .animate
        let wasTimelineHidden = timelinePanel.isHidden, isShown = !viewportPanel.isHidden && !dockPanel.isHidden
        if let placedMode, isShown, stage.bounds.width > 0 { ratios[placedMode] = viewportPanel.frame.width / stage.bounds.width }
        viewportPanel.isHidden = hidesViewport
        dockPanel.isHidden = hidesDock
        timelinePanel.isHidden = hidesTimeline
        dock.update()
        stage.adjustSubviews()
        center.adjustSubviews()
        placedMode = hidesDock || hidesViewport ? nil : mode
        // Al aparecer, cada panel empieza con un tamaño razonable.
        func place() {
            window?.contentView?.layoutSubtreeIfNeeded()
            if !hidesDock, !hidesViewport { stage.setPosition(stage.bounds.width * (ratios[mode] ?? 0.5), ofDividerAt: 0) }
            if wasTimelineHidden, !hidesTimeline { center.setPosition(center.bounds.height - 280, ofDividerAt: 0) }
            if !hidesDock { window?.contentView?.layoutSubtreeIfNeeded(); canvas.fit() }
        }
        place()
        window?.makeFirstResponder(hidesViewport ? canvas : editor.viewport)
    }

    func toggleSidebars() {
        sidebarHidden.toggle()
        right.isHidden = sidebarHidden
        columns.adjustSubviews()
        if !sidebarHidden { columns.setPosition(columns.bounds.width - 280 - Theme.gap, ofDividerAt: 0) }
    }

    private func updateTitle() {
        let document = editor.document
        window?.title = document.title
        window?.representedURL = document.url
        window?.isDocumentEdited = document.isModified
    }

    // MARK: Barra de título

    private static let modeItem = NSToolbarItem.Identifier("mode")
    /// Botones de la derecha: identificador y símbolo.
    private static let buttons = [("action_control", "magnifyingglass"), ("export", "square.and.arrow.up"), ("toggle_sidebars", "sidebar.right")]

    private func buildToolbar(_ window: NSWindow) {
        let toolbar = NSToolbar(identifier: "BlockPixelEditor2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [EditorWindow.modeItem]
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, EditorWindow.modeItem, .flexibleSpace] + EditorWindow.buttons.map { NSToolbarItem.Identifier($0.0) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id == EditorWindow.modeItem {
            // La barra de título agrega un margen de seguridad que correría el contenido dentro de su cápsula.
            let host = NSHostingView(rootView: ModePicker(editor: editor).padding(.horizontal, 2))
            host.safeAreaRegions = []
            item.view = host
            item.label = tr("Modo", "Mode")
            return item
        }
        guard let button = EditorWindow.buttons.first(where: { $0.0 == id.rawValue }) else { return nil }
        item.image = NSImage(systemSymbolName: button.1, accessibilityDescription: Actions.title(button.0))
        item.label = Actions.title(button.0)
        item.toolTip = Actions.hint(button.0)
        item.isBordered = true
        item.target = self
        item.action = #selector(runButton)
        return item
    }

    @objc private func runButton(_ sender: NSToolbarItem) { Actions.run(sender.itemIdentifier.rawValue, editor) }

    // MARK: Ventana

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !editor.isPrompting else { NSSound.beep(); return false }
        return FileFlow.confirmClose(editor)
    }

    func windowWillClose(_ notification: Notification) {
        editor.stop()
        AppDelegate.shared.closed(self)
    }

    func windowDidBecomeKey(_ notification: Notification) { TextureFlow.checkExternalChanges(editor) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated(unsafe) static let shared = AppDelegate()

    private(set) var windows: [EditorWindow] = []
    private var device: MTLDevice!
    private var timer: Timer?
    private var openedFiles = false

    var active: Editor? { (NSApp.keyWindow?.windowController as? EditorWindow ?? NSApp.mainWindow?.windowController as? EditorWindow ?? windows.last)?.editor }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Language.load(Language.preferred)
        Actions.register()
        guard let device = MTLCreateSystemDefaultDevice() else { fail(tr("Este Mac no tiene Metal", "This Mac does not support Metal")); return }
        do { _ = try Renderer(device: device) } catch { fail(error.localizedDescription); return }
        self.device = device
        applyAppearance()
        Settings.shared.observe(self) { [weak self] id in if id == "appearance" { self?.applyAppearance() } }
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.mainMenu = Menus.main()
        Shortcuts.shared.onChange = { NSApp.mainMenu = Menus.main() }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.key($0) }
        for url in pending { FileFlow.openModel(url) }
        pending = []
        recover()
        if windows.isEmpty { newDocument() }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            Backups.tick(windows.map(\.editor))
        }
        // Las copias de prueba no le quitan el teclado a nadie.
        if ProcessInfo.processInfo.environment["BLOCKPIXEL_HOME"] == nil { NSApp.activate(ignoringOtherApps: true) }
    }

    private func fail(_ message: String) {
        FileFlow.alert(tr("BlockPixel no puede arrancar", "BlockPixel cannot start"), message)
        NSApp.terminate(nil)
    }

    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard device != nil else { pending += urls; return }
        FileFlow.open(urls, in: active)
    }

    /// Todos los atajos pasan por aquí, para que los configurados manden sobre los del menú.
    func key(_ event: NSEvent) -> NSEvent? {
        // En los campos de diálogos y ajustes, las teclas de edición van al texto.
        if !ShortcutCapture.isActive, !(event.window?.windowController is EditorWindow), TextEditing.handle(event) { return nil }
        guard !ShortcutCapture.isActive, let window = event.window, let editor = (window.windowController as? EditorWindow)?.editor, window.attachedSheet == nil, !editor.isPrompting else { return event }
        let command = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
        if TextEditing.isActive, !command { return event }
        if editor.viewport?.handleFlyKey(event, down: true) == true { return nil }
        if !command, editor.canvas?.handleLassoKey(event) == true { return nil }
        if window.firstResponder is ViewportView || window.firstResponder === window, editor.viewport?.handleToolKey(event) == true { return nil }
        // Flechas y teclas sueltas dentro de listas y tablas son para esas vistas.
        if !command, let responder = window.firstResponder as? NSView, !(responder is ViewportView), !(responder is TextureCanvas), !(responder is TimelineView),
           ["up", "down", "left", "right", "return", "tab"].contains(KeyCombo(event: event)?.key ?? "") { return event }
        return Actions.handle(event, editor) ? nil : event
    }

    // MARK: Ventanas

    /// Pide los datos del modelo antes de crearlo. Sin ventanas abiertas, la hoja sale sobre una vacía.
    func newDocument() {
        if windows.isEmpty {
            open(Document(), replacesBlank: false)
            guard Settings.shared.bool("new_project_dialog"), let window = windows.last else { return }
            // La hoja espera a que la ventana esté en pantalla.
            DispatchQueue.main.async { [self] in Prompts.newModel(window.editor) { [self] in open(Document(project: $0)) } }
            return
        }
        guard Settings.shared.bool("new_project_dialog"), let editor = active else { open(Document()); return }
        guard SheetPresenter.current(editor.window) == nil else { return }
        Prompts.newModel(editor) { [self] in open(Document(project: $0)) }
    }

    func open(_ document: Document) { open(document, replacesBlank: true) }

    private func open(_ document: Document, replacesBlank: Bool) {
        // Un modelo vacío sin tocar se reemplaza en lugar de dejar otra pestaña.
        if replacesBlank, let blank = windows.first(where: { $0.editor.document.url == nil && !$0.editor.document.isModified && $0.editor.project.nodes.isEmpty }) {
            let window = make(document)
            if let sheet = blank.window?.attachedSheet { blank.window?.endSheet(sheet); sheet.orderOut(nil) }
            if let old = blank.window { window.window?.setFrame(old.frame, display: false); old.addTabbedWindow(window.window!, ordered: .above) }
            window.window?.makeKeyAndOrderFront(nil)
            blank.close()
            return
        }
        let key = NSApp.keyWindow?.windowController is EditorWindow ? NSApp.keyWindow : windows.last?.window
        let window = make(document)
        if let key { key.addTabbedWindow(window.window!, ordered: .above) }
        window.window?.makeKeyAndOrderFront(nil)
    }

    private func applyAppearance() {
        let names: [String: NSAppearance.Name] = ["light": .aqua, "dark": .darkAqua]
        NSApp.appearance = names[Settings.shared.string("appearance")].flatMap(NSAppearance.init(named:))
    }

    private func make(_ document: Document) -> EditorWindow {
        // Cada ventana tiene su propio dibujante: guarda la geometría de su modelo.
        guard let renderer = try? Renderer(device: device, sampleCount: Settings.shared.bool("antialiasing") ? 4 : 1) else { fatalError("Metal") }
        let window = EditorWindow(document: document, renderer: renderer)
        windows.append(window)
        if !document.project.nodes.isEmpty { window.editor.camera.frame(document.project.worldBounds(document.project.ordered)) }
        TextureFlow.checkExternalChanges(window.editor)
        return window
    }

    func closed(_ window: EditorWindow) { windows.removeAll { $0 === window } }

    private func recover() {
        let files = Backups.recoverable()
        guard !files.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = tr("BlockPixel no se cerró bien la última vez", "BlockPixel did not close properly last time")
        alert.informativeText = files.count == 1 ? tr("Hay un modelo con cambios sin guardar.", "There is a model with unsaved changes.") : tr("Hay \(files.count) modelos con cambios sin guardar.", "There are \(files.count) models with unsaved changes.")
        alert.addButton(withTitle: tr("Recuperar", "Recover"))
        alert.addButton(withTitle: tr("Descartar", "Discard"))
        let accepted = alert.runModal() == .alertFirstButtonReturn
        for file in files {
            if accepted {
                guard let project = try? BBModel.load(Data(contentsOf: file)) else { continue }
                let document = Document(project: project)
                document.perform(tr("Recuperado", "Recovered")) { _, _ in }
                open(document)
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for window in windows {
            guard window.editor.document.isModified else { continue }
            window.window?.makeKeyAndOrderFront(nil)
            if !FileFlow.confirmClose(window.editor) { return .terminateCancel }
        }
        return .terminateNow
    }

    func applicationDidBecomeActive(_ notification: Notification) { for window in windows { TextureFlow.checkExternalChanges(window.editor) } }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { if !hasVisibleWindows { newDocument() }; return true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
