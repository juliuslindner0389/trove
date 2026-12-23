import AppKit
import FileCore

extension OfficeApp {
    var name: String {
        switch self {
        case .word: "Word"
        case .powerpoint: "PowerPoint"
        case .excel: "Excel"
        }
    }
    var documents: String {
        switch self {
        case .word: "Documents"
        case .powerpoint: "Presentations"
        case .excel: "Spreadsheets"
        }
    }
    /// How much of a page shows, as height by width.
    var pageShape: CGFloat {
        switch self {
        case .word: 1.05
        case .powerpoint: 9 / 16
        case .excel: 0.72
        }
    }
}

/// The page of Word, PowerPoint or Excel: its documents big enough to read, and in a second view every file beside them.
final class OfficeViewController: NSViewController, NSMenuDelegate {
    private let browser: Browser, app: OfficeApp
    let documents: MediaGrid
    let files = MediaGrid()
    private(set) var chips: [NSButton] = []
    private(set) var showsFiles = false
    private let message = NSTextField(labelWithString: "")
    private var shown: [FileItem]?
    /// Replaced by the demo, so checks never open Office.
    static var open: (Browser, FileItem) -> Void = { $0.open($1) }

    private var grid: MediaGrid { showsFiles ? files : documents }
    var summary: String { "\(documents.items.count.formatted()) \(app.documents.lowercased()), \(files.items.count.formatted()) files" }

    init(browser: Browser, app: OfficeApp) {
        (self.browser, self.app) = (browser, app)
        documents = MediaGrid(pages: PageLayout(minWidth: app == .word ? 280 : 320, shape: app.pageShape))
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        chips = [app.documents, "Files"].map { title in
            let chip = NSButton(title: title, target: self, action: #selector(choose(_:)))
            chip.setButtonType(.pushOnPushOff)
            chip.bezelStyle = .recessed
            chip.showsBorderOnlyWhileMouseInside = true
            return chip
        }
        let top = NSStackView(views: chips + [NSView(), NSButton.link("Show Folder", self, #selector(showFolder))])
        top.spacing = 6
        message.textColor = .secondaryLabelColor
        let root = NSView()
        for part in [top, documents.scroll, files.scroll, message] { part.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(part) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 26), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor), message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        for grid in [documents, files] {
            grid.scroll.showsLine = false
            NSLayoutConstraint.activate([
                grid.scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10), grid.scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                grid.scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), grid.scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            grid.view.openItem = { [weak self, weak grid] i in if let self, let grid, grid.items.indices.contains(i) { Self.open(browser, grid.items[i]) } }
            grid.view.dragItems = { [weak grid] _ in grid?.dragItems() ?? [] }
            let menu = NSMenu()
            menu.delegate = self
            grid.view.menu = menu
        }
        view = root
        showView()
        NotificationCenter.default.addObserver(self, selector: #selector(updatePlaying), name: AudioPlayer.changed, object: nil)
    }

    func update() {
        let store = browser.documents(app)
        if store.items != shown {
            shown = store.items
            files.show(store.items)
            documents.show(store.items.filter { app.isDocument($0.url) })
        }
        documents.updatePages()
        let isEmpty = grid.items.isEmpty
        message.stringValue = !store.isLoaded ? "Loading…" : isEmpty ? "No \(showsFiles ? "files" : app.documents.lowercased())" : ""
        message.isHidden = !isEmpty
    }

    private func showView() {
        documents.scroll.isHidden = showsFiles
        files.scroll.isHidden = !showsFiles
        for (i, chip) in chips.enumerated() { chip.state = (i == 1) == showsFiles ? .on : .off }
    }

    // MARK: Actions

    @objc private func choose(_ sender: NSButton) {
        let next = sender === chips.last
        guard next != showsFiles else { return showView() } // a second click leaves the chip on
        showsFiles = next
        showView()
        update()
        guard !Motion.isReduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.18
        grid.scroll.wantsLayer = true
        grid.scroll.layer?.add(fade, forKey: "show")
    }
    @objc private func showFolder() { browser.go(to: .folder(Plugins.folder(app.rawValue))) }
    @objc private func updatePlaying() { files.updatePlayButtons() }

    // The same names as in the file list, so the menu bar works here too.
    @objc func openSelection(_ sender: Any?) { grid.selection.forEach { Self.open(browser, $0) } }
    @objc func copy(_ sender: Any?) { put(grid.selection) }
    private func put(_ files: [FileItem]) {
        guard !files.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(files.map { $0.url as NSURL })
    }

    /// The clicked file, or everything selected when it is part of that.
    private var targets: [FileItem] {
        guard let clicked = grid.view.clickedItem, grid.items.indices.contains(clicked) else { return [] }
        return grid.selection.contains(grid.items[clicked]) ? grid.selection : [grid.items[clicked]]
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let targets = targets
        guard let first = targets.first else { return }
        func add(_ title: String, _ action: @escaping () -> Void) { menu.addItem(ActionItem(title, action)) }
        add("Open") { [browser] in targets.forEach { Self.open(browser, $0) } }
        menu.addItem(OpenWithMenu.item(files: { targets.map(\.url) }, window: { [weak self] in self?.view.window }))
        add("Show in Folder") { [browser] in browser.go(to: .folder(first.url.deletingLastPathComponent()), selecting: first.url) }
        menu.addItem(.separator())
        add("Copy") { [weak self] in self?.put(targets) }
    }
}

/// A menu item that knows what to do.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func choose() { run() }
}

/// Columns that fill the width, each at least so wide.
final class PageLayout: NSCollectionViewFlowLayout {
    private let minWidth: CGFloat, shape: CGFloat
    init(minWidth: CGFloat, shape: CGFloat) {
        (self.minWidth, self.shape) = (minWidth, shape)
        super.init()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepare() {
        if let width = collectionView?.enclosingScrollView?.contentSize.width, width > 0 {
            let room = width - sectionInset.left - sectionInset.right, columns = max(1, floor((room + minimumInteritemSpacing) / (minWidth + minimumInteritemSpacing)))
            let side = max(80, floor((room - (columns - 1) * minimumInteritemSpacing) / columns))
            let size = NSSize(width: side, height: floor(side * shape) + PageCell.textHeight)
            if size != itemSize { itemSize = size }
        }
        super.prepare()
    }
    override func shouldInvalidateLayout(forBoundsChange new: NSRect) -> Bool { new.width != collectionView?.bounds.width }
}

/// The upper part of a document's first page, with its name.
final class PageCell: NSCollectionViewItem, FileCell {
    static let textHeight: CGFloat = 52
    private static let pageSize = CGSize(width: 420, height: 630)
    private let page = PageView()
    private let name = NSTextField(labelWithString: ""), age = NSTextField(labelWithString: "")
    private var loading: Task<Void, Never>?
    private var item: FileItem?, isWaiting = false
    var hasPage: Bool { page.picture != nil }

    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    override func loadView() {
        view = MediaCellView()
        name.font = .systemFont(ofSize: 13, weight: .medium)
        age.font = .systemFont(ofSize: 11)
        age.textColor = .secondaryLabelColor
        for label in [name, age] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for part in [page, name, age] { part.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(part) }
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.topAnchor), page.leadingAnchor.constraint(equalTo: view.leadingAnchor), page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.textHeight),
            name.topAnchor.constraint(equalTo: page.bottomAnchor, constant: 9),
            name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4), name.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),
            age.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 3), age.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        ])
    }

    func show(_ item: FileItem) {
        loading?.cancel()
        name.stringValue = item.url.deletingPathExtension().lastPathComponent
        self.item = item
        updateAge()
        view.toolTip = item.url.path
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(item.name)
        page.icon = Icons.icon(for: item)
        page.picture = Thumbnails.ready(item, size: Self.pageSize)
        updateSelection()
        load()
    }

    private func load() {
        isWaiting = false
        guard let item, page.picture == nil else { return }
        loading = Task { [weak self] in
            let image = await Thumbnails.make(item, size: Self.pageSize)
            guard !Task.isCancelled else { return }
            if let image { self?.page.picture = image } else { self?.isWaiting = item.url.isOnlyInCloud }
        }
    }

    /// The age goes on, and a document that was only in the cloud may have arrived.
    func update() {
        updateAge()
        if isWaiting, item?.url.isOnlyInCloud == false { load() }
    }

    private static let ages = RelativeDateTimeFormatter()
    private func updateAge() { age.stringValue = item?.date.map { $0.timeIntervalSinceNow > -60 ? "Just now" : Self.ages.localizedString(for: $0, relativeTo: .now) } ?? "" }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        page.picture = nil
    }
    private func updateSelection() { page.isSelected = highlightState == .forDeselection ? false : isSelected || highlightState == .forSelection }
}

/// Paper with rounded corners. A page that is taller than the space shows its upper part; a slide shows as a whole.
final class PageView: NSView {
    var picture: NSImage? { didSet { needsDisplay = true } }
    var icon: NSImage?
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 9, yRadius: 9)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.stripe.setFill()
        bounds.fill()
        if let picture, picture.size.width > 0 {
            NSGraphicsContext.current?.imageInterpolation = .high
            let scale = bounds.width / picture.size.width, height = picture.size.height * scale
            if height >= bounds.height {
                let part = bounds.height / scale
                picture.draw(in: bounds, from: NSRect(x: 0, y: picture.size.height - part, width: picture.size.width, height: part), operation: .sourceOver, fraction: 1)
            } else {
                picture.draw(in: NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height))
            }
        } else if let icon {
            icon.draw(in: NSRect(x: bounds.midX - 32, y: bounds.midY - 32, width: 64, height: 64))
        }
        NSGraphicsContext.restoreGraphicsState()
        (isSelected ? Theme.accent : Theme.separator).setStroke()
        shape.lineWidth = isSelected ? 3 : 1
        shape.stroke()
    }
}
