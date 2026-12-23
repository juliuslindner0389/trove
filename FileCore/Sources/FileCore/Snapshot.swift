import Foundation

/// Saves the index so the next launch starts instantly and only catches up on changes.
struct SnapshotHeader: Codable {
    static let currentVersion = 4 // 2 added color labels, 3 shares names, 4 can be mapped and knows folder numbers
    var version = currentVersion
    var rootPath: String
    var eventID: UInt64
    var historyID: String
    /// macOS lost track of some changes, so everything has to be read again.
    var needsScan: Bool
    var exclusions: [String]
    var removedCount: Int
    var bigSizes: [Int32: Int64]
    /// How many values each column has.
    var counts: [Int]
}

private protocol StoredColumn {
    var count: Int { get }
    var bytes: UnsafeRawBufferPointer { get }
    func map(_ file: Int32, at offset: Int, count: Int) -> Bool
}
extension Column: StoredColumn {}

extension IndexStorage {
    private var columns: [any StoredColumn] {
        [text, nameOffset, nameLength, foldedLength, parent, firstChild, nextSibling, flags, tier, size, modified]
    }

    /// Every column starts on a page of its own, so the file can be used in place of memory.
    private static func nextPage(_ offset: Int) -> Int { (offset + 0x3FFF) & ~0x3FFF }

    func save(to url: URL, eventID: UInt64, historyID: String, needsScan: Bool = false, exclusions: Exclusions) throws {
        let header = SnapshotHeader(rootPath: rootPath, eventID: eventID, historyID: historyID, needsScan: needsScan,
                                    exclusions: exclusions.prefixes, removedCount: removedCount,
                                    bigSizes: bigSizes, counts: columns.map(\.count))
        let headerData = try JSONEncoder().encode(header)
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.appendingPathExtension("partial")
        // File names are private, so only this user may read the index.
        manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? manager.removeItem(at: temporary) }
        let file = try FileHandle(forWritingTo: temporary)
        try file.write(contentsOf: withUnsafeBytes(of: UInt64(headerData.count).littleEndian) { Data($0) })
        try file.write(contentsOf: headerData)
        var end = 8 + headerData.count
        for column in columns {
            let bytes = column.bytes, start = Self.nextPage(end)
            try file.seek(toOffset: UInt64(start))
            try file.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count, deallocator: .none))
            end = start + bytes.count
        }
        try file.synchronize() // or a power failure could leave a file without its contents
        try file.close()
        // The old file stays readable for an index that still uses it.
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    /// The index with the file in place of memory. Pages are read when needed, and only changed ones take memory.
    static func load(from url: URL) -> (IndexStorage, SnapshotHeader)? {
        guard let file = try? FileHandle(forReadingFrom: url), let size = try? Int(file.seekToEnd()), (try? file.seek(toOffset: 0)) != nil,
              let length = try? file.read(upToCount: 8), length.count == 8 else { return nil }
        let headerSize = Int(clamping: length.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
        guard headerSize < size - 8, let data = try? file.read(upToCount: headerSize),
              let header = try? JSONDecoder().decode(SnapshotHeader.self, from: data), header.version == SnapshotHeader.currentVersion else { return nil }
        let storage = IndexStorage(rootPath: header.rootPath, empty: true), columns = storage.columns
        guard header.counts.count == columns.count, header.counts.allSatisfy({ (1...size).contains($0) }), Set(header.counts.dropFirst()).count == 1 else { return nil }
        var end = 8 + headerSize
        for (column, count) in zip(columns, header.counts) {
            let start = nextPage(end)
            guard column.map(file.fileDescriptor, at: start, count: count) else { return nil }
            end = start + column.bytes.count
        }
        // Nothing was read so far, which would crash if the file ended too early.
        guard end == size, storage.isIntact else { return nil }
        storage.bigSizes = header.bigSizes
        storage.removedCount = header.removedCount
        return (storage, header)
    }

    /// Whether every link leads somewhere and every chain ends. Otherwise a damaged file could crash a search or keep it going forever.
    private var isIntact: Bool {
        let parent = parent.base, flags = flags.base, tiers = tier.bytes
        guard flags[0] == .directory else { return false }
        for i in 0..<count {
            let id = Int32(i), above = parent[i], first = firstChild[i], next = nextSibling[i]
            // Folders come before their contents, and newer children before older ones.
            guard above < id, (above >= 0) == (i > 0), next < id, next < 0 || parent[Int(next)] == above,
                  first < 0 || (first > id && first < count && parent[Int(first)] == id),
                  i == 0 || flags[i].contains(.removed) || !flags[Int(above)].contains(.removed),
                  nameLength[i] > 0, Int(nameOffset[i]) + Int(nameLength[i]) + Int(foldedLength[i]) <= text.count,
                  tiers[i] <= Tier.noise.rawValue,
                  // The root is always there, and nothing is left inside a removed folder.
                  !flags[i].contains(.removed) || i > 0, above < 0 || !flags[Int(above)].contains(.removed) || flags[i].contains(.removed) else { return false }
        }
        return true
    }
}
