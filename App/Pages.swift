import AppKit
import FileCore

// What the pages have in common.

extension NSTextField {
    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        return label
    }
}

extension NSButton {
    /// Leads to another place, such as "Show Folder".
    static func link(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.contentTintColor = Theme.accent
        button.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        button.imagePosition = .imageTrailing
        return button
    }
}

extension NSScrollView {
    /// A page that scrolls up and down, with its parts below each other.
    static func page(_ stack: FlippedStack) -> NSScrollView {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 28, left: 32, bottom: 32, right: 32)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for child in stack.arrangedSubviews { child.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -64).isActive = true }
        let scroll = NSScrollView()
        scroll.documentView = stack
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }
}

/// Shows a play button that follows the player.
@MainActor protocol Playable: NSView { func updatePlaying() }

/// Something that belongs to a genre.
protocol ShelfItem: Equatable, Sendable {
    var url: URL { get }
    var genre: String { get }
    var date: Date { get }
    /// What can be heard of it.
    var audio: URL? { get }
}
extension Sample: ShelfItem {
    var date: Date { added }
    var audio: URL? { url }
}
extension LiveSet: ShelfItem { var date: Date { modified } }

/// The newest things as cards, and below them all of them by genre. Splice and Ableton only add what is special about them.
class ShelfViewController<Item: ShelfItem>: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    struct Column { let name: String, min: CGFloat, max: CGFloat; var isNumber = false }
    private enum Row { case genre(String, Int), item(Item) }

    let table = SampleTableView()
    /// The genres that show only their title.
    var closed: Set<String> = []
    /// The chosen chip, or nil for all.
    private(set) var choice: String?
    private(set) var shown: [Item]?
    private let browser: Browser, store: OverviewStore<Item>, folder: () -> URL
    private let heading: String, noun: String, columns: [Column]
    private let cards: CardRow
    private var newest: [Item] = []
    let chips = NSStackView()
    private let message = NSTextField(labelWithString: "")
    private var rows: [Row] = []

    init(browser: Browser, store: OverviewStore<Item>, folder: @escaping () -> URL, heading: String, noun: String, cardHeight: CGFloat, columns: [Column]) {
        (self.browser, self.store, self.folder) = (browser, store, folder)
        (self.heading, self.noun, self.columns) = (heading, noun, columns)
        cards = CardRow(minWidth: 180, height: cardHeight)
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: For the subclasses

    var chipNames: [String] { [] }
    func chip(of item: Item) -> String { item.genre }
    /// Genres and what is in them, in order.
    func shelves(_ items: [Item]) -> [(genre: String, items: [Item])] { [] }
    var canClose: Bool { true }
    func card(for item: Item) -> Tile { fatalError() }
    func show(_ item: Item, in cell: SampleNameCell) {}
    func text(_ column: String, of item: Item) -> String { "" }
    func open(_ item: Item) {}

    // MARK: Building

    override func loadView() {
        let top = NSStackView(views: [NSTextField.heading(heading), NSView(), NSButton.link("Show Folder", self, #selector(showFolder))])
        chips.spacing = 6

        for part in columns {
            let column = NSTableColumn(identifier: .init(part.name))
            column.title = part.name
            (column.minWidth, column.maxWidth, column.width) = (part.min, part.max, part.min)
            column.resizingMask = part.min == part.max ? [] : [.autoresizingMask, .userResizingMask]
            if part.isNumber { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        ColumnTitles.use(in: table)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .fullWidth
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.backgroundColor = .clear
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.play = { [weak self] in if let audio = self?.selection.first?.audio { AudioPlayer.shared.toggle(audio) } }
        table.setAccessibilityLabel("\(noun.capitalized) by genre")
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(message)
        let root = NSView()
        for part in [top, cards, chips, scroll] { part.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(part) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            cards.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            cards.leadingAnchor.constraint(equalTo: top.leadingAnchor), cards.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            chips.topAnchor.constraint(equalTo: cards.bottomAnchor, constant: 16),
            chips.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: -6), chips.trailingAnchor.constraint(lessThanOrEqualTo: top.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: 8), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(updatePlaying), name: AudioPlayer.changed, object: nil)
    }

    func update() {
        cards.tiles.forEach { ($0 as? Tile)?.updateAge() }
        let items = store.items
        message.stringValue = !store.isLoaded ? "Loading…" : items.isEmpty ? "No \(noun)" : ""
        guard items != shown else { return }
        shown = items
        // Unchanged cards stay, so their waveforms are not read again.
        let old = zip(newest, cards.tiles)
        newest = Array(items.sorted { $0.date > $1.date }.prefix(20))
        cards.tiles = newest.map { item in old.first { $0.0 == item }?.1 ?? card(for: item) }
        updateChips()
        reloadRows()
    }

    func updateChips() {
        let names = ["All"] + chipNames
        if let choice, !names.contains(choice) { self.choice = nil }
        guard names != chips.arrangedSubviews.compactMap({ ($0 as? NSButton)?.title }) else { return }
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for name in names {
            let chip = NSButton(title: name, target: self, action: #selector(choose(_:)))
            chip.setButtonType(.pushOnPushOff)
            chip.bezelStyle = .recessed
            chip.controlSize = .small
            chip.showsBorderOnlyWhileMouseInside = true
            chip.state = name == choice ?? "All" ? .on : .off
            chips.addArrangedSubview(chip)
        }
    }

    private func reloadRows() {
        let selected = Set(selection.map(\.url))
        rows = shelves((shown ?? []).filter { choice == nil || chip(of: $0) == choice }).flatMap { genre, items in
            [.genre(genre, items.count)] + (isClosed(genre) ? [] : items.map(Row.item))
        }
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { item(at: $0).map { selected.contains($0.url) } ?? false }), byExtendingSelection: false)
        table.sizeToFit()
    }

    private func isClosed(_ genre: String) -> Bool { canClose && closed.contains(genre) }
    func item(at row: Int) -> Item? {
        guard rows.indices.contains(row), case .item(let item) = rows[row] else { return nil }
        return item
    }
    private var selection: [Item] { table.selectedRowIndexes.compactMap(item) }

    // MARK: Actions

    @objc private func showFolder() { browser.go(to: .folder(folder())) }
    @objc private func choose(_ sender: NSButton) {
        for case let chip as NSButton in chips.arrangedSubviews { chip.state = chip === sender ? .on : .off }
        choice = sender.title == "All" ? nil : sender.title
        reloadRows()
        table.scrollRowToVisible(0)
    }
    @objc private func clicked() {
        guard canClose, rows.indices.contains(table.clickedRow), case .genre(let name, _) = rows[table.clickedRow] else { return }
        closed.formSymmetricDifference([name])
        reloadRows()
    }
    @objc private func doubleClicked() { if let item = item(at: table.clickedRow) { open(item) } }
    @objc private func updatePlaying() {
        cards.tiles.forEach { ($0 as? Playable)?.updatePlaying() }
        table.enumerateAvailableRowViews { row, _ in row.subviews.forEach { ($0 as? Playable)?.updatePlaying() } }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let item = item(at: table.clickedRow) else { return }
        menu.addItem(OpenWithMenu.item(files: { [item.url] }, window: { [weak self] in self?.view.window }))
        menu.addItem(entry("Show in Folder", #selector(showInFolder(_:)), item))
    }
    func entry(_ title: String, _ action: Selector, _ item: Item) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = item.url
        return entry
    }
    @objc private func showInFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        browser.go(to: .folder(url.deletingLastPathComponent()), selecting: url)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { item(at: row) == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { item(at: row) != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { item(at: row) == nil ? 36 : 28 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { item(at: row) == nil ? GenreRowView() : FileRowView() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let item = item(at: row) else {
            guard case .genre(let name, let count) = rows[row] else { return nil }
            return GenreRowView.title(name, count, isClosed: isClosed(name))
        }
        guard let name = column?.identifier.rawValue else { return nil }
        if name == "Name" {
            let cell = tableView.makeView(withIdentifier: SampleNameCell.identifier, owner: nil) as? SampleNameCell ?? SampleNameCell()
            show(item, in: cell)
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("text " + name)
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? textCell(id, isNumber: columns.contains { $0.name == name && $0.isNumber })
        cell.textField?.stringValue = text(name, of: item)
        return cell
    }

    private func textCell(_ id: NSUserInterfaceItemIdentifier, isNumber: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.alignment = isNumber ? .right : .left
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
