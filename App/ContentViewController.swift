import AppKit
import FileCore

/// Everything right of the sidebar: notice, search scope, file list, path bar and status bar.
final class ContentViewController: NSViewController {
    private let browser: Browser
    let list: FileListViewController
    private let home: HomeViewController
    let splice: SpliceViewController
    let songs: SongsViewController
    let claude: ClaudeViewController
    let blender: BlenderViewController
    let office: [OfficeApp: OfficeViewController]

    let notice = NSStackView()
    private let scopeBar = NSStackView()
    private let selectBar = NSStackView()
    private let selectedLabel = NSTextField(labelWithString: "")
    private var selectButtons: [NSButton] = []
    private let tickAllButton = NSButton()
    let syncBar = NSStackView()
    private let syncIcon = NSImageView()
    private let syncLabel = NSTextField(labelWithString: "")
    private let reviewButton = NSButton(title: "Review Deletions…", target: nil, action: #selector(reviewDeletions))
    private let syncButton = NSButton(title: "Sync Now", target: nil, action: #selector(syncNow))
    private let everywhereButton = NSButton()
    private let folderButton = NSButton()
    private let resultLabel = NSTextField(labelWithString: "")
    let pathControl = NSPathControl()
    private let pathBar = NSStackView()
    private var pathURLs: [URL] = [], pathPalette = ""
    private let statusLabel = NSTextField(labelWithString: "")
    private var statusText = ""
    private let indexLabel = NSTextField(labelWithString: "")

    init(browser: Browser) {
        self.browser = browser
        list = FileListViewController(browser: browser)
        home = HomeViewController(browser: browser)
        splice = SpliceViewController(browser: browser)
        songs = SongsViewController(browser: browser)
        claude = ClaudeViewController(browser: browser)
        blender = BlenderViewController(browser: browser)
        office = Dictionary(uniqueKeysWithValues: OfficeApp.allCases.map { ($0, OfficeViewController(browser: browser, app: $0)) })
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ColorView(Theme.content)
        root.translatesAutoresizingMaskIntoConstraints = true
        view = root
        addChild(list)
        addChild(home)
        addChild(splice)
        addChild(songs)
        addChild(claude)
        addChild(blender)
        office.values.forEach(addChild)
        for page in pages where page !== list.view { page.isHidden = true }
        for page in pages { page.wantsLayer = true }
        buildNotice()
        buildScopeBar()
        buildSelectBar()
        buildSyncBar()
        for name in [AudioPlayer.changed, AudioPlayer.progressed] {
            NotificationCenter.default.addObserver(self, selector: #selector(showStatus), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateBars), name: Theme.changed, object: nil)

        pathControl.pathStyle = .standard
        pathControl.controlSize = .small
        pathControl.font = .systemFont(ofSize: 11)
        pathControl.focusRingType = .none
        pathControl.target = self
        pathControl.action = #selector(pathClicked)
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [statusLabel, indexLabel, resultLabel, selectedLabel, syncLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
        }

        let toolbarBackground = ColorView(Theme.toolbar)
        let statusBar = row([statusLabel, NSView(), indexLabel])
        pathBar.orientation = .vertical
        pathBar.spacing = 0
        for part in [ColorView.separator(), background(Theme.bar, around: row([pathControl]))] {
            pathBar.addArrangedSubview(part)
            part.widthAnchor.constraint(equalTo: pathBar.widthAnchor).isActive = true
        }
        let backdrop = BackdropView(.mist, base: Theme.content)
        let stack = NSStackView(views: [notice, scopeBar, syncBar, selectBar] + pages + [pathBar, ColorView.separator(), background(Theme.bar, around: statusBar)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbarBackground)
        root.addSubview(backdrop)
        root.addSubview(stack)
        for child in stack.arrangedSubviews { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        for page in pages { page.setContentHuggingPriority(.init(1), for: .vertical) }
        NSLayoutConstraint.activate([
            toolbarBackground.topAnchor.constraint(equalTo: root.topAnchor),
            toolbarBackground.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbarBackground.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarBackground.bottomAnchor.constraint(equalTo: stack.topAnchor),
            backdrop.topAnchor.constraint(equalTo: stack.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        list.onSelectionChange = { [weak self] in self?.updateBars() }
    }

    /// The views that take turns in the middle.
    private var pages: [NSView] { [list.view, home.view, splice.view, songs.view, claude.view, blender.view] + OfficeApp.allCases.map { office[$0]!.view } }

    func update(reset: Bool) {
        let page = if !browser.hasOwnPage { list.view } else {
            switch browser.location {
            case .splice: splice.view
            case .ableton: songs.view
            case .claude: claude.view
            case .blender: blender.view
            case .office(let app): office[app]!.view
            default: home.view
            }
        }
        // Only real moves are animated, not typing in the search field or files that change.
        let previous = shownLocation
        shownLocation = browser.location
        let moves = previous != nil && previous != browser.location && !browser.isSearching && !Motion.isReduced && view.window?.isVisible == true
        frozen?.removeFromSuperview()
        // From list to list the column titles stay still, only the rows change.
        let staysList = page === list.view && !list.view.isHidden
        frozen = moves ? pages.first { !$0.isHidden }.flatMap { Motion.freeze($0, below: staysList ? list.titleHeight : 0) } : nil
        for other in pages { other.isHidden = other !== page }
        pathBar.isHidden = browser.hasOwnPage
        if page === home.view { home.update() }
        if page === splice.view { splice.update() }
        if page === songs.view { songs.update() }
        if page === claude.view { claude.update() }
        if page === blender.view { blender.update() }
        if case .office(let app) = browser.location { office[app]!.update() }
        list.update(reset: reset) // brings the bars along
        if let frozen, let previous {
            view.layoutSubtreeIfNeeded()
            Motion.change(from: frozen, to: staysList ? list.changingViews : [page], Motion.direction(from: previous, to: browser.location))
        }
    }
    private var shownLocation: Location?
    private(set) weak var frozen: FrozenView?

    // MARK: Bars

    @objc func updateBars() {
        scopeBar.isHidden = !browser.isSearching
        if browser.isSearching {
            let folder = browser.location.folder
            folderButton.isHidden = folder == nil
            folderButton.title = "“\(browser.location.title)”"
            everywhereButton.state = browser.scope == .everywhere ? .on : .off
            folderButton.state = browser.scope == .currentFolder ? .on : .off
            let shown = browser.items.count, total = browser.searchTotal
            let count = total > shown ? "Best \(shown.formatted()) of \(total.formatted())" : "\(total.formatted()) found"
            resultLabel.stringValue = browser.isApproximate ? "No exact match. Showing similar names." : count
        }

        let place = (browser.location == .blender ? Overviews.blenderFolder : browser.location.folder)?.standardizedFileURL.path ?? "", synced = browser.sync?.folder.standardizedFileURL.path ?? "-"
        syncBar.isHidden = browser.isSearching || !(place == synced || place.hasPrefix(synced + "/"))
        if let sync = browser.sync, !syncBar.isHidden {
            syncLabel.stringValue = sync.summary
            syncLabel.toolTip = sync.report.failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            syncIcon.image = NSImage(systemSymbolName: sync.symbol, accessibilityDescription: nil)
            reviewButton.isHidden = sync.goneCount == 0
            syncButton.isEnabled = sync.state != .notConnected
        }

        let selection = list.selection
        selectBar.isHidden = !browser.isSelecting
        if browser.isSelecting {
            let size = selection.compactMap(\.size).reduce(0, +)
            selectedLabel.stringValue = selection.isEmpty ? "None selected"
                : "\(selection.count.formatted()) selected" + (size > 0 ? ", \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))" : "")
            selectButtons.forEach { $0.isEnabled = !selection.isEmpty }
            tickAllButton.title = !selection.isEmpty && selection.count == browser.items.count ? "Select None" : "Select All"
        }
        if selection.count == 1 { updatePath(selection[0].url, file: selection[0]) } else { updatePath(browser.isSearching ? nil : browser.location.folder) }

        let count = browser.items.count
        let onPage = switch browser.location {
        case .splice: "\(browser.samples.items.count.formatted()) samples"
        case .ableton: "\(browser.songs.items.count.formatted()) songs"
        case .claude: "\(browser.projects.items.count.formatted()) projects"
        case .office(let app): office[app]!.summary
        case .blender: "\(blender.projectTiles.count.formatted()) projects, \(blender.materialTiles.count.formatted()) materials"
        default: ""
        }
        var text = browser.hasOwnPage ? onPage : selection.isEmpty ? "\(count.formatted()) \(count == 1 ? "item" : "items")"
            : "\(selection.count.formatted()) of \(count.formatted()) selected"
        refreshFreeSpace()
        if let free = freeSpace {
            text += (text.isEmpty ? "" : ", ") + "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) available"
        }
        statusText = text
        showStatus()
        let status = browser.status
        indexLabel.stringValue = status.isScanning ? "Indexing… \(status.itemCount.formatted()) files"
            : status.itemCount > 0 ? "\(status.itemCount.formatted()) files indexed" : ""
    }

    private var freeSpace: Int64?
    private var freeSpaceChecked = Date.distantPast

    /// macOS can take a quarter of a second to answer, so it is asked in the background at most once a minute and only for a window someone can see.
    private func refreshFreeSpace() {
        guard view.window?.occlusionState.contains(.visible) == true, Date().timeIntervalSince(freeSpaceChecked) > 60 else { return }
        freeSpaceChecked = Date()
        Task {
            let free = await Task.detached(priority: .utility) {
                try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            }.value
            guard let free, free != freeSpace else { return }
            freeSpace = free
            updateBars()
        }
    }

    @objc private func showStatus() { statusLabel.stringValue = browser.actions.activity ?? AudioPlayer.shared.summary ?? statusText }

    /// - Parameter file: the file at the end of the path, when it is not a folder that is open.
    private func updatePath(_ url: URL?, file: FileItem? = nil) {
        var urls: [URL] = []
        if var step = url?.standardizedFileURL {
            urls.append(step)
            while step.path != "/" { step.deleteLastPathComponent(); urls.append(step) }
        }
        urls.reverse()
        guard urls != pathURLs || pathPalette != Theme.palette.id else { return }
        let same = pathPalette == Theme.palette.id ? zip(urls, pathURLs).prefix { $0 == $1 }.count : 0
        (pathURLs, pathPalette) = (urls, Theme.palette.id)
        pathControl.pathItems = pathControl.pathItems.prefix(same) + urls.dropFirst(same).map { url in
            let item = NSPathControlItem(), file = url == urls.last ? file : nil
            item.title = file?.name ?? GoogleDrive.name(of: url.path)
            let icon = (file.map(Icons.icon) ?? Icons.folder(url.path)).copy() as! NSImage
            icon.size = NSSize(width: 14, height: 14)
            item.image = icon
            return item
        }
    }

    @objc private func pathClicked() {
        guard let clicked = pathControl.clickedPathItem, let i = pathControl.pathItems.firstIndex(of: clicked), pathURLs.indices.contains(i),
              let item = FileItem(url: pathURLs[i]), item.isFolder else { return }
        browser.go(to: .folder(pathURLs[i]))
    }

    // MARK: Building

    private func buildNotice() {
        let text = NSTextField(wrappingLabelWithString: "Some folders are missing from search. Trove needs Full Disk Access.")
        text.font = .systemFont(ofSize: 12)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Open Settings…", target: self, action: #selector(openSettings))
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
        let content = NSStackView(views: [text, button])
        content.edgeInsets = NSEdgeInsets(top: 7, left: 16, bottom: 7, right: 16)
        notice.orientation = .vertical
        notice.spacing = 0
        let colored = background(Theme.notice, around: content)
        notice.addArrangedSubview(colored)
        colored.widthAnchor.constraint(equalTo: notice.widthAnchor).isActive = true
        notice.isHidden = browser.hasFullAccess
    }

    private func buildScopeBar() {
        let label = NSTextField(labelWithString: "Search:")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        for (button, title, action) in [(everywhereButton, "This Mac", #selector(searchEverywhere)), (folderButton, "", #selector(searchFolder))] {
            button.title = title
            button.bezelStyle = .accessoryBar
            button.setButtonType(.pushOnPushOff)
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        let bar = background(Theme.bar, around: row([label, everywhereButton, folderButton, NSView(), resultLabel], height: 28))
        let line = ColorView.separator()
        scopeBar.orientation = .vertical
        scopeBar.spacing = 0
        for part in [bar, line] {
            scopeBar.addArrangedSubview(part)
            part.widthAnchor.constraint(equalTo: scopeBar.widthAnchor).isActive = true
        }
    }

    private func buildSelectBar() {
        func style(_ button: NSButton, _ title: String, _ action: Selector) {
            button.title = title
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
            button.target = list
            button.action = action
        }
        style(tickAllButton, "Select All", #selector(FileListViewController.tickAll(_:)))
        selectButtons = [("Copy", #selector(FileListViewController.copy(_:))), ("Copy To…", #selector(FileListViewController.copyTo(_:))),
                         ("Delete", #selector(FileListViewController.moveToTrash(_:)))].map { title, action in
            let button = NSButton()
            style(button, title, action)
            return button
        }
        selectButtons[0].toolTip = "Copy"
        selectButtons[2].toolTip = "Move to the Trash"
        selectBar.orientation = .vertical
        selectBar.spacing = 0
        for part in [background(Theme.bar, around: row([selectedLabel, NSView(), tickAllButton] + selectButtons, height: 30)), ColorView.separator()] {
            selectBar.addArrangedSubview(part)
            part.widthAnchor.constraint(equalTo: selectBar.widthAnchor).isActive = true
        }
    }

    private func buildSyncBar() {
        syncIcon.contentTintColor = Theme.accent
        syncLabel.lineBreakMode = .byTruncatingTail
        syncLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [reviewButton, syncButton] {
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
            button.target = self
        }
        syncBar.orientation = .vertical
        syncBar.spacing = 0
        for part in [background(Theme.bar, around: row([syncIcon, syncLabel, NSView(), reviewButton, syncButton], height: 30)), ColorView.separator()] {
            syncBar.addArrangedSubview(part)
            part.widthAnchor.constraint(equalTo: syncBar.widthAnchor).isActive = true
        }
    }

    @objc private func syncNow() { browser.sync?.syncNow() }
    @objc private func reviewDeletions() { if let window = view.window { browser.sync?.reviewDeletions(in: window) } }

    private func row(_ views: [NSView], height: CGFloat = 28) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        stack.heightAnchor.constraint(equalToConstant: height).isActive = true
        return stack
    }

    private func background(_ color: NSColor, around content: NSView) -> NSView {
        let box = ColorView(color)
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: box.topAnchor), content.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor), content.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    @objc private func searchEverywhere() { browser.search(browser.searchText, in: .everywhere) }
    @objc private func searchFolder() { browser.search(browser.searchText, in: .currentFolder) }
    @objc private func openSettings() { FullDiskAccess.openSettings() }
}
