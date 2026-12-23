import Foundation
import FileCore

/// What all windows have in common: the index, the recent files, the plugins' libraries and the sync. There is only one of each.
@MainActor
final class SharedFiles {
    let index: FileIndex
    let recents: Recents
    let samples = Overviews.samples()
    let songs = Overviews.songs(), projects = Overviews.projects(), blender = Overviews.blender()
    let office = Dictionary(uniqueKeysWithValues: OfficeApp.allCases.map { ($0, Overviews.documents($0)) })
    let defaults: UserDefaults
    /// The folder kept the same on a network drive.
    private(set) var sync: SyncController?
    private(set) var status = IndexStatus()
    /// Where the sync set up in the Plugins pane keeps its notes; without it there is none.
    private let syncSupport: URL?
    private var browsers: [Browser] = []

    init(index: FileIndex, recents: Recents, defaults: UserDefaults, sync: SyncController?, syncSupport: URL?) {
        self.index = index
        self.recents = recents
        self.defaults = defaults
        self.sync = sync
        self.syncSupport = syncSupport
    }

    /// Everything starts with the first window.
    func add(_ browser: Browser) {
        browsers.append(browser)
        guard browsers.count == 1 else { return }
        sync?.onChange = { [weak self] in self?.syncChanged() }
        sync?.start()
        updateSync()
        samples.onChange = { [weak self] in self?.browsers.forEach { $0.libraryChanged(.splice) } }
        songs.onChange = { [weak self] in self?.browsers.forEach { $0.libraryChanged(.ableton) } }
        projects.onChange = { [weak self] in self?.browsers.forEach { $0.libraryChanged(.claude) } }
        blender.onChange = { [weak self] in self?.browsers.forEach { $0.libraryChanged(.blender) } }
        for (app, documents) in office { documents.onChange = { [weak self] in self?.browsers.forEach { $0.libraryChanged(.office(app)) } } }
        loadPlugins() // ready before their pages are opened
        NotificationCenter.default.addObserver(self, selector: #selector(pluginsChanged), name: Plugins.changed, object: nil)
        refreshDrive()
        recents.onChange = { [weak self] in self?.browsers.forEach { $0.recentsChanged() } }
        recents.start()
        index.onStatus = { [weak self] status in
            Task { @MainActor in
                guard let self, status != self.status else { return }
                let finished = self.status.isScanning && !status.isScanning
                self.status = status
                self.browsers.forEach { $0.statusChanged(finished: finished) }
            }
        }
        index.onChange = { [weak self] folders in
            Task { @MainActor in self?.browsers.forEach { $0.foldersChanged(folders) } }
        }
        index.start()
    }
    func remove(_ browser: Browser) {
        browsers.removeAll { $0 === browser }
        updateWatching()
    }

    /// Reads Google Drive's list once for all windows.
    func refreshDrive() {
        Task { if await GoogleDrive.refresh() { browsers.forEach { $0.onUpdate?(false); $0.onSidebar?() } } }
    }

    private func syncChanged() { browsers.forEach { $0.statusChanged(finished: false) } }

    // MARK: Plugins

    private func loadPlugins() {
        if Plugins.isInstalled("splice") { samples.load() }
        if Plugins.isInstalled("ableton") { songs.load() }
        if Plugins.isInstalled("claude") { projects.load() }
        if Plugins.isInstalled("blender") { blender.load() }
        for (app, documents) in office where Plugins.isInstalled(app.rawValue) { documents.load() }
    }

    /// A library's folder is watched as long as its page can be seen in any window.
    func updateWatching() {
        let pages = browsers.filter(\.isShown).map(\.location)
        samples.isWatching = pages.contains(.splice)
        songs.isWatching = pages.contains(.ableton)
        blender.isWatching = pages.contains(.blender)
        for (app, documents) in office { documents.isWatching = pages.contains(.office(app)) }
    }

    @objc private func pluginsChanged() {
        loadPlugins()
        updateSync()
        browsers.forEach { $0.pluginsChanged() }
        // The watched folder may be another one now.
        samples.isWatching = false; songs.isWatching = false; blender.isWatching = false
        office.values.forEach { $0.isWatching = false }
        updateWatching()
    }

    /// Follows the settings of the Plugins pane; does nothing when they are the same as before.
    func updateSync() {
        guard let syncSupport else { return }
        let plugin = Plugins.installed.first(where: \.canSync), drive = Plugins.syncDrive, folder = plugin?.folder
        guard sync?.folder != folder || sync?.driveName != drive else { return }
        sync?.stop()
        sync = nil
        guard let folder, let drive else { return }
        sync = SyncController(folder: folder, driveName: drive, support: syncSupport)
        sync?.onChange = { [weak self] in self?.syncChanged() }
        sync?.start()
    }
}
