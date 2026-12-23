import AppKit
import FileCore

/// Watches a folder and reports finished downloads.
final class DownloadWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Trove.downloads", qos: .utility)
    private let detector: DownloadDetector
    private var watcher: FolderWatcher?
    private var isPlanned = false
    private let onFinish: @MainActor ([URL]) -> Void

    init(_ folder: URL, onFinish: @escaping @MainActor ([URL]) -> Void) {
        detector = DownloadDetector(folder)
        self.onFinish = onFinish
        queue.async { [self] in _ = detector.scan() }
        watcher = FolderWatcher(folder.path) { [weak self] in self.map { me in me.queue.async { me.plan() } } }
    }
    func stop() { watcher?.stop(); watcher = nil }

    /// A growing file changes all the time; two looks a second are enough.
    private func plan() {
        guard !isPlanned else { return }
        isPlanned = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            isPlanned = false
            let found = detector.scan()
            if !found.finished.isEmpty { DispatchQueue.main.async { self.onFinish(found.finished) } }
            if found.isWaiting { plan() }
        }
    }
}

/// The small card that slides in from the right edge of the screen. A click opens the folder with the file selected.
@MainActor
final class DownloadCard {
    private static let size = NSSize(width: 290, height: 64), margin: CGFloat = 16
    private(set) var panel: NSPanel?
    private(set) var tile: DownloadTile?
    private var files: [URL] = []
    private var leaving: Timer?
    private let open: (URL) -> Void
    /// How long the card stays.
    var stay = 5.0

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "downloadCard") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "downloadCard") }
    }

    init(open: @escaping (URL) -> Void) { self.open = open }

    /// - Parameter visibly: the checks keep the card off the screen.
    func show(_ new: [URL], visibly: Bool = true) {
        let isOpen = panel != nil
        // Downloads that finish while the card is there join it.
        files = (isOpen ? files : []) + new
        guard let latest = files.last, let item = FileItem(url: latest) else { return }
        show(DownloadTile(item, more: files.count - 1) { [weak self] in self?.open(latest); self?.leave(quickly: true) }, visibly: visibly)
    }

    /// Something else worth a card, such as a new version of Trove.
    func show(_ title: String, detail: String, icon: NSImage, visibly: Bool = true, action: @escaping () -> Void) {
        files = []
        show(DownloadTile(title, detail: detail, icon: icon) { [weak self] in self?.leave(quickly: true); action() }, visibly: visibly)
    }

    private func show(_ tile: DownloadTile, visibly: Bool) {
        let isOpen = panel != nil
        let panel = panel ?? makePanel()
        self.panel = panel
        tile.onHover = { [weak self] inside in if inside { self?.leaving?.invalidate() } else { self?.plan() } }
        let last = NSRect(x: Self.margin, y: Self.margin, width: Self.size.width, height: Self.size.height)
        self.tile?.removeFromSuperview()
        self.tile = tile
        tile.frame = last
        panel.contentView?.addSubview(tile)
        if visibly { panel.orderFrontRegardless() }
        if !isOpen { slide(tile, from: Self.size.width + 2 * Self.margin, to: 0, 0.32, .init(controlPoints: 0.2, 0.9, 0.3, 1)) }
        plan()
    }

    private func plan() {
        leaving?.invalidate()
        leaving = .scheduledTimer(withTimeInterval: stay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.leave() } }
    }

    func leave(quickly: Bool = false) {
        leaving?.invalidate()
        guard let panel, let tile else { return }
        self.panel = nil
        self.tile = nil
        files = []
        tile.onHover = { _ in }
        let time = quickly ? 0.15 : 0.25
        slide(tile, from: 0, to: Self.size.width + 2 * Self.margin, time, .init(name: .easeIn))
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { panel.orderOut(nil) }
    }

    /// The window stays still and only its contents move, so nothing shows on a screen to the right.
    private func slide(_ view: NSView, from: CGFloat, to: CGFloat, _ time: Double, _ curve: CAMediaTimingFunction) {
        guard let layer = view.layer else { return }
        let isReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let move = CABasicAnimation(keyPath: isReduced ? "opacity" : "transform.translation.x")
        move.fromValue = isReduced ? (from == 0 ? 1 : 0) : from
        move.toValue = isReduced ? (to == 0 ? 1 : 0) : to
        move.duration = time
        move.timingFunction = curve
        move.fillMode = .forwards
        move.isRemovedOnCompletion = to == 0
        layer.add(move, forKey: "slide")
    }

    private func makePanel() -> NSPanel {
        let mouse = NSEvent.mouseLocation, screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let room = screen?.visibleFrame ?? .zero, size = NSSize(width: Self.size.width + 2 * Self.margin, height: Self.size.height + 2 * Self.margin)
        let panel = NSPanel(contentRect: NSRect(x: room.maxX - size.width, y: room.minY + 8, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = NSView()
        panel.contentView?.wantsLayer = true
        return panel
    }
}

/// What is on the card. A file can also be dragged straight into another app.
final class DownloadTile: Tile {
    var onHover: (Bool) -> Void = { _ in }
    override func hoverChanged() { onHover(isHovered) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    convenience init(_ item: FileItem, more: Int, open: @escaping () -> Void) {
        let size = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let detail = ["Downloaded", size, more > 0 ? "+\(more) more" : nil].compactMap { $0 }.joined(separator: " · ")
        self.init(item.name, detail: detail, icon: Icons.icon(for: item), open: open)
        setAccessibilityLabel("Downloaded \(item.name)")
        dragged = (item.url, Icons.icon(for: item))
        Task { [weak picture] in
            if let preview = await Thumbnails.make(item, size: CGSize(width: 40, height: 40)) { picture?.image = preview }
        }
    }
    private let picture: NSImageView

    init(_ title: String, detail: String, icon: NSImage, open: @escaping () -> Void) {
        picture = NSImageView(image: icon)
        super.init(label: title, action: open)
        wantsLayer = true
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.masksToBounds = false
        // Trove is rarely in front when this shows, so the mouse has to be noticed anyway.
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.widthAnchor.constraint(equalToConstant: 40).isActive = true
        picture.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let text = NSStackView(views: [label(title, size: 13, color: .labelColor, weight: .medium), label(detail, size: 11, color: .secondaryLabelColor)])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [picture, text])
        row.spacing = 12
        fill(with: row, inset: 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Tiles are a little see-through; this one has the desktop behind it.
        Theme.bar.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).fill()
        super.draw(dirtyRect)
    }
}
