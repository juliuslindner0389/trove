import Foundation

struct NodeFlags: OptionSet, BitwiseCopyable {
    var rawValue: UInt8
    static let directory = NodeFlags(rawValue: 1)
    static let hidden = NodeFlags(rawValue: 2)
    static let package = NodeFlags(rawValue: 4)
    /// Another volume begins here, which is left out.
    static let mountPoint = NodeFlags(rawValue: 8)
    static let removed = NodeFlags(rawValue: 16)

    /// Finder's color number for the item, 0 to 7, kept in the top three bits.
    var label: UInt8 {
        get { rawValue >> 5 }
        set { rawValue = rawValue & 0x1F | newValue << 5 }
    }
}

/// Where a file lives, which is the strongest hint for how relevant it is.
enum Tier: UInt8, BitwiseCopyable {
    case documents, home, apps, system, noise
}

/// The file tree as parallel columns, narrow because there are millions of rows.
/// Node 0 is the root folder, and folders always come before what is in them. Callers handle locking.
final class IndexStorage {
    let rootPath: String
    let text = Column<UInt8>()
    let nameOffset = Column<UInt32>()
    let nameLength = Column<UInt16>()
    /// The folded form follows the name in `text`. 0 when both are the same.
    let foldedLength = Column<UInt16>()
    let parent = Column<Int32>()
    let firstChild = Column<Int32>()
    let nextSibling = Column<Int32>()
    let flags = Column<NodeFlags>()
    let tier = Column<Tier>()
    /// Bytes; the few files too big for the column are in `bigSizes`. Folders have their file number here instead.
    let size = Column<UInt32>()
    /// Seconds since 1970.
    let modified = Column<UInt32>()
    var bigSizes: [Int32: Int64] = [:]
    var removedCount = 0
    /// While set, a name that occurs again shares the text of the first one.
    private var names: NameTable?

    var count: Int { parent.count }
    var liveCount: Int { max(0, count - removedCount) }

    init(rootPath: String, empty: Bool = false) {
        self.rootPath = rootPath
        guard !empty else { return }
        var root = DirectoryListing()
        root.text = Array(rootPath.utf8)
        root.items = [.init(name: 0..<root.text.count, folded: 0..<root.text.count, flags: .directory,
                            size: 0, modified: 0)]
        append(root.items[0], of: root, parent: -1)
    }

    /// Most names occur many times, so sharing them saves more than half of the text.
    /// The table costs memory itself and is only kept while everything is read.
    func sharesNames(_ on: Bool) { names = on ? NameTable() : nil }

    // MARK: Editing

    @discardableResult
    func append(_ item: DirectoryListing.Item, of listing: DirectoryListing, parent parentID: Int32) -> Int32 {
        listing.text.withUnsafeBufferPointer {
            addName(UnsafeBufferPointer(rebasing: $0[item.name]),
                    folded: item.folded == item.name ? nil : UnsafeBufferPointer(rebasing: $0[item.folded]))
        }
        return addNode(flags: item.flags, size: item.size, modified: item.modified, parent: parentID)
    }

    private func addName(_ name: UnsafeBufferPointer<UInt8>, folded: UnsafeBufferPointer<UInt8>?) {
        let id = Int32(count)
        if let same = names?.find(name, orAdd: id, in: self) {
            nameOffset.append(nameOffset[Int(same)]); nameLength.append(nameLength[Int(same)]); foldedLength.append(foldedLength[Int(same)])
            return
        }
        nameOffset.append(UInt32(text.count))
        nameLength.append(UInt16(name.count))
        foldedLength.append(UInt16(folded?.count ?? 0))
        text.append(name)
        if let folded { text.append(folded) }
    }

    private func addNode(flags itemFlags: NodeFlags, size bytes: Int64, modified seconds: Int64, parent parentID: Int32) -> Int32 {
        let id = Int32(count)
        parent.append(parentID)
        firstChild.append(-1)
        flags.append(itemFlags)
        size.append(0)
        modified.append(0)
        set(id, size: bytes, modified: seconds, flags: itemFlags)
        if parentID >= 0 {
            nextSibling.append(firstChild[Int(parentID)])
            firstChild[Int(parentID)] = id
        } else {
            nextSibling.append(-1)
        }
        tier.append(parentID < 0 ? .system : tierForChild(id, of: parentID))
        return id
    }

    func set(_ id: Int32, size bytes: Int64, modified seconds: Int64, flags new: NodeFlags) {
        let i = Int(id)
        if size[i] == .max { bigSizes[id] = nil }
        size[i] = UInt32(clamping: bytes)
        if size[i] == .max { bigSizes[id] = bytes }
        modified[i] = UInt32(clamping: seconds)
        flags[i] = new
    }

    /// Whether an entry on disk is still the file or folder with this number, rather than another one of the same name.
    func isSame(_ id: Int32, as item: DirectoryListing.Item) -> Bool {
        let kind: NodeFlags = [.directory, .mountPoint], old = flags[Int(id)]
        return old.intersection(kind) == item.flags.intersection(kind) && (!old.contains(.directory) || size(of: id) == item.size)
    }

    func isUnchanged(_ id: Int32, from item: DirectoryListing.Item) -> Bool {
        flags[Int(id)] == item.flags && size(of: id) == item.size && modified[Int(id)] == UInt32(clamping: item.modified)
    }

    /// The same tree without the removed nodes, which otherwise add up while files come and go.
    func compacted() -> IndexStorage {
        let result = IndexStorage(rootPath: rootPath, empty: true)
        result.sharesNames(true)
        var moved = [Int32](repeating: -1, count: count)
        for i in 0..<count where !flags[i].contains(.removed) {
            let id = Int32(i), folded = foldedLength[i] == 0 ? nil : foldedBytes(id)
            result.addName(nameBytes(id), folded: folded)
            moved[i] = result.addNode(flags: flags[i], size: size(of: id), modified: Int64(modified[i]), parent: i == 0 ? -1 : moved[Int(parent[i])])
        }
        result.sharesNames(false)
        return result
    }

    /// Removes some of a folder's children, with everything inside them, in one pass over the folder.
    func remove(_ gone: Set<Int32>, from folder: Int32) {
        guard !gone.isEmpty else { return }
        var last: Int32 = -1, child = firstChild[Int(folder)]
        while child >= 0 {
            let next = nextSibling[Int(child)]
            if !gone.contains(child) { last = child } else if last < 0 { firstChild[Int(folder)] = next } else { nextSibling[Int(last)] = next }
            child = next
        }
        var stack = Array(gone)
        while let node = stack.popLast() {
            flags[Int(node)].insert(.removed)
            if size[Int(node)] == .max { bigSizes[node] = nil }
            removedCount += 1
            stack.append(contentsOf: children(of: node))
        }
    }

    // MARK: Reading

    func children(of id: Int32) -> [Int32] {
        var result: [Int32] = []
        var child = firstChild[Int(id)]
        while child >= 0 { result.append(child); child = nextSibling[Int(child)] }
        return result
    }

    func nameBytes(_ id: Int32) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: text.base + Int(nameOffset[Int(id)]), count: Int(nameLength[Int(id)]))
    }

    func foldedBytes(_ id: Int32) -> UnsafeBufferPointer<UInt8> { IndexView(self).foldedBytes(id) }

    func size(of id: Int32) -> Int64 { size[Int(id)] == .max ? bigSizes[id] ?? Int64(UInt32.max) : Int64(size[Int(id)]) }

    func name(_ id: Int32) -> String { String(decoding: nameBytes(id), as: UTF8.self) }

    func path(_ id: Int32) -> String {
        var parts: [String] = []
        var node = id
        while node > 0 { parts.append(name(node)); node = parent[Int(node)] }
        if parts.isEmpty { return rootPath }
        return (rootPath == "/" ? "" : rootPath) + "/" + parts.reversed().joined(separator: "/")
    }

    func node(at path: String) -> Int32? {
        guard count > 0, let relative = Self.relative(path, to: rootPath) else { return nil }
        var node: Int32 = 0
        for part in relative.split(separator: "/") {
            node = Array(part.utf8).withUnsafeBufferPointer { wanted in
                var child = firstChild[Int(node)]
                while child >= 0, NameKey(bytes: nameBytes(child)) != NameKey(bytes: wanted) { child = nextSibling[Int(child)] }
                return child
            }
            guard node >= 0 else { return nil }
        }
        return node
    }

    static func relative(_ path: String, to root: String) -> Substring? {
        if root == "/" { return path.dropFirst() }
        if path == root { return "" }
        return path.hasPrefix(root + "/") ? path.dropFirst(root.count + 1) : nil
    }

    // MARK: Tiers

    private static let noiseFolders: Set<String> = [
        "node_modules", "caches", "cache", "deriveddata", "__pycache__", ".git", ".trash", ".build", "site-packages", "logs",
    ]

    private func tierForChild(_ id: Int32, of parentID: Int32) -> Tier {
        let above = tier[Int(parentID)]
        if above == .noise || flags[Int(parentID)].contains(.package) { return .noise }
        guard flags[Int(id)].contains(.directory) else { return above }
        let folded = String(decoding: foldedBytes(id), as: UTF8.self)
        if Self.noiseFolders.contains(folded) { return .noise }
        guard rootPath == "/" else { return parentID == 0 ? .home : above }

        if parentID == 0 {
            switch folded {
            case "users": return .home
            case "applications": return .apps
            default: return .system
            }
        }
        // Folders directly inside /Users/<name>.
        let grandparent = parent[Int(parentID)]
        if grandparent > 0, parent[Int(grandparent)] == 0, above == .home {
            switch folded {
            case "desktop", "documents", "downloads": return .documents
            case "library": return .system
            case "applications": return .apps
            default: break
            }
        }
        if folded == "applications", above == .system, parent[Int(parentID)] == 0 { return .apps }
        return above
    }
}

/// Plain pointers into the storage for the search threads. Valid while the read lock is held.
struct IndexView {
    let text: UnsafePointer<UInt8>
    let nameOffset: UnsafePointer<UInt32>
    let nameLength, foldedLength: UnsafePointer<UInt16>
    let parent: UnsafePointer<Int32>
    let flags: UnsafePointer<NodeFlags>
    let tier: UnsafePointer<Tier>
    let modified: UnsafePointer<UInt32>
    let count: Int

    init(_ storage: IndexStorage) {
        text = UnsafePointer(storage.text.base)
        nameOffset = UnsafePointer(storage.nameOffset.base)
        nameLength = UnsafePointer(storage.nameLength.base); foldedLength = UnsafePointer(storage.foldedLength.base)
        parent = UnsafePointer(storage.parent.base)
        flags = UnsafePointer(storage.flags.base)
        tier = UnsafePointer(storage.tier.base)
        modified = UnsafePointer(storage.modified.base)
        count = storage.count
    }

    func nameBytes(_ id: Int32) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: text + Int(nameOffset[Int(id)]), count: Int(nameLength[Int(id)]))
    }

    func foldedBytes(_ id: Int32) -> UnsafeBufferPointer<UInt8> {
        let i = Int(id), start = text + Int(nameOffset[i]), length = Int(foldedLength[i])
        return length == 0 ? UnsafeBufferPointer(start: start, count: Int(nameLength[i])) : UnsafeBufferPointer(start: start + Int(nameLength[i]), count: length)
    }
}

/// A file name as its bytes, which compare much faster than strings.
struct NameKey: Hashable {
    let bytes: UnsafeBufferPointer<UInt8>
    static func == (a: NameKey, b: NameKey) -> Bool { a.bytes.count == b.bytes.count && memcmp(a.bytes.baseAddress!, b.bytes.baseAddress!, a.bytes.count) == 0 }
    func hash(into hasher: inout Hasher) { hasher.combine(bytes: UnsafeRawBufferPointer(bytes)) }
}

/// Finds the first node with the same name. Holds only node numbers; the names stay in the storage.
private struct NameTable {
    private var slots = [Int32](repeating: -1, count: 1 << 12)
    private var used = 0

    private static func hash(_ name: UnsafeBufferPointer<UInt8>) -> Int {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name { value = (value ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return Int(truncatingIfNeeded: value ^ value >> 32)
    }

    mutating func find(_ name: UnsafeBufferPointer<UInt8>, orAdd id: Int32, in storage: IndexStorage) -> Int32? {
        if used * 2 >= slots.count { grow(storage) }
        var slot = Self.hash(name) & (slots.count - 1)
        while slots[slot] >= 0 {
            if NameKey(bytes: storage.nameBytes(slots[slot])) == NameKey(bytes: name) { return slots[slot] }
            slot = (slot + 1) & (slots.count - 1)
        }
        slots[slot] = id
        used += 1
        return nil
    }

    private mutating func grow(_ storage: IndexStorage) {
        var larger = [Int32](repeating: -1, count: slots.count * 2)
        for id in slots where id >= 0 {
            var slot = Self.hash(storage.nameBytes(id)) & (larger.count - 1)
            while larger[slot] >= 0 { slot = (slot + 1) & (larger.count - 1) }
            larger[slot] = id
        }
        slots = larger
    }
}
