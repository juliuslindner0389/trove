import AppKit

/// A panel on the Home tab: a disk or a folder.
struct Place: Equatable {
    let url: URL
    let name: String
    let detail: String
    /// How full a disk is, from 0 to 1.
    var used: Double?
    var isDisk = false
    var isAvailable = true
    var tags: [FileTag] = []
    var isInGoogleDrive = false
}

/// Finds the connected disks and remembers the folders the user added to Home and to the sidebar.
@MainActor
final class Places {
    enum List: String { case home = "homeFolders", favorites = "sidebarFolders" }
    private let defaults: UserDefaults
    /// Sent with the sender as its object, so other windows can follow.
    static let changed = Notification.Name("PlacesChanged")
    func tellOthers() { NotificationCenter.default.post(name: Self.changed, object: self) }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func folders(in list: List) -> [String] {
        if let saved = defaults.stringArray(forKey: list.rawValue) { return saved }
        let home = NSHomeDirectory()
        return list == .home ? [home, home + "/Desktop", "/Applications"] : []
    }

    func add(_ urls: [URL], to list: List) {
        var folders = folders(in: list)
        for path in urls.map(\.standardizedFileURL.path) where !folders.contains(path) { folders.append(path) }
        defaults.set(folders, forKey: list.rawValue)
        tellOthers()
    }

    /// The order chosen for a part of the sidebar. Entries it does not know yet follow in their usual order.
    func ordered<T>(_ entries: [T], in part: String, by key: (T) -> String) -> [T] {
        let saved = defaults.stringArray(forKey: "sidebarOrder." + part) ?? []
        let known = saved.compactMap { wanted in entries.first { key($0) == wanted } }
        return known + entries.filter { !saved.contains(key($0)) }
    }
    func saveOrder(_ keys: [String], in part: String) { defaults.set(keys, forKey: "sidebarOrder." + part); tellOthers() }

    /// Asks for folders and adds them to the list.
    func choose(for list: List, in window: NSWindow, then done: @escaping () -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = list == .home ? "Choose folders to show on Home" : "Choose folders to show in the sidebar"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            self?.add(panel.urls, to: list)
            done()
        }
    }

    func remove(_ url: URL, from list: List) {
        defaults.set(folders(in: list).filter { $0 != url.path }, forKey: list.rawValue)
        tellOthers()
    }

    /// The look that is running, and the one that waits for it.
    private var looks: [Task<[Place], Never>] = []

    /// Runs in the background, because a network drive that went offline can take long to answer.
    /// Looks take turns, so such a drive never holds up more than one thread, however often this is called.
    func load() async -> [Place] {
        if looks.count < 2 {
            let last = looks.last
            looks.append(Task {
                _ = await last?.value
                defer { looks.removeFirst() }
                let folders = folders(in: .home), drive = GoogleDrive.folders
                return await Task.detached {
                    Self.disks() + folders.map { path in
                        var place = Self.folder(path)
                        place.isInGoogleDrive = drive.contains(path) || GoogleDrive.inside(path) != nil
                        return place
                    }
                }.value
            })
        }
        return await looks[looks.count - 1].value
    }

    private nonisolated static func disks() -> [Place] {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            let total = Int64(values?.volumeTotalCapacity ?? 0)
            // The first figure counts space macOS can free up, but only exists for some disks.
            var free = values?.volumeAvailableCapacityForImportantUsage ?? 0
            if free <= 0 { free = Int64(values?.volumeAvailableCapacity ?? 0) }
            let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return Place(url: url, name: values?.volumeLocalizedName ?? url.lastPathComponent,
                         detail: total > 0 ? "\(size(free)) free of \(size(total))" : "Disk",
                         used: total > 0 ? 1 - Double(free) / Double(total) : nil, isDisk: true)
        }
    }

    private nonisolated static func folder(_ path: String) -> Place {
        let exists = FileManager.default.fileExists(atPath: path)
        return Place(url: URL(fileURLWithPath: path, isDirectory: true), name: GoogleDrive.name(of: path),
                     detail: exists ? GoogleDrive.readable(path) : "Not available",
                     isAvailable: exists, tags: FileTag.read(path))
    }
}
