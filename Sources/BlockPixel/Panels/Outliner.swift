import AppKit
import SwiftUI

/// Árbol de elementos nativo: arrastrar, renombrar en el lugar, ocultar y bloquear.
struct OutlinerView: NSViewRepresentable {
    @ObservedObject var editor: Editor
    var filter: String

    func makeCoordinator() -> Coordinator { Coordinator(editor) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = Outline()
        outline.coordinator = context.coordinator
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 24
        outline.style = .sourceList
        outline.indentationPerLevel = 14
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.backgroundColor = .clear
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.registerForDraggedTypes([.string])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setAccessibilityLabel(tr("Elementos", "Elements"))
        context.coordinator.outline = outline
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.slim()
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { view.slim(); context.coordinator.update(filter: filter) }

    /// Objeto con identidad estable para cada nodo, como necesita NSOutlineView.
    final class Item: NSObject {
        let id: NodeID
        init(_ id: NodeID) { self.id = id }
    }

    final class Outline: NSOutlineView {
        weak var coordinator: Coordinator?

        override func menu(for event: NSEvent) -> NSMenu? {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
            return coordinator.map { Menus.context($0.editor) }
        }

        override func keyDown(with event: NSEvent) {
            guard let editor = coordinator?.editor else { return }
            if event.keyCode == 36, let id = editor.selection.active { coordinator?.rename(id); return }
            if !["up", "down", "left", "right"].contains(KeyCombo(event: event)?.key ?? ""), Actions.handle(event, editor) { return }
            super.keyDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
        let editor: Editor
        weak var outline: NSOutlineView?
        private var items: [NodeID: Item] = [:]
        private var signature = 0
        private var filter = ""
        private var shown: Set<NodeID>?
        private var isUpdating = false
        private var lastSelection: [NodeID] = []

        init(_ editor: Editor) { self.editor = editor }

        private func item(_ id: NodeID) -> Item {
            if let old = items[id] { return old }
            let new = Item(id)
            items[id] = new
            return new
        }

        func update(filter: String) {
            guard let outline else { return }
            let project = editor.project
            var hasher = Hasher()
            hasher.combine(filter)
            hasher.combine(Settings.shared.bool("outliner_colors"))
            for id in project.ordered {
                guard let node = project[id] else { continue }
                hasher.combine(id); hasher.combine(node.name); hasher.combine(node.visible); hasher.combine(node.locked); hasher.combine(node.parent)
                hasher.combine(node.color); hasher.combine(node.exports); hasher.combine(node.isOpen)
            }
            let next = hasher.finalize()
            isUpdating = true
            defer { isUpdating = false }
            if next != signature {
                signature = next
                self.filter = filter
                shown = nil
                if !filter.isEmpty {
                    // Muestra las coincidencias junto con los grupos que las contienen.
                    var visible = Set<NodeID>()
                    for id in project.ordered where project[id]!.name.localizedCaseInsensitiveContains(filter) {
                        var current: NodeID? = id
                        while let next = current { visible.insert(next); current = project[next]?.parent }
                    }
                    shown = visible
                }
                items = items.filter { project[$0.key] != nil }
                outline.reloadData()
                for id in project.ordered where project[id]!.kind.canHaveChildren && (project[id]!.isOpen || !filter.isEmpty) { outline.expandItem(item(id)) }
            }
            let selection = editor.selection.nodes
            if selection != lastSelection, Settings.shared.bool("outliner_reveal_on_select"), let id = selection.last {
                var parents: [NodeID] = [], current = project[id]?.parent
                while let parent = current { parents.insert(parent, at: 0); current = project[parent]?.parent }
                for parent in parents { outline.expandItem(item(parent)) }
            }
            let rows = IndexSet(selection.map { outline.row(forItem: item($0)) }.filter { $0 >= 0 })
            if rows != outline.selectedRowIndexes { outline.selectRowIndexes(rows, byExtendingSelection: false) }
            if selection != lastSelection, let row = rows.last { outline.scrollRowToVisible(row) }
            lastSelection = selection
        }

        // MARK: Datos

        private func children(_ item: Any?) -> [NodeID] {
            let list = (item as? Item).flatMap { editor.project[$0.id]?.children } ?? (item == nil ? editor.project.root : [])
            return shown.map { visible in list.filter(visible.contains) } ?? list
        }

        func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item).count }
        func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { self.item(children(item)[index]) }
        func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Item).flatMap { editor.project[$0.id] }?.kind.canHaveChildren ?? false }

        func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
            guard let id = (item as? Item)?.id, let node = editor.project[id] else { return nil }
            let row = view.makeView(withIdentifier: .init("row"), owner: self) as? Row ?? Row()
            row.configure(node, color: Settings.shared.bool("outliner_colors"), dimmed: !editor.project.isVisible(id)) { [weak self] path, name in
                self?.toggle(id, path, name)
            }
            row.label.delegate = self
            return row
        }

        private func toggle(_ id: NodeID, _ path: WritableKeyPath<Node, Bool>, _ name: String) {
            guard let node = editor.project[id] else { return }
            // Con varios elegidos, el botón actúa sobre todos.
            let targets = editor.selection.nodes.contains(id) ? editor.selection.nodes : [id], value = !node[keyPath: path]
            editor.document.perform(name) { project, _ in for target in targets { project.edit(target) { $0[keyPath: path] = value } } }
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let outline else { return }
            let ids = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Item)?.id }
            let active = outline.clickedRow >= 0 ? (outline.item(atRow: outline.clickedRow) as? Item)?.id : nil
            editor.document.select { selection in
                selection.nodes = ids.filter { $0 != active } + (active.map { ids.contains($0) ? [$0] : [] } ?? [])
                selection.mesh = selection.mesh.filter { ids.contains($0.key) }
                if editor.mode == .animate, let id = selection.nodes.last, editor.project[id]?.kind.canAnimate == true { selection.animator = id }
            }
            lastSelection = editor.selection.nodes
        }

        func outlineViewItemDidExpand(_ notification: Notification) { setOpen(notification, true) }
        func outlineViewItemDidCollapse(_ notification: Notification) { setOpen(notification, false) }

        private func setOpen(_ notification: Notification, _ open: Bool) {
            guard !isUpdating, filter.isEmpty, let id = (notification.userInfo?["NSObject"] as? Item)?.id, editor.project[id]?.isOpen != open else { return }
            // Abrir una carpeta no es un cambio que se deshaga.
            editor.document.update { project, _ in project.edit(id) { $0.isOpen = open } }
        }

        // MARK: Renombrar

        func rename(_ id: NodeID) {
            guard let outline else { return }
            let row = outline.row(forItem: item(id))
            guard row >= 0, let view = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? Row else { return }
            view.label.isEditable = true
            outline.window?.makeFirstResponder(view.label)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let label = notification.object as? NSTextField, let outline, let id = (outline.item(atRow: outline.row(for: label)) as? Item)?.id, let node = editor.project[id] else { return }
            label.isEditable = false
            let name = label.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name != node.name else { label.stringValue = node.name; return }
            editor.document.perform(Actions.title("rename")) { project, _ in project.edit(id) { $0.name = name } }
        }

        // MARK: Arrastrar

        func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? { (item as? Item).map { $0.id as NSString } }

        private func dragged(_ info: NSDraggingInfo) -> [NodeID] {
            let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .string) }.filter { editor.project[$0] != nil }
            return editor.project.ordered.filter(Set(ids).contains)
        }

        func outlineView(_ view: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            let ids = dragged(info), target = (item as? Item)?.id
            guard !ids.isEmpty else { return [] }
            if let target {
                guard editor.project[target]?.kind.canHaveChildren == true, !ids.contains(target), !ids.contains(where: { editor.project.isDescendant(target, of: $0) }) else { return [] }
                // Un armature solo admite huesos, mallas y controles.
                let inside = editor.project.armature(of: target) != nil
                for id in ids { let kind = editor.project[id]!.kind; if inside != (kind == .armatureBone), kind == .armatureBone || (inside && ![.mesh, .nullObject, .locator].contains(kind)) { return [] } }
            } else if ids.contains(where: { editor.project[$0]!.kind == .armatureBone }) { return [] }
            return .move
        }

        func outlineView(_ view: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            let ids = dragged(info), target = (item as? Item)?.id
            editor.document.perform(tl("action.move_to_group")) { project, _ in
                var position = index == NSOutlineViewDropOnItemIndex ? nil : Optional(index)
                for id in ids {
                    let list = target.flatMap { project[$0]?.children } ?? project.root
                    let old = project[id]?.parent == target ? list.firstIndex(of: id) : nil
                    project.reparent(id, to: target, at: position)
                    // Lo que venía de más arriba en la misma lista no corre la posición.
                    if let current = position { position = old.map { $0 < current } == true ? current : current + 1 }
                }
                if let target { project.edit(target) { $0.isOpen = true } }
            }
            return true
        }
    }

    private final class Row: NSTableCellView {
        let icon = NSImageView(), label = NSTextField(labelWithString: "")
        private let eye = NSButton(), lock = NSButton()
        private var isLocked = false
        private var isHovered = false { didSet { lock.alphaValue = isLocked || isHovered ? 1 : 0 } }
        private var action: ((WritableKeyPath<Node, Bool>, String) -> Void)?

        init() {
            super.init(frame: .zero)
            identifier = .init("row")
            label.lineBreakMode = .byTruncatingTail
            label.focusRingType = .none
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
            for (button, selector) in [(eye, #selector(tapEye)), (lock, #selector(tapLock))] {
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.target = self
                button.action = selector
                button.widthAnchor.constraint(equalToConstant: 20).isActive = true
            }
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let stack = NSStackView(views: [icon, label, lock, eye])
            stack.spacing = 4
            stack.distribution = .fill
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { isHovered = true }
        override func mouseExited(with event: NSEvent) { isHovered = false }

        func configure(_ node: Node, color: Bool, dimmed: Bool, _ action: @escaping (WritableKeyPath<Node, Bool>, String) -> Void) {
            self.action = action
            icon.image = NSImage(systemSymbolName: node.kind.symbol, accessibilityDescription: node.kind.title)
            let marker = MarkerColor[node.color].standard
            icon.contentTintColor = color ? NSColor(srgbRed: CGFloat(marker.x) / 255, green: CGFloat(marker.y) / 255, blue: CGFloat(marker.z) / 255, alpha: 1) : .secondaryLabelColor
            label.stringValue = node.name
            label.textColor = dimmed ? .tertiaryLabelColor : node.exports ? .labelColor : .secondaryLabelColor
            eye.image = NSImage(systemSymbolName: node.visible ? "eye" : "eye.slash", accessibilityDescription: Actions.title("toggle_visibility"))
            lock.image = NSImage(systemSymbolName: node.locked ? "lock.fill" : "lock.open", accessibilityDescription: Actions.title("toggle_locked"))
            eye.contentTintColor = node.visible ? .tertiaryLabelColor : .labelColor
            lock.contentTintColor = .labelColor
            // El candado abierto solo aparece al pasar por encima: así la lista queda limpia.
            isLocked = node.locked
            lock.alphaValue = node.locked || isHovered ? 1 : 0
        }

        @objc private func tapEye() { action?(\.visible, Actions.title("toggle_visibility")) }
        @objc private func tapLock() { action?(\.locked, Actions.title("toggle_locked")) }
    }
}
