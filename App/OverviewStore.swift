import Foundation
import FileCore

/// Reads something in the background while its page is open, and again when its folder changes.
@MainActor
final class OverviewStore<Item: Equatable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var isLoaded = false
    var onChange: (() -> Void)?
    private let folder: () -> URL?
    private let read: @Sendable () -> [Item]
    private var watcher: FolderWatcher?
    private var isLoading = false, needsLoad = false
    /// Some programs write more about a new file a moment later, so it is read once more after this time.
    private let settles: Duration?
    private var secondLook: Task<Void, Never>?

    init(watching folder: @escaping () -> URL?, settles: Duration? = nil, read: @escaping @Sendable () -> [Item]) {
        self.folder = folder
        self.settles = settles
        self.read = read
    }

    var isWatching = false {
        didSet {
            guard isWatching != oldValue, let folder = folder() else { return }
            watcher?.stop()
            watcher = !isWatching ? nil : FolderWatcher(folder.path, isRecursive: true, pollInterval: 30) { [weak self] in Task { @MainActor in self?.folderChanged() } }
        }
    }

    private func folderChanged() {
        load()
        guard let settles else { return }
        secondLook?.cancel()
        secondLook = Task { [weak self] in
            try? await Task.sleep(for: settles)
            if !Task.isCancelled { self?.load() }
        }
    }

    func load() {
        guard !isLoading else { return needsLoad = true }
        isLoading = true
        Task {
            let found = await Task.detached { [read] in read() }.value
            if found != items || !isLoaded { items = found; isLoaded = true; onChange?() }
            // A folder that keeps changing is not read without a pause. What happens meanwhile only asks for the same next read.
            if needsLoad { try? await Task.sleep(for: .seconds(1)) }
            isLoading = false
            if needsLoad { needsLoad = false; load() }
        }
    }
}

@MainActor
enum Overviews {
    nonisolated static var liveFolder: URL { Plugins.folder("ableton") }

    nonisolated static var blenderFolder: URL { Plugins.folder("blender") }

    static func blender() -> OverviewStore<BlenderItem> { OverviewStore(watching: { blenderFolder }) { BlenderLibrary.load(blenderFolder) } }
    static func samples() -> OverviewStore<Sample> {
        OverviewStore(watching: { SampleStore.packs }, settles: .seconds(3)) { SampleLibrary.load(packs: SampleStore.packs, accounts: SampleStore.accounts) }
    }
    /// What the songs say about themselves, kept until the next launch. The demo keeps nothing.
    nonisolated(unsafe) static var songCache: URL? = .cachesDirectory.appendingPathComponent((Bundle.main.bundleIdentifier ?? "Trove") + "/songs.plist")
    static func songs() -> OverviewStore<LiveSet> { OverviewStore(watching: { liveFolder }) { LiveSetLibrary.load(liveFolder, cache: songCache) } }
    static func documents(_ app: OfficeApp) -> OverviewStore<FileItem> {
        OverviewStore(watching: { Plugins.folder(app.rawValue) }) { OfficeLibrary.files(in: Plugins.folder(app.rawValue), for: app).compactMap { FileItem(url: $0) } }
    }
    static func projects() -> OverviewStore<ClaudeProject> {
        OverviewStore(watching: { nil }) {
            func place(_ path: String) -> URL { URL(fileURLWithPath: NSHomeDirectory() + "/" + path, isDirectory: true) }
            return ClaudeProjects.load(sessions: place("Library/Application Support/Claude/claude-code-sessions"), transcripts: place(".claude/projects"),
                                       programs: [place("Desktop"), URL(fileURLWithPath: "/Applications", isDirectory: true), place("Applications")])
        }
    }
}
