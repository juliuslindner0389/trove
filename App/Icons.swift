import AppKit
import UniformTypeIdentifiers

/// File icons, with folders recolored to match the palette.
@MainActor
enum Icons {
    private static var cache: [String: NSImage] = [:]
    /// Folders whose system icon carries a symbol, such as Downloads.
    private static let special: Set<String> = {
        let home = NSHomeDirectory()
        let inHome = ["", "/Desktop", "/Documents", "/Downloads", "/Library", "/Movies", "/Music", "/Pictures", "/Public", "/Applications"].map { home + $0 }
        return Set(inHome + ["/Applications", "/Applications/Utilities", "/Library", "/System", "/Users"])
    }()

    static func icon(for item: FileItem) -> NSImage {
        item.isFolder ? folder(item.url.path) : file(item.url)
    }

    /// - Parameter isPinned: pinned folders also get Drive's logo when they are somewhere inside Drive; in lists that would be on every row.
    static func folder(_ path: String, isPinned: Bool = false) -> NSImage {
        guard GoogleDrive.folders.contains(path) || GoogleDrive.inside(path) == "" || isPinned && GoogleDrive.contains(path), let badge = GoogleDrive.badge else { return plainFolder(path) }
        return cached("drive:" + path) { badged(plainFolder(path), with: badge) }
    }

    /// The line symbol of an added folder in the sidebar.
    static func symbol(for path: String) -> String {
        if path.hasPrefix("/Volumes/"), path.split(separator: "/").count == 2 { return "externaldrive" }
        if path == "/" { return "internaldrive" }
        return symbols[path] ?? "folder"
    }
    private static let symbols: [String: String] = {
        let home = NSHomeDirectory()
        return [
            "/Applications": "square.grid.2x2", home + "/Applications": "square.grid.2x2", "/Applications/Utilities": "wrench.and.screwdriver",
            home: "person", home + "/Desktop": "menubar.dock.rectangle", home + "/Documents": "doc", home + "/Downloads": "arrow.down.circle",
            home + "/Movies": "film", home + "/Music": "music.note", home + "/Pictures": "photo", home + "/Public": "person.2", home + "/Library": "building.columns",
        ]
    }()

    private static func badged(_ icon: NSImage, with badge: NSImage) -> NSImage {
        NSImage(size: icon.size, flipped: false) { rect in
            icon.draw(in: rect)
            let side = rect.width * 0.5
            badge.draw(in: NSRect(x: rect.maxX - side, y: rect.minY, width: side, height: side))
            return true
        }
    }

    private static func plainFolder(_ path: String) -> NSImage {
        if path == "/" { return cached("/") { NSWorkspace.shared.icon(forFile: "/") } }
        guard special.contains(path) else { return cached("folder") { tinted(NSWorkspace.shared.icon(for: .folder)) } }
        return cached("folder:" + path) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            return path == NSHomeDirectory() ? icon : tinted(icon)
        }
    }

    private static func file(_ url: URL) -> NSImage {
        let type = url.pathExtension.lowercased()
        // Apps have individual icons; other files share one per type.
        if type == "app" || type.isEmpty { return cached(url.path) { NSWorkspace.shared.icon(forFile: url.path) } }
        return cached("." + type) { NSWorkspace.shared.icon(for: UTType(filenameExtension: type) ?? .data) }
    }

    /// Folders are drawn again in the new color; the pictures stay the same objects, so nobody has to fetch them.
    static func recolor() { cache.values.forEach { $0.recache() } }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let hit = cache[key] { return hit }
        if cache.count > 2000 { cache.removeAll() }
        let image = make()
        cache[key] = image
        return image
    }

    private static func tinted(_ icon: NSImage) -> NSImage {
        NSImage(size: icon.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            icon.draw(in: rect)
            context.setBlendMode(.color)
            context.setFillColor(Theme.folder.cgColor)
            context.fill(rect)
            icon.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            context.endTransparencyLayer()
            return true
        }
    }
}
