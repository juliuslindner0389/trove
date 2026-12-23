import XCTest
@testable import FileCore

final class FileTransferTests: XCTestCase {
    private var root: URL!
    private var transfer: FileTransfer!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Transfer-\(UUID().uuidString)")
        for folder in ["a", "b", "trash"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        // Tests must not fill the real Trash.
        let bin = root.appendingPathComponent("trash")
        transfer = FileTransfer { url in
            let target = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    private func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }
    private func read(_ path: String) -> String? { (try? Data(contentsOf: url(path))).map { String(decoding: $0, as: UTF8.self) } }
    private func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url(path).path)) ?? []).sorted() }

    func testMoveAndUndo() throws {
        try write("a/one.txt", "1"); try write("a/folder/two.txt", "2")
        let result = transfer.transfer([url("a/one.txt"), url("a/folder")], into: url("b"), move: true)
        XCTAssertEqual(result.failures, []); XCTAssertEqual(names("a"), []); XCTAssertEqual(read("b/folder/two.txt"), "2")
        XCTAssertEqual(transfer.undo(result.steps), [])
        XCTAssertEqual(names("a"), ["folder", "one.txt"]); XCTAssertEqual(names("b"), [])
    }

    func testCopyKeepsOriginalAndUndoTrashesCopy() throws {
        try write("a/one.txt", "1")
        let result = transfer.transfer([url("a/one.txt")], into: url("b"), move: false)
        XCTAssertEqual(read("a/one.txt"), "1"); XCTAssertEqual(names("b"), ["one.txt"])
        XCTAssertEqual(transfer.undo(result.steps), [])
        XCTAssertEqual(names("b"), []); XCTAssertEqual(names("trash").count, 1); XCTAssertEqual(read("a/one.txt"), "1")
    }

    func testConflicts() throws {
        try write("a/one.txt", "new"); try write("b/one.txt", "old")
        XCTAssertEqual(FileTransfer.conflicts([url("a/one.txt")], in: url("b")).map(\.lastPathComponent), ["one.txt"])
        XCTAssertEqual(transfer.transfer([url("a/one.txt")], into: url("b"), move: true, conflict: .skip).steps, [])
        XCTAssertEqual(read("a/one.txt"), "new"); XCTAssertEqual(read("b/one.txt"), "old")

        _ = transfer.transfer([url("a/one.txt")], into: url("b"), move: false, conflict: .keepBoth)
        XCTAssertEqual(read("b/one.txt"), "old"); XCTAssertEqual(read("b/one 2.txt"), "new")

        let replaced = transfer.transfer([url("a/one.txt")], into: url("b"), move: true, conflict: .replace)
        XCTAssertEqual(read("b/one.txt"), "new"); XCTAssertEqual(names("a"), [])
        XCTAssertEqual(transfer.undo(replaced.steps), [])
        XCTAssertEqual(read("b/one.txt"), "old"); XCTAssertEqual(read("a/one.txt"), "new")
    }

    func testSameNamesInOneDropNeverReplaceEachOther() throws {
        try write("a/x/one.txt", "x"); try write("a/y/one.txt", "y"); try write("b/one.txt", "old")
        let result = transfer.transfer([url("a/x/one.txt"), url("a/y/one.txt")], into: url("b"), move: true, conflict: .replace)
        XCTAssertEqual(result.steps.count, 2); XCTAssertEqual(read("b/one.txt"), "x"); XCTAssertEqual(read("b/one 2.txt"), "y")
        XCTAssertEqual(names("trash").count, 1)
    }

    func testDangerousDropsAreRefused() throws {
        try write("a/x/x/deep.txt", "deep")
        XCTAssertEqual(transfer.transfer([url("a")], into: url("a/x"), move: true).failures.count, 1)
        // Replacing a/x with the a/x/x inside it would throw away the source.
        XCTAssertEqual(transfer.transfer([url("a/x/x")], into: url("a"), move: true, conflict: .replace).failures.count, 1)
        XCTAssertEqual(read("a/x/x/deep.txt"), "deep")
        XCTAssertEqual(transfer.transfer([url("a/gone")], into: url("b"), move: true).failures.count, 1)
    }

    func testSameFolder() throws {
        try write("a/one.txt", "1")
        XCTAssertEqual(transfer.transfer([url("a/one.txt")], into: url("a"), move: true).steps, [])
        _ = transfer.transfer([url("a/one.txt")], into: url("a"), move: false, conflict: .replace)
        XCTAssertEqual(names("a"), ["one 2.txt", "one.txt"])
    }

    func testTrashAndUndo() throws {
        try write("a/one.txt", "1"); try write("a/two.txt", "2")
        let result = transfer.trash([url("a/one.txt"), url("a/two.txt")])
        XCTAssertEqual(names("a"), [])
        try write("a/two.txt", "newer") // took the name meanwhile, so it must survive
        XCTAssertEqual(transfer.undo(result.steps).map(\.name), ["two.txt"])
        XCTAssertEqual(read("a/one.txt"), "1"); XCTAssertEqual(read("a/two.txt"), "newer")
    }

    func testFailedCopyLeavesNothingBehind() throws {
        try write("a/one.txt", "1")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url("b").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url("b").path) }
        XCTAssertEqual(transfer.transfer([url("a/one.txt")], into: url("b"), move: true).failures.count, 1)
        XCTAssertEqual(names("b"), []); XCTAssertEqual(read("a/one.txt"), "1")
    }

    private func shell(_ command: String) throws {
        let task = Process()
        (task.executableURL, task.arguments, task.currentDirectoryURL) = (URL(fileURLWithPath: "/bin/sh"), ["-c", command], root)
        try task.run(); task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0, command)
    }
    private func info(_ path: String) -> stat { var info = stat(); lstat(url(path).path, &info); return info }

    func testProtectedItemsAreCopiedWithTheirProtection() throws {
        try write("a/locked.txt", "l"); try write("a/readonly/x.txt", "x"); try write("a/Downloads/y.txt", "y")
        try shell("chflags uchg a/locked.txt; chmod 555 a/readonly; chmod +a 'group:everyone deny delete' a/Downloads")
        defer { try? shell("chflags -R nouchg .; chmod -R u+w .; chmod -R -N .") }
        let result = transfer.transfer([url("a/locked.txt"), url("a/readonly"), url("a/Downloads")], into: url("b"), move: false)
        XCTAssertEqual(result.failures, []); XCTAssertEqual(names("b"), ["Downloads", "locked.txt", "readonly"])
        XCTAssertEqual(read("b/locked.txt"), "l"); XCTAssertEqual(read("b/readonly/x.txt"), "x"); XCTAssertEqual(read("b/Downloads/y.txt"), "y")
        XCTAssertEqual(info("b/locked.txt").st_flags & UInt32(UF_IMMUTABLE), UInt32(UF_IMMUTABLE)); XCTAssertEqual(info("b/readonly").st_mode & 0o777, 0o555)
        try shell("ls -led b/Downloads | grep -q 'everyone deny delete'")
    }

    func testUnfinishedCopyWithLockedPartsIsRemoved() throws {
        try write("a/thing/deep/locked.txt", "l"); try write("b/thing", "old")
        // A shared folder passes its rights on, so there the copy grows in the folder itself.
        try shell("chflags uchg a/thing/deep/locked.txt; chmod 555 a/thing/deep; chmod +a 'group:admin allow read,file_inherit,directory_inherit' b")
        defer { try? shell("chflags -R nouchg .; chmod -R u+w .; chmod -R -N .") }
        let bin = url("b").path
        transfer.trash = { _ in
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bin).count, 2)
            throw CocoaError(.fileWriteUnknown)
        }
        XCTAssertEqual(transfer.transfer([url("a/thing")], into: url("b"), move: false, conflict: .replace).failures.count, 1)
        XCTAssertEqual(names("b"), ["thing"]); XCTAssertEqual(read("b/thing"), "old")
        try write("a/new.txt", "n")
        _ = transfer.transfer([url("a/new.txt")], into: url("b"), move: false)
        try shell("ls -le b/new.txt | grep -q 'admin inherited allow read'")
    }

    func testReplacedItemStaysUntilTheNewOneIsReady() throws {
        try write("a/one.txt", "new"); try write("b/one.txt", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url("a/one.txt").path)
        transfer.trash = { url in XCTFail("The copy never got ready"); return url }
        XCTAssertEqual(transfer.transfer([url("a/one.txt")], into: url("b"), move: false, conflict: .replace).failures.count, 1)
        XCTAssertEqual(read("b/one.txt"), "old"); XCTAssertEqual(names("b"), ["one.txt"])
    }

    func testMoveToAnotherDiskKeepsAnOriginalThatChanged() throws {
        transfer.copiesToMove = true
        try write("a/quiet/.hidden", "h"); try write("a/busy/one.txt", "1"); try write("b/busy", "old")
        XCTAssertEqual(transfer.transfer([url("a/quiet")], into: url("b"), move: true).failures, [])
        XCTAssertEqual(names("a"), ["busy"]); XCTAssertEqual(read("b/quiet/.hidden"), "h")

        // The old item is trashed after the copy was made, which is a good moment for a change.
        let late = url("a/busy/late.txt"), trash = transfer.trash
        transfer.trash = { try Data("late".utf8).write(to: late); return try trash($0) }
        XCTAssertEqual(transfer.transfer([url("a/busy")], into: url("b"), move: true, conflict: .replace).failures.count, 1)
        XCTAssertEqual(read("a/busy/late.txt"), "late"); XCTAssertEqual(read("a/busy/one.txt"), "1"); XCTAssertEqual(read("b/busy/one.txt"), "1")
    }

    /// Erasing the original stops at a locked file, and what it had erased by then would be missing.
    func testMoveToAnotherDiskTakesLockedPartsAlong() throws {
        transfer.copiesToMove = true
        for name in ["a", "b", "m", "y"] { try write("a/p/\(name).txt", name) }
        chflags(url("a/p/m.txt").path, UInt32(UF_IMMUTABLE))
        let result = transfer.transfer([url("a/p")], into: url("b"), move: true)
        XCTAssertEqual(result.failures, []); XCTAssertEqual(names("a"), []); XCTAssertEqual(names("b/p"), ["a.txt", "b.txt", "m.txt", "y.txt"])
        XCTAssertNotEqual(info("b/p/m.txt").st_flags & UInt32(UF_IMMUTABLE), 0)
        chflags(url("b/p/m.txt").path, 0)
    }

    func testMoveToAnotherDiskFromAReadOnlyFolderCanBeUndone() throws {
        transfer.copiesToMove = true
        try write("a/x/p/one.txt", "x"); try write("a/y/p/one.txt", "y"); try write("b/p/one.txt", "old")
        chmod(url("a/x").path, 0o555)
        defer { chmod(url("a/x").path, 0o755) }
        let result = transfer.transfer([url("a/x/p"), url("a/y/p")], into: url("b"), move: true, conflict: .replace)
        XCTAssertEqual(result.failures.map(\.name), ["p"]); XCTAssertEqual(result.steps.map(\.kind), [.copy, .move])
        XCTAssertEqual(read("a/x/p/one.txt"), "x", "the original is complete"); XCTAssertEqual(names("a/x"), ["p"])
        XCTAssertEqual(read("b/p/one.txt"), "x"); XCTAssertEqual(read("b/p 2/one.txt"), "y"); XCTAssertEqual(names("trash").count, 1)
        XCTAssertEqual(transfer.undo(result.steps), [])
        XCTAssertEqual(read("b/p/one.txt"), "old"); XCTAssertEqual(read("a/y/p/one.txt"), "y"); XCTAssertEqual(names("b"), ["p"])
    }

    func testNamesThatDifferInCapitalsNeverReplaceEachOther() throws {
        try write("a/x/One.txt", "x"); try write("a/y/one.txt", "y"); try write("b/one.txt", "old")
        let result = transfer.transfer([url("a/x/One.txt"), url("a/y/one.txt")], into: url("b"), move: true, conflict: .replace)
        XCTAssertEqual(result.steps.count, 2); XCTAssertEqual(names("trash").count, 1)
        XCTAssertEqual(read("b/One.txt"), "x"); XCTAssertEqual(read("b/one 2.txt"), "y")
    }

    func testWhatLiesInAChosenFolderGoesAlong() throws {
        try write("a/p/x.txt", "x"); try write("b/x.txt", "other")
        XCTAssertEqual(FileTransfer.conflicts([url("a/p"), url("a/p/x.txt")], in: url("b"), move: true), [])
        let moved = transfer.transfer([url("a/p/x.txt"), url("a/p")], into: url("b"), move: true)
        XCTAssertEqual(moved.failures, []); XCTAssertEqual(moved.steps.count, 1); XCTAssertEqual(read("b/p/x.txt"), "x")
        // The folder is there already, so only the file moves.
        let up = transfer.transfer([url("b/p"), url("b/p/x.txt")], into: url("b"), move: true)
        XCTAssertEqual(up.failures, []); XCTAssertEqual(read("b/x 2.txt"), "x")
        try write("a/q/y.txt", "y")
        let trashed = transfer.trash([url("a/q"), url("a/q/y.txt")])
        XCTAssertEqual(trashed.failures, []); XCTAssertEqual(trashed.steps.count, 1)
        XCTAssertEqual(transfer.undo(trashed.steps), []); XCTAssertEqual(read("a/q/y.txt"), "y")
    }

    func testNumbersInNames() throws {
        try write("a/Blender 4.2/x.txt", "x"); try write("a/Tool.app/x.txt", "x"); try write("a/data.v1/x.txt", "x"); try write("b/data.v1", "a file")
        _ = transfer.transfer([url("a/Blender 4.2"), url("a/Tool.app")], into: url("a"), move: false)
        _ = transfer.transfer([url("b/data.v1")], into: url("a"), move: false)
        XCTAssertEqual(names("a"), ["Blender 4.2", "Blender 4.2 2", "Tool 2.app", "Tool.app", "data 2.v1", "data.v1"])
    }

    func testUndoBringsBackWhatWasReplacedWhenTheCopyIsGone() throws {
        try write("a/one.txt", "new"); try write("b/one.txt", "old")
        let result = transfer.transfer([url("a/one.txt")], into: url("b"), move: false, conflict: .replace)
        try FileManager.default.removeItem(at: url("b/one.txt"))
        XCTAssertEqual(transfer.undo(result.steps), []); XCTAssertEqual(read("b/one.txt"), "old")
    }

    func testLinkCanGoIntoItsOwnFolder() throws {
        try write("a/project/sub/x.txt", "x")
        try FileManager.default.createSymbolicLink(at: url("b/link"), withDestinationURL: url("a/project"))
        XCTAssertTrue(FileTransfer.isInside(url("b/link"), url("b/link")), "not dropped on itself")
        XCTAssertEqual(transfer.transfer([url("b/link")], into: url("a/project/sub"), move: true).failures, [])
        XCTAssertEqual(names("a/project/sub"), ["link", "x.txt"]); XCTAssertEqual(read("a/project/sub/x.txt"), "x")
    }
}
