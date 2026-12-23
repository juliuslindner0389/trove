import Foundation

/// Tells finished downloads from everything else that appears in a folder.
/// Browsers mark what they download, and use names of their own until a file is complete.
public final class DownloadDetector {
    private let folder: String
    /// Files are remembered by number rather than name, so renaming one is not a new download.
    private var known: Set<UInt64>?
    private var sizes: [UInt64: Int64] = [:]
    /// The marks of today's downloads that were there before. A copy of a file keeps its mark.
    private var marks = Set<String>()

    public init(_ folder: URL) { self.folder = folder.path }

    /// Call after changes. The first call only takes note of what is there.
    /// - Returns: what was finished since the last call, and whether something may still be growing, so that another look is needed soon.
    public func scan(now: Date = Date()) -> (finished: [URL], isWaiting: Bool) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return ([], false) }
        let all = Set(names), isFirst = known == nil
        var finished: [URL] = [], waiting: [UInt64: Int64] = [:], new: [String] = []
        func isRecent(_ date: Date) -> Bool { abs(now.timeIntervalSince(date)) < 24 * 3600 }
        if isFirst { known = [] }
        for name in names where !name.hasPrefix(".") && !Self.unfinished.contains((name as NSString).pathExtension.lowercased()) {
            let path = folder + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { continue }
            let number = UInt64(info.st_ino), isFolder = info.st_mode & S_IFMT == S_IFDIR
            // Firefox reserves the name with an empty file beside the growing one.
            if all.contains(name + ".part") || (!isFolder && info.st_size == 0) { continue }
            if isFirst {
                known?.insert(number)
                // Reading a mark is slow, and a new one can only be on a file that changed recently.
                if isRecent(Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec))), let id = Self.mark(path)?.id { marks.insert(id) }
                continue
            }
            guard known?.contains(number) == false, let mark = Self.mark(path), isRecent(mark.date) else { continue }
            if let id = mark.id, marks.contains(id) { known?.insert(number); continue }
            // Complete once it kept its size from one look to the next.
            guard sizes[number] == Int64(info.st_size) else { waiting[number] = Int64(info.st_size); continue }
            known?.insert(number)
            finished.append(URL(fileURLWithPath: path, isDirectory: isFolder))
            if let id = mark.id { new.append(id) }
        }
        marks.formUnion(new)
        sizes = waiting
        return (finished.sorted { $0.path < $1.path }, !waiting.isEmpty)
    }

    private static let unfinished: Set = ["crdownload", "download", "part", "partial", "opdownload", "aria2", "tmp"]

    /// When a browser, a mail or chat app or AirDrop put the file here, as macOS keeps it on the file, and what tells this download from others.
    private static func mark(_ path: String) -> (date: Date, id: String?)? {
        var bytes = [UInt8](repeating: 0, count: 1024)
        let count = getxattr(path, "com.apple.quarantine", &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0 else { return nil }
        // Flags, which change when the file is opened, then the date, the app and an identifier that some apps leave empty.
        let parts = String(decoding: bytes.prefix(count), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count > 1, let date = UInt64(parts[1], radix: 16) else { return nil }
        return (Date(timeIntervalSince1970: Double(date)), parts.count > 3 && !parts[3].isEmpty ? parts.dropFirst().joined(separator: ";") : nil)
    }
}
