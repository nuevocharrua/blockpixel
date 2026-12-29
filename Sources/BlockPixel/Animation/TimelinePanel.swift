import AppKit
import Combine
import SwiftUI
import simd

struct TimelinePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(["jump_to_timeline_start", "timeline_frame_back"], id: \.self) { ActionButton(editor: editor, id: $0) }
                IconToggle(symbol: editor.isPlaying ? "pause.fill" : "play.fill", help: Actions.hint("play_animation"), isOn: editor.isPlaying) { Actions.run("play_animation", editor) }
                ForEach(["timeline_frame_forth", "jump_to_timeline_end"], id: \.self) { ActionButton(editor: editor, id: $0) }
                Divider().frame(height: 18)
                if let animation = editor.document.activeAnimation {
                    TimeLabel(editor: editor)
                    Text("/ \(JSON.format(roundTo(animation.length, 3))) s").foregroundStyle(.secondary).monospacedDigit()
                    Text(animation.name).lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $editor.playbackSpeed) { ForEach([0.1, 0.25, 0.5, 1, 2], id: \.self) { Text("\(JSON.format($0))×").tag($0) } }.labelsHidden().fixedSize()
                if editor.showsGraph { Picker("", selection: $editor.graphChannel) { ForEach([Channel.rotation, .position, .scale], id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize() }
                ForEach(["mirror_animating", "animation_onion_skin", "looped_animation_playback", "add_keyframe", "add_marker", "timeline_graph_editor"], id: \.self) { ActionButton(editor: editor, id: $0) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 0) {
                AnimationList(editor: editor).frame(width: 190)
                Rectangle().fill(Theme.line).frame(width: 1)
                if editor.document.activeAnimation == nil {
                ContentUnavailableView { Label(tr("Sin animaciones", "No animations"), systemImage: "film") } description: { Text(tr("Crea una para empezar a animar grupos y huesos.", "Create one to start animating groups and bones.")) }
                actions: { Button(Actions.title("add_animation")) { Actions.run("add_animation", editor) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { TimelineRepresentable(editor: editor) }
            }
        }
        .tint(Theme.accent(.animate))
    }
}

/// El tiempo se actualiza en cada cuadro sin refrescar el resto del panel.
private struct TimeLabel: View {
    let editor: Editor
    @State private var time = 0.0

    var body: some View {
        Text(text).monospacedDigit().onReceive(editor.onRedraw) { time = editor.document.time }.onAppear { time = editor.document.time }
    }

    private var text: String {
        if Settings.shared.bool("timecode_frame_number"), let animation = editor.document.activeAnimation { return "\(Int((time * animation.snapping).rounded()))" }
        return String(format: "%.3f", time)
    }
}

private struct TimelineRepresentable: NSViewRepresentable {
    @ObservedObject var editor: Editor

    func makeNSView(context: Context) -> TimelineView { TimelineView(editor: editor) }
    func updateNSView(_ view: TimelineView, context: Context) { view.needsDisplay = true }
}

/// Pistas de keyframes y editor de curvas.
final class TimelineView: NSView {
    private let editor: Editor
    private var subscription: AnyCancellable?
    private var scale = 180.0
    private var scrollX = 0.0
    private var scrollY = 0.0
    /// Valor en el centro y altura de una unidad, en el editor de curvas.
    private var graphCenter = 0.0
    private var graphScale = 2.0
    private var collapsed = Set<String>()

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let gutter: CGFloat = 190, ruler: CGFloat = 24, rowHeight: CGFloat = 22

    private struct Row {
        var animator: Animator
        var channel: Channel?
        var y: CGFloat
    }

    private enum Drag {
        case playhead
        case keyframes(start: Double, before: Animation)
        case value(startY: CGFloat, before: Animation, axis: Int)
        case handle(id: String, right: Bool, axis: Int)
        case box(NSPoint)
        case pan
        case end
    }

    private var drag: Drag?
    private var press = NSPoint.zero
    private var moved = false
    private var box: NSRect?

    init(editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        subscription = editor.onRedraw.sink { [weak self] in self?.followPlayhead(); self?.needsDisplay = true }
        setAccessibilityLabel(tr("Línea de tiempo", "Timeline"))
        setAccessibilityIdentifier("timeline")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var animation: Animation? { editor.document.activeAnimation }

    private func x(_ time: Double) -> CGFloat { gutter + 8 + CGFloat((time - scrollX) * scale) }
    private func time(_ x: CGFloat) -> Double { max(0, Double(x - gutter - 8) / scale + scrollX) }
    private func y(_ value: Double) -> CGFloat { ruler + (bounds.height - ruler) / 2 - CGFloat((value - graphCenter) * graphScale) }
    private func value(_ y: CGFloat) -> Double { graphCenter - Double(y - ruler - (bounds.height - ruler) / 2) / graphScale }

    private func followPlayhead() {
        guard editor.isPlaying, bounds.width > gutter + 40 else { return }
        let position = x(editor.document.time)
        if position > bounds.width - 20 || position < gutter { scrollX = max(0, editor.document.time - 0.1) }
    }

    /// Animadores con keyframes, más el nodo elegido aunque todavía no tenga ninguno.
    private var rows: [Row] {
        guard let animation else { return [] }
        var list = animation.animators.filter { !$0.keyframes.isEmpty || $0.id == editor.selection.animator }
        if let id = editor.selection.animator, !list.contains(where: { $0.id == id }), let node = editor.project[id], node.kind.canAnimate { list.append(Animator(id: id, name: node.name)) }
        var result: [Row] = [], y = ruler - CGFloat(scrollY)
        for animator in list {
            result.append(Row(animator: animator, channel: nil, y: y))
            y += rowHeight
            guard !collapsed.contains(animator.id) else { continue }
            let channels: [Channel] = animator.id == Animator.effectsID ? [.particle, .sound, .timeline] : editor.project[animator.id]?.kind == .nullObject ? [.position] : [.rotation, .position, .scale]
            for channel in channels { result.append(Row(animator: animator, channel: channel, y: y)); y += rowHeight }
        }
        return result
    }

    // MARK: Dibujo

    override func draw(_ dirty: NSRect) {
        guard let animation else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        // Fuera de la duración se ve más oscuro.
        NSColor.black.withAlphaComponent(0.16).setFill()
        let end = max(gutter, x(animation.length))
        NSRect(x: end, y: ruler, width: max(0, bounds.width - end), height: bounds.height).fill()
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height).clip()
        drawGrid(animation)
        NSGraphicsContext.restoreGraphicsState()
        if editor.showsGraph { drawGraph(animation) } else { drawRows() }
        drawRuler(animation)
        let position = x(editor.document.time)
        if position >= gutter {
            NSColor.controlAccentColor.setFill()
            NSRect(x: position - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
            let head = NSBezierPath()
            head.move(to: NSPoint(x: position - 6, y: 4)); head.line(to: NSPoint(x: position + 6, y: 4)); head.line(to: NSPoint(x: position + 6, y: 13))
            head.line(to: NSPoint(x: position, y: 20)); head.line(to: NSPoint(x: position - 6, y: 13)); head.close()
            head.fill()
        }
        if let box {
            NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
            box.fill()
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: box).stroke()
        }
    }

    /// Separación entre marcas que deja lugar para los números.
    private func tick(_ animation: Animation) -> Double {
        let frame = 1 / max(animation.snapping, 1)
        return [frame, 0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60].first { $0 >= frame && $0 * scale >= 46 } ?? 120
    }

    private func drawGrid(_ animation: Animation) {
        let frame = 1 / max(animation.snapping, 1), last = time(bounds.width)
        if frame * scale >= 6 {
            NSColor.separatorColor.withAlphaComponent(0.25).setFill()
            var i = Int(scrollX / frame)
            while Double(i) * frame <= last { NSRect(x: x(Double(i) * frame), y: ruler, width: 0.5, height: bounds.height).fill(); i += 1 }
        }
        NSColor.separatorColor.setFill()
        let step = tick(animation)
        var i = Int(scrollX / step)
        while Double(i) * step <= last { NSRect(x: x(Double(i) * step), y: ruler, width: 0.5, height: bounds.height).fill(); i += 1 }
    }

    private func drawRuler(_ animation: Animation) {
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: ruler).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: ruler - 0.5, width: bounds.width, height: 0.5).fill()
        NSRect(x: gutter, y: 0, width: 0.5, height: bounds.height).fill()
        let step = tick(animation), attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        var i = Int(scrollX / step)
        while Double(i) * step <= time(bounds.width) {
            let t = Double(i) * step, position = x(t)
            if position >= gutter {
                let text = Settings.shared.bool("timecode_frame_number") ? "\(Int((t * animation.snapping).rounded()))" : JSON.format(roundTo(t, 3))
                (text as NSString).draw(at: NSPoint(x: position + 3, y: 6), withAttributes: attributes)
            }
            i += 1
        }
        for marker in animation.markers where x(marker.time) >= gutter {
            let c = MarkerColor[marker.color].standard
            NSColor(srgbRed: CGFloat(c.x) / 255, green: CGFloat(c.y) / 255, blue: CGFloat(c.z) / 255, alpha: 1).setFill()
            NSRect(x: x(marker.time) - 1, y: 0, width: 2, height: bounds.height).fill()
        }
        if let range = editor.playRange {
            NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
            NSRect(x: max(gutter, x(range.lowerBound)), y: ruler - 5, width: max(0, x(range.upperBound) - max(gutter, x(range.lowerBound))), height: 5).fill()
        }
        // Tirador del final de la animación.
        let end = x(animation.length)
        if end >= gutter { NSColor.systemOrange.setFill(); NSBezierPath(roundedRect: NSRect(x: end - 2, y: 3, width: 4, height: ruler - 6), xRadius: 2, yRadius: 2).fill() }
    }

    private func label(_ text: String, _ rect: NSRect, _ color: NSColor, bold: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: bold ? .semibold : .regular), .foregroundColor: color, .paragraphStyle: style])
    }

    private func drawRows() {
        for row in rows where row.y > ruler - rowHeight && row.y < bounds.height {
            let isActive = row.animator.id == editor.selection.animator, name = row.animator.id == Animator.effectsID ? tr("Efectos", "Effects") : editor.project[row.animator.id]?.name ?? row.animator.name
            if row.channel == nil {
                (isActive ? NSColor.controlAccentColor.withAlphaComponent(0.22) : NSColor.quaternaryLabelColor.withAlphaComponent(0.12)).setFill()
                NSRect(x: 0, y: row.y, width: bounds.width, height: rowHeight).fill()
                label(collapsed.contains(row.animator.id) ? "▸" : "▾", NSRect(x: 6, y: row.y + 4, width: 12, height: 15), .secondaryLabelColor)
                label(name, NSRect(x: 20, y: row.y + 4, width: gutter - 50, height: 15), .labelColor, bold: true)
                let muted = editor.mutedAnimators.contains(row.animator.id)
                NSImage(systemSymbolName: muted ? "speaker.slash" : "speaker.wave.2", accessibilityDescription: nil)?.draw(in: NSRect(x: gutter - 24, y: row.y + 5, width: 14, height: 12), from: .zero, operation: .sourceOver, fraction: muted ? 0.9 : 0.35, respectFlipped: true, hints: nil)
            } else { label(row.channel!.title, NSRect(x: 34, y: row.y + 4, width: gutter - 60, height: 15), .secondaryLabelColor); label("+", NSRect(x: gutter - 20, y: row.y + 3, width: 12, height: 15), .secondaryLabelColor) }
            NSColor.separatorColor.withAlphaComponent(0.4).setFill()
            NSRect(x: 0, y: row.y + rowHeight - 0.5, width: bounds.width, height: 0.5).fill()
            let list = row.channel.map(row.animator.keyframes) ?? row.animator.keyframes
            for keyframe in list where x(keyframe.time) > gutter - 6 { diamond(NSPoint(x: x(keyframe.time), y: row.y + rowHeight / 2), keyframe, summary: row.channel == nil) }
        }
    }

    private func diamond(_ p: NSPoint, _ keyframe: Keyframe, summary: Bool) {
        let r: CGFloat = summary ? 3.5 : 5.5, path = NSBezierPath()
        switch keyframe.interpolation {
        case .step: path.appendRect(NSRect(x: p.x - r + 1, y: p.y - r + 1, width: 2 * r - 2, height: 2 * r - 2))
        case .catmullrom: path.appendOval(in: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        default: path.move(to: NSPoint(x: p.x, y: p.y - r)); path.line(to: NSPoint(x: p.x + r, y: p.y)); path.line(to: NSPoint(x: p.x, y: p.y + r)); path.line(to: NSPoint(x: p.x - r, y: p.y)); path.close()
        }
        (editor.selection.keyframes.contains(keyframe.id) ? NSColor.controlAccentColor : summary ? .tertiaryLabelColor : keyframe.interpolation == .bezier ? .systemTeal : .labelColor).setFill()
        path.fill()
    }

    // MARK: Curvas

    private var graphAnimator: Animator? { editor.selection.animator.flatMap { animation?.animator($0) } }
    private let axisColors: [NSColor] = [.systemRed, .systemGreen, .systemBlue]

    private func drawGraph(_ animation: Animation) {
        let labels: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor]
        let step = [0.1, 0.25, 0.5, 1, 2.5, 5, 10, 22.5, 45, 90, 180, 360].first { $0 * graphScale >= 24 } ?? 1000
        var level = (value(bounds.height) / step).rounded(.down) * step
        while y(level) > ruler {
            (level == 0 ? NSColor.secondaryLabelColor : .separatorColor.withAlphaComponent(0.4)).setFill()
            NSRect(x: gutter, y: y(level), width: bounds.width, height: 0.5).fill()
            (JSON.format(roundTo(level, 3)) as NSString).draw(at: NSPoint(x: gutter - 36, y: y(level) - 6), withAttributes: labels)
            level += step
        }
        guard let animator = graphAnimator else { label(tr("Elige un hueso o grupo", "Pick a bone or group"), NSRect(x: 12, y: ruler + 10, width: gutter - 20, height: 30), .secondaryLabelColor); return }
        label(editor.project[animator.id]?.name ?? animator.name, NSRect(x: 12, y: ruler + 8, width: gutter - 54, height: 15), .labelColor, bold: true)
        let channel = editor.graphChannel, keyframes = animator.keyframes(channel), loops = animation.loop == .loop
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: gutter, y: ruler, width: bounds.width, height: bounds.height).clip()
        for axis in 0..<3 {
            let path = NSBezierPath()
            path.lineWidth = 1.6
            for px in stride(from: gutter, through: bounds.width, by: 2) {
                let t = time(px)
                guard let sample = animator.sample(channel, time: t, loops: loops, context: Molang.Context(time: t, length: animation.length)) else { break }
                let point = NSPoint(x: px, y: y(sample[axis]))
                path.isEmpty ? path.move(to: point) : path.line(to: point)
            }
            axisColors[axis].setStroke()
            path.stroke()
            for keyframe in keyframes {
                let value = keyframe.pre(Molang.Context(time: keyframe.time))[axis], p = NSPoint(x: x(keyframe.time), y: y(value)), selected = editor.selection.keyframes.contains(keyframe.id)
                if keyframe.interpolation == .bezier, selected || !Settings.shared.bool("only_selected_bezier_handles") {
                    for right in [false, true] {
                        let q = handlePoint(keyframe, axis, right), line = NSBezierPath()
                        line.move(to: p); line.line(to: q)
                        axisColors[axis].withAlphaComponent(0.6).setStroke()
                        line.stroke()
                        axisColors[axis].setFill()
                        NSBezierPath(ovalIn: NSRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)).fill()
                    }
                }
                (selected ? NSColor.controlAccentColor : axisColors[axis]).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func handlePoint(_ keyframe: Keyframe, _ axis: Int, _ right: Bool) -> NSPoint {
        let value = keyframe.pre(Molang.Context(time: keyframe.time))[axis]
        return NSPoint(x: x(keyframe.time + (right ? keyframe.rightTime : keyframe.leftTime)[axis]), y: y(value + (right ? keyframe.rightValue : keyframe.leftValue)[axis]))
    }

    /// Encuadra las curvas del canal que se está viendo.
    private func fitGraph() {
        guard let animator = graphAnimator else { return }
        let values = animator.keyframes(editor.graphChannel).flatMap { k in let v = k.pre(Molang.Context()); return [v.x, v.y, v.z] }
        guard let low = values.min(), let high = values.max() else { return }
        graphCenter = (low + high) / 2
        graphScale = clamp(Double(bounds.height - ruler) * 0.7 / max(high - low, 0.5), 0.02, 400)
        needsDisplay = true
    }

    // MARK: Mouse

    private func keyframe(at p: NSPoint) -> (id: String, axis: Int)? {
        if editor.showsGraph {
            for axis in 0..<3 {
                for k in graphAnimator?.keyframes(editor.graphChannel) ?? [] where hypot(x(k.time) - p.x, y(k.pre(Molang.Context(time: k.time))[axis]) - p.y) < 7 { return (k.id, axis) }
            }
            return nil
        }
        guard let row = rows.first(where: { p.y >= $0.y && p.y < $0.y + rowHeight }) else { return nil }
        return (row.channel.map(row.animator.keyframes) ?? row.animator.keyframes).filter { abs(x($0.time) - p.x) < 7 }.min { abs(x($0.time) - p.x) < abs(x($1.time) - p.x) }.map { ($0.id, 0) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let animation else { return }
        let p = convert(event.locationInWindow, from: nil)
        (press, moved) = (p, false)
        if p.y < ruler, p.x >= gutter {
            if abs(p.x - x(animation.length)) < 6 { editor.document.begin(tr("Duración de la animación", "Animation length")); drag = .end; return }
            editor.stop()
            drag = .playhead
            editor.document.time = animation.snap(time(p.x))
            return
        }
        if p.x < gutter { clickGutter(p); return }
        let extending = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if editor.showsGraph, let animator = graphAnimator {
            for axis in 0..<3 {
                for k in animator.keyframes(editor.graphChannel) where k.interpolation == .bezier && (editor.selection.keyframes.contains(k.id) || !Settings.shared.bool("only_selected_bezier_handles")) {
                    for right in [true, false] {
                        let q = handlePoint(k, axis, right)
                        if hypot(q.x - p.x, q.y - p.y) < 6 { editor.document.begin(tr("Mover tirador", "Move handle")); drag = .handle(id: k.id, right: right, axis: axis); return }
                    }
                }
            }
        }
        if let hit = keyframe(at: p) {
            // En la fila del hueso, un clic toma todos los canales de ese instante.
            var group: Set<String> = [hit.id]
            if !editor.showsGraph, let row = rows.first(where: { p.y >= $0.y && p.y < $0.y + rowHeight }), row.channel == nil, let time = row.animator.keyframes.first(where: { $0.id == hit.id })?.time {
                group = Set(row.animator.keyframes.filter { abs($0.time - time) < 1e-4 }.map(\.id))
            }
            editor.document.select { selection in
                if extending { if group.isSubset(of: selection.keyframes) { selection.keyframes.subtract(group) } else { selection.keyframes.formUnion(group) } }
                else if !group.isSubset(of: selection.keyframes) { selection.keyframes = group }
                if let owner = animation.animators.first(where: { $0.keyframes.contains { $0.id == hit.id } }) { selection.animator = owner.id; if editor.project[owner.id] != nil { selection.nodes = [owner.id] } }
            }
            editor.document.begin(tr("Mover keyframes", "Move keyframes"))
            drag = editor.showsGraph ? .value(startY: p.y, before: animation, axis: hit.axis) : .keyframes(start: time(p.x), before: animation)
            return
        }
        if event.clickCount == 2, !editor.showsGraph, let row = rows.first(where: { p.y >= $0.y && p.y < $0.y + rowHeight }), let channel = row.channel {
            editor.document.time = animation.snap(time(p.x))
            editor.document.select { $0.animator = row.animator.id }
            if channel.isTransform { AnimationOps.addKeyframe(editor, channel) } else { addEffect(channel) }
            return
        }
        if !extending { editor.document.select { $0.keyframes = [] } }
        drag = .box(p)
    }

    private func clickGutter(_ p: NSPoint) {
        guard !editor.showsGraph, let row = rows.first(where: { p.y >= $0.y && p.y < $0.y + rowHeight }) else { return }
        let id = row.animator.id
        if row.channel == nil {
            if p.x < 18 { if !collapsed.insert(id).inserted { collapsed.remove(id) }; needsDisplay = true; return }
            if p.x > gutter - 28 { if !editor.mutedAnimators.insert(id).inserted { editor.mutedAnimators.remove(id) }; editor.redraw(); return }
        }
        editor.document.select { $0.animator = id; if editor.project[id] != nil { $0.nodes = [id] } }
        if let channel = row.channel, p.x > gutter - 28 { if channel.isTransform { AnimationOps.addKeyframe(editor, channel) } else { addEffect(channel) } }
    }

    private func addEffect(_ channel: Channel) {
        guard let index = editor.document.animationIndex else { return }
        editor.document.perform(Actions.title("add_keyframe"), .animation) { project, selection in
            if !project.animations[index].animators.contains(where: { $0.id == Animator.effectsID }) { project.animations[index].animators.append(Animator(id: Animator.effectsID, name: "effects", type: "effect")) }
            guard let a = project.animations[index].animators.firstIndex(where: { $0.id == Animator.effectsID }) else { return }
            let keyframe = Keyframe(channel: channel, time: project.animations[index].snap(editor.document.time))
            project.animations[index].animators[a].keyframes.append(keyframe)
            selection.keyframes = [keyframe.id]
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let animation, let index = editor.document.animationIndex else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - press.x, p.y - press.y) > 2 { moved = true }
        guard moved else { return }
        let free = event.modifierFlags.contains(.command)
        func snap(_ t: Double) -> Double { free ? max(0, roundTo(t, 4)) : animation.snap(t) }
        /// Rehace los keyframes elegidos a partir del estado previo al arrastre.
        func edit(_ before: Animation, _ body: @escaping (inout Keyframe) -> Void) {
            editor.document.update(.animation) { project, selection in
                project.animations[index] = before
                for a in before.animators.indices { for k in before.animators[a].keyframes.indices where selection.keyframes.contains(before.animators[a].keyframes[k].id) { body(&project.animations[index].animators[a].keyframes[k]) } }
            }
        }
        switch drag {
        case .playhead:
            let before = editor.document.time
            editor.document.time = snap(time(p.x))
            if Settings.shared.bool("audio_scrubbing"), editor.document.time > before { editor.playSounds(animation, from: before, to: editor.document.time) }
        case .end: editor.document.update(.animation) { project, _ in project.animations[index].length = snap(self.time(p.x)) }
        case .keyframes(let start, let before):
            let delta = time(p.x) - start
            edit(before) { $0.time = snap($0.time + delta) }
        case .value(let startY, let before, let axis):
            let delta = Double(startY - p.y) / graphScale, shift = Double(p.x - press.x) / scale
            edit(before) { keyframe in
                if !event.modifierFlags.contains(.shift) { keyframe.time = snap(keyframe.time + shift) }
                for i in keyframe.points.indices { if case .number(let old) = keyframe.points[i].values[axis] { keyframe.points[i].values[axis] = .number(roundTo(old + delta, 3)) } }
            }
        case .handle(let id, let right, let axis):
            editor.document.update(.animation) { project, _ in
                for a in project.animations[index].animators.indices {
                    guard let k = project.animations[index].animators[a].keyframes.firstIndex(where: { $0.id == id }) else { continue }
                    var keyframe = project.animations[index].animators[a].keyframes[k]
                    let base = keyframe.pre(Molang.Context(time: keyframe.time))[axis], dt = self.time(p.x) - keyframe.time, dv = roundTo(self.value(p.y) - base, 3)
                    if right { keyframe.rightTime[axis] = max(0, roundTo(dt, 4)); keyframe.rightValue[axis] = dv } else { keyframe.leftTime[axis] = min(0, roundTo(dt, 4)); keyframe.leftValue[axis] = dv }
                    // Unidos, el otro lado sigue la misma recta; con ⌥ se mueven por separado.
                    if keyframe.bezierLinked, !event.modifierFlags.contains(.option), abs(dt) > 1e-6 {
                        let slope = dv / dt
                        if right { keyframe.leftValue[axis] = roundTo(slope * keyframe.leftTime[axis], 3) } else { keyframe.rightValue[axis] = roundTo(slope * keyframe.rightTime[axis], 3) }
                    }
                    project.animations[index].animators[a].keyframes[k] = keyframe
                }
            }
        case .box(let start): box = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(start.x - p.x), height: abs(start.y - p.y))
        case .pan: scrollX = max(0, scrollX - Double(event.deltaX) / scale); scrollY = max(0, scrollY - Double(event.deltaY))
        case nil: break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .keyframes, .value, .handle, .end: moved ? editor.document.commit() : editor.document.cancel()
        case .box:
            if let box {
                var found = Set<String>()
                if editor.showsGraph {
                    for k in graphAnimator?.keyframes(editor.graphChannel) ?? [] { for axis in 0..<3 where box.contains(NSPoint(x: x(k.time), y: y(k.pre(Molang.Context(time: k.time))[axis]))) { found.insert(k.id) } }
                } else {
                    for row in rows where row.channel != nil || collapsed.contains(row.animator.id) {
                        for k in row.channel.map(row.animator.keyframes) ?? row.animator.keyframes where box.contains(NSPoint(x: x(k.time), y: row.y + rowHeight / 2)) { found.insert(k.id) }
                    }
                }
                editor.document.select { $0.keyframes.formUnion(found) }
            }
        default: break
        }
        (drag, box) = (nil, nil)
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) { drag = .pan; press = convert(event.locationInWindow, from: nil) }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { drag = nil }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = keyframe(at: p), !editor.selection.keyframes.contains(hit.id) { editor.document.select { $0.keyframes = [hit.id] } }
        NSMenu.popUpContextMenu(Menus.menu(["copy", "paste", "delete", "-"] + Interpolation.allCases.map { "interpolation_\($0.rawValue)" } + ["-", "reverse_keyframes", "reset_keyframe", "resolve_keyframe_expressions"]), with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || (event.phase == [] && event.momentumPhase == [] && !event.modifierFlags.contains(.shift)) {
            let factor = pow(1.12, clamp(Double(event.scrollingDeltaY) / (event.hasPreciseScrollingDeltas ? 8 : 1), -4, 4))
            if editor.showsGraph, event.modifierFlags.contains(.option) { graphScale = clamp(graphScale * factor, 0.02, 400) } else { zoom(factor, at: p) }
        } else {
            scrollX = max(0, scrollX - Double(event.scrollingDeltaX) / scale)
            if editor.showsGraph { graphCenter += Double(event.scrollingDeltaY) / graphScale } else {
                let content = Double(rows.count) * Double(rowHeight)
                scrollY = clamp(scrollY - Double(event.scrollingDeltaY), 0, max(0, content - Double(bounds.height - ruler) + 30))
            }
        }
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) { zoom(1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil)) }

    private func zoom(_ factor: Double, at p: NSPoint) {
        let anchor = time(p.x)
        scale = clamp(scale * factor, 12, 4000)
        scrollX = max(0, anchor - Double(p.x - gutter - 8) / scale)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if KeyCombo(event: event) == KeyCombo("f"), editor.showsGraph { fitGraph(); return }
        if !Actions.handle(event, editor) { super.keyDown(with: event) }
    }
}

// MARK: - Paneles

/// Animaciones del modelo, al lado de la línea de tiempo.
struct AnimationList: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Animaciones", "Animations"), symbol: "film") {
                ActionButton(editor: editor, id: "add_animation")
                Menu { ForEach(["load_animation_file", "export_animation_file"], id: \.self) { MenuItem($0, in: editor) } } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("Archivos de animación", "Animation files"))
            }
            SlimScroll { VStack(spacing: 1) {
                ForEach(editor.project.animations, id: \.id) { item in
                    HStack {
                        Image(systemName: item.loop == .loop ? "repeat" : item.loop == .hold ? "arrow.right.to.line" : "arrow.right").foregroundStyle(.secondary)
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text("\(JSON.format(roundTo(item.length, 2))) s").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(5)
                    .background(editor.selection.animation == item.id ? Theme.accent(.animate).opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                    .onPress { editor.stop(); editor.document.select { $0.animation = item.id; $0.keyframes = [] }; editor.document.time = 0 }
                    .contextMenu {
                        MenuItem(tr("Duplicar", "Duplicate"), "plus.square.on.square") { editor.document.perform(tr("Duplicar animación", "Duplicate animation"), .animation) { project, selection in var copy = item; copy.id = newUUID(); copy.name += "2"; project.animations.append(copy); selection.animation = copy.id } }
                        MenuItem(tr("Borrar", "Delete"), "trash", role: .destructive) { editor.document.perform(tr("Borrar animación", "Delete animation"), .animation) { project, selection in project.animations.removeAll { $0.id == item.id }; selection.animation = project.animations.first?.id } }
                    }
                }
            }.padding(.horizontal, 6) }
        }
    }
}

struct AnimationProperties: View {
    @ObservedObject var editor: Editor

    private func edit(_ id: String, _ body: @escaping (inout Animation) -> Void) {
        editor.document.perform(tr("Propiedades de animación", "Animation properties"), .animation) { project, _ in if let i = project.animations.firstIndex(where: { $0.id == id }) { body(&project.animations[i]) } }
    }

    var body: some View {
        if let item = editor.document.activeAnimation {
            Section(tr("Animación", "Animation")) {
                Row(tr("Nombre", "Name")) { TextField("", text: Binding(get: { item.name }, set: { name in if !name.isEmpty { edit(item.id) { $0.name = name } } })).textFieldStyle(.roundedBorder) }
                RowPicker(tr("Al terminar", "When done"), selection: Binding(get: { item.loop }, set: { new in edit(item.id) { $0.loop = new } })) { ForEach(Animation.Loop.allCases, id: \.self) { Text($0.title).tag($0) } }
                Row(tr("Duración (s)", "Length (s)")) { NumberField(value: Binding(get: { item.length }, set: { new in edit(item.id) { $0.length = max(0, new) } }), range: 0...100_000) }
                Row(tr("Cuadros por s", "Frames per s")) { NumberField(value: Binding(get: { item.snapping }, set: { new in edit(item.id) { $0.snapping = new } }), range: 1...500) }
                Toggle(tr("Reemplazar otras animaciones", "Override other animations"), isOn: Binding(get: { item.override }, set: { new in edit(item.id) { $0.override = new } }))
            }
        }
    }
}

struct KeyframePanel: View {
    @ObservedObject var editor: Editor

    private var chosen: [(animator: Animator, keyframe: Keyframe)] {
        (editor.document.activeAnimation?.animators ?? []).flatMap { animator in animator.keyframes.filter { editor.selection.keyframes.contains($0.id) }.map { (animator, $0) } }
    }

    private func edit(_ body: @escaping (inout Keyframe) -> Void) { AnimationOps.editKeyframes(editor, tr("Cambiar keyframe", "Change keyframe"), body) }

    var body: some View {
        let list = chosen
        if let first = list.first {
            let keyframe = first.keyframe
            Section(list.count == 1 ? "Keyframe · \(keyframe.channel.title)" : tr("\(list.count) keyframes", "\(list.count) keyframes")) {
                Row(tr("Tiempo", "Time")) { NumberField(value: Binding(get: { keyframe.time }, set: { new in let delta = new - keyframe.time; edit { $0.time = max(0, roundTo($0.time + delta, 4)) } }), range: 0...100_000).frame(width: 76) }
                if keyframe.channel.isTransform {
                    ForEach(keyframe.points.indices, id: \.self) { p in
                        if keyframe.points.count > 1 { Text(p == 0 ? tr("Antes", "Before") : tr("Después", "After")).font(.caption).foregroundStyle(.secondary) }
                        ForEach(0..<3, id: \.self) { axis in
                            HStack { Text(["X", "Y", "Z"][axis]).font(.caption.bold()).foregroundStyle(Palette.axis(axis).color); ExpressionField(value: keyframe.points[p].values[axis]) { new in edit { if $0.channel == keyframe.channel, $0.points.indices.contains(p) { $0.points[p].values[axis] = new } } } }
                        }
                    }
                    Toggle(tr("Valor distinto antes y después", "Different value before and after"), isOn: Binding(get: { keyframe.points.count > 1 }, set: { on in edit { if on, $0.points.count == 1 { $0.points.append($0.points[0]) } else if !on { $0.points = [$0.points[0]] } } }))
                    RowPicker(tr("Interpolación", "Interpolation"), selection: Binding(get: { keyframe.interpolation }, set: { new in edit { $0.interpolation = new } })) { ForEach(Interpolation.allCases, id: \.self) { Text($0.title).tag($0) } }
                    if keyframe.interpolation == .bezier { Toggle(tr("Tiradores unidos", "Linked handles"), isOn: Binding(get: { keyframe.bezierLinked }, set: { new in edit { $0.bezierLinked = new } })) }
                    if keyframe.channel == .rotation, let index = editor.document.animationIndex {
                        Toggle(tr("Interpolar por el camino más corto", "Interpolate along the shortest path"), isOn: Binding(get: { first.animator.quaternion }, set: { new in
                            editor.document.perform(tr("Interpolación de rotación", "Rotation interpolation"), .animation) { project, _ in if let a = project.animations[index].animators.firstIndex(where: { $0.id == first.animator.id }) { project.animations[index].animators[a].quaternion = new } }
                        }))
                    }
                } else {
                    if keyframe.channel != .timeline { TextField(tr("Efecto", "Effect"), text: Binding(get: { keyframe.points[0].effect }, set: { new in edit { $0.points[0].effect = new } })).textFieldStyle(.roundedBorder) }
                    if keyframe.channel == .sound {
                        Row(tr("Archivo", "File")) {
                            Button(keyframe.points[0].file.isEmpty ? tr("Elegir…", "Choose…") : (keyframe.points[0].file as NSString).lastPathComponent) {
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.audio]
                                if panel.runModal() == .OK, let url = panel.url { edit { $0.points[0].file = url.path; if $0.points[0].effect.isEmpty { $0.points[0].effect = url.deletingPathExtension().lastPathComponent } } }
                            }
                        }
                    }
                    if keyframe.channel == .particle { TextField(tr("Localizador", "Locator"), text: Binding(get: { keyframe.points[0].locator }, set: { new in edit { $0.points[0].locator = new } })).textFieldStyle(.roundedBorder) }
                    if keyframe.channel != .sound { TextField(tr("Instrucción", "Script"), text: Binding(get: { keyframe.points[0].script }, set: { new in edit { $0.points[0].script = new } })).textFieldStyle(.roundedBorder).monospaced() }
                }
            }
        } else if editor.document.activeAnimation != nil {
            Text(tr("Elige un keyframe para ver sus valores. Q agrega uno en el tiempo actual.", "Pick a keyframe to see its values. Q adds one at the current time.")).font(.callout).foregroundStyle(.secondary).padding(12)
        }
    }
}

struct ExpressionField: View {
    let value: KeyValue
    let set: (KeyValue) -> Void
    @State private var text = ""

    var body: some View {
        TextField("", text: $text).textFieldStyle(.roundedBorder).monospaced().controlSize(.small)
            .onAppear { text = value.text }
            .onChange(of: value) { _, new in text = new.text }
            .onSubmit { let new = KeyValue(text); if new != value { set(new) } }
    }
}
