import AppKit
import FileCore

/// Carries out moves, copies and deletions, asks when names clash, and keeps them undoable.
@MainActor
final class FileActions {
    weak var window: NSWindow?
    /// Called when work starts or ends; `finished` means files changed.
    var onChange: ((_ finished: Bool) -> Void)?
    /// What is going on right now, for the status bar.
    private(set) var activity: String?
    private(set) var running = 0
    var transfer = FileTransfer()

    // MARK: Drops

    /// The files being dragged and the answers for the folders they were over, so the disk is not asked again with every move of the mouse.
    private var drop: (number: Int, files: [URL], answers: [String: (NSDragOperation) -> NSDragOperation])?

    static func files(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// As in Finder: move on the same disk, copy to another; Option forces a copy, Command a move.
    func operation(for drag: NSDraggingInfo, into folder: URL) -> NSDragOperation {
        if drop?.number != drag.draggingSequenceNumber { drop = (drag.draggingSequenceNumber, Self.files(drag.draggingPasteboard), [:]) }
        let answer = drop?.answers[folder.path] ?? Self.rule(for: drop?.files ?? [], into: folder)
        drop?.answers[folder.path] = answer
        return answer(drag.draggingSourceOperationMask)
    }

    private static func rule(for files: [URL], into folder: URL) -> (NSDragOperation) -> NSDragOperation {
        guard !files.isEmpty, FileManager.default.isWritableFile(atPath: folder.path), !FileTransfer.isInside(folder, anyOf: files) else { return { _ in [] } }
        let place = folder.standardizedFileURL.path
        let staysHere = files.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == place }
        let sameDisk = files.allSatisfy { FileTransfer.isSameVolume($0, folder) }
        return { mask in
            if mask == .copy { return .copy }
            let canMove = mask.contains(.move) || mask.contains(.generic)
            if staysHere { return [] }
            if !sameDisk, mask.contains(.copy) { return .copy }
            return canMove ? .move : mask.contains(.copy) ? .copy : []
        }
    }

    func accept(_ drag: NSDraggingInfo, into folder: URL) -> Bool {
        let operation = operation(for: drag, into: folder)
        let files = drop?.files ?? []
        drop = nil
        guard !operation.isEmpty else { return false }
        put(files, into: folder, move: operation == .move)
        return true
    }

    // MARK: Actions

    func put(_ files: [URL], into folder: URL, move: Bool) {
        guard !files.isEmpty else { return }
        // Looking for clashes can take long too, and the window has to stay until it is done.
        running += 1
        Task {
            defer { running -= 1; if running == 0 { activity = nil }; onChange?(false) }
            let clashes = await Task.detached { FileTransfer.conflicts(files, in: folder, move: move) }.value
            var choice = FileTransfer.Conflict.keepBoth
            if !clashes.isEmpty {
                guard let answer = await ask(about: clashes, in: folder) else { return }
                choice = answer
            }
            let conflict = choice, transfer = transfer
            await run(move ? "Moving" : "Copying", files.count, undoName: move ? "Move" : "Copy") {
                transfer.transfer(files, into: folder, move: move, conflict: conflict)
            }
        }
    }

    func trash(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let transfer = transfer
        Task { await run("Deleting", files.count, undoName: "Delete") { transfer.trash(files) } }
    }

    private func run(_ verb: String, _ count: Int, undoName: String, _ work: @escaping @Sendable () -> FileTransfer.Outcome) async {
        begin("\(verb) \(count.formatted()) \(count == 1 ? "item" : "items")…")
        let outcome = await Task.detached(priority: .userInitiated, operation: work).value
        if !outcome.steps.isEmpty, let undo = window?.undoManager {
            undo.registerUndo(withTarget: self) { actions in MainActor.assumeIsolated { actions.undo(outcome.steps) } }
            undo.setActionName(undoName)
        }
        end()
        report(outcome.failures, "Some items could not be processed")
    }

    /// One undo waits for the other, in all windows, because it may need what the first one puts back.
    private static var lastUndo: Task<Void, Never>?

    private func undo(_ steps: [FileTransfer.Step]) {
        let transfer = transfer, before = Self.lastUndo
        begin("Undoing…")
        Self.lastUndo = Task {
            await before?.value
            let failures = await Task.detached { transfer.undo(steps) }.value
            end()
            report(failures, "Some items could not be put back")
        }
    }

    private func begin(_ text: String) { running += 1; activity = text; onChange?(false) }
    private func end() { running -= 1; if running == 0 { activity = nil }; onChange?(true) }

    // MARK: Messages

    private func ask(about clashes: [URL], in folder: URL) async -> FileTransfer.Conflict? {
        guard let window else { return nil }
        // The question brings back a window that was closed meanwhile.
        let wasClosed = !window.isVisible && !window.isMiniaturized && !NSApp.isHidden
        defer { if wasClosed { window.orderOut(nil) } }
        let place = GoogleDrive.name(of: folder.path)
        let alert = NSAlert()
        alert.messageText = clashes.count == 1 ? "“\(clashes[0].lastPathComponent)” already exists in “\(place)”"
            : "\(clashes.count.formatted()) items already exist in “\(place)”"
        alert.informativeText = "Keep Both adds a number to the new name. Replace moves the existing \(clashes.count == 1 ? "item" : "items") to the Trash."
        for title in ["Keep Both", "Replace", "Skip", "Cancel"] { alert.addButton(withTitle: title) }
        alert.buttons[3].keyEquivalent = "\u{1b}"
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        case .alertThirdButtonReturn: return .skip
        default: return nil
        }
    }

    private func report(_ failures: [FileTransfer.Failure], _ title: String) {
        guard !failures.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        var lines = failures.prefix(5).map { "\($0.name): \($0.reason)" }
        if failures.count > 5 { lines.append("and \((failures.count - 5).formatted()) more") }
        alert.informativeText = lines.joined(separator: "\n")
        alert.beginSheetModal(for: window)
    }
}
