import AppKit

enum SplitView: String, CaseIterable {
    case single, double = "double_horizontal", quad

    var title: String { tl("action.split_screen.\(rawValue)") }
    var shortTitle: String { self == .single ? tr("1 vista", "1 view") : self == .double ? tr("2 vistas", "2 views") : tr("4 vistas", "4 views") }
    var symbol: String { self == .single ? "square" : self == .double ? "square.split.2x1" : "square.split.2x2" }
}

/// Una, dos o cuatro vistas del mismo modelo, cada una con su cámara.
final class ViewGrid: NSView {
    private let editor: Editor
    private let renderer: Renderer
    private var views: [ViewportView] = []

    init(editor: Editor, renderer: Renderer) {
        self.editor = editor
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.32, alpha: 1).cgColor
        arrange(.single)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func arrange(_ mode: SplitView) {
        let count = mode == .single ? 1 : mode == .double ? 2 : 4
        // La vista en uso queda primera, con su cámara tal como estaba.
        if let active = editor.viewport, let index = views.firstIndex(of: active) { views.swapAt(0, index) }
        while views.count > count { views.removeLast().removeFromSuperview() }
        while views.count < count {
            let view = ViewportView(editor: editor, renderer: renderer)
            if let first = views.first {
                // Las demás son las vistas ortográficas clásicas: frente, arriba y lado.
                view.camera = first.camera
                view.camera.set([Camera.Preset.south, .top, .east][views.count - 1])
                view.camera.isOrthographic = true
            }
            views.append(view)
            addSubview(view)
        }
        editor.viewport = views[0]
        needsLayout = true
        editor.redraw()
    }

    override func layout() {
        super.layout()
        let columns = views.count == 1 ? 1 : 2, rows = views.count == 4 ? 2 : 1, gap: CGFloat = 1
        let width = (bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns), height = (bounds.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for (i, view) in views.enumerated() {
            view.frame = NSRect(x: CGFloat(i % columns) * (width + gap), y: CGFloat(rows - 1 - i / columns) * (height + gap), width: width, height: height)
        }
    }
}
