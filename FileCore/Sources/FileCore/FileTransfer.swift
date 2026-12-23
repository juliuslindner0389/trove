import Foundation

/// Moves, copies and trashes files. Nothing is ever overwritten or erased:
/// replaced items go to the Trash, and every step is recorded so it can be undone.
public struct FileTransfer: Sendable {
    public enum Conflict: Sendable { case keepBoth, replace, skip }

    /// One finished step.
    public struct Step: Sendable, Equatable {
        public enum Kind: Sendable { case move, copy, trash }
        public var kind: Kind
        public var from: URL
        public var to: URL
        /// Where an item that was replaced now lies in the Trash.
        public var replaced: URL?
    }

    public struct Failure: Sendable, Equatable {
        public var name: String
        public var reason: String
    }

    public struct Outcome: Sendable {
        public var steps: [Step] = []
        public var failures: [Failure] = []
    }

    /// Puts an item in the Trash and returns where it went.
    public var trash: @Sendable (URL) throws -> URL
    /// Tests have only one disk, so they can ask for moves to be done as if there were two.
    var copiesToMove = false

    public init(trash: @escaping @Sendable (URL) throws -> URL = FileTransfer.systemTrash) { self.trash = trash }

    public static let systemTrash: @Sendable (URL) throws -> URL = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return result as URL
    }

    // MARK: Questions

    /// The items already in `folder` that have the same name as something about to arrive.
    public static func conflicts(_ sources: [URL], in folder: URL, move: Bool = false) -> [URL] {
        (move ? travellers(sources, to: folder) : sources).filter { !isSame($0.deletingLastPathComponent(), folder) }
            .map { folder.appendingPathComponent($0.lastPathComponent) }.filter(exists)
    }

    /// Whether `item` is `folder` itself or lies somewhere inside it.
    public static func isInside(_ item: URL, _ folder: URL) -> Bool { isInside(item, anyOf: [folder]) }

    public static func isInside(_ item: URL, anyOf folders: [URL]) -> Bool {
        let inner = realPath(item), place = item.standardizedFileURL.path
        return folders.contains { folder in
            var info = stat()
            // Files hold nothing, and neither do links: they travel without the folder they point to.
            if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR { return place == folder.standardizedFileURL.path }
            let outer = realPath(folder)
            return inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/")
        }
    }

    public static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        return lstat(a.path, &first) == 0 && stat(b.path, &second) == 0 && first.st_dev == second.st_dev
    }

    // MARK: Actions

    /// - Parameter conflict: what to do with names that existed before; other clashes always keep both.
    public func transfer(_ sources: [URL], into folder: URL, move: Bool, conflict: Conflict = .keepBoth) -> Outcome {
        var outcome = Outcome()
        var arrived = Set<String>(), workshops: [String: URL] = [:]
        defer { workshops.values.forEach(Self.discard) }
        /// The disk takes names that differ only in capitals for the same.
        func key(_ url: URL) -> String { url.path.lowercased().precomposedStringWithCanonicalMapping }
        for source in move ? Self.travellers(sources, to: folder) : sources {
            let name = source.lastPathComponent
            do {
                guard Self.exists(source) else { throw Problem("It no longer exists.") }
                guard !Self.isInside(folder, source) else { throw Problem("A folder can't be put inside itself.") }
                let staysHere = Self.isSame(source.deletingLastPathComponent(), folder)
                if staysHere, move { continue }

                var target = folder.appendingPathComponent(name)
                var replaces = false, replaced: URL?
                if Self.exists(target) {
                    if staysHere || arrived.contains(key(target)) || conflict == .keepBoth {
                        target = Self.freeName(for: target, like: source)
                    } else if conflict == .skip {
                        continue
                    } else {
                        guard !Self.isInside(source, target) else { throw Problem("It is inside the folder it would replace.") }
                        replaces = true
                    }
                }
                let left: String?
                do {
                    left = try place(source, at: target, move: move, &workshops) { if replaces, Self.exists(target) { replaced = try trash(target) } }
                } catch {
                    if let replaced { try? FileManager.default.moveItem(at: replaced, to: target) }
                    throw error
                }
                arrived.insert(key(target))
                // With its original still there, it was only copied.
                outcome.steps.append(Step(kind: move && left == nil ? .move : .copy, from: source, to: target, replaced: replaced))
                if let left { outcome.failures.append(Failure(name: name, reason: left)) }
            } catch { outcome.failures.append(Failure(name: name, reason: error.localizedDescription)) }
        }
        return outcome
    }

    public func trash(_ items: [URL]) -> Outcome {
        var outcome = Outcome()
        for item in Self.outermost(items, of: items) {
            do { outcome.steps.append(Step(kind: .trash, from: item, to: try trash(item))) }
            catch { outcome.failures.append(Failure(name: item.lastPathComponent, reason: error.localizedDescription)) }
        }
        return outcome
    }

    /// Reverses the steps, last one first. Copies go to the Trash rather than being erased.
    public func undo(_ steps: [Step]) -> [Failure] {
        var failures: [Failure] = [], workshops: [String: URL] = [:]
        defer { workshops.values.forEach(Self.discard) }
        for step in steps.reversed() {
            do {
                if step.kind == .copy { if Self.exists(step.to) { _ = try trash(step.to) } }
                else {
                    guard !Self.exists(step.from) else { throw Problem("Something else now has this name in the original folder.") }
                    if let left = try place(step.to, at: step.from, move: true, &workshops) { throw Problem(left) }
                }
                if let replaced = step.replaced { try FileManager.default.moveItem(at: replaced, to: step.to) }
            } catch { failures.append(Failure(name: step.from.lastPathComponent, reason: error.localizedDescription)) }
        }
        return failures
    }

    // MARK: Helpers

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Copies under a temporary name first, so an interrupted copy never looks finished
    /// and a move to another disk only removes the original once its copy is complete.
    /// - Parameter workshops: where copies grow, by folder; whoever asks discards them.
    /// - Parameter makeRoom: called when everything is ready and only the last step is left.
    /// - Returns: why the original of a move is still there, although its copy arrived.
    private func place(_ source: URL, at target: URL, move: Bool, _ workshops: inout [String: URL], makeRoom: () throws -> Void = {}) throws -> String? {
        let manager = FileManager.default, folder = target.deletingLastPathComponent()
        if move, !copiesToMove, Self.isSameVolume(source, folder) {
            try makeRoom()
            try manager.moveItem(at: source, to: target)
            return nil
        }
        let before = move ? Self.contents(of: source) : [:]
        let workshop = workshops[folder.path] ?? Self.workshop(for: folder)
        workshops[folder.path] = workshop
        let partial = (workshop ?? folder).appendingPathComponent(".\(UUID().uuidString).trove-partial")
        defer { Self.discard(partial) }
        try manager.copyItem(at: source, to: partial)
        let lock = Self.unlock(partial)
        try makeRoom()
        try manager.moveItem(at: partial, to: target)
        lock(target)
        return move ? remove(source, asItWas: before) : nil
    }

    /// Takes the original of a move aside in one step before erasing it, so it is never left half empty.
    /// - Returns: why it is still there.
    private func remove(_ original: URL, asItWas before: [String: [Int]]) -> String? {
        let manager = FileManager.default, aside = original.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).trove-moved")
        do { try manager.moveItem(at: original, to: aside) }
        catch { return "It was copied, but the original could not be removed: \(error.localizedDescription)" }
        let isUnchanged = Self.contents(of: aside) == before
        if isUnchanged { Self.discard(aside) }
        guard Self.exists(aside) else { return nil }
        try? manager.moveItem(at: aside, to: original)
        return isUnchanged ? "It was copied, but parts of the original could not be removed." : "It was copied, but the original was kept because it changed meanwhile."
    }

    /// Where a copy for `folder` can grow on the same disk. The system empties this place after a crash.
    private static func workshop(for folder: URL) -> URL? {
        // Network drives have none, and in a folder that can't be written to the copy should fail at the start.
        guard (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true, access(folder.path, W_OK) == 0 else { return nil }
        // New files take on the rights a shared folder passes on only when they are made inside it.
        if let rights = acl_get_file(folder.path, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(rights)) }
            guard let text = acl_to_text(rights, nil) else { return nil }
            defer { acl_free(text) }
            if String(cString: text).contains("_inherit") { return nil }
        }
        guard let place = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) else { return nil }
        if isSameVolume(place, folder) { return place }
        try? FileManager.default.removeItem(at: place)
        return nil
    }

    /// Locked items, read-only folders and those the system protects, such as Downloads, can't be moved, and neither can their copies.
    /// - Returns: gives the item its protection back at its new place.
    private static func unlock(_ item: URL) -> (URL) -> Void {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { return { _ in } }
        let locks = info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND), type = info.st_mode & S_IFMT
        if locks != 0 { lchflags(item.path, info.st_flags & ~locks) }
        let isReadOnly = type == S_IFDIR && info.st_mode & S_IWUSR == 0
        if isReadOnly { chmod(item.path, info.st_mode & 0o7777 | S_IWUSR) }
        let rights = type == S_IFLNK ? nil : acl_get_file(item.path, ACL_TYPE_EXTENDED)
        if rights != nil { removeRights(item.path) }
        return { place in
            if let rights {
                acl_set_file(place.path, ACL_TYPE_EXTENDED, rights)
                acl_free(UnsafeMutableRawPointer(rights))
            }
            if isReadOnly { chmod(place.path, info.st_mode & 0o7777) }
            if locks != 0 { lchflags(place.path, info.st_flags) }
        }
    }

    private static func removeRights(_ path: String) {
        guard let none = acl_init(0) else { return }
        acl_set_file(path, ACL_TYPE_EXTENDED, none)
        acl_free(UnsafeMutableRawPointer(none))
    }

    /// Erases an unfinished copy, also when parts of it are locked.
    private static func discard(_ copy: URL) {
        guard exists(copy), (try? FileManager.default.removeItem(at: copy)) == nil else { return }
        func open(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            lchflags(path, 0)
            guard info.st_mode & S_IFMT != S_IFLNK else { return }
            removeRights(path)
            if info.st_mode & S_IFMT == S_IFDIR { chmod(path, 0o700) }
        }
        open(copy.path)
        for case let part as String in FileManager.default.enumerator(atPath: copy.path) ?? .init() { open(copy.path + "/" + part) }
        try? FileManager.default.removeItem(at: copy)
    }

    /// Everything in an item with size and date, to notice changes. Folders only count by name, and Finder's notes on how it shows them not at all.
    private static func contents(of item: URL) -> [String: [Int]] {
        var found: [String: [Int]] = [:]
        /// - Returns: whether it is a folder.
        func add(_ name: String, _ path: String) -> Bool {
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            let isFolder = info.st_mode & S_IFMT == S_IFDIR
            if !name.hasSuffix(".DS_Store") { found[name] = isFolder ? [] : [Int(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec] }
            return isFolder
        }
        guard add("", item.path) else { return found }
        for case let name as String in FileManager.default.enumerator(atPath: item.path) ?? .init() { _ = add(name, item.path + "/" + name) }
        return found
    }

    /// The items that have to be moved one by one: what lies inside another one goes along, unless that one is there already.
    private static func travellers(_ items: [URL], to folder: URL) -> [URL] {
        outermost(items, of: items.filter { !isSame($0.deletingLastPathComponent(), folder) })
    }

    /// Leaves out what lies inside one of `folders`.
    private static func outermost(_ items: [URL], of folders: [URL]) -> [URL] {
        let chosen = Set(folders.map(\.path))
        return items.filter { item in
            var parent = (item.path as NSString).deletingLastPathComponent
            while parent.count > 1 { if chosen.contains(parent) { return false }; parent = (parent as NSString).deletingLastPathComponent }
            return true
        }
    }

    /// "Report.pdf" becomes "Report 2.pdf", then "Report 3.pdf".
    /// - Parameter item: what gets the name. In a folder's name a dot starts no ending, as in "Blender 4.2".
    private static func freeName(for url: URL, like item: URL) -> URL {
        let kind = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let folder = url.deletingLastPathComponent(), ending = kind?.isDirectory == true && kind?.isPackage != true ? "" : url.pathExtension
        let base = ending.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var number = 2
        while true {
            let candidate = folder.appendingPathComponent("\(base) \(number)" + (ending.isEmpty ? "" : ".\(ending)"))
            if !exists(candidate) { return candidate }
            number += 1
        }
    }

    /// Also true for links whose target is gone.
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func isSame(_ a: URL, _ b: URL) -> Bool { realPath(a) == realPath(b) }

    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
