import AppKit

enum FullDiskAccess {
    /// Only apps with Full Disk Access can open this system file. Nothing is read from it.
    static var isGranted: Bool {
        let file = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard file >= 0 else { return false }
        close(file)
        return true
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
