import Foundation

public enum FileKind: String, CaseIterable, Sendable {
    case folder, app, image, video, audio, pdf, document, spreadsheet, presentation, archive, code

    init?(alias: String) {
        let singular = alias.hasSuffix("s") ? String(alias.dropLast()) : alias
        switch singular {
        case "dir", "directory": self = .folder
        case "application": self = .app
        case "photo", "picture", "img": self = .image
        case "movie", "film": self = .video
        case "music", "sound", "song": self = .audio
        case "doc", "text": self = .document
        case "sheet", "excel": self = .spreadsheet
        case "slide", "powerpoint": self = .presentation
        case "zip": self = .archive
        default: self.init(rawValue: singular)
        }
    }

    var extensions: Set<String> {
        switch self {
        case .folder: []
        case .app: ["app"]
        case .image: ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "webp", "svg", "bmp", "raw", "dng", "cr2", "nef", "arw", "psd", "ico", "icns", "avif"]
        case .video: ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "wmv", "flv"]
        case .audio: ["mp3", "m4a", "wav", "aif", "aiff", "flac", "aac", "ogg", "opus", "mid", "midi", "caf"]
        case .pdf: ["pdf"]
        case .document: ["pdf", "doc", "docx", "pages", "txt", "rtf", "rtfd", "md", "odt", "tex", "epub"]
        case .spreadsheet: ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]
        case .presentation: ["ppt", "pptx", "key", "odp"]
        case .archive: ["zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso", "zst"]
        case .code: ["swift", "c", "h", "m", "mm", "cpp", "hpp", "rs", "go", "py", "js", "jsx", "ts", "tsx", "java", "kt", "rb", "php", "cs", "html", "css", "scss", "json", "yml", "yaml", "toml", "xml", "sh", "zsh", "sql", "lua", "ipynb"]
        }
    }
}

/// What the user typed, e.g. `invoice type:pdf after:2026-01 size:>5mb in:~/Documents`.
public struct SearchQuery: Sendable, Equatable {
    public var terms: [String] = []
    public var extensions: Set<String> = []
    public var includesFolders = false
    public var minSize: Int64?
    public var maxSize: Int64?
    public var after: Date?
    public var before: Date?
    /// Limit to everything below this path.
    public var folderPath: String?
    /// Limit to everything below any folder with this name.
    public var folderName: String?

    public init() {}

    public init(parsing text: String, now: Date = Date(), calendar: Calendar = .current, home: String = NSHomeDirectory()) {
        for token in Self.tokenize(text) {
            guard !token.quoted, let colon = token.text.firstIndex(of: ":") else { addTerm(token.text); continue }
            let key = token.text[..<colon].lowercased()
            let value = String(token.text[token.text.index(after: colon)...])
            switch key {
            case "type", "kind":
                for part in value.lowercased().split(separator: ",").map(String.init) {
                    if let kind = FileKind(alias: part) {
                        extensions.formUnion(kind.extensions)
                        if kind == .folder { includesFolders = true }
                    } else { extensions.insert(part) }
                }
            case "ext":
                for part in value.lowercased().split(separator: ",") { extensions.insert(part.hasPrefix(".") ? String(part.dropFirst()) : String(part)) }
            case "in":
                guard !value.isEmpty else { break }
                if value.contains("/") || value == "~" {
                    var path = value.hasPrefix("~") ? home + value.dropFirst() : value
                    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                    folderPath = path
                } else { folderName = Fold.string(value) }
            case "size":
                if value.hasPrefix("<") { maxSize = Self.bytes(value.dropFirst()) }
                else { minSize = Self.bytes(value.hasPrefix(">") ? value.dropFirst() : value[...]) }
            case "after", "since": after = Self.date(value, now: now, calendar: calendar)
            case "before": before = Self.date(value, now: now, calendar: calendar)
            default: addTerm(token.text)
            }
        }
    }

    public var isEmpty: Bool { self == SearchQuery() }

    private mutating func addTerm(_ text: String) {
        let folded = Fold.string(text)
        if !folded.isEmpty { terms.append(folded) }
    }

    /// Splits on spaces; quotes keep words together, also after a filter: `in:"My Folder"`.
    private static func tokenize(_ text: String) -> [(text: String, quoted: Bool)] {
        var tokens: [(String, Bool)] = []
        var current = "", inside = false, startedQuoted = false
        for character in text {
            if character == "\"" || character == "“" || character == "”" {
                if current.isEmpty { startedQuoted = true }
                inside.toggle()
            } else if character.isWhitespace, !inside {
                if !current.isEmpty { tokens.append((current, startedQuoted)) }
                current = ""; startedQuoted = false
            } else { current.append(character) }
        }
        if !current.isEmpty { tokens.append((current, startedQuoted)) }
        return tokens
    }

    private static func bytes(_ text: Substring) -> Int64? {
        let lower = text.lowercased()
        let digits = lower.prefix { $0.isNumber || $0 == "." || $0 == "," }
        guard let number = Double(digits.replacingOccurrences(of: ",", with: ".")) else { return nil }
        let factor: Double
        switch lower.dropFirst(digits.count) {
        case "", "b": factor = 1
        case "k", "kb": factor = 1e3
        case "m", "mb": factor = 1e6
        case "g", "gb": factor = 1e9
        case "t", "tb": factor = 1e12
        default: return nil
        }
        let result = number * factor
        return result < 9e18 ? Int64(result) : nil
    }

    private static func date(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch text.lowercased() {
        case "today": return today
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        case "week": return calendar.date(byAdding: .day, value: -7, to: today)
        case "month": return calendar.date(byAdding: .month, value: -1, to: today)
        case "year": return calendar.date(byAdding: .year, value: -1, to: today)
        default: break
        }
        if text.hasSuffix("d"), let days = Int(text.dropLast()), (-99_999...99_999).contains(days) {
            return calendar.date(byAdding: .day, value: -days, to: today)
        }
        let parts = text.split(separator: "-").map { Int($0) }
        guard (1...3).contains(parts.count), let year = parts[0], (1900...9999).contains(year), !parts.contains(nil) else { return nil }
        let month = parts.count > 1 ? parts[1]! : 1, day = parts.count > 2 ? parts[2]! : 1
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}
