import Foundation

public struct PathSuggestion: Sendable, Equatable {
    public var path: String
    public var isFolder: Bool
    public init(path: String, isFolder: Bool) { self.path = path; self.isFolder = isFolder }
}

/// Suggests files and folders for a path that is being typed.
public enum PathCompleter {
    /// The full path for typed text, or nil when it is just a name rather than a path.
    public static func expand(_ text: String, home: String = NSHomeDirectory()) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "~" { return home }
        if text.hasPrefix("~/") { return home + text.dropFirst() }
        return text.hasPrefix("/") ? text : nil
    }

    /// Folders come before files, and names that start with the typed part before those that contain it.
    /// When the text already names a folder, its contents follow.
    public static func suggestions(for text: String, limit: Int = 8, home: String = NSHomeDirectory()) -> [PathSuggestion] {
        guard let path = expand(text, home: home), let slash = path.lastIndex(of: "/") else { return [] }
        let folder = slash == path.startIndex ? "/" : String(path[..<slash])
        let typed = String(path[path.index(after: slash)...])
        var found = matches(typed, in: folder).filter { $0.path != path }
        var isFolder: ObjCBool = false
        if !typed.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
            found += matches("", in: path)
        }
        return Array(found.prefix(limit))
    }

    private static func matches(_ typed: String, in folder: String) -> [PathSuggestion] {
        let wanted = Fold.string(typed)
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey])) ?? []
        let ranked: [(rank: Int, name: String, isFolder: Bool)] = entries.compactMap { entry in
            let name = entry.lastPathComponent, folded = Fold.string(name)
            let starts = folded.hasPrefix(wanted)
            guard starts || folded.contains(wanted) else { return nil }
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey])
            // Hidden items only show up once their name is being typed.
            if values?.isHidden == true, wanted.isEmpty || !starts { return nil }
            let isFolder = values?.isDirectory ?? false
            return ((starts ? 0 : 2) + (isFolder ? 0 : 1), name, isFolder)
        }
        return ranked.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { PathSuggestion(path: (folder == "/" ? "" : folder) + "/" + $0.name, isFolder: $0.isFolder) }
    }
}
