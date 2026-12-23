import CoreServices
import Foundation

/// Reports folders whose contents changed, using the same system service Spotlight relies on.
final class ChangeWatcher {
    struct Change { var path: String; var recursive: Bool; var arrival = DispatchTime.now() }

    private var stream: FSEventStreamRef?
    private let handler: ([Change], UInt64) -> Void

    init(root: String, since: UInt64, latency: Double = 0.5, queue: DispatchQueue, handler: @escaping ([Change], UInt64) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info, count > 0 else { return }
            let watcher = Unmanaged<ChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            var changes: [Change] = []
            for i in 0..<count {
                guard flags[i] & UInt32(kFSEventStreamEventFlagHistoryDone) == 0, var path = list[i] as? String else { continue }
                while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                if path == "/System/Volumes/Data" { path = "/" } else if path.hasPrefix("/System/Volumes/Data/") { path.removeFirst("/System/Volumes/Data".count) }
                changes.append(.init(path: path, recursive: flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0))
            }
            watcher.handler(changes, ids[count - 1])
        }
        stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, since, latency,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    static var currentEvent: UInt64 { FSEventsGetCurrentEventId() }

    /// Identifies the volume's change history; a different value means old event numbers are useless.
    static func historyID(for path: String) -> String {
        var info = stat()
        guard stat(path == "/" ? "/System/Volumes/Data" : path, &info) == 0,
              let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else { return "" }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
