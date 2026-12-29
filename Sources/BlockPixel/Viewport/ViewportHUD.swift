import AppKit
import SwiftUI
import simd

/// Lo que mide un arrastre, para mostrarlo junto a lo que se mueve.
struct Measurement: Equatable {
    struct Part: Equatable {
        var label = ""
        var value: String
        /// Eje que le da color; nil para blanco.
        var axis: Int?
    }

    var parts: [Part]
    /// Punto del mundo al que acompaña.
    var anchor: V3
    /// De dónde salió, para dibujar el recorrido.
    var origin: V3?

    var text: String { parts.map { ($0.label.isEmpty ? "" : $0.label + " ") + $0.value }.joined(separator: "  ") }

    static func signed(_ value: Double, _ digits: Int = 3) -> String {
        let value = roundTo(value, digits)
        return value > 0 ? "+\(JSON.format(value))" : value < 0 ? "−\(JSON.format(-value))" : "0"
    }

    /// Desplazamiento por ejes; los que no cambian no se muestran.
    static func offset(_ delta: V3) -> [Part] {
        let parts = (0..<3).filter { abs(delta[$0]) > 1e-6 }.map { Part(label: ["X", "Y", "Z"][$0], value: signed(delta[$0]), axis: $0) }
        return parts.isEmpty ? [Part(value: "0")] : parts
    }
}

/// Píldora con la medida del arrastre en curso.
final class MeasureLabel: NSView {
    private var text = NSAttributedString()
    var string: String { isHidden ? "" : text.string }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityIdentifier("measure")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    /// `point` va desde arriba a la izquierda de la vista que la contiene.
    func show(_ parts: [Measurement.Part], near point: CGPoint) {
        guard let container = superview else { return }
        let result = NSMutableAttributedString(), font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        for (i, part) in parts.enumerated() {
            if i > 0 { result.append(NSAttributedString(string: "   ")) }
            let color = part.axis.map { Palette.axis($0) }.map { NSColor(srgbRed: CGFloat($0.x) / 255, green: CGFloat($0.y) / 255, blue: CGFloat($0.z) / 255, alpha: 1) } ?? .white
            if !part.label.isEmpty { result.append(NSAttributedString(string: part.label + " ", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: color])) }
            result.append(NSAttributedString(string: part.value, attributes: [.font: font, .foregroundColor: NSColor.white]))
        }
        text = result
        let size = result.size(), width = ceil(size.width) + 18, height: CGFloat = 25, area = container.bounds
        // Arriba a la derecha del punto, sin salirse de la vista.
        let x = clamp(Double(point.x + 18), 6, max(6, Double(area.width - width - 6))), y = clamp(Double(point.y - height - 16), 6, max(6, Double(area.height - height - 6)))
        frame = NSRect(x: x, y: container.isFlipped ? y : Double(area.height) - y - Double(height), width: Double(width), height: Double(height))
        isHidden = false
        needsDisplay = true
    }

    func hide() { isHidden = true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        NSColor(srgbRed: 0.08, green: 0.07, blue: 0.12, alpha: 0.9).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        path.stroke()
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// Ejes de la esquina, como en Godot: arrastrar orbita y un clic en una punta mira desde ahí.
final class AxisWidget: NSView {
    weak var viewport: ViewportView?
    private var hovered: Int?
    private var isInside = false
    private var pressed = NSPoint.zero
    private var dragged = false

    init(viewport: ViewportView) {
        self.viewport = viewport
        super.init(frame: NSRect(x: 0, y: 0, width: 92, height: 92))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(tr("Orientación de la vista", "View orientation"))
        setAccessibilityIdentifier("axes")
        toolTip = tr("Arrastra para orbitar. Clic en una punta para mirar desde ese lado.", "Drag to orbit. Click a tip to look from that side.")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let presets: [Camera.Preset] = [.east, .west, .top, .bottom, .south, .north]

    /// Puntas en la vista: índice, posición y cercanía al que mira.
    func tips() -> [(index: Int, point: NSPoint, depth: Double)] {
        guard let camera = viewport?.camera else { return [] }
        let inverse = camera.orientation.inverse, reach = Double(bounds.width) / 2 - 13
        return (0..<6).map { i in
            let d = inverse.act(V3.unit(i / 2) * (i % 2 == 0 ? 1 : -1))
            return (i, NSPoint(x: bounds.midX + d.x * reach, y: bounds.midY - d.y * reach), d.z)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isInside {
            NSColor.white.withAlphaComponent(0.09).setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        for tip in tips().sorted(by: { $0.depth < $1.depth }) {
            let axis = tip.index / 2, isPositive = tip.index % 2 == 0, p = Palette.axis(axis), fade = 0.72 + 0.28 * tip.depth
            let color = NSColor(srgbRed: CGFloat(p.x) / 255 * fade, green: CGFloat(p.y) / 255 * fade, blue: CGFloat(p.z) / 255 * fade, alpha: 1)
            let r: CGFloat = isPositive ? 9.5 : 7, circle = NSBezierPath(ovalIn: NSRect(x: tip.point.x - r, y: tip.point.y - r, width: r * 2, height: r * 2))
            if isPositive {
                let line = NSBezierPath()
                line.move(to: center)
                line.line(to: tip.point)
                line.lineWidth = 2.5
                color.setStroke()
                line.stroke()
            }
            (isPositive ? color : color.withAlphaComponent(0.35)).setFill()
            circle.fill()
            if !isPositive { color.setStroke(); circle.lineWidth = 1.2; circle.stroke() }
            if hovered == tip.index { NSColor.white.setStroke(); circle.lineWidth = 2; circle.stroke() }
            if isPositive || hovered == tip.index {
                let text = NSAttributedString(string: (isPositive ? "" : "-") + ["X", "Y", "Z"][axis], attributes: [.font: NSFont.systemFont(ofSize: isPositive ? 11 : 9, weight: .bold), .foregroundColor: NSColor.black.withAlphaComponent(0.8)])
                let size = text.size()
                text.draw(at: NSPoint(x: tip.point.x - size.width / 2, y: tip.point.y - size.height / 2))
            }
        }
    }

    private func hit(_ event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return tips().filter { hypot($0.point.x - p.x, $0.point.y - p.y) < 11 }.max { $0.depth < $1.depth }?.index
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isInside = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isInside = false; hovered = nil; needsDisplay = true }
    override func mouseMoved(with event: NSEvent) { let next = hit(event); if next != hovered { hovered = next; needsDisplay = true } }

    override func mouseDown(with event: NSEvent) { (pressed, dragged) = (event.locationInWindow, false) }

    override func mouseDragged(with event: NSEvent) {
        if hypot(event.locationInWindow.x - pressed.x, event.locationInWindow.y - pressed.y) > 2 { dragged = true }
        if dragged { viewport?.camera.orbit(dx: Double(event.deltaX) * 0.9, dy: Double(event.deltaY) * 0.9) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragged, let index = hit(event), let viewport else { return }
        // Un segundo clic en la misma punta pasa al lado contrario.
        var next = viewport.camera, preset = AxisWidget.presets[index]
        next.set(preset)
        if abs(trimDegrees(next.yaw - viewport.camera.yaw)) < 0.01, abs(next.pitch - viewport.camera.pitch) < 0.01 { preset = preset.opposite; next = viewport.camera; next.set(preset) }
        viewport.animateCamera(to: next)
    }
}

/// Proyección y modo de vista, arriba a la izquierda del visor.
struct ViewportHeader: View {
    final class State: ObservableObject { @Published var title = "" }

    @ObservedObject var editor: Editor
    @ObservedObject var state: State
    weak var viewport: ViewportView?

    static func host(_ editor: Editor, _ state: State, _ viewport: ViewportView) -> NSView { NSHostingView(rootView: ViewportHeader(editor: editor, state: state, viewport: viewport)) }

    var body: some View {
        HStack(spacing: 5) {
            menu(state.title) {
                ForEach(["camera_initial", "-", "camera_north", "camera_south", "camera_east", "camera_west", "camera_top", "camera_bottom", "-", "toggle_camera_projection", "focus_on_selection"], id: \.self) { id in
                    if id == "-" { Divider() } else { MenuItem(Actions.title(id), Actions.byID[id]?.symbol ?? "circle") { if let viewport { editor.viewport = viewport }; Actions.run(id, editor) } }
                }
            }
            menu(editor.viewMode.title) { Picker(tr("Modo de vista", "View mode"), selection: $editor.viewMode) { ForEach(ViewMode.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline) }
        }
        .environment(\.colorScheme, .dark).padding(8)
    }

    private func menu(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        Menu(content: content) {
            HStack(spacing: 4) { Text(title); Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.7) }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.9)).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).frame(height: 22).background(.black.opacity(0.34), in: Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

extension Camera.Preset {
    /// Nombre en español e inglés.
    var titles: (Phrase, Phrase) {
        switch self {
        case .initial: return ("Vista inicial", "Initial view")
        case .top: return ("Arriba", "Top")
        case .bottom: return ("Abajo", "Bottom")
        case .north: return ("Norte (frente)", "North (front)")
        case .south: return ("Sur (atrás)", "South (back)")
        case .east: return ("Este", "East")
        case .west: return ("Oeste", "West")
        }
    }
}

extension Camera {
    /// Nombre de la vista: el lado si está alineada, o su proyección.
    var title: String {
        if isOrthographic {
            for preset in Preset.allCases where preset != .initial {
                var other = self
                other.set(preset)
                if abs(trimDegrees(other.yaw - yaw)) < 0.05 || abs(pitch) > 89.95, abs(other.pitch - pitch) < 0.05 {
                    return tr(preset.titles.0, preset.titles.1)
                }
            }
        }
        return isOrthographic ? tr("Ortogonal", "Orthographic") : tr("Perspectiva", "Perspective")
    }
}
