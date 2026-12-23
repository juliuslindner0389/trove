import Foundation
import SQLite3

/// One downloaded sample with what Splice knows about it.
public struct Sample: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case beats = "Beats", hits = "Drum Hits", bass = "Bass", melodies = "Melodies", synths = "Synths", vocals = "Vocals", effects = "FX", other = "Other"
    }

    public let url: URL
    public var pack: String
    public var tags: [String]
    public var genre: String
    public var kind: Kind
    public var bpm: Int?
    /// For example "D# min"
    public var key: String?
    public var added: Date

    /// The file name without pack codes, tempo and key, which have their own columns.
    public let title: String

    init(url: URL, pack: String, tags: [String], genre: String, kind: Kind, bpm: Int? = nil, key: String? = nil, added: Date) {
        (self.url, self.pack, self.tags, self.genre, self.kind) = (url, pack, tags, genre, kind)
        (self.bpm, self.key, self.added) = (bpm, key, added)
        title = Self.title(of: url)
    }

    /// "D#min", "F" and every other way to write a key.
    private static let keys = Set("ABCDEFG".flatMap { note in ["", "#", "b"].flatMap { sign in ["", "m", "min", "maj"].map { "\(note)\(sign)\($0)" } } })

    /// "140" or "140bpm"
    private static func isTempo(_ word: String) -> Bool {
        let digits = word.hasSuffix("bpm") || word.hasSuffix("BPM") ? word.dropLast(3) : word[...]
        return (2...3).contains(digits.count) && digits.allSatisfy(\.isNumber)
    }

    private static func title(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        var words = name.split { $0 == "_" || $0 == " " }.map(String.init)
        if words.count > 1, keys.contains(words.last!) { words.removeLast() }
        // Codes at the start are written in capitals and digits, like "XYZ AB12 70".
        while words.count > 1, words[0].allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "#" || $0 == "." }),
              words.dropFirst().contains(where: { $0.contains(where: \.isLowercase) }) { words.removeFirst() }
        let kept = words.filter { !isTempo($0) }
        let title = (kept.isEmpty ? words : kept).joined(separator: " ")
        return title.isEmpty ? name : title.prefix(1).uppercased() + title.dropFirst()
    }
}

/// Reads the samples Splice has downloaded. Nothing of Splice's is ever changed.
public enum SampleLibrary {
    /// - Parameters:
    ///   - packs: the folder Splice downloads to
    ///   - accounts: Splice's folder with one `sounds.db` per account
    public static func load(packs: URL, accounts: URL?) -> [Sample] {
        var known: [String: Record] = [:]
        for database in accounts.map(databases) ?? [] {
            for record in read(database) { known[key(record.path)] = record }
        }
        let wanted: Set<String> = ["wav", "aif", "aiff", "mp3", "flac", "m4a", "ogg"]
        let base = packs.standardizedFileURL.path
        guard let files = FileManager.default.enumerator(at: packs, includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var samples: [Sample] = []
        for case let url as URL in files where wanted.contains(url.pathExtension.lowercased()) {
            guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            let record = known[key(path)]
            let inside = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : url.lastPathComponent
            let tags = record.map(\.tags).flatMap { $0.isEmpty ? nil : $0 } ?? guessTags(inside)
            let isLoop = record?.isLoop ?? !["one shot", "one_shot", "oneshot"].contains(where: inside.lowercased().contains)
            samples.append(Sample(
                url: url, pack: record?.pack ?? inside.components(separatedBy: "/")[0], tags: tags,
                genre: genre(tags: tags, packGenre: record?.packGenre), kind: kind(tags: tags, isLoop: isLoop, name: url.lastPathComponent),
                bpm: record?.bpm, key: record?.key, added: values.creationDate ?? .distantPast))
        }
        return samples
    }

    // MARK: Sorting

    /// Splice has over a hundred genre tags. These are the shelves they go on; the precise ones count double,
    /// so something tagged "hip hop, trap" ends up in Trap.
    private static let shelves: [(name: String, precise: [String], broad: [String])] = [
        ("Trap", ["trap", "rage", "jerk trap", "trap edm", "plugg", "pluggnb"], []),
        ("Hip Hop", ["boom bap", "lo-fi hip hop", "west coast", "g-funk", "cloud rap", "rap vocal", "east coast"], ["hip hop"]),
        ("Drill & Grime", ["drill", "uk drill", "grime"], []),
        ("Phonk", ["phonk", "drift phonk"], []),
        ("R&B, Soul & Funk", ["rnb", "soul", "neo soul", "future soul", "gospel", "funk", "disco"], []),
        ("House", ["deep house", "tech house", "progressive house", "melodic house", "french house", "acid house", "afro house", "bass house", "big room house", "amapiano", "future house", "tropical house"], ["house"]),
        ("UK Garage", ["uk garage", "speed garage", "future garage"], []),
        ("Techno", ["techno", "dub techno", "melodic techno", "minimal techno", "hard techno", "hyper techno", "ghettotech", "detroit"], ["industrial", "minimal", "acid", "electro"]),
        ("Trance & Hard Dance", ["trance", "psy trance", "progressive trance", "hardstyle", "hard dance", "hardcore"], []),
        ("Drum & Bass", ["drum and bass", "liquid dnb", "jungle", "jump up dnb", "breakcore", "neurofunk"], ["breakbeat"]),
        ("Dubstep & Bass Music", ["dubstep", "deep dubstep", "future bass", "leftfield bass", "glitch hop"], ["bass music"]),
        ("Downtempo & Ambient", ["downtempo", "ambient", "chillout", "chillwave", "trip hop", "vaporwave", "slowcore"], ["lo-fi"]),
        ("Pop & Electronic", ["synth-pop", "hyperpop", "indie electronic", "indie dance", "electronica", "deconstructed club", "witch house"], ["pop", "edm", "experimental"]),
        ("Indie & Rock", ["indie pop", "indie rock", "dream pop", "shoegaze", "rock", "heavy metal", "nu metal", "metal", "punk", "folk", "country", "americana"], ["indie"]),
        ("Reggae, Latin & Afro", ["reggae", "dub", "dancehall", "reggaeton", "cumbia", "latin american", "latin", "caribbean", "afropop & afrobeats", "afrobeats", "asian", "gamelan"], ["spanish"]),
        ("Jazz", ["jazz"], []),
        ("Cinematic & Sound Design", [], ["cinematic", "game audio", "live sounds", "science fiction", "orchestral", "fantasy", "foley"]),
    ]
    public static let otherGenre = "Other"

    private static let shelfOfTag: [String: (index: Int, weight: Double)] = {
        var result: [String: (Int, Double)] = [:]
        for (i, shelf) in shelves.enumerated() {
            for tag in shelf.precise { result[tag] = (i, 2) }
            for tag in shelf.broad { result[tag] = (i, 1) }
        }
        return result
    }()

    static func genre(tags: [String], packGenre: String?) -> String {
        var points: [Int: Double] = [:]
        for tag in Set(tags) { if let shelf = shelfOfTag[tag] { points[shelf.index, default: 0] += shelf.weight } }
        // What the whole pack is about settles close calls.
        if let shelf = packGenre.flatMap({ shelfOfTag[$0] }) { points[shelf.index, default: 0] += shelf.weight * 0.75 }
        return points.max { ($0.value, -$0.key) < ($1.value, -$1.key) }.map { shelves[$0.key].name } ?? otherGenre
    }

    private static let kinds: [(Set<String>, Sample.Kind)] = [
        (["vocals", "rap vocal", "spoken word", "adlib", "verse", "shouts", "phrases", "hooks"], .vocals),
        (["fx", "risers", "downers", "sweeps", "transitions", "siren", "alarm", "alerts", "scratches"], .effects),
        (["drums", "percussion", "grooves", "tops", "hats", "kicks", "snares", "claps", "shakers", "rims", "toms", "cymbals", "crash", "bongos", "conga", "breaks", "drum machine"], .beats),
        (["bass", "808", "sub", "electric bass", "reese"], .bass),
        (["keys", "piano", "electric piano", "guitar", "electric guitar", "flute", "brass & woodwinds", "horns", "trumpet", "saxophone", "strings", "mallets", "vibraphone", "bells", "chimes", "mellotron", "melody", "songstarters"], .melodies),
        (["synth", "pads", "leads", "arp", "stabs", "plucks", "chords", "riffs"], .synths),
        (["live sounds", "atmospheres", "textures", "foley", "game audio", "bubbles", "water", "birds"], .effects),
    ]

    /// When the tags fit several types, as with a bass loop from a drum kit, the file name decides.
    static func kind(tags: [String], isLoop: Bool, name: String = "") -> Sample.Kind {
        let fitting = kinds.filter { !$0.0.isDisjoint(with: tags) }
        let named = fitting.count > 1 ? guessTags(name) : []
        let found = (fitting.first { !$0.0.isDisjoint(with: named) } ?? fitting.first)?.1 ?? .other
        return found == .beats && !isLoop ? .hits : found
    }

    /// Every tag by how it is written in a name, with spaces only.
    private static let knownTags = Dictionary(uniqueKeysWithValues: Set(shelfOfTag.keys).union(kinds.flatMap(\.0)).map { ($0.replacingOccurrences(of: "-", with: " "), $0) })
    private static let mostWords = knownTags.keys.map { $0.split(separator: " ").count }.max() ?? 1
    private static let spellings = [
        "hiphop": "hip hop", "dnb": "drum and bass", "r&b": "rnb", "drum": "drums", "kick": "kicks", "snare": "snares", "hat": "hats", "clap": "claps",
        "perc": "percussion", "vocal": "vocals", "vox": "vocals", "pad": "pads", "lead": "leads", "chord": "chords", "riser": "risers", "shaker": "shakers", "scratch": "scratches", "songstarter": "songstarters", "synths": "synth", "groove": "grooves", "top": "tops", "hihat": "hats", "horn": "horns", "string": "strings", "stab": "stabs", "sfx": "fx"]

    /// Without Splice's own tags, the pack, folder and file names say a lot too.
    static func guessTags(_ path: String) -> [String] {
        let words = path.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "&") }
        var found = Set<String>()
        for start in words.indices {
            if let tag = spellings[String(words[start])] { found.insert(tag) }
            for end in start..<min(start + mostWords, words.count) {
                if let tag = knownTags[words[start...end].joined(separator: " ")] { found.insert(tag) }
            }
        }
        return found.sorted()
    }

    // MARK: Splice's database

    private struct Record {
        var path: String, tags: [String], isLoop: Bool, bpm: Int?, key: String?, pack: String?, packGenre: String?
    }

    /// File names can spell the same letter in two ways.
    private static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

    private static func databases(_ accounts: URL) -> [URL] {
        guard let all = FileManager.default.enumerator(at: accounts, includingPropertiesForKeys: nil) else { return [] }
        return all.compactMap { $0 as? URL }.filter { $0.lastPathComponent == "sounds.db" }
    }

    /// Works on a private copy, so a running Splice is never disturbed.
    private static func read(_ database: URL) -> [Record] {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("trove-samples-" + UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("sounds.db")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: database, to: copy)
        } catch { return [] }
        try? files.copyItem(atPath: database.path + "-wal", toPath: copy.path + "-wal") // the newest changes

        var db: OpaquePointer?, query: OpaquePointer?
        defer { sqlite3_finalize(query); sqlite3_close(db) }
        let sql = """
            SELECT s.local_path, s.tags, s.sample_type, s.bpm, s.audio_key, s.chord_type, p.name, p.genre
            FROM samples s LEFT JOIN packs p ON p.uuid = s.pack_uuid WHERE s.local_path IS NOT NULL AND s.local_path != ''
            """
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return [] }
        func text(_ column: Int32) -> String? { sqlite3_column_text(query, column).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 } }
        func number(_ column: Int32) -> Int? { let n = Int(sqlite3_column_int64(query, column)); return n > 0 ? n : nil }
        var records: [Record] = []
        while sqlite3_step(query) == SQLITE_ROW {
            guard let path = text(0) else { continue }
            let scale = switch text(5) { case "minor": " min"; case "major": " maj"; default: "" }
            records.append(Record(
                path: path, tags: (text(1) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() },
                isLoop: text(2) != "oneshot", bpm: number(3), key: text(4).map { $0.prefix(1).uppercased() + $0.dropFirst() + scale },
                pack: text(6), packGenre: text(7)?.lowercased()))
        }
        return records
    }
}
