import AppKit

/// The Home tab: a row of recent files above panels for disks and folders.
final class HomeViewController: NSViewController {
    private let browser: Browser
    private let recentsGrid = CardRow(minWidth: 128, height: 164)
    private let placesGrid = TileGrid(minWidth: 210, height: 94)
    private let emptyLabel = NSTextField(labelWithString: "")
    private var shownRecents: [FileItem]?
    private var shownPlaces: [Place]?
    private var loading: Task<Void, Never>?

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(disksChanged), name: name, object: nil)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let showAll = NSButton.link("Show All", self, #selector(showRecents))
        showAll.setAccessibilityLabel("Show all recents")

        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "Add folder")!, target: self, action: #selector(addFolders))
        add.isBordered = false
        add.contentTintColor = Theme.accent
        add.toolTip = "Add a folder"

        let places = DropHeader(headerParts("Locations", add))
        places.onDrop = { [weak self] in self?.browser.places.add($0, to: .home); self?.update() }

        emptyLabel.textColor = .secondaryLabelColor
        let stack = FlippedStack(views: [NSStackView(views: headerParts("Recents", showAll)), emptyLabel, recentsGrid, places, placesGrid])
        stack.setCustomSpacing(36, after: recentsGrid)
        stack.setCustomSpacing(36, after: emptyLabel)
        let scroll = NSScrollView.page(stack)
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(playingChanged), name: AudioPlayer.changed, object: nil)
        // Nothing on this page holds the keyboard, so Space is picked up here for the card under the mouse.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.playsHovered(event) == true } ? nil : event
        }
    }
    private var keys: Any?
    deinit { if let keys { NSEvent.removeMonitor(keys) } }
    private var recentTiles: [RecentTile] { recentsGrid.tiles.compactMap { $0 as? RecentTile } }
    @objc private func playingChanged() { recentTiles.forEach { $0.updatePlaying() } }

    private func playsHovered(_ event: NSEvent) -> Bool {
        guard event.charactersIgnoringModifiers == " ", !view.isHiddenOrHasHiddenAncestor, let window = view.window, event.window === window,
              !(window.firstResponder is NSText), let tile = recentTiles.first(where: { $0.isHovered && $0.audio != nil }) else { return false }
        if !event.isARepeat { tile.togglePlaying() }
        return true
    }

    /// Rebuilds only the parts whose contents changed.
    func update() {
        recentTiles.forEach { $0.updateAge() }
        let recents = Array(browser.recentItems.prefix(24))
        if recents != shownRecents {
            shownRecents = recents
            let old = recentTiles
            recentsGrid.tiles = recents.map { item in old.first { $0.item == item } ?? RecentTile(item) { [browser] in browser.open($0) } }
        }
        recentsGrid.isHidden = recents.isEmpty
        emptyLabel.isHidden = !recents.isEmpty
        emptyLabel.stringValue = browser.areRecentsLoading ? "Loading…" : "No recent files"

        loading?.cancel()
        loading = Task {
            let places = await browser.places.load()
            guard !Task.isCancelled, places != shownPlaces else { return }
            shownPlaces = places
            placesGrid.tiles = places.map { place in
                PlaceTile(place, actions: browser.actions, open: { [browser] in browser.go(to: .folder(place.url)) },
                          remove: place.isDisk ? nil : { [weak self] in
                              self?.browser.places.remove(place.url, from: .home)
                              self?.update()
                          })
            }
        }
    }

    @objc private func disksChanged() { if isViewLoaded, !view.isHidden { update() } }
    @objc private func showRecents() { browser.go(to: .recents) }

    @objc private func addFolders() {
        guard let window = view.window else { return }
        browser.places.choose(for: .home, in: window) { [weak self] in self?.update() }
    }

    private func headerParts(_ title: String, _ button: NSButton) -> [NSView] {
        button.setContentHuggingPriority(.required, for: .horizontal)
        return [NSTextField.heading(title), NSView(), button]
    }
}

final class FlippedStack: NSStackView { override var isFlipped: Bool { true } }

/// Lays out equally sized tiles in as many columns as fit.
final class TileGrid: NSView {
    private let minWidth: CGFloat, height: CGFloat
    private let gap: CGFloat = 18
    private var lastWidth: CGFloat = 0

    init(minWidth: CGFloat, height: CGFloat) {
        self.minWidth = minWidth; self.height = height
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    var tiles: [NSView] = [] {
        didSet {
            // Leaves tiles alone that were there before, as in CardRow.
            subviews = NSOrderedSet(array: tiles).array as! [NSView]
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private var columns: Int { max(1, Int((bounds.width + gap) / (minWidth + gap))) }

    override var intrinsicContentSize: NSSize {
        let rows = (tiles.count + columns - 1) / columns
        return NSSize(width: NSView.noIntrinsicMetric, height: max(0, CGFloat(rows) * (height + gap) - gap))
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if size.width != lastWidth { lastWidth = size.width; invalidateIntrinsicContentSize(); needsLayout = true }
    }

    override func layout() {
        super.layout()
        let columns = columns
        let width = floor((bounds.width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        for (i, tile) in tiles.enumerated() {
            let row = i / columns
            tile.frame = NSRect(x: CGFloat(i % columns) * (width + gap), y: CGFloat(row) * (height + gap), width: width, height: height)
        }
    }
}

/// A rounded panel that reacts to hovering, clicks and the keyboard.
class Tile: NSView, NSDraggingSource {
    private let action: () -> Void
    private(set) var isHovered = false { didSet { hoverChanged() } }
    func hoverChanged() {}
    /// The only part that takes clicks itself.
    weak var button: NSButton?
    private var isPressed = false { didSet { needsDisplay = true } }
    /// The file that can be dragged out of this panel.
    var dragged: (url: URL, icon: NSImage)?
    private var pressPoint = NSPoint.zero
    var isDropTarget = false { didSet { needsDisplay = true } }

    init(label: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        (isPressed ? Theme.sidebarSelection : Theme.stripe.withAlphaComponent(0.85)).setFill()
        shape.fill()
        Theme.separator.setStroke()
        shape.stroke()
        if isDropTarget {
            Theme.accent.setStroke()
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
            outline.lineWidth = 2
            outline.stroke()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropTarget = false }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === button ? hit : self
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    /// Nothing else tells a tile that it moved away from under a resting mouse.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if isHovered, let window, !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { isHovered = false }
    }
    override func mouseDown(with event: NSEvent) { isPressed = true; pressPoint = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let dragged else { return isPressed = bounds.contains(point) }
        guard isPressed, hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 4 else { return }
        isPressed = false
        let item = NSDraggingItem(pasteboardWriter: dragged.url as NSURL)
        item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48), contents: dragged.icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if event.clickCount < 2 { action() } // a double-click is meant once
    }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.charactersIgnoringModifiers == "\r" { action() } else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }

    func label(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private static let ages = RelativeDateTimeFormatter()
    private var aged: (label: NSTextField, date: Date, facts: [String])?
    /// How long ago something was, behind other facts.
    func age(_ date: Date, after facts: [String?] = []) -> NSTextField {
        let label = label("", size: 11, color: .secondaryLabelColor)
        aged = (label, date, facts.compactMap { $0 })
        updateAge()
        return label
    }
    /// Pages keep their panels for days, so they call this whenever they are shown.
    func updateAge() {
        guard let aged else { return }
        aged.label.stringValue = (aged.facts + [Self.ages.localizedString(for: aged.date, relativeTo: Date())]).joined(separator: " · ")
    }

    func dots(_ tags: [FileTag]) -> TagDotsView {
        let view = TagDotsView()
        view.tags = tags
        view.isHidden = tags.isEmpty
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    /// Contents are centered, or start at the top so that a row of panels lines up.
    func fill(with content: NSView, inset: CGFloat, fromTop: Bool = false) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            fromTop ? content.topAnchor.constraint(equalTo: topAnchor, constant: inset) : content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

final class RecentTile: Tile {
    let item: FileItem
    private let listen = NSButton(image: NSImage(), target: nil, action: nil)
    let nameLabel = NSTextField(wrappingLabelWithString: "")
    private var fullName = "", dotsWidth: CGFloat = 0
    private lazy var nameWidth = nameLabel.widthAnchor.constraint(equalToConstant: 60)

    /// Fits the name before the layout starts, so everything around it follows.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let room = bounds.width - 28 - dotsWidth
        if room > 20 {
            let text = Self.shorten(fullName, toLines: 2, width: room, font: nameLabel.font!)
            if nameLabel.stringValue != text { nameLabel.stringValue = text }
            if nameLabel.preferredMaxLayoutWidth != room { nameLabel.preferredMaxLayoutWidth = room }
            // As wide as its longest line, so that a wrapped name stays centered.
            let lines = (text as NSString).boundingRect(with: NSSize(width: room - 5, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: nameLabel.font!])
            let width = min(room, ceil(lines.width) + 5)
            if nameWidth.constant != width { nameWidth.constant = width }
            nameWidth.isActive = true
        }
    }

    /// Takes letters out of the middle until the name fits, so its ending stays readable.
    static func shorten(_ name: String, toLines lines: Int, width: CGFloat, font: NSFont) -> String {
        func fits(_ text: String) -> Bool {
            let size = (text as NSString).boundingRect(with: NSSize(width: width - 5, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font])
            return size.height < CGFloat(lines) * (font.ascender - font.descender + font.leading) + 4
        }
        guard !fits(name) else { return name }
        var fewest = 2, most = name.count - 1
        func cut(_ kept: Int) -> String { name.prefix(kept - kept / 2) + "…" + name.suffix(kept / 2) }
        while fewest < most {
            let middle = (fewest + most + 1) / 2
            if fits(cut(middle)) { fewest = middle } else { most = middle - 1 }
        }
        return cut(fewest)
    }

    /// Set for audio files, which play right here.
    private(set) var audio: URL?

    @objc private func openFile() { _ = accessibilityPerformPress() }
    @objc private func showInFinder() { if let dragged { NSWorkspace.shared.activateFileViewerSelecting([dragged.url]) } }
    @objc func togglePlaying() { if let audio { AudioPlayer.shared.toggle(audio) } }
    override func hoverChanged() { updatePlaying() }

    /// The button shows under the mouse, and stays while the file is playing or paused.
    func updatePlaying() {
        listen.isHidden = audio == nil || !(isHovered || AudioPlayer.shared.url == audio)
        listen.image = playImage(audio, size: 28, style: .init(paletteColors: [.white, .black.withAlphaComponent(0.6)]))
        listen.toolTip = listen.image?.accessibilityDescription
    }

    init(_ item: FileItem, open: @escaping (FileItem) -> Void) {
        self.item = item
        super.init(label: item.name) { open(item) }
        toolTip = item.url.path
        dragged = (item.url, Icons.icon(for: item))
        let picture = NSImageView(image: Icons.icon(for: item))
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.heightAnchor.constraint(equalToConstant: 72).isActive = true
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fullName = item.name
        nameLabel.stringValue = item.name
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 2
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dotsWidth = item.tags.isEmpty ? 0 : dots(item.tags).intrinsicContentSize.width + 4
        let name = NSStackView(views: item.tags.isEmpty ? [nameLabel] : [nameLabel, dots(item.tags)])
        name.setHuggingPriority(.required, for: .horizontal) // else the name sits at the left of a wide row
        name.spacing = 4
        let stack = NSStackView(views: [picture, name, item.date.map { age($0) } ?? label("", size: 11, color: .secondaryLabelColor)])
        stack.orientation = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(8, after: picture)
        for part in [picture, name] { part.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true }
        fill(with: stack, inset: 14, fromTop: true)

        if item.group == .music { audio = item.url }
        if !item.isFolder {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open", action: #selector(openFile), keyEquivalent: "").target = self
            menu.addItem(OpenWithMenu.item(files: { [item.url] }, window: { [weak self] in self?.window }))
            menu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder), keyEquivalent: "").target = self
            self.menu = menu
        }
        listen.isBordered = false
        listen.target = self
        listen.action = #selector(togglePlaying)
        listen.translatesAutoresizingMaskIntoConstraints = false
        addSubview(listen)
        button = listen
        NSLayoutConstraint.activate([
            listen.centerXAnchor.constraint(equalTo: picture.centerXAnchor), listen.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
            listen.widthAnchor.constraint(equalToConstant: 36), listen.heightAnchor.constraint(equalToConstant: 36),
        ])
        updatePlaying()

        Task { [weak picture] in
            if let preview = await Thumbnails.make(item, size: CGSize(width: 108, height: 72)) { picture?.image = preview }
        }
    }
}

private final class PlaceTile: Tile {
    private let remove: (() -> Void)?
    private let folder: URL
    private let actions: FileActions

    init(_ place: Place, actions: FileActions, open: @escaping () -> Void, remove: (() -> Void)?) {
        self.remove = remove
        self.actions = actions
        folder = place.url
        // Drive's own folder says it all with its name.
        let detail = !place.isInGoogleDrive || !place.isAvailable || place.detail.hasPrefix("Google Drive/") ? place.detail
            : GoogleDrive.inside(place.url.path) == "" ? "" : "Google Drive · \(place.detail)"
        super.init(label: detail.isEmpty ? place.name : "\(place.name), \(detail)", action: place.isAvailable ? open : {})
        toolTip = GoogleDrive.readable(place.url.path)
        if place.isAvailable { registerForDraggedTypes([.fileURL]) }
        alphaValue = place.isAvailable ? 1 : 0.5
        let icon = NSImageView(image: place.isDisk ? NSWorkspace.shared.icon(forFile: place.url.path) : Icons.folder(place.url.path, isPinned: true))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 40).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let title = NSStackView(views: [label(place.name, size: 13, color: .labelColor, weight: .medium), dots(place.tags)])
        title.spacing = 5
        let text = NSStackView(views: [title])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        if let used = place.used {
            let bar = CapacityBar(used)
            text.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        }
        if !detail.isEmpty { text.addArrangedSubview(label(detail, size: 11, color: .secondaryLabelColor)) }
        let row = NSStackView(views: [icon, text])
        row.spacing = 10
        row.distribution = .fill
        text.setHuggingPriority(.init(1), for: .horizontal)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        fill(with: row, inset: 16)

        if remove != nil {
            let menu = NSMenu()
            menu.addItem(withTitle: "Remove from Home", action: #selector(removePlace), keyEquivalent: "").target = self
            self.menu = menu
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = actions.operation(for: sender, into: folder)
        isDropTarget = !operation.isEmpty
        return operation
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { actions.accept(sender, into: folder) }

    @objc private func removePlace() { remove?() }
}

/// The Locations title. Folders dropped on it are pinned; the folders themselves stay where they are.
final class DropHeader: NSStackView {
    var onDrop: ([URL]) -> Void = { _ in }
    private var isDropTarget = false { didSet { layer?.backgroundColor = isDropTarget ? Theme.accent.withAlphaComponent(0.18).cgColor : nil } }

    init(_ views: [NSView]) {
        super.init(frame: .zero)
        views.forEach(addArrangedSubview)
        wantsLayer = true
        layer?.cornerRadius = 6
        registerForDraggedTypes([.fileURL])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func folders(_ drag: NSDraggingInfo) -> [URL] {
        FileActions.files(drag.draggingPasteboard).filter { FileItem(url: $0)?.isFolder == true }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropTarget = !folders(sender).isEmpty
        return isDropTarget ? sender.draggingSourceOperationMask.intersection([.copy, .generic]) : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropTarget = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop(folders(sender)); return true }
}

private final class CapacityBar: NSView {
    private let used: Double
    init(_ used: Double) {
        self.used = min(max(used, 0), 1)
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 5).isActive = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Theme.separator.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5).fill()
        (used > 0.9 ? Theme.warning : Theme.accent).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width * used, height: bounds.height), xRadius: 2.5, yRadius: 2.5).fill()
    }
}
