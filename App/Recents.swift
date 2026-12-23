import Foundation

/// Recently opened files, from the same system records Finder's Recents uses.
@MainActor
final class Recents {
    var onChange: (() -> Void)?
    private(set) var items: [FileItem] = []
    private(set) var isLoading = true
    private let query = NSMetadataQuery()
    private var gathering: Task<Void, Never>?
    private static let limit = 200

    private let isFixed: Bool

    /// - Parameter fixed: shown instead of the real recent files, for demos.
    init(fixed: [FileItem]? = nil) {
        isFixed = fixed != nil
        if let fixed { items = fixed; isLoading = false }
    }

    func start() {
        guard !isFixed else { return }
        let since = Calendar.current.date(byAdding: .month, value: -6, to: Date())! as NSDate
        query.predicate = NSPredicate(format: "%K >= %@", NSMetadataItemLastUsedDateKey, since)
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
        query.notificationBatchingInterval = 1
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            NotificationCenter.default.addObserver(self, selector: #selector(collect), name: name, object: query)
        }
        query.start()
    }

    @objc private func collect() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        let library = NSHomeDirectory() + "/Library/"
        var found: [(String, Date)] = []
        for i in 0..<query.resultCount where found.count < Self.limit * 2 {
            guard let result = query.result(at: i) as? NSMetadataItem,
                  let path = result.value(forAttribute: NSMetadataItemPathKey) as? String, !path.hasPrefix(library),
                  let opened = result.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date else { continue }
            found.append((path, opened))
        }
        gathering?.cancel()
        gathering = Task {
            let limit = Self.limit
            let new = await Task.detached {
                Array(found.lazy.compactMap { FileItem(url: URL(fileURLWithPath: $0.0), date: $0.1) }
                    .filter { !$0.isFolder && !$0.isHidden && $0.url.pathExtension != "app" }.prefix(limit))
            }.value
            guard !Task.isCancelled, new != items || isLoading else { return }
            items = new
            isLoading = false
            onChange?()
        }
    }
}
