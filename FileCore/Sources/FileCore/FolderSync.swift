import CryptoKit
import Foundation

/// Keeps a folder on this Mac and one on a network drive the same.
///
/// The newest version of a file wins and the replaced one is moved to a backup folder on its own side.
/// A file that disappeared on one side is only reported; it is deleted or brought back when the user says so.
public struct FolderSync: Sendable {
    /// What a file looked like, to notice changes without reading it.
    struct Stamp: Codable, Equatable {
        var isFolder: Bool
        var size: Int64
        /// Milliseconds since 1970.
        var modified: Int64
    }
    struct Pair: Codable, Equatable { var local: Stamp, remote: Stamp }

    public enum Side: Sendable { case local, remote }

    /// What to do with items that are gone on one side.
    public enum Decision: Sendable { case delete, bringBack }

    /// An item that could not be synced, and what both sides looked like then.
    public struct Attempt: Sendable, Equatable {
        let local: Stamp?, remote: Stamp?
        let date: Date, reason: String
    }

    public struct Report: Sendable, Equatable {
        public var uploaded: [String] = []
        public var downloaded: [String] = []
        /// Replaced or deleted files that were moved to the backups.
        public var backedUp: [String] = []
        /// Deleted on this Mac but still on the drive.
        public var goneHere: [String] = []
        /// Deleted on the drive but still on this Mac.
        public var goneThere: [String] = []
        public var failures: [FileTransfer.Failure] = []
        /// The failures that would only happen again, by path.
        public var attempts: [String: Attempt] = [:]
        public init() {}
    }

    public enum Problem: LocalizedError, Equatable {
        case notConnected, folderMissing(String), unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .notConnected: "The drive is not connected."
            case .folderMissing(let path): "The folder \(path) is missing."
            case .unreadable(let path): "\(path) could not be read."
            }
        }
    }

    let local: URL, remote: URL
    /// Remembers both sides after each sync; this is how a deleted file is told apart from a new one.
    let stateFile: URL
    /// Notes from before their name told folders of the same name apart.
    let oldStateFile: URL?
    /// On the same volume as their side, so making a backup is instant.
    let localBackups: URL, remoteBackups: URL
    let isConnected: @Sendable () -> Bool
    var backupLimit: Int64 = 5_000_000_000
    var backupDays = 30.0
    /// How long a failed item waits when nothing about it changed, in seconds.
    var retryDelay = 600.0
    /// How old an unfinished copy must be to count as left behind, in seconds.
    var leftoverAge = 86400.0

    public init(local: URL, remote: URL, stateFile: URL, oldStateFile: URL? = nil, localBackups: URL, remoteBackups: URL, isConnected: @escaping @Sendable () -> Bool) {
        (self.local, self.remote, self.stateFile, self.oldStateFile) = (local, remote, stateFile, oldStateFile)
        (self.localBackups, self.remoteBackups, self.isConnected) = (localBackups, remoteBackups, isConnected)
    }

    /// The name of the notes for a folder and a drive. It holds the whole path, because another folder may have the same name.
    public static func stateName(_ folder: URL, drive: String) -> String {
        let name = (drive + "-" + folder.standardizedFileURL.path).replacingOccurrences(of: "/", with: ":")
        // The disk allows 255 bytes.
        return (name.utf8.count <= 240 ? name : SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()) + ".json"
    }

    // MARK: Running

    /// - Parameter decisions: answers for items reported as gone, by path; an answer covers everything inside a folder.
    /// - Parameter attempts: what the last run could not do. It is left alone for a while unless it changed, instead of being transferred in full again.
    /// - Parameter progress: called with the name of each file about to be copied.
    public func run(decisions: [String: Decision] = [:], attempts: [String: Attempt] = [:], progress: (String) -> Void = { _ in }) throws -> Report {
        try checkConnection()
        let (here, linksHere) = try scan(local)
        var (there, linksThere) = try scan(remote)
        // A drive that vanished during the scan must not look like an empty folder.
        try checkConnection()

        var state = loadState(for: here)
        let saved = state
        var report = Report()
        let session = Self.sessionName(Date())
        defer { if state != saved { saveState(state) } }
        respell(&there, &linksThere, &state, as: here, linksHere)
        let links = linksHere.union(linksThere)

        func decision(for path: String) -> Decision? {
            var path = path
            while !path.isEmpty {
                if let answer = decisions[path] { return answer }
                path = (path as NSString).deletingLastPathComponent
            }
            return nil
        }
        /// Copies the item at `path` from `side` to the other one, or creates the folder there.
        func send(_ path: String, from side: Side, _ stamp: Stamp, replacing old: Stamp?) throws {
            var arrived = stamp
            if stamp.isFolder {
                try FileManager.default.createDirectory(at: root(side.other).appendingPathComponent(path), withIntermediateDirectories: true)
            } else {
                progress(path)
                let copy = try copy(path, from: side, expecting: stamp, replacing: old, session: session)
                arrived = copy.stamp
                if copy.backedUp { report.backedUp.append(path) }
                if side == .local { report.uploaded.append(path) } else { report.downloaded.append(path) }
            }
            // Not what is there by now: somebody may have saved again since, and that has to count as a change.
            state[path] = side == .local ? Pair(local: stamp, remote: arrived) : Pair(local: arrived, remote: stamp)
        }

        var emptied: [(String, Side)] = []
        for path in Set(here.keys).union(there.keys).sorted() {
            let a = here[path], b = there[path], known = state[path]
            // What a link points to is somebody else's; writing through it would put files outside the folder.
            if !links.isEmpty, sequence(first: path, next: Self.parent).contains(where: links.contains) { continue }
            if let last = attempts[path], last.local == a, last.remote == b, decision(for: path) == nil, (0..<retryDelay).contains(Date().timeIntervalSince(last.date)) {
                report.attempts[path] = last
                report.failures.append(.init(name: path, reason: last.reason))
                continue
            }
            do {
                try checkConnection()
                switch (a, b) {
                case (let a?, let b?):
                    if a.isFolder != b.isFolder { throw Failed("It is a folder on one side and a file on the other.") }
                    if a.isFolder || known == Pair(local: a, remote: b) { state[path] = Pair(local: a, remote: b); continue }
                    if a.size == b.size, try hasSameContents(path) { state[path] = Pair(local: a, remote: b); continue }
                    let winner: Side = if known?.remote == b { .local } else if known?.local == a { .remote } else { a.modified >= b.modified ? .local : .remote }
                    try send(path, from: winner, winner == .local ? a : b, replacing: winner == .local ? b : a)
                case (let only?, nil), (nil, let only?):
                    let side: Side = a != nil ? .local : .remote
                    let last = side == .local ? known?.local : known?.remote
                    let isUnchanged = last.map { $0.isFolder && only.isFolder || $0 == only } ?? false
                    if !isUnchanged { try send(path, from: side, only, replacing: nil); continue } // new, or edited after it was deleted elsewhere
                    switch decision(for: path) {
                    case .bringBack: try send(path, from: side, only, replacing: nil)
                    case .delete where only.isFolder: emptied.append((path, side))
                    case .delete:
                        guard stamp(path, side) == only else { throw Failed("It changed just now.") }
                        try backUp(path, side, session: session)
                        report.backedUp.append(path)
                        state[path] = nil
                    case nil: if side == .local { report.goneThere.append(path) } else { report.goneHere.append(path) }
                    }
                case (nil, nil): break
                }
            } catch Problem.notConnected { throw Problem.notConnected }
            catch {
                report.failures.append(.init(name: path, reason: error.localizedDescription))
                // An answer counts once, so its item has to come up again.
                if decision(for: path) == nil { report.attempts[path] = Attempt(local: a, remote: b, date: Date(), reason: error.localizedDescription) }
            }
        }
        // Folders last and deepest first; one that still holds something stays.
        for (path, side) in emptied.reversed() {
            let folder = root(side).appendingPathComponent(path)
            if let rest = try? FileManager.default.contentsOfDirectory(atPath: folder.path), rest.allSatisfy(Self.isIgnored) {
                _ = try? backUp(path, side, session: session)
            }
            if stamp(path, side) == nil { state[path] = nil }
        }
        for path in state.keys where here[path] == nil && there[path] == nil { state[path] = nil }
        report.goneHere = Self.outermost(report.goneHere)
        report.goneThere = Self.outermost(report.goneThere)
        if !report.backedUp.isEmpty { prune(localBackups); prune(remoteBackups) }
        return report
    }

    // MARK: Files

    private struct Failed: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private func root(_ side: Side) -> URL { side == .local ? local : remote }

    private func checkConnection() throws {
        guard isConnected() else { throw Problem.notConnected }
    }

    /// System clutter and caches that programs make again by themselves.
    static func isIgnored(_ name: String) -> Bool {
        name.hasPrefix("._") || name.hasSuffix(".trove-partial") || name.hasSuffix(".trove-moved") || name.hasSuffix(".pyc")
            || [".DS_Store", ".localized", "Icon\r", "Thumbs.db", "desktop.ini", "__pycache__", ".Trashes", ".fseventsd", ".Spotlight-V100", "$RECYCLE.BIN"].contains(name)
    }

    private static func parent(_ path: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }

    /// Everything inside the folder by relative path, and the links in it, which are not synced. Fails as a whole if any part can't be read.
    private func scan(_ root: URL) throws -> (items: [String: Stamp], links: Set<String>) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
            try checkConnection()
            throw Problem.folderMissing(root.path)
        }
        var found: [String: Stamp] = [:], links = Set<String>()
        var folders = [""]
        while let folder = folders.popLast() {
            let url = folder.isEmpty ? root : root.appendingPathComponent(folder)
            let items: [URL]
            do { items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(Self.keys)) }
            catch { try checkConnection(); throw Problem.unreadable(url.path) }
            for item in items {
                removeLeftover(item)
                if Self.isIgnored(item.lastPathComponent) { continue }
                let name = item.lastPathComponent.precomposedStringWithCanonicalMapping
                guard let values = try? item.resourceValues(forKeys: Self.keys) else { throw Problem.unreadable(item.path) }
                let path = folder.isEmpty ? name : folder + "/" + name
                if values.isSymbolicLink == true { links.insert(path); continue }
                found[path] = Self.stamp(values)
                if values.isDirectory == true { folders.append(path) }
            }
        }
        return (found, links)
    }

    /// Erases an unfinished copy that was left behind by a crash or a lost connection.
    private func removeLeftover(_ item: URL) {
        let ending = ".trove-partial", name = item.lastPathComponent
        var info = stat()
        guard name.hasPrefix("."), name.hasSuffix(ending), UUID(uuidString: String(name.dropFirst().dropLast(ending.count))) != nil, lstat(item.path, &info) == 0 else { return }
        // A copy takes over the date of its source, but not the one of the last change to the file itself.
        guard Date().timeIntervalSince1970 - Double(max(info.st_ctimespec.tv_sec, info.st_birthtimespec.tv_sec)) > leftoverAge else { return }
        try? FileManager.default.removeItem(at: item)
    }

    /// Items whose names differ only in capitals are the same to both disks, so the drive and the notes take on the spelling used on this Mac.
    private func respell(_ there: inout [String: Stamp], _ linksThere: inout Set<String>, _ state: inout [String: Pair], as here: [String: Stamp], _ linksHere: Set<String>) {
        var spelling = Dictionary((Array(here.keys) + linksHere).map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        func spelled(_ path: String) -> String {
            if here[path] != nil { return path }
            if let known = spelling[path.lowercased()] { return known }
            let name = Self.parent(path).map { spelled($0) + "/" + (path as NSString).lastPathComponent } ?? path
            spelling[path.lowercased()] = name
            return name
        }
        func respelled<V>(_ items: [String: V]) -> [String: V] {
            Dictionary(items.map { path, value in
                let name = spelled(path)
                return (items[name] == nil ? name : path, value)
            }, uniquingKeysWith: { a, _ in a })
        }
        // A drive that does tell capitals apart doesn't find the other spelling.
        if let other = there.keys.first(where: { there[spelled($0)] == nil }), stamp(spelled(other), .remote) == nil { return }
        there = respelled(there)
        linksThere = Set(linksThere.map(spelled))
        state = respelled(state)
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    private static func stamp(_ values: URLResourceValues) -> Stamp {
        let isFolder = values.isDirectory == true
        return Stamp(isFolder: isFolder, size: isFolder ? 0 : Int64(values.fileSize ?? 0),
                     modified: isFolder ? 0 : Int64(((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000).rounded()))
    }

    private func stamp(_ path: String, _ side: Side) -> Stamp? {
        // A new URL each time, because URLs remember old values.
        (try? URL(fileURLWithPath: root(side).path + "/" + path).resourceValues(forKeys: Self.keys)).map(Self.stamp)
    }

    private func hasSameContents(_ path: String) throws -> Bool {
        let a = try FileHandle(forReadingFrom: local.appendingPathComponent(path)), b = try FileHandle(forReadingFrom: remote.appendingPathComponent(path))
        defer { try? a.close(); try? b.close() }
        while true {
            let (one, two) = try autoreleasepool { (try a.read(upToCount: 1 << 20) ?? Data(), try b.read(upToCount: 1 << 20) ?? Data()) }
            if one != two { return false }
            if one.isEmpty { return true }
        }
    }

    /// Copies under a temporary name and only swaps it in when it is complete and neither side changed meanwhile.
    /// Returns whether an older version went to the backups, and what the copy looks like on its side.
    private func copy(_ path: String, from side: Side, expecting source: Stamp, replacing old: Stamp?, session: String) throws -> (backedUp: Bool, stamp: Stamp) {
        let from = root(side).appendingPathComponent(path), to = root(side.other).appendingPathComponent(path)
        let folder = to.deletingLastPathComponent()
        func checkOther() throws {
            guard stamp(path, side.other) == old else { throw Failed("The other version changed just now. Trove will try again.") }
        }
        try checkOther()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(".\(UUID().uuidString).trove-partial")
        defer { unlink(partial.path) }
        // Only the contents: Mac extras such as download marks would litter a Windows drive.
        guard copyfile(from.path, partial.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw Failed(String(cString: strerror(errno))) }
        var info = stat()
        guard lstat(from.path, &info) == 0 else { throw Failed("It disappeared while it was being copied.") }
        var times = [info.st_mtimespec, info.st_mtimespec]
        guard utimensat(AT_FDCWD, partial.path, &times, 0) == 0 else { throw Failed(String(cString: strerror(errno))) }
        var copied = stat()
        guard lstat(partial.path, &copied) == 0, copied.st_size == source.size, stamp(path, side) == source else { throw Failed("It changed while it was being copied. Trove will try again.") }
        try checkOther()

        var backup: URL?
        if old != nil {
            var before = stat()
            if side == .remote, lstat(to.path, &before) == 0 {
                chmod(partial.path, before.st_mode & 0o777)
                // Finder tags and other marks stay with the file.
                copyfile(to.path, partial.path, nil, copyfile_flags_t(COPYFILE_XATTR))
            }
            backup = try backUp(path, side.other, session: session)
        }
        let copy = try Self.stamp(partial.resourceValues(forKeys: Self.keys))
        // Fails instead of overwriting if something appeared at the last moment.
        do { try FileManager.default.moveItem(at: partial, to: to) }
        catch {
            if let backup { try? FileManager.default.moveItem(at: backup, to: to) }
            throw error
        }
        return (backup != nil, copy)
    }

    // MARK: Backups

    @discardableResult
    private func backUp(_ path: String, _ side: Side, session: String) throws -> URL {
        var target = (side == .local ? localBackups : remoteBackups).appendingPathComponent(session).appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: target.path) { target = target.appendingPathExtension(UUID().uuidString) }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root(side).appendingPathComponent(path), to: target)
        return target
    }

    private static let sessionFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format
    }()
    static func sessionName(_ date: Date) -> String { sessionFormat.string(from: date) }

    /// Removes old backup sets: after 30 days, or the oldest ones when they take too much room. The newest set always stays.
    private func prune(_ backups: URL) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).filter { Self.sessionFormat.date(from: $0) != nil }.sorted(by: >)
        var total: Int64 = 0
        for (i, name) in names.enumerated() {
            let set = backups.appendingPathComponent(name)
            let age = Self.sessionFormat.date(from: name).map { Date().timeIntervalSince($0) } ?? 0
            // Only what the newer sets take up counts, so one large set isn't lost to the next small one.
            if i > 0, age > backupDays * 86400 || total > backupLimit { try? FileManager.default.removeItem(at: set); continue }
            for case let file as URL in FileManager.default.enumerator(at: set, includingPropertiesForKeys: [.fileSizeKey]) ?? .init() {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
    }

    // MARK: Memory

    private func loadState(for here: [String: Stamp]) -> [String: Pair] {
        func read(_ file: URL) -> [String: Pair]? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Pair].self, from: $0) } }
        // Without it everything counts as new, which can bring files back but never removes any.
        guard let oldStateFile, !FileManager.default.fileExists(atPath: stateFile.path) else { return read(stateFile) ?? [:] }
        // Old notes may be those of another folder with the same name; then none of the files is as they say.
        guard let old = read(oldStateFile), old.contains(where: { !$1.local.isFolder && here[$0] == $1.local }) else { return [:] }
        try? FileManager.default.moveItem(at: oldStateFile, to: stateFile)
        return old
    }

    private func saveState(_ state: [String: Pair]) {
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// "a", "a/b" and "c" become "a" and "c".
    private static func outermost(_ paths: [String]) -> [String] {
        let all = Set(paths)
        return paths.filter { path in
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty { if all.contains(parent) { return false }; parent = (parent as NSString).deletingLastPathComponent }
            return true
        }
    }
}

extension FolderSync.Side { var other: Self { self == .local ? .remote : .local } }

/// Finds connected network drives without waiting for one that stopped answering.
public enum NetworkDrive {
    /// Where the shared folder with this name is connected, if it is.
    public static func mountPoint(ofShare name: String) -> String? { connected().first { $0.share == name }?.place }
    /// The names of all shared folders connected right now.
    public static func shares() -> [String] { connected().map(\.share) }

    private static func connected() -> [(share: String, place: String)] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var drives = Array(repeating: statfs(), count: Int(count) + 4)
        let found = getfsstat(&drives, Int32(drives.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return drives.prefix(Int(max(0, found))).compactMap { drive in
            var drive = drive
            func text<T>(_ field: inout T) -> String { withUnsafeBytes(of: &field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
            guard text(&drive.f_fstypename) == "smbfs" else { return nil }
            let source = text(&drive.f_mntfromname).removingPercentEncoding ?? ""
            return ((source as NSString).lastPathComponent, text(&drive.f_mntonname))
        }
    }
}
