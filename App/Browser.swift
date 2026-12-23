import AppKit
import FileCore

enum Location: Hashable {
    case home
    case recents
    case folder(URL)
    /// The samples Splice has downloaded.
    case splice
    /// The songs made in Live.
    case ableton
    /// The projects made with Claude.
    case claude
    /// Blender projects and materials.
    case blender
    /// The documents of Word, PowerPoint or Excel, and everything beside them.
    case office(OfficeApp)
    /// Everything tagged with one of Finder's colors.
    case tag(Int)

    static var homeFolder: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    static let downloads = Location.folder(homeFolder.appendingPathComponent("Downloads", isDirectory: true))
    static let documents = Location.folder(homeFolder.appendingPathComponent("Documents", isDirectory: true))

    @MainActor var title: String {
        switch self {
        case .home: "Home"
        case .recents: "Recents"
        case .splice: "Splice"
        case .ableton: "Ableton"
        case .claude: "Claude"
        case .blender: "Blender"
        case .office(let app): app.name
        case .tag(let color): FileTag.name(of: color)
        case .folder(let url): GoogleDrive.name(of: url.path)
        }
    }

    var folder: URL? { if case .folder(let url) = self { url } else { nil } }
    /// Has a page of its own instead of the file list.
    var isPage: Bool {
        switch self {
        case .home, .splice, .ableton, .claude, .blender, .office: true
        case .recents, .folder, .tag: false
        }
    }
}

/// Where the window is and what it shows. Views read from here and never touch the disk.
@MainActor
final class Browser {
    enum Scope { case everywhere, currentFolder }

    /// Called after any change; `reset` means the list shows something else than before.
    var onUpdate: ((_ reset: Bool) -> Void)?

    /// Called as soon as another place is chosen, before its files are read.
    var onMove: (() -> Void)?

    /// Called when only the index status changed, so the list can stay untouched.
    var onStatus: (() -> Void)?

    private(set) var location = Location.home
    private(set) var items: [FileItem] = []
    private(set) var message: String?
    private(set) var searchText = ""
    private(set) var searchTotal = 0
    private(set) var isApproximate = false
    var status: IndexStatus { shared.status }
    private(set) var selectAfterLoad: URL?
    private(set) var scope = Scope.everywhere
    var showsHidden = false { didSet { reload() } }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }
    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }

    let hasFullAccess = FullDiskAccess.isGranted
    let shared: SharedFiles
    private var index: FileIndex { shared.index }
    private var recents: Recents { shared.recents }
    private var defaults: UserDefaults { shared.defaults }
    let places: Places
    let actions = FileActions()
    var samples: OverviewStore<Sample> { shared.samples }
    var songs: OverviewStore<LiveSet> { shared.songs }
    var projects: OverviewStore<ClaudeProject> { shared.projects }
    var blender: OverviewStore<BlenderItem> { shared.blender }
    func documents(_ app: OfficeApp) -> OverviewStore<FileItem> { shared.office[app]! }
    /// Shows checkboxes, and clicks tick files instead of selecting just one.
    private(set) var isSelecting = false
    var sync: SyncController? { shared.sync }
    /// Called when the sidebar has to show something else, such as after installing a plugin.
    var onSidebar: (() -> Void)?
    enum ViewMode {
        case list
        /// A list on top and a grid of the chosen kinds below.
        case listAndMedia
    }
    /// Not remembered on purpose: Trove always opens with the plain list.
    var viewMode = ViewMode.list { didSet { if viewMode != oldValue { onUpdate?(false) } } }
    /// What the grid shows; everything else stays in the list.
    var gridKinds: Set<GridKind> {
        get { defaults.stringArray(forKey: "gridKinds").map { Set($0.compactMap(GridKind.init)) } ?? [.pictures, .videos] }
        set {
            guard newValue != gridKinds else { return }
            defaults.set(newValue.map(\.rawValue).sorted(), forKey: "gridKinds")
            onUpdate?(false)
            places.tellOthers()
        }
    }
    /// The sidebar lists every color, or just a few dots.
    var showsAllTags: Bool {
        get { defaults.bool(forKey: "showsAllTags") }
        set { defaults.set(newValue, forKey: "showsAllTags"); places.tellOthers() }
    }
    /// How much of the height the list gets when the grid is below it.
    var listShare: Double {
        get { defaults.object(forKey: "listShare") as? Double ?? 0.4 }
        set { defaults.set(newValue, forKey: "listShare") }
    }
    private var past: [Location] = []
    private var future: [Location] = []
    private var loading: Task<Void, Never>?
    private var folderWatcher: FolderWatcher?
    private var refreshing: Set<URL> = []
    private var needsRefresh = false
    /// Something else is to be shown, and no load has delivered it yet.
    private var isResetDue = false
    private var tagCheck: Task<Void, Never>?
    private var isStale = false
    /// Whether anything of the window can be seen. As long as not, changes are only noted, and it catches up later.
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            shared.updateWatching()
            // Nobody watched a plugin's folder meanwhile.
            guard isShown, isStale || location.isPage else { return }
            isStale = false
            catchUp()
            onStatus?()
        }
    }

    var recentItems: [FileItem] { recents.items }
    var areRecentsLoading: Bool { recents.isLoading }

    init(root: String = "/", snapshotURL: URL? = .applicationSupportDirectory.appendingPathComponent("Trove/index.bin"),
         defaults: UserDefaults = .standard, demoRecents: [FileItem]? = nil, sync: SyncController? = nil, syncSupport: URL? = nil) {
        shared = SharedFiles(index: FileIndex(.init(root: root, snapshotURL: snapshotURL, exclusions: .standard(fullAccess: hasFullAccess))),
                             recents: Recents(fixed: demoRecents), defaults: defaults, sync: sync, syncSupport: syncSupport)
        places = Places(defaults: defaults)
    }

    /// For another window, which uses the same index and sync.
    init(sharing other: Browser) {
        shared = other.shared
        places = Places(defaults: other.shared.defaults)
    }

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(placesChanged), name: Places.changed, object: nil)
        actions.onChange = { [weak self] finished in
            if finished { self?.reload() }
            self?.onStatus?()
        }
        shared.add(self)
        onSidebar?() // now with the sync
        reload(reset: true)
    }

    /// Saves the index when Trove quits.
    func stop() { index.save() }

    /// Ends all work of a window that is gone for good.
    func close() {
        shared.remove(self)
        NotificationCenter.default.removeObserver(self)
        loading?.cancel()
        tagCheck?.cancel()
        folderWatcher?.stop()
        folderWatcher = nil
    }

    func recentsChanged() {
        guard isShown else { return isStale = true }
        if location == .recents || location == .home, !isSearching { reload() }
    }
    func statusChanged(finished: Bool) {
        guard isShown else { return isStale = true }
        onStatus?()
        guard finished else { return }
        if isSearching { reload() } else if case .tag = location { reload() }
    }
    /// A plugin's library was read again.
    func libraryChanged(_ page: Location) {
        guard location == page, !isSearching else { return }
        guard isShown else { return isStale = true }
        onUpdate?(false)
    }

    /// Another window changed the favorites, Home or what the grid shows.
    @objc private func placesChanged(_ note: Notification) {
        guard note.object as? Places !== places else { return }
        onSidebar?()
        if viewMode == .listAndMedia || location == .home && !isSearching { onUpdate?(false) }
    }

    /// Catches up after the user was in another app.
    func becameActive() {
        guard isShown else { return isStale = true }
        catchUp()
    }

    /// A folder has only one such read at a time, so one on a drive that doesn't answer holds up no more than that.
    private func catchUp() {
        if location.folder != nil, !isSearching { refreshFolder() } else { reload() }
    }

    // MARK: Navigation

    func go(to next: Location, selecting: URL? = nil) {
        if next != location { past.append(location); future = [] }
        show(next, selecting: selecting)
    }

    // MARK: Plugins

    func pluginsChanged() {
        let gone = Plugins.all.filter { !Plugins.isInstalled($0.id) }.compactMap(\.page)
        past.removeAll(where: gone.contains)
        future.removeAll(where: gone.contains)
        // Back and Forward never lead to where the window already is.
        func merged(_ places: [Location]) -> [Location] { places.reduce(into: []) { if $0.last != $1 { $0.append($1) } } }
        (past, future) = (merged(past), merged(future))
        let place = gone.contains(location) ? .home : location
        while past.last == place { past.removeLast() }
        while future.last == place { future.removeLast() }
        if place != location { show(place) } else { onUpdate?(false) }
        onSidebar?()
    }

    func goBack() {
        guard let previous = past.popLast() else { return }
        future.append(location)
        show(previous, selecting: location.folder)
    }

    func goForward() {
        guard let next = future.popLast() else { return }
        past.append(location)
        show(next)
    }

    func goUp() {
        guard let folder = location.folder, folder.path != "/" else { return }
        go(to: .folder(folder.deletingLastPathComponent()), selecting: folder)
    }

    func open(_ item: FileItem) {
        recordUse(of: item.url)
        let target = item.url.resolvingSymlinksInPath()
        let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if values?.isDirectory == true, values?.isPackage != true {
            go(to: .folder(target))
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    /// Goes to a folder, or to a file's folder with the file selected. Returns false if nothing is there.
    func open(path: String) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard let item = FileItem(url: url) else { return false }
        if item.isFolder { go(to: .folder(URL(fileURLWithPath: url.path, isDirectory: true))) }
        else { go(to: .folder(url.deletingLastPathComponent()), selecting: url) }
        return true
    }

    /// Folders anywhere on the disk whose name matches, best first.
    func findFolders(named text: String) async -> [PathSuggestion] {
        var query = SearchQuery(parsing: text)
        guard !query.terms.isEmpty else { return [] }
        query.includesFolders = true
        return await index.find(query, limit: 8, usage: uses).hits.map { PathSuggestion(path: $0.path, isFolder: true) }
    }

    /// Home and most apps have pages of their own rather than the file list, so there is nothing to tick.
    var canSelect: Bool { !hasOwnPage }
    var hasOwnPage: Bool { location.isPage && !isSearching }

    func setSelecting(_ on: Bool) {
        guard on != isSelecting else { return }
        isSelecting = on && canSelect
        onUpdate?(false)
    }

    private func show(_ next: Location, selecting: URL? = nil) {
        isSelecting = false
        if next != location { AudioPlayer.shared.stop(in: actions.window) }
        if next != location { watch(next.folder) }
        location = next
        shared.updateWatching()
        searchText = ""
        scope = .everywhere
        selectAfterLoad = selecting
        onMove?()
        reload(reset: true)
    }

    // MARK: Search

    func search(_ text: String, in newScope: Scope? = nil) {
        let wasSearching = isSearching
        searchText = text
        if let newScope { scope = newScope }
        guard isSearching || wasSearching else { return }
        reload(reset: true)
    }

    // MARK: Loading

    /// - Parameter reset: the list is about to show something else. This holds until a load is done, also when another one takes over.
    func reload(reset: Bool = false) {
        if reset { isResetDue = true }
        loading?.cancel()
        if isSearching { return runSearch() }
        switch location {
        case .home: finish([], message: nil)
        case .splice:
            samples.load()
            finish([], message: nil)
        case .ableton:
            songs.load()
            finish([], message: nil)
        case .blender:
            blender.load()
            finish([], message: nil)
        case .office(let app):
            documents(app).load()
            finish([], message: nil)
        case .claude:
            projects.load()
            finish([], message: nil)
        case .recents:
            let empty = recents.isLoading ? "Loading…" : "No recent files"
            finish(recents.items, message: recents.items.isEmpty ? empty : nil)
        case .tag(let color):
            let index = index
            loading = Task {
                let items = await Task.detached {
                    index.coloredItems().filter { FileTag.read($0).contains { $0.colorIndex == color } }
                        .compactMap { FileItem(url: URL(fileURLWithPath: $0)) }
                }.value
                guard !Task.isCancelled else { return }
                let empty = status.isScanning ? "Indexing…" : "No items"
                finish(items, message: items.isEmpty ? empty : nil)
            }
        case .folder(let url):
            let hidden = showsHidden
            loading = Task {
                let result = await Task.detached { Result { try FileItem.contents(of: url, showHidden: hidden) } }.value
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let items): finish(items, message: items.isEmpty ? "Empty" : nil)
                case .failure(let error): finish([], message: error.localizedDescription)
                }
            }
        }
    }

    private func watch(_ folder: URL?) {
        folderWatcher?.stop()
        folderWatcher = folder.map { folder in
            FolderWatcher(folder.path) { [weak self] in Task { @MainActor in self?.refreshFolder() } }
        }
    }

    /// Reads the open folder again after a change. Changes that arrive meanwhile lead to one more read,
    /// so a folder that changes all the time still updates and never piles up work.
    private func refreshFolder() {
        guard isShown else { return isStale = true }
        guard case .folder(let url) = location, !isSearching else { return }
        guard refreshing.insert(url).inserted else { needsRefresh = true; return }
        let hidden = showsHidden
        Task {
            let items = await Task.detached { try? FileItem.contents(of: url, showHidden: hidden) }.value
            if location == .folder(url), !isSearching, hidden == showsHidden {
                if let items { finish(items, message: items.isEmpty ? "Empty" : nil) } else { reload() }
            }
            try? await Task.sleep(for: .milliseconds(100))
            refreshing.remove(url)
            if needsRefresh { needsRefresh = false; refreshFolder() }
        }
    }

    private func runSearch() {
        var query = SearchQuery(parsing: searchText)
        if scope == .currentFolder, query.folderPath == nil { query.folderPath = location.folder?.path }
        let index = index, uses = uses
        loading = Task {
            // A short pause keeps fast typing from starting a search per letter.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                let cancelled = Cancellation()
                return await withTaskCancellationHandler {
                    let results = index.search(query, usage: uses) { cancelled.isSet }
                    return (results, results.hits.map { FileItem($0) })
                } onCancel: { cancelled.set() }
            }
            let (results, items) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            searchTotal = results.total
            isApproximate = results.isApproximate
            finish(items, message: items.isEmpty ? (status.isScanning ? "Nothing yet, still indexing…" : "No results") : nil)
        }
    }

    private func finish(_ items: [FileItem], message: String?) {
        let reset = isResetDue
        isResetDue = false
        // Nothing new: leave the list alone, so scrolling and clicks are not disturbed.
        if !reset, !hasOwnPage, items == self.items, message == self.message { return }
        self.items = items
        self.message = message
        onUpdate?(reset)
        selectAfterLoad = nil
    }

    func foldersChanged(_ folders: Set<String>) {
        guard isShown else { return isStale = true }
        if isSearching {
            if items.contains(where: { folders.contains($0.url.deletingLastPathComponent().path) }) { reload() }
        } else if let folder = location.folder {
            // The watcher sees what happens in the open folder, but not that the folder itself is gone.
            if folders.contains(where: { folder.path.hasPrefix($0 + "/") }), access(folder.path, F_OK) != 0 { reload() }
        } else if case .tag = location, tagCheck == nil {
            // Files change all the time, and each look goes through the whole index.
            tagCheck = Task {
                try? await Task.sleep(for: .seconds(3))
                tagCheck = nil
                if !Task.isCancelled, case .tag = location, !isSearching { reload() }
            }
        }
    }

    // MARK: Often-used files

    private static let usesKey = "openCounts"
    private var uses: [String: Int] { defaults.dictionary(forKey: Self.usesKey) as? [String: Int] ?? [:] }

    private func recordUse(of url: URL) {
        var counts = uses
        counts[url.path, default: 0] += 1
        if counts.count > 300 { counts = Dictionary(uniqueKeysWithValues: counts.sorted { $0.value > $1.value }.prefix(200).map { ($0.key, $0.value) }) }
        defaults.set(counts, forKey: Self.usesKey)
    }
}

/// Lets running work notice from any thread that it is no longer needed.
final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
