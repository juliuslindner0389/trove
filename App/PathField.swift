import AppKit
import FileCore

/// The folder name in the toolbar. A click turns it into a text field with the full path and suggestions.
final class PathField: NSView, NSTextFieldDelegate {
    /// Finds folders for a plain name; paths are completed from the disk.
    var findFolders: ((String) async -> [PathSuggestion])?
    /// Opens a path; returns false when nothing exists there.
    var open: ((String) -> Bool)?
    /// The path to start editing with, empty when the current place has none.
    var currentPath: (() -> String)?
    var onFinish: (() -> Void)?

    var title = "" {
        didSet {
            guard title != oldValue else { return }
            label.stringValue = title
            setAccessibilityLabel("\(title), edit path")
            updateWidth()
        }
    }

    private(set) var isEditing = false
    private let label = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private let list = SuggestionList()
    private var lookup: Task<Void, Never>?
    private var isHovered = false { didSet { needsDisplay = true } }
    private lazy var width = widthAnchor.constraint(equalToConstant: 80)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.font = .systemFont(ofSize: 13)
        field.bezelStyle = .roundedBezel
        field.placeholderString = "Path or folder"
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = self
        field.isHidden = true
        field.setAccessibilityLabel("Path")
        for part in [label, field] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            part.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width, heightAnchor.constraint(equalToConstant: 28),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        toolTip = "Edit path"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        list.onPick = { [weak self] in self?.go(to: $0.path) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Title

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isEditing || hit == nil ? hit : self
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { if !isEditing { beginEditing() } }
    override func accessibilityPerformPress() -> Bool { beginEditing(); return true }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered, !isEditing else { return }
        Theme.inactiveSelection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    private func updateWidth() {
        width.constant = isEditing ? 400 : min(260, ceil(label.intrinsicContentSize.width) + 16)
    }

    // MARK: Editing

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        field.stringValue = currentPath?() ?? ""
        field.textColor = .labelColor
        showEditor(true)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil) // ready to copy or to type over
    }

    private func endEditing() {
        guard isEditing else { return }
        isEditing = false
        lookup?.cancel()
        list.hide()
        showEditor(false)
        onFinish?()
    }

    private func showEditor(_ shown: Bool) {
        field.isHidden = !shown
        label.isHidden = shown
        toolTip = shown ? nil : "Edit path"
        updateWidth()
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) { endEditing() }

    func controlTextDidChange(_ notification: Notification) {
        field.textColor = .labelColor
        suggest()
    }

    private func suggest() {
        lookup?.cancel()
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return list.hide() }
        lookup = Task {
            let found = PathCompleter.expand(text) == nil ? await findFolders?(text) ?? []
                : await Task.detached { PathCompleter.suggestions(for: text) }.value
            guard !Task.isCancelled, isEditing else { return }
            list.show(found, below: field)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if list.isShown { fill(list.move(1)) } else { suggest() }
        case #selector(NSResponder.moveUp(_:)): fill(list.move(-1))
        case #selector(NSResponder.insertTab(_:)):
            // Completes and moves on into the folder, as in Terminal.
            guard let choice = list.selected ?? list.first else { return true }
            fill(choice, stepInto: true)
            suggest()
        case #selector(NSResponder.insertNewline(_:)): accept()
        case #selector(NSResponder.cancelOperation(_:)): endEditing()
        default: return false
        }
        return true
    }

    private func fill(_ suggestion: PathSuggestion?, stepInto: Bool = false) {
        guard let suggestion else { return }
        field.stringValue = suggestion.path + (stepInto && suggestion.isFolder ? "/" : "")
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    private func accept() {
        if let path = PathCompleter.expand(field.stringValue) { return go(to: path) }
        if let choice = list.selected { return go(to: choice.path) }
        // The suggestions on screen may still belong to an earlier text.
        let text = field.stringValue
        Task {
            await lookup?.value
            guard isEditing, field.stringValue == text else { return }
            if let first = list.first { go(to: first.path) } else { reject() }
        }
    }

    private func go(to path: String) {
        if open?(path) == true { endEditing() } else { reject() }
    }

    /// Keeps the text, so a typo can be corrected.
    private func reject() {
        NSSound.beep()
        field.textColor = .systemRed
    }

    #if DEBUG
    /// Types into the field as a person would, for the demo pictures.
    func demoType(_ text: String) -> NSWindow { field.stringValue = text; suggest(); return list.panel }
    func demoCommand(_ selector: Selector) -> String { _ = control(field, textView: NSTextView(), doCommandBy: selector); return field.stringValue }
    #endif
}

/// The suggestions below the path field. It never takes the keyboard away from the field.
private final class SuggestionList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var onPick: ((PathSuggestion) -> Void)?
    private var items: [PathSuggestion] = []
    private let table = NSTableView()
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private static let rowHeight: CGFloat = 26

    var isShown: Bool { !items.isEmpty }
    var first: PathSuggestion? { items.first }
    var selected: PathSuggestion? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil }

    override init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: .init("suggestion")))
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Suggestions")
        let box = SuggestionBox()
        table.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: box.topAnchor, constant: 5), table.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
            table.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
        ])
        panel.contentView = box
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
    }

    func show(_ suggestions: [PathSuggestion], below field: NSView) {
        items = suggestions
        table.reloadData()
        table.deselectAll(nil)
        guard !items.isEmpty, let window = field.window else { return hide() }
        let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
        let height = CGFloat(items.count) * Self.rowHeight + 10
        panel.appearance = window.appearance
        panel.setFrame(NSRect(x: anchor.minX, y: anchor.minY - height - 4, width: anchor.width, height: height), display: true)
        table.tableColumns[0].width = anchor.width - 10
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        items = []
        table.reloadData() // it may not have drawn the last rows yet and would still ask for them
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(_ step: Int) -> PathSuggestion? {
        guard !items.isEmpty else { return nil }
        let row = table.selectedRow < 0 ? (step > 0 ? 0 : items.count - 1) : (table.selectedRow + step + items.count) % items.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        return items[row]
    }

    @objc private func clicked() { if items.indices.contains(table.clickedRow) { onPick?(items[table.clickedRow]) } }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SuggestionRowView() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row], url = URL(fileURLWithPath: item.path)
        let icon = NSImageView(image: item.isFolder && url.pathExtension != "app" ? Icons.folder(item.path) : NSWorkspace.shared.icon(forFile: item.path))
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let name = NSTextField(labelWithString: GoogleDrive.inside(item.path) == "" ? "Google Drive" : url.lastPathComponent)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        let place = NSTextField(labelWithString: GoogleDrive.readable(url.deletingLastPathComponent().path))
        place.font = .systemFont(ofSize: 11)
        place.textColor = .secondaryLabelColor
        place.lineBreakMode = .byTruncatingHead
        place.alignment = .right
        place.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        place.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [icon, name, place])
        stack.distribution = .fill
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 7)
        stack.toolTip = GoogleDrive.readable(item.path)
        return stack
    }
}

private final class SuggestionBox: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Theme.toolbar.setFill()
        shape.fill()
        Theme.separator.setStroke()
        shape.stroke()
    }
}

private final class SuggestionRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.sidebarSelection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
}
