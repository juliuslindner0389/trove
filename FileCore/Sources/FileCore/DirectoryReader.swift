import Foundation

/// The entries of one directory. Names share one buffer so listing a folder needs few allocations.
struct DirectoryListing {
    struct Item {
        var name: Range<Int>
        var folded: Range<Int>
        var flags: NodeFlags
        var size: Int64
        var modified: Int64
        /// Whether it is a folder of this volume, so that its contents belong into the index as well.
        var hasContents: Bool { flags.contains(.directory) && !flags.contains(.mountPoint) }
    }

    /// When the folder itself was changed last.
    var modified: Int64 = 0
    var text: [UInt8] = []
    var items: [Item] = []

    mutating func reset() {
        text.removeAll(keepingCapacity: true)
        items.removeAll(keepingCapacity: true)
    }

    func name(_ item: Item) -> String { String(decoding: text[item.name], as: UTF8.self) }
}

/// Lists directories with `getattrlistbulk`, which returns names and metadata together.
final class DirectoryReader {
    private static let bufferSize = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
    deinit { buffer.deallocate() }

    /// Whether this thread may download cloud files just by looking at them. Threads are shared,
    /// so whoever switches this off has to switch it on again.
    static func setDownloads(_ on: Bool) {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, on ? IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT : IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    private static let common = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        | attrgroup_t(bitPattern: ATTR_CMN_NAME) | attrgroup_t(bitPattern: ATTR_CMN_ERROR)
        | attrgroup_t(bitPattern: ATTR_CMN_OBJTYPE) | attrgroup_t(bitPattern: ATTR_CMN_MODTIME)
        | attrgroup_t(bitPattern: ATTR_CMN_FNDRINFO) | attrgroup_t(bitPattern: ATTR_CMN_FLAGS) | attrgroup_t(bitPattern: ATTR_CMN_FILEID)

    /// Whether another volume begins at this folder.
    static func isMountPoint(_ path: String) -> Bool {
        var volume = statfs()
        guard statfs(path, &volume) == 0 else { return false }
        return withUnsafeBytes(of: volume.f_mntonname) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) } == path
    }

    /// Fills `listing`; returns 0 or an errno.
    func read(_ path: String, into listing: inout DirectoryListing) -> Int32 {
        listing.reset()
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        var info = stat()
        if fstat(fd, &info) == 0 { listing.modified = Int64(info.st_mtimespec.tv_sec) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = Self.common
        request.dirattr = attrgroup_t(bitPattern: ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(bitPattern: ATTR_FILE_DATALENGTH)

        while true {
            let found = getattrlistbulk(fd, &request, buffer, Self.bufferSize, 0)
            if found == 0 { return 0 }
            if found < 0 {
                if errno == EINTR { continue }
                return errno
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<found {
                parse(entry, into: &listing)
                entry += Int(entry.loadUnaligned(as: UInt32.self))
            }
        }
    }

    private func parse(_ entry: UnsafeRawPointer, into listing: inout DirectoryListing) {
        var p = entry + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        func has(_ group: attrgroup_t, _ attribute: Int32) -> Bool { group & attrgroup_t(bitPattern: attribute) != 0 }

        if has(returned.commonattr, ATTR_CMN_ERROR) { p += 4 }
        guard has(returned.commonattr, ATTR_CMN_NAME) else { return }
        let reference = p.loadUnaligned(as: attrreference_t.self)
        let nameStart = p + Int(reference.attr_dataoffset)
        let nameLength = Int(reference.attr_length) - 1
        p += MemoryLayout<attrreference_t>.size
        guard nameLength > 0 else { return }

        var flags: NodeFlags = []
        if has(returned.commonattr, ATTR_CMN_OBJTYPE) {
            let type = p.loadUnaligned(as: UInt32.self)
            if type == VDIR.rawValue { flags.insert(.directory) }
            p += 4
        }
        var modified: Int64 = 0
        if has(returned.commonattr, ATTR_CMN_MODTIME) {
            modified = Int64(p.loadUnaligned(as: timespec.self).tv_sec)
            p += MemoryLayout<timespec>.size
        }
        if has(returned.commonattr, ATTR_CMN_FNDRINFO) {
            // Finder's own flags are a big-endian number at byte 8; bits 1 to 3 hold the color.
            flags.label = p.load(fromByteOffset: 9, as: UInt8.self) >> 1 & 7
            p += 32
        }
        if has(returned.commonattr, ATTR_CMN_FLAGS) {
            if p.loadUnaligned(as: UInt32.self) & UInt32(UF_HIDDEN) != 0 { flags.insert(.hidden) }
            p += 4
        }
        var size: Int64 = 0
        if has(returned.commonattr, ATTR_CMN_FILEID) {
            // The lower part tells two folders of the same name apart well enough.
            if flags.contains(.directory) { size = Int64(p.loadUnaligned(as: UInt64.self) & 0x7FFF_FFFF) }
            p += 8
        }
        if has(returned.dirattr, ATTR_DIR_MOUNTSTATUS) {
            if p.loadUnaligned(as: UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0 { flags.insert(.mountPoint) }
            p += 4
        }
        if has(returned.fileattr, ATTR_FILE_DATALENGTH) { size = p.loadUnaligned(as: Int64.self) }

        let raw = UnsafeRawBufferPointer(start: nameStart, count: nameLength)
        if raw[0] == UInt8(ascii: ".") { flags.insert(.hidden) }
        let name = listing.text.count..<(listing.text.count + nameLength)
        listing.text.append(contentsOf: raw)
        let folded = Self.fold(raw, name: name, into: &listing.text)
        if flags.contains(.directory), Packages.isPackage(listing.text[folded]) { flags.insert(.package) }
        listing.items.append(.init(name: name, folded: folded, flags: flags, size: size, modified: modified))
    }

    /// Names that are already lowercase ASCII share their bytes with the folded form.
    private static func fold(_ raw: UnsafeRawBufferPointer, name: Range<Int>, into text: inout [UInt8]) -> Range<Int> {
        var isASCII = true, hasUpper = false
        for byte in raw {
            if byte >= 0x80 { isASCII = false; break }
            if byte >= 65 && byte <= 90 { hasUpper = true }
        }
        let start = text.count
        if isASCII {
            guard hasUpper else { return name }
            for byte in raw { text.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
        } else {
            text.append(contentsOf: Fold.bytes(String(decoding: raw, as: UTF8.self)))
        }
        return start..<text.count
    }
}

/// Folders that Finder shows as a single item, or whose insides are rarely what you search for.
enum Packages {
    static let extensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "photoslibrary", "musiclibrary", "tvlibrary",
        "imovielibrary", "fcpbundle", "logicx", "band", "xcodeproj", "xcworkspace", "xcassets", "playground",
        "xcarchive", "dsym", "pages", "numbers", "key", "rtfd", "sparsebundle", "prefpane", "qlgenerator",
        "mdimporter", "component", "vst", "vst3", "lproj", "download", "pkg", "mpkg", "saver", "workflow",
    ]

    static func isPackage(_ folded: ArraySlice<UInt8>) -> Bool {
        guard let dot = folded.lastIndex(of: UInt8(ascii: ".")), dot > folded.startIndex else { return false }
        return extensions.contains(String(decoding: folded[(dot + 1)...], as: UTF8.self))
    }
}
