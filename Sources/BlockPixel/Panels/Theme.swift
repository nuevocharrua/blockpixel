import AppKit
import SwiftUI

/// Colores y medidas de la interfaz. Salen del icono: índigo de fondo, violeta y naranja para lo activo.
enum Theme {
    /// Separación entre las zonas de la ventana.
    static let gap: CGFloat = 6
    static let radius: CGFloat = 10

    private static func dynamic(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1) -> NSColor {
        func color(_ v: UInt32, _ a: CGFloat) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a) }
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark, darkAlpha) : color(light, lightAlpha) }
    }

    /// Fondo de la ventana, visible en las separaciones.
    static let baseColor = dynamic(0xe4e2ec, 0x131219)
    static let panelColor = dynamic(0xf8f7fb, 0x1f1d28)
    static let raisedColor = dynamic(0xffffff, 0x2a2836)
    static let wellColor = dynamic(0xeceaf2, 0x17161e)
    static let lineColor = dynamic(0x1b1730, 0xffffff, 0.09, 0.07)
    static let violet = dynamic(0x6a45f0, 0x8b6cff)
    static let coral = dynamic(0xe4572e, 0xff8352)
    static let teal = dynamic(0x0e8f9e, 0x2fc3d3)

    static let base = Color(nsColor: baseColor), panel = Color(nsColor: panelColor), raised = Color(nsColor: raisedColor)
    static let well = Color(nsColor: wellColor), line = Color(nsColor: lineColor)

    private static var usesSystemAccent: Bool { Settings.shared.string("accent_color") == "system" }
    static var accent: Color { usesSystemAccent ? .accentColor : Color(nsColor: violet) }

    /// Cada modo tiene su color, para saber de un vistazo dónde se está.
    static func accent(_ mode: Mode) -> Color {
        usesSystemAccent ? .accentColor : Color(nsColor: mode == .edit ? violet : mode == .paint ? coral : teal)
    }

    static func nsAccent(_ mode: Mode) -> NSColor { usesSystemAccent ? .controlAccentColor : mode == .edit ? violet : mode == .paint ? coral : teal }
}

extension View {
    /// Responde al clic y también a VoiceOver y a las demás ayudas de accesibilidad, que no pasan por el mouse.
    func onPress(_ action: @escaping () -> Void) -> some View { onTapGesture(perform: action).accessibilityAction(.default, action) }
}

/// Icono de cabecera en los diálogos.
struct SheetIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(LinearGradient(colors: [Color(nsColor: Theme.coral), Color(nsColor: Theme.violet)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Botón pequeño con forma de píldora.
struct ChipStyle: ButtonStyle {
    var isOn = false
    var tint = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 8).frame(height: 20)
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.primary.opacity(configuration.isPressed ? 0.16 : 0.07)), in: Capsule())
            .contentShape(Capsule())
    }
}

/// Título de una zona, con lugar para botones a la derecha.
struct PanelHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, symbol: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        (self.title, self.symbol, self.trailing) = (title, symbol, trailing())
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14)
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 10).frame(height: 32)
    }
}

/// Zona redondeada de la ventana. En AppKit, para alojar también los lienzos de Metal.
final class PanelView: NSView {
    private let fill: NSColor

    init(_ content: NSView? = nil, fill: NSColor = Theme.panelColor) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        if let content { fillWith(content) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func fillWith(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = fill.cgColor }
}

/// Divisor sin línea: la separación entre zonas se arrastra.
final class GapSplitView: NSSplitView {
    override var dividerThickness: CGFloat { Theme.gap }
    override func drawDivider(in rect: NSRect) {}
}

/// Agrega barras de desplazamiento finas aunque haya un mouse conectado: las gruesas se comen el panel.
struct SlimScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View { ScrollView { content.background(SlimScroller()) } }
}

private struct SlimScroller: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.enclosingScrollView?.slim() }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.enclosingScrollView?.slim() }
}

extension NSScrollView {
    func slim() {
        scrollerStyle = .overlay
        autohidesScrollers = true
        verticalScroller?.controlSize = .mini
    }
}
