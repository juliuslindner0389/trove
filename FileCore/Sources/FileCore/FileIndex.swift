import Foundation

public struct IndexStatus: Sendable, Equatable {
    public var isScanning = false
    public var itemCount = 0
    public var unreadableFolders = 0
    public var lastScanSeconds: Double?
    public init() {}
}

/// A live index of every file name below `root`. Safe to use from any thread.
public final class FileIndex: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var root: String
        public var snapshotURL: URL?
        public var exclusions: Exclusions
        public init(root: String = "/", snapshotURL: URL? = nil, exclusions: Exclusions) {
            self.root = root; self.snapshotURL = snapshotURL; self.exclusions = exclusions
        }
    }

    /// Called with the folders whose contents changed.
    public var onChange: (@Sendable (Set<String>) -> Void)?
    public var onStatus: (@Sendable (IndexStatus) -> Void)?

    private let configuration: Configuration
    private let lock = ReadWriteLock()
    private let work = DispatchQueue(label: "FileIndex.work", qos: .utility)
    private let events = DispatchQueue(label: "FileIndex.events", qos: .utility)
    private var storage: IndexStorage
    private let stateLock = NSLock()
    private var guardedState = IndexStatus()
    /// Changes nobody has looked at yet, guarded like the state.
    private var waiting: (changes: [ChangeWatcher.Change], last: UInt64) = ([], 0)
    private var watcher: ChangeWatcher?
    private var ticker: DispatchSourceTimer?
    private var saveTimer: DispatchSourceTimer?
    /// Set for good when Trove quits. Changes are left for the next launch then.
    private let isStopping = Flag()
    // The rest is only touched on `work`, which is also the only one to change the storage, so it reads that without the lock.
    private let reader = DirectoryReader()
    private var eventID: UInt64 = 0
    private var hasUnsavedChanges = false
    private var published = IndexStatus()
    /// When the last full scan began.
    private var lastScan: DispatchTime?
    private(set) var isRescanPlanned = false
    /// Folders already read for the current batch of changes. All of them happened before, so once is enough.
    private var done = Set<String>()
    /// Huge cache folders that were read just now and are left alone for a while,
    /// and for those that changed since, the last event before that.
    private var resting = Set<String>()
    private var skipped: [String: UInt64] = [:]

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        storage = IndexStorage(rootPath: configuration.root)
    }

    deinit {
        saveTimer?.cancel()
        if let watcher { events.async { watcher.stop() } }
    }

    /// Loads the saved index, or scans if there is none, then follows changes.
    public func start() {
        work.async { [self] in
            guard !isStopping.isSet else { return }
            let history = ChangeWatcher.historyID(for: configuration.root)
            if let url = configuration.snapshotURL, let (saved, header) = IndexStorage.load(from: url),
               header.rootPath == configuration.root, header.historyID == history, !history.isEmpty,
               header.exclusions == configuration.exclusions.prefixes {
                lock.write { storage = saved }
                eventID = header.eventID
                watch(since: eventID)
                if header.needsScan { planRescan() }
                publish()
            } else {
                eventID = ChangeWatcher.currentEvent
                watch(since: eventID)
                rescan()
            }
            let timer = DispatchSource.makeTimerSource(queue: work)
            // The file is large and is also written on quitting. After a crash, macOS reports the changes since the last save.
            timer.schedule(deadline: .now() + 3 * 3600, repeating: 3 * 3600, leeway: .seconds(600))
            timer.setEventHandler { [weak self] in self?.saveNow() }
            timer.resume()
            saveTimer = timer
        }
    }

    /// Stops following changes. The index stays searchable.
    public func stop() {
        isStopping.set()
        work.sync {
            saveTimer?.cancel(); saveTimer = nil
            events.sync { watcher?.stop() }
            watcher = nil
        }
    }

    /// Reads everything once and returns when done. Used by tests and the benchmark.
    public func scanAndWait() { work.sync { rescan() } }

    /// Brings one folder up to date immediately.
    public func refresh(_ path: String) {
        work.sync {
            resting.remove(path)
            apply([.init(path: path, recursive: false)], last: eventID)
        }
    }

    /// Writes the index to disk before Trove quits, and does not follow changes any more.
    /// Waits only shortly, because the next launch can also catch up from an older file.
    public func save() {
        isStopping.set()
        guard !state.isScanning else { return }
        let last = DispatchWorkItem(qos: .userInitiated, flags: .enforceQoS) { [self] in saveNow() }
        work.async(execute: last)
        _ = last.wait(timeout: .now() + 3)
    }

    public var status: IndexStatus {
        var result = state
        result.itemCount = lock.read { storage.liveCount }
        return result
    }

    /// - Parameter usage: how often each path was opened; often-used files rank higher.
    public func search(_ query: SearchQuery, limit: Int = 500, usage: [String: Int] = [:],
                       isCancelled: @escaping @Sendable () -> Bool = { false }) -> SearchResults {
        if isCancelled() { return SearchResults() }
        var query = query
        // The disk ignores capitals and follows links, the index does not.
        if let path = query.folderPath, let real = realpath(path, nil) { query.folderPath = String(cString: real); free(real) }
        return lock.read {
            var opened: [Int32: Int] = [:]
            for (path, count) in usage { if let id = storage.node(at: path) { opened[id] = count } }
            return SearchEngine(storage: storage, query: query, limit: limit, usage: opened, isCancelled: isCancelled).run()
        }
    }

    /// Searches in the background, after a short pause that keeps fast typing from starting a search per letter.
    /// Ends early, with nothing, when the calling task is cancelled.
    public func find(_ query: SearchQuery, limit: Int = 500, usage: [String: Int] = [:]) async -> SearchResults {
        try? await Task.sleep(for: .milliseconds(30))
        let cancelled = Flag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { [self] in search(query, limit: limit, usage: usage) { cancelled.isSet } }.value
        } onCancel: { cancelled.set() }
    }

    private var state: IndexStatus {
        get { stateLock.withLock { guardedState } }
        set { stateLock.withLock { guardedState = newValue } }
    }

    /// Every item with a Finder color. The number only tells the color set last,
    /// so read the item's tags to learn all of them.
    public func coloredItems() -> [String] {
        lock.read {
            let view = IndexView(storage)
            return (0..<view.count).filter { view.flags[$0].label != 0 && !view.flags[$0].contains(.removed) }.map { storage.path(Int32($0)) }
        }
    }

    // MARK: Scanning (on `work`)

    private func rescan() {
        let started = Date(), upTo = ChangeWatcher.currentEvent
        lastScan = .now()
        let fresh = IndexStorage(rootPath: configuration.root)
        fresh.sharesNames(true)
        // On the first run, search works while the scan is still filling the index.
        let isFirst = lock.read { storage.count <= 1 }
        if isFirst { lock.write { storage = fresh } }
        state.isScanning = true
        startTicker(fresh)
        let freshLock = isFirst ? lock : ReadWriteLock()
        let scanner = Scanner(storage: fresh, lock: freshLock, exclusions: configuration.exclusions, start: [(0, configuration.root)])
        state.unreadableFolders = isFirst ? scanner.run() : scanner.run(threads: 2)
        eventID = max(eventID, upTo)
        freshLock.write { fresh.sharesNames(false) }
        events.sync { ticker?.cancel() } // none of its reports may come after the last one below
        ticker = nil
        if !isFirst { lock.write { storage = fresh } }
        state.isScanning = false
        state.lastScanSeconds = Date().timeIntervalSince(started)
        hasUnsavedChanges = true
        saveNow()
        publish()
    }

    private func startTicker(_ fresh: IndexStorage) {
        let snapshot = state, timer = DispatchSource.makeTimerSource(queue: events)
        timer.schedule(deadline: .now(), repeating: 0.25)
        timer.setEventHandler { [weak self] in
            var status = snapshot
            status.itemCount = fresh.count
            self?.onStatus?(status)
        }
        timer.resume()
        ticker = timer
    }

    private func publish() {
        state.itemCount = storage.liveCount
        let now = state
        guard now != published else { return }
        published = now
        onStatus?(now)
    }

    private func saveNow() {
        guard hasUnsavedChanges, let url = configuration.snapshotURL else { return }
        if storage.removedCount > storage.count / 8 {
            let compact = storage.compacted()
            lock.write { storage = compact }
        }
        do {
            try storage.save(to: url, eventID: skipped.values.min() ?? eventID, historyID: ChangeWatcher.historyID(for: configuration.root),
                             needsScan: isRescanPlanned, exclusions: configuration.exclusions)
            hasUnsavedChanges = false
            // From here on the file takes the place of the memory.
            if !isStopping.isSet, let (mapped, _) = IndexStorage.load(from: url) { lock.write { storage = mapped } }
        } catch { NSLog("Could not save the file index: \(error.localizedDescription)") }
    }

    // MARK: Live updates (on `work`)

    private func watch(since event: UInt64) {
        watcher = ChangeWatcher(root: configuration.root, since: event, latency: 3, queue: events) { [weak self] changes, last in
            self?.collect(changes, last: last)
        }
    }

    /// While many files change, macOS sends hundreds of small batches a second. Taken together, each folder is read only once.
    private func collect(_ changes: [ChangeWatcher.Change], last: UInt64) {
        let isFirst = stateLock.withLock {
            defer { waiting.changes += changes; waiting.last = max(waiting.last, last) }
            return waiting.changes.isEmpty
        }
        guard isFirst else { return }
        work.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let (changes, last) = stateLock.withLock { defer { self.waiting = ([], 0) }; return self.waiting }
            apply(changes, last: last)
        }
    }

    func apply(_ changes: [ChangeWatcher.Change], last: UInt64) {
        DirectoryReader.setDownloads(false)
        defer { DirectoryReader.setDownloads(true) }
        done = []
        var seen = Set<String>()
        for change in changes where !configuration.exclusions.contains(change.path) {
            // macOS lost track of what changed. It says so again and again while the disk is busy,
            // and a scan that began after that has seen it all.
            if change.recursive, IndexStorage.relative(configuration.root, to: change.path) != nil {
                if lastScan.map({ change.arrival > $0 }) ?? true { planRescan() }
                continue
            }
            guard seen.insert(change.path).inserted || change.recursive else { continue }
            if isStopping.isSet { return } // the next launch hears of all this again
            update(change.path, recursive: change.recursive)
        }
        eventID = max(eventID, last)
        if !seen.isEmpty {
            hasUnsavedChanges = true
            publish()
            onChange?(seen)
        }
    }

    /// Reads everything again a little later, and at most once an hour, because that is a lot of work.
    private func planRescan() {
        guard !isRescanPlanned else { return }
        isRescanPlanned = true
        hasUnsavedChanges = true
        let soon = DispatchTime.now() + 60
        work.asyncAfter(deadline: max(soon, lastScan.map { $0 + 3600 } ?? soon)) { [weak self] in
            guard let self, !isStopping.isSet else { return }
            isRescanPlanned = false
            rescan()
        }
    }

    /// Looks at a huge cache folder again if it changed while it was left alone.
    private func wake(_ path: String) {
        resting.remove(path)
        guard let event = skipped.removeValue(forKey: path) else { return }
        apply([.init(path: path, recursive: false)], last: eventID)
        if isStopping.isSet { skipped[path] = event } // it may not have been read any more
    }

    /// Compares a folder on disk with the index and applies the difference.
    private func update(_ requested: String, recursive: Bool) {
        // A folder the index does not know yet is picked up through its nearest known parent.
        var path = requested, known = storage.node(at: path)
        func up() -> String { (path as NSString).deletingLastPathComponent }
        while known == nil {
            guard path.count > configuration.root.count else { return }
            path = up()
            known = storage.node(at: path)
        }
        guard let folder = known, !configuration.exclusions.contains(path) else { return }
        // The contents of other volumes are left out, but their folder may have come or gone.
        if folder > 0, DirectoryReader.isMountPoint(path) { return update(up(), recursive: false) }
        let recursive = recursive && path == requested
        guard recursive || !resting.contains(path) else { skipped[path] = skipped[path] ?? eventID; return }
        guard done.insert(recursive ? path + "/" : path).inserted else { return }

        var listing = DirectoryListing()
        let status = reader.read(path, into: &listing)
        if status == ENOENT || status == ENOTDIR {
            if folder > 0 { update(up(), recursive: false) }
            return
        }
        guard status == 0 else { return }
        if listing.items.count > 2000, storage.tier[Int(folder)] == .noise {
            resting.insert(path)
            work.asyncAfter(deadline: .now() + 30) { [weak self] in self?.wake(path) }
        }

        // Searches only have to wait when something is different.
        var old: [NameKey: Int32] = [:], gone = Set<Int32>()
        for child in storage.children(of: folder) { old[NameKey(bytes: storage.nameBytes(child))] = child }
        var changed: [(Int32, DirectoryListing.Item)] = [], new: [DirectoryListing.Item] = []
        listing.text.withUnsafeBufferPointer { text in
            for item in listing.items {
                let id = old.removeValue(forKey: NameKey(bytes: UnsafeBufferPointer(rebasing: text[item.name])))
                if let id, storage.isSame(id, as: item), !recursive || !item.hasContents {
                    if !storage.isUnchanged(id, from: item) { changed.append((id, item)) }
                } else {
                    if let id { gone.insert(id) }
                    new.append(item)
                }
            }
        }
        gone.formUnion(old.values)
        let date = UInt32(clamping: listing.modified)
        guard !changed.isEmpty || !new.isEmpty || !gone.isEmpty || storage.modified[Int(folder)] != date else { return }

        let prefix = path == "/" ? "/" : path + "/"
        var added: [(Int32, String)] = []
        lock.write {
            storage.modified[Int(folder)] = date
            for (id, item) in changed { storage.set(id, size: item.size, modified: item.modified, flags: item.flags) }
            storage.remove(gone, from: folder)
            for item in new {
                let id = storage.append(item, of: listing, parent: folder)
                if item.hasContents { added.append((id, prefix + listing.name(item))) }
            }
        }
        _ = Scanner(storage: storage, lock: lock, exclusions: configuration.exclusions, start: added).run(threads: 1)
    }
}
