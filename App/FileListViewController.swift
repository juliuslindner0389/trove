import AppKit

/// The files of the open place: a sortable list and, in the split mode, a grid of pictures and videos below it.
/// Every action works on whatever is selected in either half.
final class FileListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSplitViewDelegate, NSMenuItemValidation, NSMenuDelegate {
    private enum Column: String, CaseIterable {
        case check, name, location, date, size, kind
        var width: CGFloat { [.check: 20, .name: 300, .location: 170, .date: 126, .size: 80, .kind: 70][self]! }
        var title: String { self == .check ? "" : self == .location ? "Where" : self == .date ? "Date Modified" : rawValue.capitalized }
    }

    private let browser: Browser
    private let table = FileTableView()
    let grid = MediaGrid()
    private let split = FileSplitView()
    /// Set once the user drags the divider; until then a short list only takes the room it needs.
    private var isDividerMoved = false
    private var isUpdating = false
    /// An update is due as soon as the mouse button or the menu is let go.
    private var isWaiting = false
    private let messageLabel = NSTextField(labelWithString: "")
    private var rows: [FileItem] = []
    /// The files the open context menu is about, whatever happens to the list meanwhile.
    private var menuTargets: [FileItem]?
    /// The folder on screen, when the list shows one. The browser may already be on its way to another.
    private var dropFolder: URL?
    private var layout: String?
    private var needsColumnFit = true
    private var fittedWidth: CGFloat = 0
    var onSelectionChange: (() -> Void)?

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var selection: [FileItem] { listSelection + grid.selection }
    private var listSelection: [FileItem] { table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }
    /// The half that takes the keyboard first.
    var keyView: NSView { rows.isEmpty && !grid.items.isEmpty ? grid.view : table }

    override func loadView() {
        for kind in Column.allCases {
            let column = NSTableColumn(identifier: .init(kind.rawValue))
            column.title = kind.title
            column.width = kind.width
            column.minWidth = kind == .check ? 20 : 60
            if kind == .check {
                column.isHidden = true
                column.resizingMask = []
            } else {
                column.sortDescriptorPrototype = NSSortDescriptor(key: kind.rawValue, ascending: kind != .date && kind != .size)
            }
            if kind == .size { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        ColumnTitles.use(in: table)
        table.style = .inset
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.backgroundColor = .clear // the moving background shows through
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing // viewDidLayout sizes the name column
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.setAccessibilityLabel("Files")
        table.registerForDraggedTypes([.fileURL])
        for isLocal in [true, false] { table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: isLocal) }
        table.isPicking = { [browser] in browser.isSelecting }
        grid.view.spacePressed = { [weak self] in self?.table.spacePressed() ?? false }
        table.spacePressed = { [weak self] in
            guard let self, selection.count == 1, selection[0].group == .music else { return false }
            AudioPlayer.shared.toggle(selection[0].url)
            return true
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updatePlayButtons), name: AudioPlayer.changed, object: nil)
        table.dragItems = { [weak self] in self?.dragItems(in: $0) ?? [] }
        for half in [table, grid.view] as [NSView] {
            let menu = NSMenu()
            for (title, action) in [("Open", #selector(openSelection(_:))), ("Show in Finder", #selector(revealInFinder(_:))), ("Copy", #selector(copy(_:))), ("Copy Path", #selector(copyPath(_:))), ("Move to Trash", #selector(moveToTrash(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            // Placed right below Open. It asks for the files when it opens, while the clicked row is still known.
            menu.insertItem(OpenWithMenu.item(files: { [weak self, weak menu] in
                guard let self, let first = menu?.items.first else { return [] }
                return targets(first).filter { !$0.isFolder }.map(\.url)
            }, window: { [weak self] in self?.view.window }), at: 1)
            menu.delegate = self
            half.menu = menu
        }
        grid.view.isPicking = table.isPicking
        grid.view.dragItems = table.dragItems
        grid.view.openItem = { [weak self] in if let self { browser.open(grid.items[$0]) } }
        grid.view.dropOperation = { [weak self] in
            guard let self, let dropFolder else { return [] }
            return browser.actions.operation(for: $0, into: dropFolder)
        }
        grid.view.acceptDrop = { [weak self] in
            guard let self, let dropFolder else { return false }
            return browser.actions.accept($0, into: dropFolder)
        }
        grid.onSelectionChange = { [weak self] in
            guard let self else { return }
            if !browser.isSelecting, !grid.selection.isEmpty { changeQuietly { self.table.deselectAll(nil) } }
            onSelectionChange?()
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        messageLabel.font = .systemFont(ofSize: 15)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 3
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
        ])
        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        split.addSubview(scroll)
        split.addSubview(grid.scroll)
        grid.scroll.isHidden = true
        view = split
    }

    /// The column titles above the rows, when the list is showing.
    var titleHeight: CGFloat { table.enclosingScrollView!.isHidden ? 0 : table.headerView?.frame.height ?? 0 }
    /// Everything that changes from one folder to the next.
    var changingViews: [NSView] { [table.enclosingScrollView!.contentView, messageLabel, grid.scroll] }

    func update(reset: Bool) {
        // Rows must not move between pressing and dragging one, or under an open menu.
        if !reset, RunLoop.main.currentMode == .eventTracking {
            guard !isWaiting else { return }
            isWaiting = true
            return RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated { self?.isWaiting = false; self?.update(reset: false) }
            }
        }
        isUpdating = true
        defer { isUpdating = false }
        let selected = Set(selection.map(\.url)), old = rows
        if reset {
            applyLayout()
            dropFolder = browser.isSearching ? nil : browser.location.folder
        }
        if column(.check).isHidden == browser.isSelecting {
            column(.check).isHidden = !browser.isSelecting
            needsColumnFit = true
            view.needsLayout = true
        }
        let gridGroups = browser.viewMode == .listAndMedia ? browser.gridKinds.reduce(into: Set<FileGroup>()) { $0.formUnion($1.groups) } : []
        let all = sorted(browser.items)
        rows = gridGroups.isEmpty ? all : all.filter { !gridGroups.contains($0.group) }
        // Without a changed file it is something else, such as Drive's logos, and concerns every row.
        let changed = !reset && old.elementsEqual(rows) { $0.url == $1.url } ? IndexSet(rows.indices.filter { rows[$0] != old[$0] }) : []
        if changed.isEmpty { table.reloadData() } else { table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(table.tableColumns.indices)) }
        grid.isTicking = browser.isSelecting
        grid.show(gridGroups.isEmpty ? [] : all.filter { gridGroups.contains($0.group) })
        // A half without files leaves its room to the other one.
        let hidesList = rows.isEmpty && !grid.items.isEmpty
        if table.enclosingScrollView!.isHidden != hidesList || grid.scroll.isHidden != grid.items.isEmpty || reset {
            table.enclosingScrollView!.isHidden = hidesList
            grid.scroll.isHidden = grid.items.isEmpty
            if reset { isDividerMoved = false }
            view.needsLayout = true
        }
        split.resizeSubviews(withOldSize: split.bounds.size) // also moves the divider line
        messageLabel.stringValue = browser.message ?? ""
        messageLabel.isHidden = browser.message == nil

        if reset {
            let row = browser.selectAfterLoad.flatMap { wanted in rows.firstIndex { $0.url.path == wanted.path } }
            if let row { table.selectRowIndexes([row], byExtendingSelection: false) } else { table.deselectAll(nil) }
            table.scrollRowToVisible(row ?? 0)
            grid.select(browser.selectAfterLoad.map { wanted in Set(grid.items.map(\.url).filter { $0.path == wanted.path }) } ?? [], scrolling: true)
            if browser.selectAfterLoad == nil { grid.view.scroll(.zero) }
        } else {
            table.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].url) }), byExtendingSelection: false)
            grid.select(selected)
        }
        onSelectionChange?()
    }

    func focus(selectingFirst: Bool = false) {
        view.window?.makeFirstResponder(keyView)
        guard selectingFirst, selection.isEmpty else { return }
        if rows.isEmpty { grid.select(Set(grid.items.prefix(1).map(\.url))); onSelectionChange?() } else { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    /// Recents and search show where files are; each kind of list starts with its natural order.
    private func applyLayout() {
        let next = browser.isSearching ? "search" : browser.location == .recents ? "recents" : browser.location.folder == nil ? "tag" : "folder"
        guard next != layout else { return }
        layout = next
        column(.location).isHidden = next == "folder"
        column(.kind).isHidden = next == "search"
        column(.date).title = next == "recents" ? "Last Opened" : "Date Modified"
        switch next {
        case "search": table.sortDescriptors = [] // best match first
        case "recents": table.sortDescriptors = [NSSortDescriptor(key: Column.date.rawValue, ascending: false)]
        default: table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: true)]
        }
        needsColumnFit = true
        view.needsLayout = true
    }

    /// Divides the height; a hidden half leaves everything to the other one.
    private func divideHeight() {
        let size = split.bounds.size, list = table.enclosingScrollView!
        guard !list.isHidden, !grid.scroll.isHidden else {
            (list.isHidden ? grid.scroll : list).frame = split.bounds
            return
        }
        var height = size.height * browser.listShare
        if !isDividerMoved { height = min(height, CGFloat(rows.count) * table.rowHeight + 56) } // header and margins
        height = max(80, min(height, size.height - 100)).rounded()
        let gridTop = height + split.dividerThickness
        list.frame = NSRect(x: 0, y: 0, width: size.width, height: height)
        grid.scroll.frame = NSRect(x: 0, y: gridTop, width: size.width, height: max(0, size.height - gridTop))
        view.window?.invalidateCursorRects(for: split)
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { divideHeight() }

    /// The strip that can be dragged, always where the halves really meet.
    func splitView(_ splitView: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect, ofDividerAt index: Int) -> NSRect {
        NSRect(x: 0, y: grid.scroll.frame.minY - 5, width: splitView.bounds.width, height: 9)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { 80 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { splitView.bounds.height - 100 }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, NSApp.currentEvent?.type == .leftMouseDragged,
              split.bounds.height > 0 else { return }
        isDividerMoved = true
        browser.listShare = table.enclosingScrollView!.frame.height / split.bounds.height
    }

    /// Gives the name column whatever room the other columns leave.
    override func viewDidLayout() {
        super.viewDidLayout()
        guard !view.isHidden, let width = table.enclosingScrollView?.contentSize.width, width > 100,
              needsColumnFit || width != fittedWidth else { return }
        fittedWidth = width
        needsColumnFit = false
        let name = column(.name)
        name.width = 160
        table.tile()
        // The table never gets narrower than its clip view, so measure the last column's edge instead.
        if let last = table.tableColumns.lastIndex(where: { !$0.isHidden }) {
            name.width = max(160, name.width + width - 16 - table.rect(ofColumn: last).maxX)
        }
    }

    private func column(_ kind: Column) -> NSTableColumn { table.tableColumn(withIdentifier: .init(kind.rawValue))! }

    private func sorted(_ items: [FileItem]) -> [FileItem] {
        guard let sort = table.sortDescriptors.first, let key = sort.key.flatMap(Column.init) else { return items }
        // Working out a place takes a while, so it is done once per file and not in every comparison.
        let places = key == .location ? Dictionary(items.map { ($0.url, $0.location) }, uniquingKeysWith: { a, _ in a }) : [:]
        return items.sorted { a, b in
            // Folders stay on top in both directions.
            if key == .kind, a.isFolder != b.isFolder { return a.isFolder }
            let order: ComparisonResult = switch key {
            case .name, .check: .orderedSame
            case .location: places[a.url]!.localizedStandardCompare(places[b.url]!)
            case .date: (a.date ?? .distantPast).compare(b.date ?? .distantPast)
            case .size: (a.size ?? -1) == (b.size ?? -1) ? .orderedSame : (a.size ?? -1) < (b.size ?? -1) ? .orderedAscending : .orderedDescending
            case .kind: a.group == b.group ? a.kind.localizedStandardCompare(b.kind) : a.group.rawValue < b.group.rawValue ? .orderedAscending : .orderedDescending
            }
            if order != .orderedSame { return (order == .orderedAscending) == sort.ascending }
            let names = a.name.localizedStandardCompare(b.name)
            if names == .orderedSame { return a.url.path < b.url.path }
            return (names == .orderedAscending) == (key == .name ? sort.ascending : true)
        }
    }

    // MARK: Actions

    /// Right-clicking an unselected row acts on that row, as in Finder.
    /// Everything else, such as the menu bar, acts on the selection only.
    private func targets(_ sender: Any?) -> [FileItem] {
        if let menu = (sender as? NSMenuItem)?.menu, menu === table.menu || menu === grid.view.menu, let menuTargets { return menuTargets }
        if let menu = (sender as? NSMenuItem)?.menu, menu === grid.view.menu, let clicked = grid.view.clickedItem,
           grid.items.indices.contains(clicked), !grid.selection.contains(grid.items[clicked]) { return [grid.items[clicked]] }
        let clicked = table.clickedRow
        if (sender as? NSMenuItem)?.menu === table.menu, rows.indices.contains(clicked), !table.selectedRowIndexes.contains(clicked) { return [rows[clicked]] }
        return selection
    }

    @objc private func openClicked() { if rows.indices.contains(table.clickedRow) { browser.open(rows[table.clickedRow]) } }
    @objc func openSelection(_ sender: Any?) {
        let items = targets(sender)
        if items.count == 1 { browser.open(items[0]) } else { items.filter { !$0.isFolder }.forEach(browser.open) }
    }
    @objc func revealInFinder(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting(targets(sender).map(\.url)) }
    @objc func copyPath(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(targets(sender).map(\.url.path).joined(separator: "\n"), forType: .string)
    }

    @objc func copy(_ sender: Any?) {
        let files = targets(sender).map { $0.url as NSURL }
        guard !files.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(files)
    }
    @objc func paste(_ sender: Any?) {
        guard let folder = dropFolder else { return }
        browser.actions.put(FileActions.files(.general), into: folder, move: false)
    }
    @objc func moveToTrash(_ sender: Any?) { browser.actions.trash(targets(sender).map(\.url)) }
    @objc func copyTo(_ sender: Any?) {
        let files = selection.map(\.url)
        guard let window = view.window, !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.beginSheetModal(for: window) { [browser] response in
            if response == .OK, let folder = panel.url { browser.actions.put(files, into: folder, move: false) }
        }
    }
    @objc func tickAll(_ sender: Any?) {
        let all = selection.count == rows.count + grid.items.count
        changeQuietly {
            if all { table.deselectAll(nil) } else { table.selectAll(nil) }
            grid.select(all ? [] : Set(grid.items.map(\.url)))
        }
        updateTicks()
        onSelectionChange?()
    }

    /// Folders open in Trove, so Open With is only there for files.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let first = menu.items.first, let openWith = menu.items.first(where: { $0.submenu is OpenWithMenu }) else { return }
        menuTargets = nil
        menuTargets = targets(first)
        openWith.isHidden = !targets(first).contains { !$0.isFolder }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) { return dropFolder != nil && !FileActions.files(.general).isEmpty }
        return !targets(item).isEmpty
    }

    // MARK: Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        rows.indices.contains(row) ? rows[row].url as NSURL : nil
    }

    /// Everything selected in both halves, with positions inside the view the drag starts from.
    private func dragItems(in source: NSView) -> [NSDraggingItem] {
        let listed = table.selectedRowIndexes.filter(rows.indices.contains).map { row in
            let item = NSDraggingItem(pasteboardWriter: rows[row].url as NSURL)
            let cell = table.rect(ofRow: row)
            item.setDraggingFrame(source.convert(NSRect(x: cell.minX + 40, y: cell.midY - 9, width: 18, height: 18), from: table), contents: Icons.icon(for: rows[row]))
            return item
        }
        let media = grid.view.selectionIndexPaths.sorted().map { path in
            let item = NSDraggingItem(pasteboardWriter: grid.items[path.item].url as NSURL)
            let cell = grid.view.frameForItem(at: path.item)
            item.setDraggingFrame(source.convert(NSRect(x: cell.midX - 24, y: cell.minY + 26, width: 48, height: 48), from: grid.view), contents: Icons.icon(for: grid.items[path.item]))
            return item
        }
        return listed + media
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if proposedDropOperation == .on, rows.indices.contains(row), rows[row].isFolder {
            let operation = browser.actions.operation(for: info, into: rows[row].url)
            if !operation.isEmpty { return operation }
        }
        guard let dropFolder else { return [] }
        tableView.setDropRow(-1, dropOperation: .on) // the whole list lights up
        return browser.actions.operation(for: info, into: dropFolder)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let folder = rows.indices.contains(row) ? rows[row].url : dropFolder else { return false }
        return browser.actions.accept(info, into: folder)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard layout != nil, !rows.isEmpty, !isUpdating else { return }
        update(reset: false)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        updateTicks()
        if !browser.isSelecting, table.selectedRow >= 0 { grid.select([]) }
        onSelectionChange?()
    }

    /// Changes one half without the other half reacting to it.
    private func changeQuietly(_ change: () -> Void) {
        isUpdating = true
        change()
        isUpdating = false
    }

    @objc private func updatePlayButtons() {
        grid.updatePlayButtons()
        let names = table.column(withIdentifier: .init(Column.name.rawValue))
        table.enumerateAvailableRowViews { _, row in
            (table.view(atColumn: names, row: row, makeIfNecessary: false) as? NameCellView)?.updatePlayButton()
        }
    }

    private func updateTicks() {
        guard browser.isSelecting else { return }
        let checks = table.column(withIdentifier: .init(Column.check.rawValue))
        table.enumerateAvailableRowViews { _, row in
            (table.view(atColumn: checks, row: row, makeIfNecessary: false) as? TickView)?.state = table.isRowSelected(row) ? .on : .off
        }
    }

    @objc private func tick(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard row >= 0 else { return }
        if table.isRowSelected(row) { table.deselectRow(row) } else { table.selectRowIndexes([row], byExtendingSelection: true) }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        column?.identifier.rawValue == Column.name.rawValue ? rows[row].name : nil
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row"), view = tableView.makeView(withIdentifier: id, owner: nil) as? FileRowView ?? FileRowView()
        view.identifier = id
        view.isStriped = row % 2 == 1
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let kind = Column(rawValue: column.identifier.rawValue) else { return nil }
        if kind == .check {
            let box = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? TickView ?? TickView(checkboxWithTitle: "", target: self, action: #selector(tick(_:)))
            box.identifier = column.identifier
            box.state = tableView.isRowSelected(row) ? .on : .off
            box.setAccessibilityLabel("Select \(rows[row].name)")
            return box
        }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(kind, column.identifier)
        let item = rows[row]
        cell.textField?.stringValue = switch kind {
        case .name, .check: item.name
        case .location: item.location
        case .date: item.date.map(Self.describe) ?? "--"
        case .size: item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--"
        case .kind: item.kind
        }
        if kind == .name {
            cell.imageView?.image = Icons.icon(for: item)
            (cell as? NameCellView)?.dots.tags = item.tags
            (cell as? NameCellView)?.audio = item.group == .music ? item.url : nil
            cell.imageView?.alphaValue = item.isHidden ? 0.5 : 1
        }
        cell.toolTip = kind == .name || kind == .location ? item.url.path : nil
        if kind == .date { cell.toolTip = item.date?.formatted(date: .long, time: .shortened) }
        if kind == .name, !item.tags.isEmpty { cell.toolTip! += "\nTags: " + item.tags.map(\.name).joined(separator: ", ") }
        return cell
    }

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX") // keeps the digits and order fixed
        formatter.dateFormat = "dd.MM.yy HH:mm"
        return formatter
    }()

    private static func describe(_ date: Date) -> String { dates.string(from: date) }

    private func makeCell(_ kind: Column, _ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = kind == .name ? NameCellView() : NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.font = kind == .size || kind == .date ? .monospacedDigitSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13)
        label.textColor = kind == .name ? .labelColor : .secondaryLabelColor
        label.alignment = kind == .size ? .right : .left
        label.lineBreakMode = kind == .name || kind == .location ? .byTruncatingMiddle : .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var trailing = label.trailingAnchor.constraint(equalTo: cell.trailingAnchor)
        var leading = label.leadingAnchor.constraint(equalTo: cell.leadingAnchor)
        if kind == .name {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 20),
                icon.heightAnchor.constraint(equalToConstant: 20),
            ])
            leading = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9)
        }
        if let dots = (cell as? NameCellView)?.dots {
            dots.translatesAutoresizingMaskIntoConstraints = false
            dots.setContentHuggingPriority(.required, for: .horizontal)
            dots.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(dots)
            dots.trailingAnchor.constraint(equalTo: cell.trailingAnchor).isActive = true
            dots.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
            trailing = label.trailingAnchor.constraint(equalTo: dots.leadingAnchor, constant: -4)
        }
        NSLayoutConstraint.activate([
            leading,
            trailing,
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

private final class FileSplitView: NSSplitView {
    /// The grid draws the line along its upper edge, so it always moves with it.
    override var dividerColor: NSColor { .clear }
}

private final class NameCellView: NSTableCellView {
    let dots = TagDotsView()
    /// Set for audio files: pointing at the row turns the icon into a play button.
    var audio: URL? { didSet { updatePlayButton() } }
    private var isPointedAt = false { didSet { updatePlayButton() } }
    private var area: NSTrackingArea?
    private lazy var play: NSButton = {
        let button = NSButton(image: NSImage(), target: self, action: #selector(togglePlaying))
        button.isBordered = false
        button.contentTintColor = Theme.accent
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: imageView!.centerXAnchor), button.centerYAnchor.constraint(equalTo: imageView!.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 22), button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }()

    func updatePlayButton() {
        let isCurrent = audio != nil && AudioPlayer.shared.url == audio
        let shows = audio != nil && (isPointedAt || isCurrent)
        imageView?.isHidden = shows
        guard shows else { subviews.first { $0 is NSButton }?.isHidden = true; return }
        play.isHidden = false
        let isPlaying = isCurrent && AudioPlayer.shared.isPlaying
        play.image = NSImage(systemSymbolName: isPlaying ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: isPlaying ? "Pause" : "Play")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        play.toolTip = isPlaying ? "Pause" : "Play"
    }

    @objc private func togglePlaying() { if let audio { AudioPlayer.shared.toggle(audio) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { isPointedAt = true }
    override func mouseExited(with event: NSEvent) { isPointedAt = false }
    override func prepareForReuse() { super.prepareForReuse(); isPointedAt = false }
}

private final class FileTableView: NSTableView {
    var isPicking: () -> Bool = { false }
    var spacePressed: () -> Bool = { false }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", spacePressed() { return }
        super.keyDown(with: event)
    }

    /// Only for a row; below them the menu would act on a selection that may be out of sight.
    override func menu(for event: NSEvent) -> NSMenu? { row(at: convert(event.locationInWindow, from: nil)) < 0 ? nil : super.menu(for: event) }

    var dragItems: (NSView) -> [NSDraggingItem] = { _ in [] }
    fileprivate let dragSource = FileDragSource()

    override func mouseDown(with event: NSEvent) {
        if isPicking(), event.modifierFlags.isDisjoint(with: [.command, .shift, .control]) { return pick(with: event) }
        // Clicking empty space clears the selection, as in Finder.
        if row(at: convert(event.locationInWindow, from: nil)) < 0 { deselectAll(nil) }
        super.mouseDown(with: event)
    }
}

private extension FileTableView {
    /// A click ticks or unticks one row and leaves the others; dragging takes everything ticked.
    func pick(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let window else { return }
        window.makeFirstResponder(self)
        let wasTicked = isRowSelected(row)
        if !wasTicked { selectRowIndexes([row], byExtendingSelection: true) }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if wasTicked { deselectRow(row) }
                return
            }
            if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 4 {
                beginDraggingSession(with: dragItems(self), event: event, source: dragSource)
                return
            }
        }
    }
}

/// Shows the tick; the table handles the clicks, so a drag can start on it too.
private final class TickView: NSButton {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FileRowView: NSTableRowView {
    var isStriped = false { didSet { if isStriped != oldValue { needsDisplay = true } } }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1.5), xRadius: 5, yRadius: 5) }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isStriped else { return }
        Theme.stripe.withAlphaComponent(0.55).setFill()
        shape.fill()
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        Theme.accent.setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 11, dy: 1), xRadius: 5, yRadius: 5)
        outline.lineWidth = 2
        outline.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if isEmphasized { Theme.fillHighlight(shape) } else {
            Theme.inactiveSelection.withAlphaComponent(0.8).setFill()
            shape.fill()
        }
    }
    /// The glow is light enough for normal text colors.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Column titles in the palette, with dividers only between columns.
final class ColumnTitles: NSTableHeaderView {
    static func use(in table: NSTableView) {
        table.headerView = ColumnTitles(frame: table.headerView?.frame ?? NSRect(x: 0, y: 0, width: 100, height: 28))
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.content.setFill()
        bounds.fill()
        Theme.separator.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
        guard let table = tableView else { return }
        let shown = table.tableColumns.indices.filter { !table.tableColumns[$0].isHidden }
        for i in shown {
            let column = table.tableColumns[i], area = headerRect(ofColumn: i), sort = table.sortDescriptors.first
            let isSorted = sort != nil && sort?.key == column.sortDescriptorPrototype?.key
            if i != shown.last {
                Theme.separator.setFill()
                NSRect(x: area.maxX - 1, y: area.minY + 6, width: 1, height: area.height - 12).fill()
            }
            var room = area.insetBy(dx: 8, dy: 0)
            if isSorted, let arrow = NSImage(systemSymbolName: sort!.ascending ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [.secondaryLabelColor]))) {
                let place = NSRect(x: room.maxX - arrow.size.width, y: area.midY - arrow.size.height / 2, width: arrow.size.width, height: arrow.size.height)
                arrow.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                room.size.width -= arrow.size.width + 4
            }
            let style = NSMutableParagraphStyle()
            style.alignment = column.headerCell.alignment
            style.lineBreakMode = .byTruncatingTail
            let title = NSAttributedString(string: column.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: isSorted ? .semibold : .medium), .foregroundColor: isSorted ? NSColor.labelColor : .secondaryLabelColor, .paragraphStyle: style,
            ])
            let height = title.size().height
            title.draw(with: NSRect(x: room.minX, y: area.midY - height / 2, width: room.width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}
