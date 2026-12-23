import AppKit
import SQLite3

/// Knows which folders Google Drive keeps in sync and marks them with its logo.
/// Drive stores nothing on the folders themselves; its own settings list them.
@MainActor
enum GoogleDrive {
    private(set) static var folders: Set<String> = []

    #if DEBUG
    static var demoFolders: Set<String>?
    #endif

    // MARK: Drive's own folder

    /// Splits a path at Drive's own folder, "~/Library/CloudStorage/GoogleDrive-" and the account's address, or the link to it in the home folder.
    /// Returns what follows, which is empty for the folder itself, or nil for places outside.
    nonisolated static func inside(_ path: String, home: String = NSHomeDirectory()) -> String? {
        for start in [home + "/Library/CloudStorage/GoogleDrive-", home + "/Google Drive"] where path.hasPrefix(start) {
            let rest = path.dropFirst(start.count)
            if start.hasSuffix("Drive"), !rest.isEmpty, rest.first != "/" { continue }
            return rest.firstIndex(of: "/").map { String(rest[rest.index(after: $0)...]) } ?? ""
        }
        return nil
    }

    /// Everything Drive keeps in sync gets its logo when it is pinned.
    static func contains(_ path: String) -> Bool { folders.contains(path) || inside(path) != nil }

    /// The name to show. Drive's own folder is called "Google Drive", not by the account's address.
    nonisolated static func name(of path: String) -> String {
        if inside(path) == "" { return "Google Drive" }
        // A network drive may have stopped answering, so it is not asked for the names of its folders.
        return path.hasPrefix("/Volumes/") ? (path as NSString).lastPathComponent : FileManager.default.displayName(atPath: path)
    }

    /// A path to read, not to use: short, and without the account's address.
    nonisolated static func readable(_ path: String) -> String {
        guard let rest = inside(path) else { return (path as NSString).abbreviatingWithTildeInPath }
        return rest.isEmpty ? "Google Drive" : "Google Drive/" + rest
    }

    /// Reads the list again. Returns whether it changed.
    static func refresh() async -> Bool {
        #if DEBUG
        if let demoFolders { defer { folders = demoFolders }; return folders != demoFolders }
        #endif
        let found = await Task.detached { readFolders() }.value
        guard found != folders else { return false }
        folders = found
        return true
    }

    /// Drive's logo from the installed app, or nil when Drive is not installed.
    static let badge: NSImage? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.drivefs").flatMap {
        NSImage(contentsOf: $0.appendingPathComponent("Contents/Resources/drive_logo_with_circular_white_background.png"))
    }

    private nonisolated static func readFolders() -> Set<String> {
        let home = NSHomeDirectory()
        // Drive's own folders, one per account.
        let cloud = home + "/Library/CloudStorage"
        var found = Set(((try? FileManager.default.contentsOfDirectory(atPath: cloud)) ?? [])
            .filter { $0.hasPrefix("GoogleDrive-") }.map { cloud + "/" + $0 })

        // Folders on this Mac that Drive keeps in sync. Opened read-only.
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let path = home + "/Library/Application Support/Google/DriveFS/root_preference_sqlite.db"
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return found }
        sqlite3_busy_timeout(database, 500)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT last_seen_absolute_path FROM roots", -1, &statement, nil) == SQLITE_OK else { return found }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { found.insert(String(cString: text)) }
        }
        return found
    }
}
