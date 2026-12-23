import Foundation

/// Which folders are never read.
public struct Exclusions: Sendable {
    public var prefixes: [String]

    /// - Parameter fullAccess: without Full Disk Access, private folders are left out,
    ///   because reading them would trigger one permission dialog after another.
    public static func standard(fullAccess: Bool, home: String = NSHomeDirectory()) -> Exclusions {
        var prefixes = ["/System/Volumes", "/Volumes", "/dev", "/net", "/home", "/.vol", "/.nofollow", "/.resolve"]
        if !fullAccess { prefixes += ["Library", "Pictures", "Music", "Movies"].map { home + "/" + $0 } }
        return Exclusions(prefixes: prefixes)
    }

    public init(prefixes: [String]) { self.prefixes = prefixes }

    func contains(_ path: String) -> Bool {
        prefixes.contains { path.hasPrefix($0) && (path.utf8.count == $0.utf8.count || path.utf8[path.utf8.index(path.startIndex, offsetBy: $0.utf8.count)] == UInt8(ascii: "/")) }
    }
}

/// Walks a folder tree on several threads and adds everything it finds to the storage.
final class Scanner {
    private let storage: IndexStorage
    private let lock: ReadWriteLock
    private let exclusions: Exclusions
    private let condition = NSCondition()
    private var queue: [(id: Int32, path: String)]
    private var active = 0
    private var unreadable = 0

    init(storage: IndexStorage, lock: ReadWriteLock, exclusions: Exclusions, start: [(Int32, String)]) {
        self.storage = storage
        self.lock = lock
        self.exclusions = exclusions
        queue = start.map { (id: $0.0, path: $0.1) }
    }

    /// Blocks until the whole tree is read. Returns how many folders could not be opened.
    /// - Parameter threads: one or two take longer but leave the computer to others. One is the caller's,
    ///   which has to switch off downloads itself.
    func run(threads: Int = max(3, ProcessInfo.processInfo.activeProcessorCount)) -> Int {
        guard !queue.isEmpty else { return 0 }
        if threads == 1 { work(); return unreadable }
        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            let thread = Thread { DirectoryReader.setDownloads(false); self.work(); group.leave() }
            thread.qualityOfService = threads == 2 ? .utility : .userInitiated
            thread.start()
        }
        group.wait()
        return unreadable
    }

    private func work() {
        let reader = DirectoryReader()
        var listing = DirectoryListing()
        while let job = next() {
            let status = exclusions.contains(job.path) ? 0 : reader.read(job.path, into: &listing)
            var found: [(id: Int32, path: String)] = []
            if exclusions.contains(job.path) { listing.reset() }
            if !listing.items.isEmpty {
                let prefix = job.path == "/" ? "/" : job.path + "/"
                lock.write {
                    for item in listing.items {
                        let id = storage.append(item, of: listing, parent: job.id)
                        if item.hasContents { found.append((id, prefix + listing.name(item))) }
                    }
                }
            }
            finish(found, failed: status != 0)
        }
    }

    private func next() -> (id: Int32, path: String)? {
        condition.lock(); defer { condition.unlock() }
        while queue.isEmpty {
            if active == 0 { return nil }
            condition.wait()
        }
        active += 1
        return queue.removeLast()
    }

    private func finish(_ found: [(id: Int32, path: String)], failed: Bool) {
        condition.lock(); defer { condition.unlock() }
        active -= 1
        if failed { unreadable += 1 }
        queue.append(contentsOf: found)
        if found.count > 1 || active == 0 { condition.broadcast() }
    }
}
