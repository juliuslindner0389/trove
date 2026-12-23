import AppKit

/// A Finder tag: its name and one of Finder's seven colors.
struct FileTag: Sendable, Equatable {
    let name: String
    /// Finder's own numbering; 0 means a tag without a color.
    let colorIndex: Int

    var color: NSColor? { Theme.tags[colorIndex] }

    /// Finder's order in its sidebar.
    static let sidebarOrder = [6, 7, 5, 2, 4, 3, 1]

    /// The user's name for a color, as set in Finder.
    @MainActor static func name(of colorIndex: Int) -> String { NSWorkspace.shared.fileLabels[colorIndex] }

    private static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// Reads the tags stored on the file. Each one is saved as "Name\n<color number>".
    static func read(_ path: String) -> [FileTag] {
        let size = getxattr(path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, 0) }
        guard count > 0, let entries = try? PropertyListSerialization.propertyList(from: data.prefix(count), format: nil) as? [String] else { return [] }
        return entries.map { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1)
            return FileTag(name: parts.first.map(String.init) ?? "", colorIndex: parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        }
    }
}

/// Overlapping dots like Finder's; the newest tag is in front.
final class TagDotsView: NSView {
    private static let dot: CGFloat = 10, step: CGFloat = 6

    var tags: [FileTag] = [] {
        didSet {
            guard tags != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            setAccessibilityElement(!tags.isEmpty)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Tags: " + tags.map(\.name).joined(separator: ", "))
        }
    }

    private var shown: ArraySlice<FileTag> { tags.suffix(3) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: shown.isEmpty ? 0 : Self.dot + CGFloat(shown.count - 1) * Self.step + 2, height: Self.dot + 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, tag) in shown.enumerated() {
            let circle = NSBezierPath(ovalIn: NSRect(x: 1 + CGFloat(i) * Self.step, y: (bounds.height - Self.dot) / 2, width: Self.dot, height: Self.dot))
            (tag.color ?? Theme.content).setFill()
            circle.fill()
            (tag.color == nil ? NSColor.secondaryLabelColor : Theme.content).setStroke()
            circle.stroke()
        }
    }
}
