import AppKit
import FileCore

/// One row in the file list.
struct FileItem: Sendable, Equatable {
    let url: URL
    let name: String
    /// A folder you can step into; apps and other packages count as files.
    let isFolder: Bool
    let isHidden: Bool
    let size: Int64?
    let date: Date?
    let kind: String
    let tags: [FileTag]

    var location: String { GoogleDrive.readable(url.deletingLastPathComponent().path) }

    private static let keys: Set<URLResourceKey> = [
        .localizedNameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey,
    ]

    /// - Parameter date: shown instead of the modification date, e.g. when the file was last opened.
    init?(url: URL, date: Date? = nil) {
        guard let values = try? url.resourceValues(forKeys: Self.keys) else { return nil }
        let isDirectory = values.isDirectory ?? false
        self.url = url
        name = GoogleDrive.inside(url.path) == "" ? "Google Drive" : values.localizedName ?? url.lastPathComponent
        isFolder = isDirectory && !(values.isPackage ?? false)
        isHidden = values.isHidden ?? false
        size = isDirectory ? nil : values.fileSize.map(Int64.init)
        self.date = date ?? values.contentModificationDate
        kind = Self.kind(of: url, isFolder: isFolder)
        tags = FileTag.read(url.path)
    }

    init(_ hit: SearchHit) {
        url = URL(fileURLWithPath: hit.path, isDirectory: hit.isDirectory)
        name = GoogleDrive.inside(hit.path) == "" ? "Google Drive" : hit.name
        isFolder = hit.isDirectory && !hit.isPackage
        isHidden = false
        size = hit.isDirectory ? nil : hit.size
        date = hit.modified
        kind = Self.kind(of: url, isFolder: isFolder)
        tags = FileTag.read(url.path)
    }

    static func contents(of folder: URL, showHidden: Bool) throws -> [FileItem] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                    options: showHidden ? [] : .skipsHiddenFiles)
            .compactMap { FileItem(url: $0) }
    }

    /// Just the ending, e.g. "PDF"; words only where there is no useful ending.
    private static func kind(of url: URL, isFolder: Bool) -> String {
        if isFolder { return "Folder" }
        let ending = url.pathExtension.lowercased()
        return ending == "app" ? "App" : ending.isEmpty ? "File" : ending.uppercased()
    }
}
