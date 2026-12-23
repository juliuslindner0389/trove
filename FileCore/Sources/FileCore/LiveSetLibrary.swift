import Foundation

/// One Ableton song, with what its file says about it.
public struct LiveSet: Equatable, Sendable {
    public let url: URL
    /// The Ableton project folder it belongs to.
    public let project: String
    public let genre: String
    public let bpm: Int?
    public let tracks: Int
    public let modified: Date
    /// Samples the song uses that are no longer on the disk.
    public let missing: [String]
    /// A rendered version with the same name.
    public let audio: URL?
    public var title: String { url.deletingPathExtension().lastPathComponent }
}

/// Finds the songs in a folder and sorts them by genre. It only ever reads.
public enum LiveSetLibrary {
    public static let genres = ["Rap", "House & Techno", "Bass & Breaks", "Latin", "Other", archive]
    public static let archive = "Archive"

    struct Facts: Codable {
        struct Reference: Codable { let path, relative: String }
        var bpm: Int?, tracks = 0, samples: [Reference] = []
    }
    /// Unpacking a song takes a moment, so its facts are kept until the file changes.
    private struct Known: Codable { let modified: Date, size: Int, facts: Facts }
    /// What the next launch starts with. Raise the version when `read` finds something else in the same file.
    private struct Saved: Codable { var version = 1, songs: [String: Known] }
    nonisolated(unsafe) private static var known: [String: Known]?
    nonisolated(unsafe) private static var hasNews = false
    private static let lock = NSLock()

    /// The name says most. Otherwise it is rap, unless a house folder and the tempo speak against it.
    static func genre(title: String, folders: [String], bpm: Int?) -> String {
        let name = title.lowercased(), places = folders.map { $0.lowercased() }
        func has(_ words: [String], in text: String) -> Bool { words.contains { text.contains($0) } }
        if places.contains(where: { has(["archive", "misc"], in: $0) }) || ["untitled", "empty"].contains(name) { return archive }
        if has(["dnb", "jungle", "breaks", "ukbass", "drum and bass"], in: name) { return "Bass & Breaks" }
        if has(["latin", "cumbia", "spanish", "reggaeton"], in: name) { return "Latin" }
        if has(["house", "haus", "techno", "tekno", "dub", "psy", "goa", "trance"], in: name) { return "House & Techno" }
        if has(["trap", "beat", "bap", "rap", "hood", "drill"], in: name) { return "Rap" }
        if has(["rock"], in: name) { return "Other" }
        if places.contains(where: { has(["house", "techno"], in: $0) }), let bpm, (115...138).contains(bpm) { return "House & Techno" }
        return "Rap"
    }

    /// - Parameter cache: a file that keeps the facts until the next launch.
    public static func load(_ root: URL, cache: URL? = nil) -> [LiveSet] {
        lock.withLock { if known == nil { known = cache.flatMap(saved) ?? [:] } }
        let files = FileManager.default
        var songs: [(url: URL, modified: Date, size: Int)] = [], audio: [String: URL] = [:]
        let walk = files.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = walk?.nextObject() as? URL {
            let ending = url.pathExtension.lowercased()
            if ["Backup", "Samples", "Ableton Project Info"].contains(url.lastPathComponent) { walk?.skipDescendants(); continue }
            if ending == "als" {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                songs.append((url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0))
            } else if ["wav", "mp3", "aif", "aiff", "m4a", "flac"].contains(ending) {
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                if audio[name] == nil || ending == "wav" { audio[name] = url }
            }
        }
        var found = [LiveSet?](repeating: nil, count: songs.count)
        let depth = root.standardizedFileURL.pathComponents.count
        DispatchQueue.concurrentPerform(iterations: songs.count) { i in
            let (url, modified, size) = songs[i]
            let files = FileManager.default
            guard let facts = facts(url, modified, size) else { return }
            var project = url.deletingLastPathComponent()
            while project.pathComponents.count > depth, !files.fileExists(atPath: project.path + "/Ableton Project Info") { project.deleteLastPathComponent() }
            let title = url.deletingPathExtension().lastPathComponent
            let folders = Array(project.standardizedFileURL.pathComponents.dropFirst(depth).dropLast())
            let missing = facts.samples.filter { !files.fileExists(atPath: $0.path) && ($0.relative.isEmpty || !files.fileExists(atPath: project.appendingPathComponent($0.relative).standardizedFileURL.path)) }
            let set = LiveSet(url: url, project: project.lastPathComponent.replacingOccurrences(of: " Project", with: ""),
                              genre: genre(title: title, folders: folders, bpm: facts.bpm), bpm: facts.bpm, tracks: facts.tracks, modified: modified,
                              missing: Array(Set(missing.map { ($0.path as NSString).lastPathComponent })).sorted(), audio: audio[title.lowercased()])
            lock.withLock { found[i] = set }
        }
        if let cache { save(Set(songs.map(\.url.path)), to: cache) }
        return found.compactMap { $0 }
    }

    private static func facts(_ url: URL, _ modified: Date, _ size: Int) -> Facts? {
        if let old = lock.withLock({ known?[url.path] }), old.modified == modified, old.size == size { return old.facts }
        // Not kept, so the song is read as soon as it is on this Mac.
        guard !url.isOnlyInCloud else { return Facts() }
        // The unpacked text is many times larger than the file and has to go before the next one.
        guard let facts = autoreleasepool(invoking: { (try? Data(contentsOf: url)).flatMap(unpack).map(read) }) else { return nil }
        lock.withLock { known?[url.path] = Known(modified: modified, size: size, facts: facts); hasNews = true }
        return facts
    }

    private static func saved(_ cache: URL) -> [String: Known]? {
        let saved = (try? Data(contentsOf: cache)).flatMap { try? PropertyListDecoder().decode(Saved.self, from: $0) }
        return saved?.version == Saved(songs: [:]).version ? saved?.songs : nil
    }

    /// Songs that are gone are left out, so the file does not grow.
    private static func save(_ paths: Set<String>, to cache: URL) {
        lock.withLock {
            guard hasNews, let songs = known?.filter({ paths.contains($0.key) }) else { return }
            (known, hasNews) = (songs, false)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary // the text format cuts dates to whole seconds
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoder.encode(Saved(songs: songs)).write(to: cache, options: .atomic)
        }
    }

    /// Starts over as after a launch.
    static func forget() { lock.withLock { known = nil } }

    /// A Live set is gzipped XML. Foundation unpacks what follows the gzip header.
    static func unpack(_ data: Data) -> Data? {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b else { return nil }
        var start = 10
        if bytes[3] & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [UInt8(8), 16] where bytes[3] & flag != 0 {
            while start < bytes.count, bytes[start] != 0 { start += 1 }
            start += 1
        }
        if bytes[3] & 2 != 0 { start += 2 }
        guard start < data.count - 8 else { return nil }
        return try? (data.subdata(in: start..<(data.count - 8)) as NSData).decompressed(using: .zlib) as Data
    }

    static func read(_ xml: Data) -> Facts {
        var facts = Facts()
        xml.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            func find(_ word: StaticString, from: Int, to end: Int) -> Int? {
                guard from < end, let at = memmem(all.baseAddress! + from, end - from, word.utf8Start, word.utf8CodeUnitCount) else { return nil }
                return UnsafeRawPointer(at) - all.baseAddress!
            }
            func value(_ word: StaticString, from: Int, to end: Int) -> String? {
                guard let at = find(word, from: from, to: end) else { return nil }
                let start = at + word.utf8CodeUnitCount
                guard let quote = find("\"", from: start, to: end) else { return nil }
                return String(decoding: all[start..<quote], as: UTF8.self)
            }
            let end = all.count
            if let tempo = find("<Tempo>", from: 0, to: end), let text = value("<Manual Value=\"", from: tempo, to: min(end, tempo + 2000)), let number = Double(text) {
                facts.bpm = Int(exactly: number.rounded())
            }
            for word in ["<MidiTrack Id", "<AudioTrack Id"] as [StaticString] {
                var at = 0
                while let next = find(word, from: at, to: end) { facts.tracks += 1; at = next + 5 }
            }
            var at = 0, seen = Set<String>()
            while let start = find("<FileRef>", from: at, to: end), let stop = find("</FileRef>", from: start, to: end) {
                at = stop
                guard let raw = value("<Path Value=\"", from: start, to: stop), seen.insert(raw).inserted else { continue }
                let path = plain(raw), type = value("<RelativePathType Value=\"", from: start, to: stop) ?? ""
                // Types 5 to 7 are Live's own library, which Live finds by itself.
                guard ["wav", "aif", "aiff", "mp3", "flac", "m4a", "ogg"].contains((path as NSString).pathExtension.lowercased()),
                      !["5", "6", "7"].contains(type), !path.contains(".app/") else { continue }
                facts.samples.append(.init(path: path, relative: plain(value("<RelativePath Value=\"", from: start, to: stop) ?? "")))
            }
        }
        return facts
    }

    private static func plain(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return [("&quot;", "\""), ("&apos;", "'"), ("&#x27;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
