import XCTest
@testable import FileCore

final class FolderSyncTests: XCTestCase {
    private final class Switch: @unchecked Sendable { var checksLeft = Int.max; var isOn: Bool { checksLeft -= 1; return checksLeft >= 0 } }
    private var root: URL!
    private var connection: Switch!
    private var sync: FolderSync!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Sync-\(UUID().uuidString)")
        for name in ["mac", "pc"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
        let connection = Switch()
        self.connection = connection
        sync = FolderSync(local: url("mac"), remote: url("pc"), stateFile: url("state.json"), localBackups: url("macBackups"), remoteBackups: url("pcBackups")) { connection.isOn }
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    private func write(_ path: String, _ text: String, age: Double = 100) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url(path).path)
    }
    private func read(_ path: String) -> String? { (try? Data(contentsOf: url(path))).map { String(decoding: $0, as: UTF8.self) } }
    private func remove(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }
    private func tree(_ path: String) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: url(path).path)) ?? []).sorted() }
    private func backups(_ path: String) -> [String] { tree(path).compactMap { read(path + "/" + $0) }.sorted() }

    func testFirstSyncMergesBothSidesAndThenRests() throws {
        try write("mac/materials/wood/a.png", "a"); try write("mac/materials/.DS_Store", "x"); try write("pc/robot.blend", "s")
        try FileManager.default.createDirectory(at: url("pc/empty"), withIntermediateDirectories: true)
        let report = try sync.run()
        XCTAssertEqual(report.uploaded, ["materials/wood/a.png"]); XCTAssertEqual(report.downloaded, ["robot.blend"])
        XCTAssertEqual(report.failures, []); XCTAssertEqual(report.backedUp, [])
        XCTAssertEqual(tree("pc"), ["empty", "materials", "materials/wood", "materials/wood/a.png", "robot.blend"])
        XCTAssertEqual(read("mac/robot.blend"), "s"); XCTAssertTrue(tree("mac").contains("empty"))
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testChangesTravelBothWaysWithBackups() throws {
        try write("mac/a.txt", "a1"); try write("pc/b.txt", "b1"); _ = try sync.run()
        try write("mac/a.txt", "a2!", age: 50); try write("pc/b.txt", "b2!", age: 50)
        let report = try sync.run()
        XCTAssertEqual(report.uploaded, ["a.txt"]); XCTAssertEqual(report.downloaded, ["b.txt"])
        XCTAssertEqual(read("pc/a.txt"), "a2!"); XCTAssertEqual(read("mac/b.txt"), "b2!")
        XCTAssertEqual(backups("pcBackups"), ["a1"]); XCTAssertEqual(backups("macBackups"), ["b1"])
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testNewestWinsWhenBothChanged() throws {
        try write("mac/a.txt", "one"); _ = try sync.run()
        try write("mac/a.txt", "older", age: 60); try write("pc/a.txt", "newest", age: 20)
        XCTAssertEqual(try sync.run().downloaded, ["a.txt"])
        XCTAssertEqual(read("mac/a.txt"), "newest"); XCTAssertEqual(read("pc/a.txt"), "newest"); XCTAssertEqual(backups("macBackups"), ["older"])
    }

    func testOnlyChangedSideWinsEvenWithAnOldDate() throws {
        try write("mac/a.txt", "one", age: 10); _ = try sync.run()
        try write("pc/a.txt", "restored from archive", age: 90000)
        _ = try sync.run()
        XCTAssertEqual(read("mac/a.txt"), "restored from archive")
    }

    func testSameContentsAreNotCopied() throws {
        try write("mac/a.txt", "same", age: 500); try write("pc/a.txt", "same", age: 10)
        XCTAssertEqual(try sync.run(), FolderSync.Report())
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testDeletionsAreOnlyReported() throws {
        try write("mac/keep.txt", "k"); try write("mac/folder/x.txt", "x"); try write("mac/folder/y.txt", "y"); try write("mac/z.txt", "z"); _ = try sync.run()
        try remove("mac/z.txt"); try remove("pc/folder")
        for _ in 0..<2 {
            let report = try sync.run()
            XCTAssertEqual(report.goneHere, ["z.txt"]); XCTAssertEqual(report.goneThere, ["folder"])
            XCTAssertEqual(report.uploaded + report.downloaded, [])
        }
        XCTAssertEqual(read("pc/z.txt"), "z"); XCTAssertEqual(read("mac/folder/x.txt"), "x")

        let done = try sync.run(decisions: ["folder": .delete, "z.txt": .bringBack])
        XCTAssertEqual(done.failures, []); XCTAssertEqual(read("mac/z.txt"), "z")
        XCTAssertEqual(tree("mac"), ["keep.txt", "z.txt"]); XCTAssertEqual(backups("macBackups"), ["x", "y"])
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testFileEditedAfterDeletionComesBack() throws {
        try write("mac/a.txt", "one"); _ = try sync.run()
        try remove("mac/a.txt"); try write("pc/a.txt", "still working on it", age: 5)
        XCTAssertEqual(try sync.run().downloaded, ["a.txt"])
        XCTAssertEqual(read("mac/a.txt"), "still working on it")
    }

    func testLostConnectionChangesNothing() throws {
        try write("mac/a.txt", "a"); try write("pc/b.txt", "b"); _ = try sync.run()
        try write("mac/c.txt", "c")
        // The drive vanishes: its folder looks empty, or is gone.
        try FileManager.default.moveItem(at: url("pc"), to: url("offline")); try FileManager.default.createDirectory(at: url("pc"), withIntermediateDirectories: true)
        connection.checksLeft = 1
        XCTAssertThrowsError(try sync.run()) { XCTAssertEqual($0 as? FolderSync.Problem, .notConnected) }
        XCTAssertEqual(tree("mac"), ["a.txt", "b.txt", "c.txt"]); XCTAssertEqual(tree("pc"), [])
        try remove("pc"); connection.checksLeft = .max
        XCTAssertThrowsError(try sync.run()) { XCTAssertEqual($0 as? FolderSync.Problem, .folderMissing(url("pc").path)) }
        try FileManager.default.moveItem(at: url("offline"), to: url("pc"))
        XCTAssertEqual(try sync.run().uploaded, ["c.txt"])
    }

    func testInterruptedSyncContinues() throws {
        for i in 0..<6 { try write("mac/\(i).txt", "\(i)") }
        connection.checksLeft = 5
        XCTAssertThrowsError(try sync.run())
        let partway = tree("pc").count
        XCTAssertGreaterThan(partway, 0); XCTAssertLessThan(partway, 6)
        connection.checksLeft = .max
        XCTAssertEqual(try sync.run().uploaded.count, 6 - partway)
        XCTAssertEqual(tree("pc").count, 6)
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testUnreadableFolderStopsBeforeAnyChange() throws {
        try write("mac/locked/a.txt", "a"); _ = try sync.run()
        try write("pc/new.txt", "n")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url("pc/locked").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url("pc/locked").path) }
        XCTAssertThrowsError(try sync.run())
        XCTAssertNil(read("mac/new.txt"))
    }

    func testClashOfFileAndFolderIsLeftAlone() throws {
        try write("mac/thing", "file"); try write("pc/thing/inside.txt", "i")
        let report = try sync.run()
        XCTAssertTrue(report.failures.contains { $0.name == "thing" })
        XCTAssertEqual(read("mac/thing"), "file"); XCTAssertEqual(read("pc/thing/inside.txt"), "i")
    }

    func testOldBackupsArePruned() throws {
        try write("macBackups/2020-01-01 10.00.00/old.txt", "old"); try write("macBackups/mine/keep.txt", "not a backup set")
        try write("mac/a.txt", "one"); _ = try sync.run()
        try write("pc/a.txt", "two!", age: 5); _ = try sync.run()
        XCTAssertEqual(backups("macBackups"), ["not a backup set", "one"])
    }

    func testLargeDeletionSurvivesTheNextSmallSync() throws {
        sync.backupLimit = 100
        let big = String(repeating: "x", count: 500)
        try write("macBackups/\(FolderSync.sessionName(Date(timeIntervalSinceNow: -60)))/big.txt", big)
        try write("macBackups/\(FolderSync.sessionName(Date(timeIntervalSinceNow: -120)))/older.txt", "no room left")
        try write("mac/a.txt", "one"); _ = try sync.run()
        try write("pc/a.txt", "two!", age: 5); _ = try sync.run()
        XCTAssertEqual(backups("macBackups"), ["one", big])
    }

    /// A save right after the copy was checked must still count as a change, on either side.
    func testASaveDuringTheLastStepIsSyncedNext() throws {
        for i in 0..<12 {
            let (from, to) = i % 2 == 0 ? ("mac", "pc") : ("pc", "mac"), base = "swap\(i)/"
            for side in ["mac", "pc"] { try FileManager.default.createDirectory(at: url(base + side), withIntermediateDirectories: true) }
            let sync = FolderSync(local: url(base + "mac"), remote: url(base + "pc"), stateFile: url(base + "state.json"), localBackups: url(base + "mac-old"), remoteBackups: url(base + "pc-old")) { true }
            try write(base + from + "/a.txt", "first"); _ = try sync.run()
            try write(base + from + "/a.txt", "second", age: 50)
            let file = url(base + from + "/a.txt").path, backups = url(base + to + "-old").path, done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                var info = stat()
                let end = Date(timeIntervalSinceNow: 2)
                while lstat(backups, &info) != 0, Date() < end {} // comes after the last check
                try? Data("saved in the middle".utf8).write(to: URL(fileURLWithPath: file))
                done.signal()
            }
            _ = try sync.run()
            done.wait()
            _ = try sync.run()
            XCTAssertEqual(read(base + to + "/a.txt"), "saved in the middle")
            XCTAssertEqual(try sync.run(), FolderSync.Report())
        }
    }

    private func sync(_ folder: String) -> FolderSync {
        FolderSync(local: url(folder), remote: url("pc"), stateFile: url("Sync/" + FolderSync.stateName(url(folder), drive: "PC")), oldStateFile: url("Sync/PC-mac.json"),
                   localBackups: url("macBackups"), remoteBackups: url("pcBackups")) { true }
    }

    func testNotesUnderTheOldNameAreTakenOver() throws {
        let old = FolderSync(local: url("mac"), remote: url("pc"), stateFile: url("Sync/PC-mac.json"), localBackups: url("macBackups"), remoteBackups: url("pcBackups")) { true }
        try write("mac/a.txt", "a"); try write("mac/b.txt", "b"); try write("mac/c.txt", "c"); _ = try old.run()
        try remove("mac/b.txt"); try remove("pc/c.txt")
        // The deletions still wait for an answer, and nothing is copied or compared.
        for _ in 0..<2 {
            let report = try sync("mac").run()
            XCTAssertEqual(report.goneHere, ["b.txt"]); XCTAssertEqual(report.goneThere, ["c.txt"])
            XCTAssertEqual(report.uploaded + report.downloaded, [])
        }
        XCTAssertEqual(tree("Sync"), [FolderSync.stateName(url("mac"), drive: "PC")])
    }

    func testAnotherFolderWithTheSameNameStartsAnew() throws {
        let old = FolderSync(local: url("mac"), remote: url("pc"), stateFile: url("Sync/PC-mac.json"), localBackups: url("macBackups"), remoteBackups: url("pcBackups")) { true }
        try write("mac/a.txt", "a"); _ = try old.run()
        try FileManager.default.createDirectory(at: url("other/mac"), withIntermediateDirectories: true)
        let report = try sync("other/mac").run()
        XCTAssertEqual(report.downloaded, ["a.txt"]); XCTAssertEqual(report.goneHere, [])
        XCTAssertEqual(try sync("mac").run(), FolderSync.Report())
        XCTAssertEqual(tree("Sync").count, 2); XCTAssertFalse(tree("Sync").contains("PC-mac.json"))
        XCTAssertLessThan(FolderSync.stateName(url(String(repeating: "deep/", count: 80)), drive: "PC").utf8.count, 255)
    }

    func testNotesAreOnlyWrittenAfterChanges() throws {
        try write("mac/a.txt", "a"); _ = try sync.run()
        func number() throws -> Int? { try FileManager.default.attributesOfItem(atPath: url("state.json").path)[.systemFileNumber] as? Int }
        let before = try number()
        _ = try sync.run(); XCTAssertEqual(try number(), before)
        try write("mac/b.txt", "b"); _ = try sync.run(); XCTAssertNotEqual(try number(), before)
    }

    func testNewCapitalsAreNoNewFiles() throws {
        try write("mac/Materials/Wood.txt", "w"); try write("mac/Materials/Stone.txt", "s"); _ = try sync.run()
        try FileManager.default.moveItem(at: url("mac/Materials"), to: url("mac/materials")); try FileManager.default.moveItem(at: url("mac/materials/Wood.txt"), to: url("mac/materials/wood.txt"))
        XCTAssertEqual(try sync.run(), FolderSync.Report()); XCTAssertEqual(try sync.run(), FolderSync.Report())
        // New, changed and deleted files in such a folder are still noticed.
        try write("pc/Materials/new.txt", "n"); try write("mac/materials/wood.txt", "changed", age: 5); try remove("mac/materials/Stone.txt")
        let report = try sync.run()
        XCTAssertEqual(report.failures, []); XCTAssertEqual(report.downloaded, ["materials/new.txt"]); XCTAssertEqual(report.uploaded, ["materials/wood.txt"])
        XCTAssertEqual(report.goneHere, ["materials/Stone.txt"]); XCTAssertEqual(read("pc/Materials/Wood.txt"), "changed")
        XCTAssertEqual(try sync.run(decisions: ["materials/Stone.txt": .delete]).failures, [])
        XCTAssertEqual(try sync.run(), FolderSync.Report()); XCTAssertEqual(tree("pc").count, 3)
    }

    func testFailedFileWaitsUntilSomethingChanges() throws {
        try write("mac/a.txt", "one"); _ = try sync.run()
        try write("pc/a.txt", "newer", age: 5); try write("mac/other.txt", "o")
        XCTAssertEqual(chflags(url("mac/a.txt").path, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(url("mac/a.txt").path, 0) }
        var copied: [String] = []
        func run(_ last: FolderSync.Report?) throws -> FolderSync.Report { copied = []; return try sync.run(attempts: last?.attempts ?? [:]) { copied.append($0) } }
        let first = try run(nil)
        XCTAssertEqual(first.failures.map(\.name), ["a.txt"]); XCTAssertEqual(copied, ["a.txt", "other.txt"])
        try write("mac/more.txt", "m")
        let second = try run(first)
        XCTAssertEqual(second.failures, first.failures); XCTAssertEqual(second.attempts, first.attempts); XCTAssertEqual(copied, ["more.txt"])
        try write("pc/a.txt", "newest", age: 2)
        let third = try run(second); XCTAssertEqual(copied, ["a.txt"])
        sync.retryDelay = 0; _ = try run(third); XCTAssertEqual(copied, ["a.txt"]); sync.retryDelay = 600
        chflags(url("mac/a.txt").path, 0)
        XCTAssertEqual(try run(nil).downloaded, ["a.txt"]); XCTAssertEqual(read("mac/a.txt"), "newest")
    }

    func testMarksStayWhenANewerVersionArrives() throws {
        try write("mac/a.txt", "one"); _ = try sync.run()
        XCTAssertEqual(setxattr(url("mac/a.txt").path, "com.apple.metadata:_kMDItemUserTags", "Red", 3, 0, 0), 0)
        try write("pc/a.txt", "newer", age: 5)
        XCTAssertEqual(try sync.run().downloaded, ["a.txt"]); XCTAssertEqual(read("mac/a.txt"), "newer")
        XCTAssertEqual(getxattr(url("mac/a.txt").path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0), 3)
        XCTAssertEqual(try sync.run(), FolderSync.Report())
    }

    func testLeftoversOfInterruptedCopiesAreRemoved() throws {
        let leftover = ".\(UUID().uuidString).trove-partial"
        try write("pc/sub/" + leftover, "half", age: 200_000); try write("mac/" + leftover, "half"); try write("mac/mine.trove-partial", "not ours")
        _ = try sync.run()
        XCTAssertEqual(tree("pc"), ["sub", "sub/" + leftover], "it may still be growing, whatever its date says")
        sync.leftoverAge = -10
        _ = try sync.run()
        XCTAssertEqual(tree("pc"), ["sub"]); XCTAssertEqual(tree("mac"), ["mine.trove-partial", "sub"])
    }

    func testNothingIsWrittenThroughLinks() throws {
        try write("mac/tex/a.png", "a"); _ = try sync.run()
        try write("elsewhere/a.png", "mine"); try remove("mac/tex")
        try FileManager.default.createSymbolicLink(at: url("mac/tex"), withDestinationURL: url("elsewhere"))
        try write("pc/tex/b.png", "b")
        for _ in 0..<2 { XCTAssertEqual(try sync.run(), FolderSync.Report()) }
        XCTAssertEqual(tree("elsewhere"), ["a.png"]); XCTAssertEqual(tree("pc"), ["tex", "tex/a.png", "tex/b.png"])
    }
}
