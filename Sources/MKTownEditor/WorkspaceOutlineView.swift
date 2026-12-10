import AppKit

/// Native disclosure and row selection stay with NSOutlineView. Only activating a file
/// (single click, Return, or accessibility press) opens a document or attachment.
final class WorkspaceOutlineView: NSOutlineView {
    var openNode: ((WorkspaceNode) -> Void)?
    var isPinned: ((WorkspaceNode) -> Bool)?
    var togglePin: ((WorkspaceNode) -> Void)?
    var fileAction: ((WorkspaceFileAction) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(clickedFile)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // AppKit sends collapse notifications for disappearing children in both modes.
    // Keep the caller's intent through any nested calls during the collapse.
    private(set) var collapsesDescendants: Bool?

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        let previous = collapsesDescendants
        collapsesDescendants = previous ?? collapseChildren
        defer { collapsesDescendants = previous }
        super.collapseItem(item, collapseChildren: collapseChildren)
    }

    private func node(at row: Int) -> WorkspaceNode? {
        guard row >= 0 else { return nil }
        return (item(atRow: row) as? WorkspaceOutlineTree.Item)?.node
    }

    @objc private func clickedFile() {
        openClickedFile(at: clickedRow, event: NSApp.currentEvent)
    }

    func openClickedFile(at row: Int, event: NSEvent?) {
        guard let event,
              event.type == .leftMouseUp || event.type == .leftMouseDown,
              !event.modifierFlags.contains(.control), ListKeyboardSelection.isSingleClick(event),
              let node = node(at: row), !node.isDirectory else { return }
        openNode?(node)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}",
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let node = node(at: selectedRow), !node.isDirectory {
            openNode?(node)
        } else {
            super.keyDown(with: event)
        }
    }

    func cell(for node: WorkspaceNode) -> NSTableCellView {
        let cell = makeView(withIdentifier: WorkspaceOutlineCell.reuseID, owner: self) as? WorkspaceOutlineCell
            ?? WorkspaceOutlineCell(frame: .zero)
        cell.configure(node: node, pinned: isPinned?(node) ?? false) { [weak self] in self?.openNode?(node) }
        return cell
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = ListKeyboardSelection.isPointerEvent(event)
            ? row(at: convert(event.locationInWindow, from: nil)) : selectedRow
        guard let node = node(at: row) else { return nil }
        let menu = NSMenu()
        let pinTitle = isPinned?(node) == true ? String(localized: "ピン留めを外す") : String(localized: "ピン留め")
        let pin = menu.addItem(withTitle: pinTitle, action: #selector(pinNode(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = node
        menu.addItem(.separator())

        func add(_ title: String, _ action: WorkspaceFileAction) {
            let item = menu.addItem(withTitle: title, action: #selector(performFileAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
        if node.isDirectory {
            add(String(localized: "新規Markdown書類…"), .createDocument(node.url))
            add(String(localized: "新規フォルダ…"), .createFolder(node.url))
            menu.addItem(.separator())
        }
        add(String(localized: "名前を変更…"), .rename(node.url))
        add(String(localized: "移動…"), .move(node.url))
        add(String(localized: "ゴミ箱へ移動…"), .trash(node.url))
        return menu
    }

    @objc private func pinNode(_ sender: NSMenuItem) {
        if let node = sender.representedObject as? WorkspaceNode { togglePin?(node) }
    }

    @objc private func performFileAction(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? WorkspaceFileAction { fileAction?(action) }
    }
}

private final class WorkspaceOutlineCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("WorkspaceOutlineCell")
    private let nameField = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let pin = NSImageView()
    private var openFile: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView = icon
        textField = nameField
        icon.contentTintColor = .controlAccentColor
        icon.setAccessibilityElement(false)
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
        pin.contentTintColor = .secondaryLabelColor
        pin.setAccessibilityElement(false)
        let stack = NSStackView(views: [icon, nameField, pin])
        stack.spacing = 5
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(node: WorkspaceNode, pinned: Bool, open: @escaping () -> Void) {
        let symbol = node.isDirectory ? "folder" : (node.isEditableDocument ? "doc.text" : "paperclip")
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        nameField.stringValue = node.name
        pin.isHidden = !pinned
        setAccessibilityLabel(node.name)
        setAccessibilityValue(pinned ? String(localized: "ピン留め") : nil)
        openFile = node.isDirectory ? nil : open
    }

    override func accessibilityPerformPress() -> Bool {
        guard let openFile else { return super.accessibilityPerformPress() }
        openFile()
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformPress) { return openFile != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}
