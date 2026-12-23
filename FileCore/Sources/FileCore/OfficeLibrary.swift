import Foundation

/// The Office apps and the documents that belong to them.
public enum OfficeApp: String, CaseIterable, Sendable {
    case word, powerpoint, excel

    public var extensions: Set<String> {
        switch self {
        case .word: ["docx", "doc", "docm", "dotx", "dot", "rtf", "odt"]
        case .powerpoint: ["pptx", "ppt", "pptm", "ppsx", "pps", "potx", "odp"]
        case .excel: ["xlsx", "xls", "xlsm", "xlsb", "xltx", "csv", "ods"]
        }
    }
    public func isDocument(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
}

public enum OfficeLibrary {
    /// The files in the folder and the folders inside it, the newest first.
    /// - Parameter limit: how many other files come along; the app's own documents are all there.
    public static func files(in folder: URL, for app: OfficeApp, limit: Int = 3000) -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isPackageKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [(URL, Date)] = []
        for case let url as URL in all {
            // While a document is open, Office keeps a small file named "~$…" beside it.
            guard !url.lastPathComponent.hasPrefix("~$"), let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true || values.isPackage == true else { continue }
            found.append((url, values.contentModificationDate ?? .distantPast))
        }
        var others = 0
        return found.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path < $1.0.path }.map(\.0).filter { url in
            if app.isDocument(url) { return true }
            others += 1
            return others <= limit
        }
    }
}
