import CoreServices
import Foundation

/// Watches the one folder on screen and reports changes almost immediately.
public final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .userInitiated)
    private var watcher: ChangeWatcher?
    private var timer: DispatchSourceTimer?

    /// - Parameter isRecursive: also reports changes anywhere further down.
    /// - Parameter pollInterval: network drives do not report changes made by other computers,
    ///   so there `onChange` is simply called this often, in seconds.
    public init(_ folder: String, isRecursive: Bool = false, pollInterval: Double = 2, onChange: @escaping @Sendable () -> Void) {
        // Asking an unreachable network drive can take long, so nothing here runs on the caller's thread.
        queue.async { [self] in
            var volume = statfs()
            if statfs(folder, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) == 0 {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval)
                timer.setEventHandler(handler: onChange)
                timer.resume()
                self.timer = timer
            }
            let resolved = realpath(folder, nil)
            defer { free(resolved) }
            let path = resolved.map { String(cString: $0) } ?? folder
            watcher = ChangeWatcher(root: path, since: UInt64(kFSEventStreamEventIdSinceNow), latency: 0.05, queue: queue) { changes, _ in
                // The folder itself, or a direct subfolder, whose date is shown in the list.
                if isRecursive || changes.contains(where: { $0.recursive || $0.path == path || ($0.path as NSString).deletingLastPathComponent == path }) { onChange() }
            }
        }
    }

    deinit {
        timer?.cancel()
        if let watcher { queue.async { watcher.stop() } }
    }

    /// Call before letting go of the watcher.
    public func stop() {
        queue.async { [self] in
            watcher?.stop(); watcher = nil
            timer?.cancel(); timer = nil
        }
    }
}
