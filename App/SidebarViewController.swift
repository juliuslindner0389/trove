import AppKit

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Row {
        case header(String)
        /// Click to show or hide the list of colors.
        case tagsHeader
        case place(String, symbol: String, Location)
        /// A folder the user added; it can be removed again.
        case folder(URL)
        /// The plus below the favorites.
        case add
        /// The Plugins button below the plugins.
        case manage
        case tag(Int)
        case app(Plugin)

        var location: Location? {
            switch self {
            case .header, .tagsHeader, .add, .manage: nil
            case .place(_, _, let place): place
            case .folder(let url): .folder(url)
            case .tag(let color): .tag(color)
            case .app(let card): card.location
            }
        }

        /// The part of the sidebar this row can be moved in, and its lasting name there.
        var place: (part: String, key: String)? {
            switch self {
            case .header, .tagsHeader, .tag, .add, .manage: nil
            case .place(let name, _, _): ("favorites", name)
            case .folder(let url): ("favorites", url.standardizedFileURL.path)
            case .app(let card): ("apps", card.name)
            }
        }
    }

    private var rows: [Row] = []

    private func makeRows() -> [Row] {
        let places: [Row] = [
            .place("Home", symbol: "house", .home),
            .place("Recents", symbol: "clock", .recents),
            .place("Downloads", symbol: "arrow.down.circle", .downloads),
            .place("Documents", symbol: "doc", .documents),
        ]
        let added = browser.places.folders(in: .favorites).map { Row.folder(URL(fileURLWithPath: $0, isDirectory: true)) }
        let plugins = Plugins.installed
        func ordered(_ rows: [Row], _ part: String) -> [Row] { browser.places.ordered(rows, in: part) { $0.place?.key ?? "" } }
        var rows: [Row] = [.header("Favorites")]
        rows += ordered(places + added, "favorites")
        rows += [.add, .tagsHeader]
        if browser.showsAllTags { rows += FileTag.sidebarOrder.map(Row.tag) }
        if !plugins.isEmpty { rows += [.header("Plugins")] + ordered(plugins.map(Row.app), "apps") }
        return rows + [.manage]
    }

    private let browser: Browser
    private let table = SidebarTableView()
    let highlight = SidebarHighlight()

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let background = ColorView(Theme.sidebar)
        background.translatesAutoresizingMaskIntoConstraints = true
        table.addTableColumn(NSTableColumn(identifier: .init("place")))
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.selectionHighlightStyle = .none // drawn by SidebarRowView in the palette
        table.backgroundColor = .clear
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.titleClicked = { [weak self] row in
            guard let self, rows.indices.contains(row), case .tagsHeader = rows[row] else { return false }
            toggleTags()
            return true
        }
        table.setAccessibilityLabel("Sidebar")
        table.registerForDraggedTypes([.fileURL, Self.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        rows = makeRows()
        table.addSubview(highlight, positioned: .below, relativeTo: nil)
        table.laidOut = { [weak self] in self?.moveHighlight(animated: false) }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let backdrop = BackdropView(.dots, base: Theme.sidebar)
        background.addSubview(backdrop)
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: background.topAnchor), backdrop.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: background.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: background.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        // Scrolled rows disappear beneath the window's buttons instead of being cut off in the open.
        let line = ColorView.separator()
        topEdge.addSubview(line)
        topEdge.alphaValue = 0
        background.addSubview(topEdge, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            topEdge.topAnchor.constraint(equalTo: background.topAnchor), topEdge.bottomAnchor.constraint(equalTo: scroll.topAnchor),
            topEdge.leadingAnchor.constraint(equalTo: background.leadingAnchor), topEdge.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            line.leadingAnchor.constraint(equalTo: topEdge.leadingAnchor), line.trailingAnchor.constraint(equalTo: topEdge.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: topEdge.bottomAnchor),
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateEdge), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view = background
    }

    let topEdge = ColorView(Theme.sidebar)

    /// The edge comes in with the first few points that are hidden behind it.
    @objc private func updateEdge() { topEdge.alphaValue = min(1, max(0, (table.enclosingScrollView?.contentView.bounds.minY ?? 0) / 10)) }

    /// Highlights the current place, or nothing when the window is somewhere else.
    func update() {
        for dot in tagDots { dot.isCurrent = !browser.isSearching && browser.location == .tag(dot.tag) }
        let current = rows.firstIndex { $0.location == browser.location }
        let wanted = browser.isSearching ? nil : current
        if let wanted {
            if table.selectedRow != wanted { table.selectRowIndexes([wanted], byExtendingSelection: false) }
        } else { table.deselectAll(nil) }
        moveHighlight(animated: true)
    }

    /// Where the sliding highlight belongs. App cards have one of their own that fades instead.
    var highlightTarget: NSRect? {
        let row = table.selectedRow
        guard rows.indices.contains(row) else { return nil }
        if case .app = rows[row] { return nil }
        return table.rect(ofRow: row).insetBy(dx: 10.5, dy: 1.5)
    }

    /// For the checks: how much a card grows and shrinks back.
    func hoverSizes(of row: Int, _ event: NSEvent) -> [CGFloat] {
        guard rows.indices.contains(row), let view = table.rowView(atRow: row, makeIfNecessary: true) else { return [] }
        view.mouseEntered(with: event); let grown = view.layer?.transform.m11 ?? 0
        view.mouseExited(with: event)
        return [grown, view.layer?.transform.m11 ?? 0]
    }

    /// The app card that is highlighted right now.
    var highlightedCard: String? {
        for (row, content) in rows.enumerated() {
            if case .app(let card) = content, (table.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)?.isLit == true { return card.name }
        }
        return nil
    }

    private func moveHighlight(animated: Bool) { highlight.move(to: highlightTarget, animated: animated) }

    @objc private func addLocation() {
        guard let window = view.window else { return }
        browser.places.choose(for: .favorites, in: window) { [weak self] in self?.reload() }
    }

    @objc private func showPlugins(_ sender: NSButton) {
        let pane = NSPopover()
        pane.behavior = .transient
        pane.contentViewController = PluginsViewController(window: { [weak self] in self?.view.window }, show: { [weak self, weak pane] in
            pane?.close()
            self?.browser.go(to: .folder($0))
        })
        // Held by the sidebar itself: the button's row is rebuilt whenever a plugin comes or goes.
        pane.show(relativeTo: view.convert(sender.bounds, from: sender), of: view, preferredEdge: .maxX)
    }

    private weak var syncIcon: NSImageView?

    func updateSync() {
        guard let sync = browser.sync, let syncIcon, syncIcon.toolTip != sync.summary else { return }
        syncIcon.image = NSImage(systemSymbolName: sync.symbol, accessibilityDescription: sync.summary)
        syncIcon.toolTip = sync.summary
    }

    /// Shows the list again after folders were added or removed.
    func reload() {
        lifted = nil
        rows = makeRows()
        table.reloadData()
        moveHighlight(animated: false) // the rows jump too
        update()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rows.indices.contains(table.clickedRow), case .folder(let url) = rows[table.clickedRow] else { return }
        let item = menu.addItem(withTitle: "Remove from Sidebar", action: #selector(removeFolder(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = url
    }

    @objc private func removeFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        browser.places.remove(url, from: .favorites)
        reload()
    }

    @objc private func clicked() {
        if rows.indices.contains(table.clickedRow), case .add = rows[table.clickedRow] { return addLocation() }
        open(table.clickedRow)
    }

    private var tagDots: [TagDotButton] = []

    @objc private func openTag(_ sender: NSButton) { browser.go(to: .tag(sender.tag)) }

    @objc private func toggleTags() {
        browser.showsAllTags.toggle()
        reload()
    }

    private func open(_ row: Int) {
        guard rows.indices.contains(row), let place = rows[row].location else { return }
        if place != browser.location || browser.isSearching { browser.go(to: place) }
    }

    // MARK: Changing the order

    private static let rowType = NSPasteboard.PasteboardType("local.Trove.sidebar-row")
    /// The row being dragged.
    private var lifted: Int?
    /// Names in the order shown, for one part of the sidebar.
    func order(of part: String) -> [String] { rows.compactMap { $0.place?.part == part ? $0.place?.key : nil } }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let place = rows[row].place else { return nil }
        let item = NSPasteboardItem()
        item.setString(place.key, forType: Self.rowType)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forRowIndexes indexes: IndexSet) {
        guard let row = indexes.first else { return }
        session.animatesToStartingPositionsOnCancelOrFail = false
        lift(row)
    }

    func lift(_ row: Int) {
        lifted = row
        (table.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)?.isLifted = true
    }

    /// The others make room while the row moves, but it stays among its own kind.
    private func moveLifted(to point: NSPoint) {
        guard let from = lifted, let part = rows[from].place?.part else { return }
        let own = rows.indices.filter { rows[$0].place?.part == part }
        guard let first = own.first, let last = own.last else { return }
        let to = point.y < table.rect(ofRow: first).minY ? first : point.y > table.rect(ofRow: last).maxY ? last : table.row(at: point)
        guard own.contains(to), to != from else { return }
        rows.insert(rows.remove(at: from), at: to)
        lifted = to
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isReduced ? 0 : 0.2
            context.allowsImplicitAnimation = true
            table.moveRow(at: from, to: to)
        }
        moveHighlight(animated: true)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { drop(keep: operation == .move) }

    func drop(keep: Bool) {
        guard let row = lifted else { return }
        lifted = nil
        (table.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)?.isLifted = false
        if keep, let part = rows[row].place?.part {
            browser.places.saveOrder(order(of: part), in: part)
            update()
        } else if !keep {
            reload() // back to the saved order
        }
    }

    // MARK: Drops

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingPasteboard.types?.contains(Self.rowType) == true {
            moveLifted(to: table.convert(info.draggingLocation, from: nil))
            guard let lifted else { return [] }
            table.setDropRow(lifted, dropOperation: .on)
            return .move
        }
        guard proposedDropOperation == .on, rows.indices.contains(row), let folder = rows[row].location?.folder else { return [] }
        return browser.actions.operation(for: info, into: folder)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if info.draggingPasteboard.types?.contains(Self.rowType) == true { return lifted != nil }
        guard let folder = rows[row].location?.folder else { return false }
        return browser.actions.accept(info, into: folder)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        switch rows[row] {
        case .header, .tagsHeader: true
        default: false
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].location != nil }

    func tableViewSelectionDidChange(_ notification: Notification) {
        moveHighlight(animated: true)
        // Arrow keys move through the places; clicks arrive through `clicked`.
        if view.window?.firstResponder === table { open(table.selectedRow) }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = SidebarRowView()
        if case .app = rows[row] { view.isCard = true }
        return view
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .app: 54
        case .header, .tagsHeader: 26 // the system adds space above
        case .tag: 25
        case .add: 24
        case .manage: 38
        default: 29
        }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4).isActive = true

        switch rows[row] {
        case .header(let title):
            label.stringValue = title
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        case .tagsHeader:
            label.stringValue = "Tags"
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            let isOpen = browser.showsAllTags
            let arrow = NSButton(image: NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)!
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))!, target: self, action: #selector(toggleTags))
            arrow.isBordered = false
            arrow.contentTintColor = .secondaryLabelColor
            arrow.setAccessibilityLabel(isOpen ? "Show fewer tags" : "Show all tags")
            let dots: [NSView] = isOpen ? [] : FileTag.sidebarOrder.prefix(4).map { color in
                let dot = TagDotButton(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: FileTag.name(of: color))!
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))!, target: self, action: #selector(openTag(_:)))
                dot.tag = color
                dot.isBordered = false
                dot.contentTintColor = Theme.tags[color] ?? Theme.accent
                dot.toolTip = FileTag.name(of: color)
                dot.widthAnchor.constraint(equalToConstant: 18).isActive = true
                dot.heightAnchor.constraint(equalToConstant: 18).isActive = true
                dot.isCurrent = !browser.isSearching && browser.location == .tag(color)
                return dot
            }
            tagDots = dots.compactMap { $0 as? TagDotButton }
            let end = NSStackView(views: dots + [arrow])
            end.spacing = 1
            end.setCustomSpacing(5, after: dots.last ?? arrow)
            end.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(end)
            cell.toolTip = isOpen ? "Show fewer tags" : "Show all tags"
            end.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
            end.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4).isActive = true
        case .place(let title, let symbol, _):
            addIcon(symbol, color: Theme.accent, title: title, to: cell, label)
        case .folder(let url):
            addIcon(Icons.symbol(for: url.path), color: Theme.accent, title: GoogleDrive.name(of: url.path), logo: GoogleDrive.contains(url.path) ? GoogleDrive.badge : nil, to: cell, label)
            cell.toolTip = GoogleDrive.readable(url.path)
        case .manage:
            let manage = NSButton(title: "Plugins", image: NSImage(systemSymbolName: "puzzlepiece.extension.fill", accessibilityDescription: nil)!, target: self, action: #selector(showPlugins(_:)))
            manage.isBordered = false
            manage.imagePosition = .imageLeading
            manage.imageHugsTitle = true
            manage.contentTintColor = Theme.accent
            manage.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(manage)
            NSLayoutConstraint.activate([
                manage.centerXAnchor.constraint(equalTo: cell.centerXAnchor), manage.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: manage.trailingAnchor),
            ])
        case .add:
            let plus = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!)
            plus.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            plus.contentTintColor = .secondaryLabelColor
            plus.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(plus)
            NSLayoutConstraint.activate([
                plus.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                plus.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: plus.trailingAnchor),
            ])
            cell.toolTip = "Add to Favorites"
            cell.setAccessibilityLabel("Add to Favorites")
        case .tag(let color):
            addIcon("circle.fill", color: Theme.tags[color] ?? Theme.accent, title: FileTag.name(of: color), size: 10.5, to: cell, label)
        case .app(let card):
            label.stringValue = card.name
            label.font = .systemFont(ofSize: 13, weight: .medium)
            if !card.usualFolders.isEmpty { cell.toolTip = card.folder.path }
            let logo = NSImageView(image: card.logo)
            logo.imageScaling = .scaleProportionallyUpOrDown
            logo.contentTintColor = Theme.accent
            logo.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(logo)
            NSLayoutConstraint.activate([
                logo.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                logo.widthAnchor.constraint(equalToConstant: 28),
                logo.heightAnchor.constraint(equalToConstant: 28),
                logo.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 8),
            ])
            if card.canSync, card.folder.path == browser.sync?.folder.path {
                let icon = NSImageView()
                icon.contentTintColor = Theme.accent
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                icon.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6).isActive = true
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
                syncIcon = icon
                updateSync()
            }
        }
        return cell
    }

    private func addIcon(_ symbol: String, color: NSColor, title: String, logo: NSImage? = nil, size: CGFloat? = nil, to cell: NSTableCellView, _ label: NSTextField) {
        label.stringValue = title
        let icon = NSImageView(image: logo ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.contentTintColor = color
        if let size { icon.symbolConfiguration = .init(pointSize: size, weight: .regular) }
        if logo != nil {
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.heightAnchor.constraint(equalToConstant: 17).isActive = true
        }
        icon.translatesAutoresizingMaskIntoConstraints = false
        // Not assigned to `cell.imageView`, which would replace the tint with the system accent.
        cell.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
        ])
    }
}

/// One color of the collapsed Tags section. It grows under the mouse and has a ring while its files are shown.
final class TagDotButton: NSButton {
    var isCurrent = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        wantsLayer = true
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { grow(to: 1.35) }
    override func mouseExited(with event: NSEvent) { grow(to: 1) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isCurrent else { return }
        (contentTintColor ?? Theme.accent).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 7.5, y: bounds.midY - 7.5, width: 15, height: 15))
        ring.lineWidth = 1.5
        ring.stroke()
    }
}

/// Tables ignore clicks on section titles, so those are handled here.
private final class SidebarTableView: NSTableView {
    var laidOut: () -> Void = {}
    override func layout() { super.layout(); laidOut() }
    var titleClicked: (Int) -> Bool = { _ in false }
    /// Buttons inside section titles would otherwise never get their clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let place = convert(point, from: superview), row = row(at: place)
        guard row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) else { return hit }
        func button(in view: NSView) -> NSButton? {
            for part in view.subviews.reversed() where !part.isHidden && part.bounds.contains(part.convert(place, from: self)) {
                if let found = part as? NSButton ?? button(in: part) { return found }
            }
            return nil
        }
        return button(in: cell) ?? hit
    }
    override func mouseDown(with event: NSEvent) {
        if !titleClicked(row(at: convert(event.locationInWindow, from: nil))) { super.mouseDown(with: event) }
    }
}

/// The highlight below the rows. It slides from one place to the next, moved by the graphics chip alone.
final class SidebarHighlight: NSView {
    private(set) var target: NSRect?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = -1
        layer?.cornerCurve = .continuous
        layer?.opacity = 0
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.highlight.cgColor }

    var isShown: Bool { layer?.opacity == 1 }

    func move(to next: NSRect?, animated: Bool) {
        guard next != target, let layer else { return }
        // Continues from where it is on screen right now, also in the middle of a slide.
        let now = layer.presentation() ?? layer
        let start = (now.position, now.bounds, now.opacity)
        let slides = target != nil && next != nil && animated && !Motion.isReduced
        target = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let next {
            frame = next
            layer.cornerRadius = 6
        }
        layer.opacity = next == nil ? 0 : 1
        for key in ["position", "bounds"] { layer.removeAnimation(forKey: key) }
        if slides {
            for (key, from) in [("position", NSValue(point: start.0)), ("bounds", NSValue(rect: start.1))] as [(String, NSValue)] {
                let slide = CASpringAnimation(perceptualDuration: 0.3, bounce: 0)
                slide.keyPath = key
                slide.fromValue = from
                slide.duration = slide.settlingDuration
                layer.add(slide, forKey: key)
            }
        }
        if animated, !Motion.isReduced, start.2 != layer.opacity {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start.2
            fade.duration = 0.18
            layer.add(fade, forKey: "opacity")
        }
        CATransaction.commit()
    }
}

private final class HighlightFill: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.highlight.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SidebarRowView: NSTableRowView {
    var isCard = false {
        didSet {
            guard isCard, light.superview == nil else { return }
            light.wantsLayer = true
            light.layer?.cornerRadius = 9.5
            light.layer?.cornerCurve = .continuous
            light.layer?.opacity = isSelected ? 1 : 0
            addSubview(light, positioned: .below, relativeTo: nil)
        }
    }
    /// The highlight of an app card, which fades in and out in place.
    private let light = HighlightFill()
    private var wasShown = false
    private var area: NSTrackingArea?

    /// Plugin cards grow a tiny bit under the mouse.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard isCard, area == nil else { return }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { if isCard, !isLifted { grow(to: 1.025) } }
    override func mouseExited(with event: NSEvent) { if isCard { grow(to: 1) } }
    var isLit: Bool { light.layer?.opacity == 1 }

    override func layout() {
        super.layout()
        light.frame = bounds.insetBy(dx: 10, dy: 4)
    }

    private func updateLight() {
        guard isCard, let layer = light.layer else { return }
        let wanted: Float = isSelected ? 1 : 0
        guard layer.opacity != wanted else { return }
        let start = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = wanted
        if wasShown, !Motion.isReduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start
            fade.duration = 0.18
            layer.add(fade, forKey: "opacity")
        }
        CATransaction.commit()
    }

    private var shape: NSBezierPath {
        isCard ? NSBezierPath(roundedRect: bounds.insetBy(dx: 10.5, dy: 4.5), xRadius: 9, yRadius: 9)
            : NSBezierPath(roundedRect: bounds.insetBy(dx: 10.5, dy: 1.5), xRadius: 6, yRadius: 6)
    }

    override var isEmphasized: Bool { get { false } set {} }
    override var isSelected: Bool { didSet { updateLight() } }
    /// The row under the mouse during a move; its place is only hinted at.
    var isLifted = false { didSet { alphaValue = isLifted ? 0.35 : 1; if isLifted, isCard { grow(to: 1) } } }
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        guard !isLifted else { return }
        Theme.accent.setStroke()
        let outline = isCard ? shape : NSBezierPath(roundedRect: bounds.insetBy(dx: 11, dy: 1), xRadius: 6, yRadius: 6)
        outline.lineWidth = 2
        outline.stroke()
    }
    override func drawBackground(in dirtyRect: NSRect) {
        guard isCard else { return }
        wasShown = true
        Theme.stripe.withAlphaComponent(0.85).setFill()
        shape.fill()
        Theme.separator.setStroke()
        shape.stroke()
    }
}
