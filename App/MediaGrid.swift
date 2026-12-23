import AppKit

/// What the grid shows for one file.
@MainActor protocol FileCell: NSCollectionViewItem { func show(_ item: FileItem) }

/// Files as a grid of previews. Its owner handles every action on the files.
@MainActor
final class MediaGrid: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let scroll = LinedScrollView()
    let view = MediaCollectionView()
    private let isPages: Bool
    private(set) var items: [FileItem] = []
    var isTicking = false {
        didSet { if isTicking != oldValue { view.visibleItems().forEach { ($0 as? MediaCell)?.isTicking = isTicking } } }
    }
    /// Called when the user changes the selection.
    var onSelectionChange: (() -> Void)?

    var selection: [FileItem] { view.selectionIndexPaths.map(\.item).sorted().filter(items.indices.contains).map { items[$0] } }

    /// - Parameter layout: for documents, their pages big; otherwise small previews.
    init(pages layout: PageLayout? = nil) {
        isPages = layout != nil
        super.init()
        let layout = layout ?? NSCollectionViewFlowLayout()
        if !isPages { layout.itemSize = MediaCell.size }
        let gap: CGFloat = isPages ? 24 : 14, edge: CGFloat = isPages ? 32 : 18
        layout.minimumInteritemSpacing = gap
        layout.minimumLineSpacing = gap
        layout.sectionInset = NSEdgeInsets(top: isPages ? 8 : edge, left: edge, bottom: edge, right: edge)
        view.collectionViewLayout = layout
        view.backgroundColors = [.clear]
        view.isSelectable = true
        view.allowsMultipleSelection = true
        view.register(isPages ? PageCell.self : MediaCell.self, forItemWithIdentifier: MediaCell.identifier)
        view.dataSource = self
        view.delegate = self
        view.registerForDraggedTypes([.fileURL])
        for isLocal in [true, false] { view.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: isLocal) }
        view.setAccessibilityLabel("Grid")
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
    }

    /// Replaces only the cells of files that came, went or changed, so the others go on making their previews.
    func show(_ next: [FileItem]) {
        guard next != items else { return }
        func byURL(_ files: [FileItem]) -> [URL: FileItem] { Dictionary(files.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a }) }
        let before = byURL(items), after = byURL(next)
        func stays(_ file: FileItem) -> Bool { before[file.url] == after[file.url] }
        func others(_ files: [FileItem]) -> Set<IndexPath> { Set(files.indices.filter { !stays(files[$0]) }.map { IndexPath(item: $0, section: 0) }) }
        let gone = others(items), new = others(next), selected = Set(selection.map(\.url))
        defer { select(selected) }
        guard !items.isEmpty, gone.count + new.count < 50, items.filter(stays) == next.filter(stays) else {
            items = next
            return view.reloadData()
        }
        view.performBatchUpdates {
            items = next // not earlier, because a reload that is still due happens first
            view.deleteItems(at: gone)
            view.insertItems(at: new)
        }
    }

    func updatePages() { view.visibleItems().forEach { ($0 as? PageCell)?.update() } }

    /// Everything selected, each with its icon where it is in the grid.
    func dragItems() -> [NSDraggingItem] {
        view.selectionIndexPaths.sorted().filter { items.indices.contains($0.item) }.map { path in
            let item = NSDraggingItem(pasteboardWriter: items[path.item].url as NSURL), cell = view.frameForItem(at: path.item)
            item.setDraggingFrame(NSRect(x: cell.midX - 24, y: cell.minY + 26, width: 48, height: 48), contents: Icons.icon(for: items[path.item]))
            return item
        }
    }

    func updatePlayButtons() { view.visibleItems().forEach { ($0 as? MediaCell)?.updatePlayButton() } }

    func select(_ urls: Set<URL>, scrolling: Bool = false) {
        let paths = Set(items.indices.filter { urls.contains(items[$0].url) }.map { IndexPath(item: $0, section: 0) })
        if view.selectionIndexPaths != paths { view.selectionIndexPaths = paths }
        if scrolling, !paths.isEmpty {
            view.layoutSubtreeIfNeeded()
            view.scrollToItems(at: paths, scrollPosition: .nearestHorizontalEdge)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: MediaCell.identifier, for: indexPath) as! FileCell
        (cell as? MediaCell)?.isTicking = isTicking
        cell.show(items[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { onSelectionChange?() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { onSelectionChange?() }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        items.indices.contains(indexPath.item) ? items[indexPath.item].url as NSURL : nil
    }
}

final class MediaCollectionView: NSCollectionView {
    var isPicking: () -> Bool = { false }
    var dragItems: (NSView) -> [NSDraggingItem] = { _ in [] }
    var spacePressed: () -> Bool = { false }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", spacePressed() { return }
        super.keyDown(with: event)
    }
    var openItem: (Int) -> Void = { _ in }
    var dropOperation: (NSDraggingInfo) -> NSDragOperation = { _ in [] }
    var acceptDrop: (NSDraggingInfo) -> Bool = { _ in false }
    /// The item that was right-clicked.
    private(set) var clickedItem: Int?
    private let dragSource = FileDragSource()
    private var isDropTarget = false {
        didSet {
            enclosingScrollView?.wantsLayer = true
            effectiveAppearance.performAsCurrentDrawingAppearance { enclosingScrollView?.layer?.borderColor = Theme.accent.cgColor }
            enclosingScrollView?.layer?.borderWidth = isDropTarget ? 2 : 0
        }
    }

    private func item(at event: NSEvent) -> Int? { indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item }

    override func menu(for event: NSEvent) -> NSMenu? {
        clickedItem = item(at: event)
        return clickedItem == nil ? nil : menu
    }

    override func mouseDown(with event: NSEvent) {
        // Presses on empty space draw a selection rectangle, which in select mode leaves the ticks alone, as with Command.
        guard let item = item(at: event), !event.modifierFlags.contains(.control) else {
            let press = isPicking() && !event.modifierFlags.contains(.control) ? event.cgEvent?.copy() : nil
            press?.flags.insert(.maskCommand)
            return super.mouseDown(with: press.flatMap(NSEvent.init(cgEvent:)) ?? event)
        }
        if event.clickCount == 2, !isPicking(), event.modifierFlags.isDisjoint(with: [.command, .shift]) { return openItem(item) }
        press(item, with: event)
    }

    /// Where a selection extended with Shift starts.
    private var anchor = 0

    private func press(_ item: Int, with event: NSEvent) {
        guard let window else { return }
        window.makeFirstResponder(self)
        let path = IndexPath(item: item, section: 0)
        let wasSelected = selectionIndexPaths.contains(path)
        // In select mode a plain click ticks or unticks one item, like Command does otherwise.
        let toggles = event.modifierFlags.contains(.command) || (isPicking() && !event.modifierFlags.contains(.shift))
        if event.modifierFlags.contains(.shift) {
            // The arrow keys and the selection rectangle leave the anchor behind.
            let first = selectionIndexPaths.contains(IndexPath(item: anchor, section: 0)) ? anchor : selectionIndexPaths.map(\.item).min() ?? item
            change(selectionIndexPaths.union((min(first, item)...max(first, item)).map { IndexPath(item: $0, section: 0) }))
        } else {
            anchor = item
            if !wasSelected { change(toggles ? selectionIndexPaths.union([path]) : [path]) }
        }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if wasSelected, !event.modifierFlags.contains(.shift) { change(toggles ? selectionIndexPaths.subtracting([path]) : [path]) }
                return
            }
            if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 4 {
                beginDraggingSession(with: dragItems(self), event: event, source: dragSource)
                return
            }
        }
    }

    private func change(_ paths: Set<IndexPath>) {
        guard paths != selectionIndexPaths else { return }
        selectionIndexPaths = paths
        delegate?.collectionView?(self, didSelectItemsAt: paths)
    }

    // Files dropped anywhere on the grid go into the open folder.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = dropOperation(sender)
        if isDropTarget == operation.isEmpty { isDropTarget = !operation.isEmpty }
        return operation
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropTarget = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { acceptDrop(sender) }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { isDropTarget = false }
}

/// Lets files dragged from Trove be moved or copied by whatever receives them.
final class FileDragSource: NSObject, NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
}

/// One preview with its name.
private final class MediaCell: NSCollectionViewItem, FileCell {
    static let identifier = NSUserInterfaceItemIdentifier("media")
    static let size = NSSize(width: 146, height: 134)
    private static let previewSize = CGSize(width: 126, height: 92)

    private let preview = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let dots = TagDotsView()
    private let play = NSImageView(image: NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")!)
    private let listen = NSButton(image: NSImage(), target: nil, action: nil)
    private var audio: URL?
    private let tick = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var loading: Task<Void, Never>?

    var isTicking = false { didSet { tick.isHidden = !isTicking } }
    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    override func loadView() {
        let cell = MediaCellView(frame: NSRect(origin: .zero, size: Self.size))
        cell.button = listen
        view = cell
        listen.isBordered = false
        listen.target = self
        listen.action = #selector(togglePlaying)
        preview.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        play.symbolConfiguration = .init(pointSize: 24, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.55)]))
        tick.isHidden = true
        let name = NSStackView(views: [label, dots])
        name.spacing = 4
        for part in [preview, name, play, listen, tick] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            preview.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            preview.widthAnchor.constraint(equalToConstant: Self.previewSize.width),
            preview.heightAnchor.constraint(equalToConstant: Self.previewSize.height),
            name.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 6),
            name.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            name.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -14),
            play.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            play.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            listen.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            listen.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            listen.widthAnchor.constraint(equalToConstant: 34),
            listen.heightAnchor.constraint(equalToConstant: 34),
            tick.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            tick.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
        ])
    }

    func show(_ item: FileItem) {
        loading?.cancel()
        label.stringValue = item.name
        dots.tags = item.tags
        audio = item.group == .music ? item.url : nil
        updatePlayButton()
        dots.isHidden = item.tags.isEmpty
        play.isHidden = true // the plain file icon needs no play symbol
        preview.alphaValue = item.isHidden ? 0.5 : 1
        view.toolTip = item.url.path
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(item.name)
        updateSelection()
        if let ready = Thumbnails.ready(item, size: Self.previewSize) {
            preview.image = ready
            play.isHidden = item.group != .movies
            return
        }
        preview.image = Icons.icon(for: item)
        loading = Task { [weak self] in
            let image = await Thumbnails.make(item, size: Self.previewSize)
            guard let image, !Task.isCancelled, let self else { return }
            preview.image = image
            play.isHidden = item.group != .movies
        }
    }

    @objc private func togglePlaying() { if let audio { AudioPlayer.shared.toggle(audio) } }

    func updatePlayButton() {
        listen.isHidden = audio == nil
        guard audio != nil else { return }
        let isPlaying = AudioPlayer.shared.url == audio && AudioPlayer.shared.isPlaying
        listen.image = NSImage(systemSymbolName: isPlaying ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: isPlaying ? "Pause" : "Play")?
            .withSymbolConfiguration(.init(pointSize: 28, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.6)])))
        listen.toolTip = isPlaying ? "Pause" : "Play"
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        preview.image = nil
    }

    private func updateSelection() {
        let isOn = highlightState == .forDeselection ? false : isSelected || highlightState == .forSelection
        (view as? MediaCellView)?.isSelected = isOn
        tick.state = isOn ? .on : .off
    }
}

final class MediaCellView: NSView {
    var isSelected = false { didSet { needsDisplay = true } }
    /// The only part that takes clicks itself.
    weak var button: NSButton?
    /// Keeps clicks away from the parts inside; from here they go on to the grid.
    /// Returning nil instead would make the grid ignore the item.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === button ? hit : self
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        Theme.fillHighlight(NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 5), xRadius: 9, yRadius: 9))
    }
}

/// A scroll view with a thin line along its upper edge.
final class LinedScrollView: NSScrollView {
    private let line = ColorView(Theme.separator)
    var showsLine = true { didSet { line.isHidden = !showsLine } }

    override func tile() {
        super.tile()
        if line.superview == nil {
            line.translatesAutoresizingMaskIntoConstraints = true
            addSubview(line)
        }
        line.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - 1, width: bounds.width, height: 1)
    }
}
