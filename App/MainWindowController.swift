import AppKit

final class MainWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    /// Fits the widest sidebar plus all columns with a readable name column.
    private static let comfortableWidth: CGFloat = 960
    let browser: Browser
    let sidebar: SidebarViewController
    let content: ContentViewController
    private let searchItem = NSSearchToolbarItem(itemIdentifier: .init("search"))
    private let navigation = NSToolbarItem(itemIdentifier: .init("navigation"))
    let arrows = ["chevron.left", "chevron.right"].map { NSButton(image: NSImage(systemSymbolName: $0, accessibilityDescription: $0 == "chevron.left" ? "Back" : "Forward")!, target: nil, action: nil) }
    private let titleItem = NSToolbarItem(itemIdentifier: .init("title"))
    let pathField = PathField()
    let viewItem = NSToolbarItem(itemIdentifier: .init("view"))
    let viewSwitch: ViewSwitch
    /// Chooses what the grid shows. Its place beside the switch is always kept free, so nothing moves when it appears.
    let kindsButton = NSButton(image: NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Grid contents")!, target: nil, action: #selector(showKinds(_:)))
    private(set) var showsKinds = false
    let selectItem = NSToolbarItem(itemIdentifier: .init("select"))
    private let selectButton = NSButton(title: "Select", target: nil, action: #selector(toggleSelecting(_:)))

    init(browser: Browser, remembersFrame: Bool = true) {
        self.browser = browser
        sidebar = SidebarViewController(browser: browser)
        content = ContentViewController(browser: browser)
        viewSwitch = ViewSwitch(images: [NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "List")!, Self.twoPills],
                                tips: ["List", "List and grid"])

        let split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 150
        side.maximumThickness = 280
        split.addSplitViewItem(side)
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 420
        split.addSplitViewItem(main)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 960, height: 600))
        window.minSize = NSSize(width: 620, height: 360)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden // the path field shows it instead
        window.backgroundColor = Theme.content
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)

        for (arrow, action) in zip(arrows, [#selector(goBack(_:)), #selector(goForward(_:))]) {
            arrow.isBordered = false
            arrow.symbolConfiguration = .init(pointSize: 16, weight: .regular)
            arrow.target = self
            arrow.action = action
            arrow.widthAnchor.constraint(equalToConstant: 32).isActive = true
            arrow.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        let both = NSStackView(views: arrows)
        both.spacing = 4
        navigation.view = both
        navigation.label = "Back and Forward"
        navigation.isNavigational = true
        navigation.autovalidates = false
        viewItem.autovalidates = false
        viewItem.label = "View"
        let group = NSView(frame: NSRect(x: 0, y: 0, width: viewSwitch.frame.width + 38, height: 28))
        group.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(viewSwitch)
        group.addSubview(kindsButton)
        NSLayoutConstraint.activate([
            group.widthAnchor.constraint(equalToConstant: group.frame.width), group.heightAnchor.constraint(equalToConstant: 28),
            viewSwitch.leadingAnchor.constraint(equalTo: group.leadingAnchor), viewSwitch.centerYAnchor.constraint(equalTo: group.centerYAnchor),
            kindsButton.trailingAnchor.constraint(equalTo: group.trailingAnchor), kindsButton.centerYAnchor.constraint(equalTo: group.centerYAnchor),
            kindsButton.widthAnchor.constraint(equalToConstant: 36), kindsButton.heightAnchor.constraint(equalToConstant: 28),
        ])
        viewItem.view = group
        viewSwitch.choose = { [weak self] in self?.browser.viewMode = $0 == 0 ? .list : .listAndMedia }
        kindsButton.target = self
        kindsButton.isBordered = false
        kindsButton.contentTintColor = .secondaryLabelColor
        kindsButton.toolTip = "Grid contents"
        kindsButton.alphaValue = 0
        kindsButton.isHidden = true
        kindsButton.translatesAutoresizingMaskIntoConstraints = false
        browser.actions.window = window
        selectButton.target = self
        selectButton.bezelStyle = .toolbar
        selectButton.toolTip = "Tick several files"
        selectItem.view = selectButton
        selectItem.label = "Select"
        titleItem.view = pathField
        titleItem.label = "Path"
        pathField.currentPath = { [browser] in browser.location.folder?.path ?? "" }
        pathField.findFolders = { [browser] in await browser.findFolders(named: $0) }
        pathField.open = { [browser] in browser.open(path: $0) }
        pathField.onFinish = { [weak self] in self?.content.list.focus() }
        searchItem.searchField.delegate = self
        searchItem.searchField.placeholderString = "Search"
        searchItem.preferredWidthForSearchField = 220
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.center()
        if remembersFrame { window.setFrameAutosaveName("main") }
        // Always open wide enough for every column, even if the window was left narrower.
        let room = (window.screen ?? NSScreen.main)?.visibleFrame
        if window.frame.width < Self.comfortableWidth {
            var frame = window.frame
            frame.size.width = min(Self.comfortableWidth, room?.width ?? Self.comfortableWidth)
            if let room { frame.origin.x = max(room.minX, min(frame.minX, room.maxX - frame.width)) }
            window.setFrame(frame, display: false)
        }

        browser.onUpdate = { [weak self] reset in self?.update(reset: reset) }
        browser.onMove = { [weak self] in self?.sidebar.update() }
        browser.onSidebar = { [weak self] in self?.sidebar.reload() }
        browser.onStatus = { [weak self] in self?.content.updateBars(); self?.sidebar.updateSync() }
        browser.start()
        window.initialFirstResponder = content.list.keyView
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var isBusy: Bool { browser.actions.running > 0 }
    func stop() { browser.stop() }
    func refresh() { browser.becameActive() }

    /// Nothing could pause the sound once the window is gone.
    @objc private func windowCloses() { AudioPlayer.shared.stop(in: window) }
    /// Also false when the window is closed, minimized, on another desktop or completely covered.
    @objc private func visibilityChanged() { browser.isShown = window?.occlusionState.contains(.visible) == true }

    private func update(reset: Bool) {
        window?.title = browser.isSearching ? "Searching “\(browser.scope == .everywhere ? "This Mac" : browser.location.title)”" : browser.location.title
        selectButton.title = browser.isSelecting ? "Done" : "Select"
        viewSwitch.selected = browser.viewMode == .list ? 0 : 1
        fadeKinds(in: browser.canSelect && browser.viewMode == .listAndMedia)
        // What does not apply to a page is not there, rather than gray.
        for item in [viewItem, selectItem] where item.isHidden == browser.canSelect { item.isHidden = !browser.canSelect }
        pathField.title = window?.title ?? ""
        arrows[0].isEnabled = browser.canGoBack
        arrows[1].isEnabled = browser.canGoForward
        if !browser.isSearching, !searchItem.searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            searchItem.searchField.stringValue = ""
        }
        sidebar.update()
        content.update(reset: reset)
    }

    private func fadeKinds(in shows: Bool) {
        guard shows != showsKinds else { return }
        showsKinds = shows
        kindsButton.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : shows ? 0.3 : 0.18
            kindsButton.animator().alphaValue = shows ? 1 : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { if let self, !self.showsKinds { self.kindsButton.isHidden = true } }
        }
    }

    // MARK: Search field

    func controlTextDidChange(_ notification: Notification) { browser.search(searchItem.searchField.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            content.list.focus(selectingFirst: true)
            return true
        default: return false
        }
    }

    // MARK: Menu actions

    @objc private func showKinds(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Show in Grid"))
        for kind in GridKind.allCases {
            let item = menu.addItem(withTitle: kind.rawValue, action: #selector(toggleKind(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            item.image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)
            item.state = browser.gridKinds.contains(kind) ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 6 : -6), in: sender)
    }
    @objc private func toggleKind(_ sender: NSMenuItem) {
        guard let kind = (sender.representedObject as? String).flatMap(GridKind.init) else { return }
        browser.gridKinds.formSymmetricDifference([kind])
    }
    @objc func toggleMotion(_ sender: Any?) { BackdropView.isMoving.toggle() }
    @objc func showList(_ sender: Any?) { browser.viewMode = .list }
    @objc func showListAndMedia(_ sender: Any?) { browser.viewMode = .listAndMedia }
    @objc func toggleSelecting(_ sender: Any?) { browser.setSelecting(!browser.isSelecting) }
    @objc func goBack(_ sender: Any?) { browser.goBack() }
    @objc func goForward(_ sender: Any?) { browser.goForward() }
    @objc func goUp(_ sender: Any?) { browser.goUp() }
    @objc func goRecents(_ sender: Any?) { browser.go(to: .recents) }
    @objc func goDocuments(_ sender: Any?) { browser.go(to: .documents) }
    @objc func goDownloads(_ sender: Any?) { browser.go(to: .downloads) }
    @objc func goHome(_ sender: Any?) { browser.go(to: .home) }
    @objc func goHomeFolder(_ sender: Any?) { browser.go(to: .folder(Location.homeFolder)) }
    @objc func goComputer(_ sender: Any?) { browser.go(to: .folder(URL(fileURLWithPath: "/", isDirectory: true))) }
    @objc func toggleHidden(_ sender: Any?) { browser.showsHidden.toggle() }
    @objc func find(_ sender: Any?) { searchItem.beginSearchInteraction() }

    @objc func goToFolder(_ sender: Any?) { pathField.beginEditing() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): return browser.canGoBack
        case #selector(goForward(_:)): return browser.canGoForward
        case #selector(goUp(_:)): return browser.location.folder.map { $0.path != "/" } ?? false
        case #selector(showList(_:)): item.state = browser.viewMode == .list ? .on : .off; return true
        case #selector(showListAndMedia(_:)): item.state = browser.viewMode == .listAndMedia ? .on : .off; return true
        case #selector(toggleMotion(_:)): item.state = BackdropView.isMoving ? .on : .off; return true
        case #selector(toggleHidden(_:)): item.state = browser.showsHidden ? .on : .off; return true
        default: return true
        }
    }

    // MARK: Toolbar

    /// Two pills, one above the other: the list and the grid.
    private static let twoPills: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 15), flipped: false) { _ in
            for y in [1.25, 8.75] {
                let pill = NSBezierPath(roundedRect: NSRect(x: 1, y: y, width: 16, height: 5), xRadius: 2.5, yRadius: 2.5)
                pill.lineWidth = 1.4
                pill.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "List and media"
        return image
    }()

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, navigation.itemIdentifier, titleItem.itemIdentifier, .flexibleSpace, viewItem.itemIdentifier, selectItem.itemIdentifier, searchItem.itemIdentifier]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        switch identifier {
        case navigation.itemIdentifier: navigation
        case searchItem.itemIdentifier: searchItem
        case viewItem.itemIdentifier: viewItem
        case selectItem.itemIdentifier: selectItem
        case titleItem.itemIdentifier: titleItem
        default: nil
        }
    }
}

/// The list and grid buttons. Only the active one is marked; nothing lights up under the mouse.
final class ViewSwitch: NSView {
    var choose: (Int) -> Void = { _ in }
    var selected = 0 { didSet { if selected != oldValue { show() } } }
    let buttons: [NSButton]

    init(images: [NSImage], tips: [String]) {
        buttons = images.map { NSButton(image: $0, target: nil, action: nil) }
        super.init(frame: NSRect(x: 0, y: 0, width: 38 * CGFloat(images.count), height: 28))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: frame.width), heightAnchor.constraint(equalToConstant: 28)])
        for (i, button) in buttons.enumerated() {
            button.isBordered = false
            button.tag = i
            button.target = self
            button.action = #selector(pressed)
            button.toolTip = tips[i]
            button.setAccessibilityRole(.radioButton)
            button.frame = NSRect(x: 38 * CGFloat(i), y: 0, width: 38, height: 28)
            addSubview(button)
        }
        show()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed(_ sender: NSButton) { choose(sender.tag) }

    private func show() {
        for (i, button) in buttons.enumerated() {
            button.contentTintColor = i == selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(i == selected)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: buttons[selected].frame.insetBy(dx: 1, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
}
