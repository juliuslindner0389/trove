import AppKit
import QuickLookThumbnailing

/// Small previews of files, made by the system and kept while the app runs.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    // The date and the size are part of the key, so an edited picture gets a new preview. For recent files the date only tells when they were opened.
    private static func key(_ item: FileItem, _ size: CGSize) -> NSString {
        "\(item.url.path)|\(item.date?.timeIntervalSinceReferenceDate ?? 0)|\(item.size ?? 0)|\(Int(size.width))" as NSString
    }

    static func ready(_ item: FileItem, size: CGSize) -> NSImage? { cache.object(forKey: key(item, size)) }

    static func make(_ item: FileItem, size: CGSize) async -> NSImage? {
        if let ready = ready(item, size: size) { return ready }
        let url = item.url
        guard !(await Task.detached { isOnlyInCloud(url) }.value), !Task.isCancelled else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: size, scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        let preview = await withTaskCancellationHandler {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        } onCancel: { QLThumbnailGenerator.shared.cancel(request) }
        guard let image = preview?.nsImage else { return nil }
        cache.setObject(image, forKey: key(item, size), cost: Int(size.width * size.height) * 16) // four bytes a pixel at double resolution
        return image
    }

    /// Making a preview would download the file.
    private nonisolated static func isOnlyInCloud(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
