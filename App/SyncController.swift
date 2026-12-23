import AppKit
import FileCore

/// Keeps one folder in sync with a network drive while Trove is open: when the drive connects,
/// when something changes on this Mac, and every half minute for changes made on the other computer.
@MainActor
final class SyncController {
    enum State: Equatable { case notConnected, syncing(String?), done(Date), failed(String) }

    let folder: URL
    let driveName: String
    private(set) var state = State.notConnected { didSet { if state != oldValue { onChange?() } } }
    private(set) var report = FolderSync.Report()
    var onChange: (() -> Void)?

    private let mountPoint: @Sendable () -> String?
    private let support: URL
    private var watcher: FolderWatcher?
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var isRunning = false
    private var isWanted = false
    /// Set for good when the sync is turned off or another folder is chosen.
    private let cancelled = Cancellation()
    /// Whether the next run also tries what failed a moment ago.
    private var retriesAll = false
    private var observers: [NSObjectProtocol] = []
    private var decisions: [String: FolderSync.Decision] = [:]

    /// - Parameter mountPoint: where the drive is connected right now, if it is.
    init(folder: URL, driveName: String, support: URL, mountPoint: (@Sendable () -> String?)? = nil) {
        self.folder = folder
        self.driveName = driveName
        self.support = support
        self.mountPoint = mountPoint ?? { NetworkDrive.mountPoint(ofShare: driveName) }
    }

    func start() {
        watcher = FolderWatcher(folder.path, isRecursive: true) { [weak self] in Task { @MainActor in self?.changed() } }
        timer = .scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.run() } }
        timer?.tolerance = 5
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncNow() }
            })
        }
        syncNow()
    }

    /// Ends for good; what is being copied right now is still finished.
    func stop() {
        cancelled.set()
        onChange = nil
        watcher?.stop()
        timer?.invalidate()
        pending?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    /// Waits until saving has settled before looking at the files.
    private func changed() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { run() }
        }
    }

    func decide(_ decision: FolderSync.Decision, for paths: [String]) {
        for path in paths { decisions[path] = decision }
        run()
    }

    func syncNow() {
        retriesAll = true
        run()
    }

    private func run() {
        guard !cancelled.isSet else { return }
        guard !isRunning else { isWanted = true; return }
        guard let mount = mountPoint() else { state = .notConnected; return }
        isRunning = true
        let name = folder.lastPathComponent, mountPoint = mountPoint, cancelled = cancelled, answers = decisions
        let attempts = retriesAll ? [:] : report.attempts, notes = support.appendingPathComponent("Sync")
        decisions = [:]
        retriesAll = false
        let sync = FolderSync(local: folder, remote: URL(fileURLWithPath: mount).appendingPathComponent(name),
                              stateFile: notes.appendingPathComponent(FolderSync.stateName(folder, drive: driveName)),
                              oldStateFile: notes.appendingPathComponent("\(driveName)-\(name).json"),
                              localBackups: support.appendingPathComponent("Sync Backups/\(name)"),
                              remoteBackups: URL(fileURLWithPath: mount).appendingPathComponent("Trove Backups/\(name)"),
                              isConnected: { !cancelled.isSet && mountPoint() == mount })
        Task {
            let result = await Task.detached(priority: .utility) { [weak self] in
                Result { try sync.run(decisions: answers, attempts: attempts) { file in Task { @MainActor in if self?.isRunning == true { self?.state = .syncing(file) } } } }
            }.value
            isRunning = false
            switch result {
            case .success(let report):
                self.report = report
                state = .done(Date())
            case .failure(let error):
                decisions.merge(answers) { newer, _ in newer }
                state = error as? FolderSync.Problem == .notConnected ? .notConnected : .failed(error.localizedDescription)
            }
            if isWanted { isWanted = false; run() }
        }
    }

    // MARK: Words

    var goneCount: Int { report.goneHere.count + report.goneThere.count }

    var summary: String {
        switch state {
        case .notConnected: return "\(driveName) not connected"
        case .syncing(let file): return "Syncing…" + (file.map { " " + ($0 as NSString).lastPathComponent } ?? "")
        case .failed(let reason): return "Sync failed: \(reason)"
        case .done(let date):
            if let first = report.failures.first {
                let count = report.failures.count
                return "\(count) \(count == 1 ? "item" : "items") not synced. \((first.name as NSString).lastPathComponent): \(first.reason)"
            }
            if goneCount > 0 { return "\(goneCount) \(goneCount == 1 ? "deletion" : "deletions") to review" }
            return "Synced \(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))"
        }
    }

    var symbol: String {
        switch state {
        case .notConnected: "wifi.slash"
        case .syncing: "arrow.triangle.2.circlepath"
        case .failed: "exclamationmark.triangle"
        case .done: report.failures.isEmpty && goneCount == 0 ? "checkmark.circle" : "exclamationmark.triangle"
        }
    }

    /// Asks what to do with items that are gone on one side.
    func reviewDeletions(in window: NSWindow) {
        let here = report.goneHere, there = report.goneThere
        guard goneCount > 0 else { return }
        func list(_ title: String, _ paths: [String]) -> String {
            paths.isEmpty ? "" : title + "\n" + paths.prefix(8).map { "• " + $0 }.joined(separator: "\n") + (paths.count > 8 ? "\n…and \(paths.count - 8) more" : "")
        }
        let alert = NSAlert()
        alert.messageText = "Delete these on the other side too?"
        alert.informativeText = [list("Deleted on this Mac, still on \(driveName):", here), list("Deleted on \(driveName), still on this Mac:", there),
                                 "Deleted files are kept in Trove's backups for up to 30 days."].filter { !$0.isEmpty }.joined(separator: "\n\n")
        alert.addButton(withTitle: "Bring Them Back")
        alert.addButton(withTitle: "Delete on Both")
        alert.addButton(withTitle: "Later")
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertThirdButtonReturn { return }
            self?.decide(answer == .alertFirstButtonReturn ? .bringBack : .delete, for: here + there)
        }
    }
}
