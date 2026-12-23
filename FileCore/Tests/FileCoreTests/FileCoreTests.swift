import AppKit
import XCTest
@testable import FileCore

final class FileCoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        root = URL(fileURLWithPath: realpathString(base.path)).appendingPathComponent("FileCore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func realpathString(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func write(_ path: String, bytes: Int = 1, modified: Date? = nil) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    private func makeIndex(snapshot: URL? = nil) -> FileIndex {
        FileIndex(.init(root: root.path, snapshotURL: snapshot, exclusions: .init(prefixes: [root.path + "/skipped"])))
    }

    private func names(_ index: FileIndex, _ text: String) -> [String] {
        index.search(SearchQuery(parsing: text)).hits.map(\.name)
    }

    func testSharesNamesAndDropsRemovedFiles() throws {
        for folder in ["a", "b", "c"] { try write("\(folder)/README.md", bytes: 3); try write("\(folder)/über Index.js") }
        for i in 0..<40 { try write("many/file \(i).txt", bytes: i) }
        // A file larger than the size column, without using that much disk.
        try write("movie.mov")
        XCTAssertEqual(truncate(root.appendingPathComponent("movie.mov").path, 6_000_000_000), 0)
        let storage = IndexStorage(rootPath: root.path)
        storage.sharesNames(true)
        _ = Scanner(storage: storage, lock: ReadWriteLock(), exclusions: .init(prefixes: []), start: [(0, root.path)]).run()
        let readme = (0..<storage.count).filter { storage.name(Int32($0)) == "README.md" }
        XCTAssertEqual(Set(readme.map { storage.nameOffset[$0] }).count, 1, "the text is stored once")

        let many = try XCTUnwrap(storage.node(at: root.path + "/many")), files = storage.children(of: many)
        storage.remove(Set(files.filter { storage.size(of: $0) % 2 == 0 }), from: many)
        XCTAssertEqual(storage.removedCount, 20)
        func all(_ storage: IndexStorage) -> [String] {
            (0..<storage.count).map(Int32.init).filter { !storage.flags[Int($0)].contains(.removed) }
                .map { "\(storage.path($0)) \(String(decoding: storage.foldedBytes($0), as: UTF8.self)) \(storage.size(of: $0)) \(storage.modified[Int($0)]) \(storage.tier[Int($0)])" }.sorted()
        }
        let compact = storage.compacted()
        XCTAssertEqual(compact.removedCount, 0); XCTAssertEqual(compact.count, storage.liveCount)
        XCTAssertEqual(all(compact), all(storage))
        XCTAssertEqual(compact.size(of: try XCTUnwrap(compact.node(at: root.path + "/movie.mov"))), 6_000_000_000)
        let left = compact.children(of: try XCTUnwrap(compact.node(at: root.path + "/many"))).map(compact.name)
        XCTAssertEqual(left.count, 20); XCTAssertEqual(left, storage.children(of: many).map(storage.name), "same order")

        let url = root.appendingPathComponent("saved.index")
        try compact.save(to: url, eventID: 7, historyID: "x", exclusions: .init(prefixes: []))
        let (loaded, header) = try XCTUnwrap(IndexStorage.load(from: url))
        XCTAssertEqual(header.eventID, 7); XCTAssertEqual(all(loaded), all(storage))
    }

    func testFindsEverythingIncludingHiddenAndAccents() throws {
        try write("a/b/c/Report.txt")
        try write(".hidden/secret.txt")
        try write("Müller Übersicht.pdf")
        try write("skipped/never.txt")
        let index = makeIndex(); index.scanAndWait()
        XCTAssertEqual(names(index, "report"), ["Report.txt"])
        XCTAssertEqual(names(index, "secret"), ["secret.txt"])
        XCTAssertEqual(names(index, "muller ubersicht").count, 1)
        XCTAssertEqual(names(index, "never"), [])
        XCTAssertEqual(index.search(SearchQuery(parsing: "report")).hits.first?.path, root.path + "/a/b/c/Report.txt")
    }

    func testCountMatchesFileManager() throws {
        for i in 0..<3000 { try write("many/file-\(i).dat") }
        for i in 0..<40 { try write("deep/\(i)/x/y/z.txt") }
        let index = makeIndex(); index.scanAndWait()
        let expected = try FileManager.default.subpathsOfDirectory(atPath: root.path).count
        XCTAssertEqual(index.status.itemCount, expected + 1) // plus the root itself
    }

    func testRanking() throws {
        try write("reinvoiced.txt"); try write("my invoice 2.txt"); try write("invoices-old.txt")
        try write("invoice.txt"); try write("node_modules/invoice.txt"); try write("NewInvoice.txt")
        let index = makeIndex(); index.scanAndWait()
        let hits = index.search(SearchQuery(parsing: "invoice")).hits
        XCTAssertEqual(hits.first?.path, root.path + "/invoice.txt")
        XCTAssertEqual(hits.map(\.name).filter { $0 != "invoice.txt" }, ["invoices-old.txt", "NewInvoice.txt", "my invoice 2.txt", "reinvoiced.txt"])
        XCTAssertEqual(hits.count, 6)
        let boosted = index.search(SearchQuery(parsing: "invoice"), usage: [root.path + "/my invoice 2.txt": 5]).hits
        XCTAssertLessThan(boosted.firstIndex { $0.name == "my invoice 2.txt" }!, boosted.firstIndex { $0.name == "NewInvoice.txt" }!)
    }

    func testTypos() throws {
        try write("invoice.txt"); try write("holiday.jpg")
        let index = makeIndex(); index.scanAndWait()
        let results = index.search(SearchQuery(parsing: "invocie"))
        XCTAssertEqual(results.hits.map(\.name), ["invoice.txt"])
        XCTAssertTrue(results.isApproximate)
        XCTAssertFalse(index.search(SearchQuery(parsing: "invoice")).isApproximate)
        XCTAssertEqual(names(index, "hoilday"), ["holiday.jpg"])
        XCTAssertEqual(names(index, "banana"), [])
    }

    func testFilters() throws {
        let old = Date(timeIntervalSince1970: 1_600_000_000) // September 2020
        try write("work/plan.pdf", bytes: 2000); try write("home/plan.pdf", bytes: 10, modified: old)
        try write("home/plan.png"); try FileManager.default.createDirectory(at: root.appendingPathComponent("plan"), withIntermediateDirectories: true)
        let index = makeIndex(); index.scanAndWait()
        XCTAssertEqual(names(index, "plan type:pdf").count, 2)
        XCTAssertEqual(names(index, "plan type:folder"), ["plan"])
        XCTAssertEqual(names(index, "plan ext:png"), ["plan.png"])
        XCTAssertEqual(index.search(SearchQuery(parsing: "plan size:>1kb")).hits.map(\.path), [root.path + "/work/plan.pdf"])
        XCTAssertEqual(index.search(SearchQuery(parsing: "plan before:2021")).hits.map(\.path), [root.path + "/home/plan.pdf"])
        XCTAssertEqual(names(index, "plan in:home").count, 2)
        XCTAssertEqual(names(index, "plan in:\"\(root.path)/work\"").count, 1)
        XCTAssertEqual(names(index, "plan in:/does/not/exist").count, 0)
        XCTAssertEqual(names(index, "plan size:>").count, 4) // unfinished filters are ignored
    }

    func testRefreshAddsRemovesAndRenames() throws {
        try write("x/one.txt"); try write("x/sub/two.txt")
        let index = makeIndex(); index.scanAndWait()
        try FileManager.default.moveItem(at: root.appendingPathComponent("x/sub"), to: root.appendingPathComponent("x/moved"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("x/one.txt"))
        try write("x/three.txt")
        index.refresh(root.path + "/x")
        XCTAssertFalse(names(index, "one").contains("one.txt"))
        XCTAssertEqual(names(index, "three"), ["three.txt"])
        XCTAssertEqual(index.search(SearchQuery(parsing: "two")).hits.map(\.path), [root.path + "/x/moved/two.txt"])
        XCTAssertEqual(index.status.itemCount, try FileManager.default.subpathsOfDirectory(atPath: root.path).count + 1)
    }

    func testFolderReplacedByAnotherOfTheSameNameIsReadAgain() throws {
        try write("app/old.txt"); try write("app/sub/old deep.txt")
        let index = makeIndex(); index.scanAndWait()
        try FileManager.default.moveItem(at: root.appendingPathComponent("app"), to: root.appendingPathComponent("app.bak"))
        try write("app/new.txt"); try write("app/sub/new deep.txt")
        try FileManager.default.removeItem(at: root.appendingPathComponent("app.bak"))
        index.refresh(root.path)
        XCTAssertEqual(names(index, "old"), [])
        XCTAssertEqual(Set(names(index, "new")), ["new.txt", "new deep.txt"])
        XCTAssertEqual(index.search(SearchQuery(parsing: "app type:folder")).hits.first?.size, 0, "the file number is not a size")
    }

    func testFolderDateFollowsItsContents() throws {
        try write("project/a.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: root.path + "/project")
        let index = makeIndex(); index.scanAndWait()
        XCTAssertEqual(names(index, "project type:folder after:today"), [])
        try write("project/b.txt")
        index.refresh(root.path + "/project")
        XCTAssertEqual(names(index, "project type:folder after:today"), ["project"])
    }

    func testSearchesInAFolderHoweverItsPathIsWritten() throws {
        try write("Documents/doc.txt"); try write("U\u{308}bersicht/doc.txt")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: root.path + "/Documents")
        let index = makeIndex(); index.scanAndWait()
        for folder in ["Documents", "documents", "\u{DC}bersicht", "link"] {
            XCTAssertEqual(names(index, "doc.txt in:\(root.path)/\(folder)"), ["doc.txt"], folder)
        }
    }

    func testThreadMayDownloadAgainAfterAnUpdate() throws {
        func policy() -> Int32 { getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) }
        let before = policy(), index = makeIndex(); index.scanAndWait()
        try write("new/file.txt")
        index.apply([.init(path: root.path, recursive: false)], last: 0)
        XCTAssertEqual(names(index, "file"), ["file.txt"])
        XCTAssertEqual(policy(), before)
    }

    func testLostChangesLeadToOneScanLater() throws {
        let index = makeIndex(), early = ChangeWatcher.Change(path: root.path, recursive: true)
        index.scanAndWait()
        try write("later.txt")
        let seconds = index.status.lastScanSeconds
        for _ in 0..<3 { index.apply([early], last: ChangeWatcher.currentEvent) }
        XCTAssertFalse(index.isRescanPlanned, "the scan began after these changes")
        // Notices for a part of the disk name the top folder, and their event number may be missing.
        for path in [root.path, "/"] { index.apply([.init(path: path, recursive: true)], last: 0) }
        XCTAssertTrue(index.isRescanPlanned)
        XCTAssertEqual(index.status.lastScanSeconds, seconds, "nothing is scanned right away")
        XCTAssertEqual(names(index, "later"), [])
    }

    func testNoticeForAnUnknownFolderLeavesItsNeighborsAlone() throws {
        for i in 0..<5 { try write("x/kept \(i)/a.txt") }
        for i in 0..<100 { try write("other/\(i)") } // or so much would be gone that saving tidies up
        let snapshot = root.appendingPathComponent("skipped/saved.index"), index = makeIndex(snapshot: snapshot); index.scanAndWait()
        try write("x/new/sub/b.txt")
        index.apply([.init(path: root.path + "/x/new", recursive: true)], last: 0)
        XCTAssertEqual(names(index, "b.txt"), ["b.txt"])
        index.save()
        XCTAssertEqual(try XCTUnwrap(IndexStorage.load(from: snapshot)).1.removedCount, 0)
    }

    func testHugeCacheFoldersRest() throws {
        for folder in ["Caches/big", "big"] { for i in 0..<2001 { try write("\(folder)/\(i)") } }
        let snapshot = root.appendingPathComponent("skipped/saved.index"), index = makeIndex(snapshot: snapshot); index.scanAndWait()
        let event = ChangeWatcher.currentEvent + 1000
        func changed(_ file: String, last: UInt64) throws {
            for folder in ["Caches/big", "big"] {
                try write("\(folder)/\(file)")
                index.apply([.init(path: root.path + "/" + folder, recursive: false)], last: last)
            }
        }
        try changed("first", last: event)
        XCTAssertEqual(names(index, "first").count, 2)
        try changed("second", last: event + 1)
        XCTAssertEqual(index.search(SearchQuery(parsing: "second")).hits.map(\.path), [root.path + "/big/second"])
        index.refresh(root.path + "/Caches/big")
        XCTAssertEqual(names(index, "second").count, 2)
        index.save()
        XCTAssertEqual(try XCTUnwrap(IndexStorage.load(from: snapshot)).1.eventID, event, "what was left out comes again after a restart")
    }

    func testOtherVolumesAreLeftOut() throws {
        XCTAssertTrue(DirectoryReader.isMountPoint("/System/Volumes/Preboot")); XCTAssertFalse(DirectoryReader.isMountPoint("/System/Volumes"))
        let index = FileIndex(.init(root: "/System/Volumes", exclusions: .init(prefixes: []))); index.scanAndWait()
        let count = index.status.itemCount
        index.refresh("/System/Volumes/Preboot")
        XCTAssertEqual(index.status.itemCount, count)
        XCTAssertEqual(names(index, "Preboot").filter { $0 == "Preboot" }.count, 1)
    }

    func testStatusIsOnlyReportedWhenItChanged() throws {
        try write("a.txt")
        let index = makeIndex(), reported = DispatchSemaphore(value: 0)
        index.scanAndWait()
        index.refresh(root.path)
        index.onStatus = { _ in reported.signal() }
        try write("a.txt", bytes: 500)
        index.refresh(root.path)
        XCTAssertEqual(reported.wait(timeout: .now()), .timedOut)
        try write("b.txt")
        index.refresh(root.path)
        XCTAssertEqual(reported.wait(timeout: .now()), .success)
    }

    func testNothingChangesAfterTheLastSave() throws {
        let snapshot = root.appendingPathComponent("skipped/saved.index"), index = makeIndex(snapshot: snapshot); index.scanAndWait()
        index.apply([.init(path: root.path, recursive: true)], last: 0)
        index.save()
        try write("late.txt")
        index.apply([.init(path: root.path, recursive: false)], last: .max)
        XCTAssertEqual(names(index, "late"), [])
        XCTAssertTrue(try XCTUnwrap(IndexStorage.load(from: snapshot)).1.needsScan, "the planned scan is not forgotten")
    }

    func testWorksWithoutAPlaceToSave() throws {
        try write("a.txt")
        let index = makeIndex(snapshot: URL(fileURLWithPath: "/dev/null/no.index")); index.scanAndWait()
        try write("b.txt"); index.refresh(root.path)
        XCTAssertEqual(index.status.itemCount, 3)
    }

    func testCancelledSearchFindsNothing() async throws {
        try write("a.txt")
        let index = makeIndex(); index.scanAndWait()
        let search = Task { await index.find(SearchQuery(parsing: "a.txt")).total }
        let cancelled = Task { await index.find(SearchQuery(parsing: "a.txt")).total }
        cancelled.cancel()
        let found = await search.value, none = await cancelled.value
        XCTAssertEqual(found, 1); XCTAssertEqual(none, 0)
    }

    func testSavedIndexStandsInForMemory() throws {
        for i in 0..<5000 { try write("many/File \(i).txt", bytes: i % 7) }
        let storage = IndexStorage(rootPath: root.path), lock = ReadWriteLock(), none = Exclusions(prefixes: [])
        _ = Scanner(storage: storage, lock: lock, exclusions: none, start: [(0, root.path)]).run()
        let url = root.appendingPathComponent("saved.index")
        func save(_ storage: IndexStorage) throws { try storage.save(to: url, eventID: 1, historyID: "", exclusions: none) }
        func paths(_ storage: IndexStorage) -> [String] { (0..<storage.count).map { storage.path(Int32($0)) } }
        try save(storage)
        let before = try Data(contentsOf: url), (mapped, _) = try XCTUnwrap(IndexStorage.load(from: url))
        XCTAssertEqual(paths(mapped), paths(storage))

        // Changes stay in memory, and replacing the file does not disturb an index that still shows the old one.
        let many = try XCTUnwrap(mapped.node(at: root.path + "/many"))
        mapped.remove(Set(mapped.children(of: many).prefix(2000)), from: many)
        for _ in 0..<5000 { mapped.append(.init(name: 0..<3, folded: 0..<3, flags: [], size: 1, modified: 2), of: { var l = DirectoryListing(); l.text = Array("new".utf8); return l }(), parent: many) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        let changed = paths(mapped)
        try save(mapped)
        XCTAssertEqual(paths(mapped), changed)
        XCTAssertEqual(paths(try XCTUnwrap(IndexStorage.load(from: url)).0), changed)
        XCTAssertEqual(mapped.children(of: many).count, 8000)

        // A damaged file is turned down, or at least harmless.
        var rejected = 0
        for value in [UInt8(0), 0xFF, 0x11] {
            for page in 0..<(before.count / 0x4000 + 1) {
                var damaged = before
                damaged.replaceSubrange((page * 0x4000)..<min(before.count, (page + 1) * 0x4000), with: repeatElement(value, count: min(0x4000, before.count - page * 0x4000)))
                try damaged.write(to: url)
                guard let (loaded, _) = IndexStorage.load(from: url) else { rejected += 1; continue }
                XCTAssertEqual(paths(loaded).count, storage.count)
                XCTAssertEqual(paths(loaded.compacted()).count, loaded.count - (0..<loaded.count).filter { loaded.flags[$0].contains(.removed) }.count)
            }
        }
        XCTAssertGreaterThan(rejected, 20)
        for length in [0, 5, 100, 0x4000, before.count - 1] {
            try before.prefix(length).write(to: url)
            XCTAssertNil(IndexStorage.load(from: url))
        }

        // A save that fails leaves nothing behind.
        try FileManager.default.removeItem(at: url)
        try write("saved.index/in the way")
        XCTAssertThrowsError(try save(storage))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".partial"))
    }

    func testHugeNumberOfDaysIsIgnored() {
        XCTAssertNil(SearchQuery(parsing: "after:\(Int.min)d").after)
        XCTAssertNotNil(SearchQuery(parsing: "after:30d").after)
    }

    func testColorsAreFoundAndFollowChanges() throws {
        try write("plain.txt"); try write("a/red.txt"); try write("a/later.txt")
        func tag(_ path: String, _ names: [String]) throws {
            try (root.appendingPathComponent(path) as NSURL).setResourceValue(names, forKey: .tagNamesKey)
        }
        let red = NSWorkspace.shared.fileLabels[6]
        try tag("a/red.txt", [red]); try tag("a", [red])
        let index = makeIndex(); index.start()
        waitUntil { Set(index.coloredItems()) == [self.root.path + "/a/red.txt", self.root.path + "/a"] }
        XCTAssertEqual(names(index, "red"), ["red.txt"])
        usleep(1_200_000) // let earlier events pass, so the next one is really about the tag
        try tag("a/later.txt", [red]); try tag("a/red.txt", [])
        waitUntil { Set(index.coloredItems()) == [self.root.path + "/a/later.txt", self.root.path + "/a"] }
        index.stop()
    }

    func testOpenFolderReportsChangesQuickly() throws {
        try write("open/sub/deep/x.txt")
        let count = NSLock(); nonisolated(unsafe) var calls = 0
        func current() -> Int { count.withLock { calls } }
        let watcher = FolderWatcher(root.path + "/open") { count.withLock { calls += 1 } }
        defer { watcher.stop() }
        usleep(700_000) // the watcher starts in the background, and setup events pass
        for (what, change) in [("add", { try self.write("open/new.txt") }), ("edit", { try self.write("open/new.txt", bytes: 500) }),
                               ("remove", { try FileManager.default.removeItem(at: self.root.appendingPathComponent("open/new.txt")) }),
                               ("subfolder", { try self.write("open/sub/y.txt") })] as [(String, () throws -> Void)] {
            let before = current(), start = Date()
            try change()
            while current() == before, Date().timeIntervalSince(start) < 5 { usleep(2000) }
            let delay = Date().timeIntervalSince(start)
            print("DELAY \(what): \(Int(delay * 1000)) ms")
            XCTAssertLessThan(delay, 1, what)
            usleep(300_000)
        }
        let before = current()
        try write("open/sub/deep/z.txt")
        usleep(500_000)
        XCTAssertEqual(current(), before, "changes further down are not visible in the list")
    }

    /// Letting go of a watcher without stopping it must not leave a stream behind that calls into freed memory.
    func testForgottenWatcherIsSilent() throws {
        try write("open/x.txt")
        let called = DispatchSemaphore(value: 0)
        var watcher: FolderWatcher? = FolderWatcher(root.path + "/open") { called.signal() }
        usleep(700_000)
        withExtendedLifetime(watcher) {}
        watcher = nil
        usleep(200_000)
        while called.wait(timeout: .now()) == .success {}
        for i in 0..<20 { try write("open/\(i).txt"); usleep(20_000) }
        XCTAssertEqual(called.wait(timeout: .now() + 0.3), .timedOut)
    }

    func testPathSuggestions() throws {
        try write("Documents/Invoices/a.txt"); try write("Documents/Inbox.txt"); try write("Documents/Old invoices/b.txt")
        try write("Documents/.hidden/c.txt"); try write("Docs/x.txt")
        func suggest(_ text: String) -> [String] {
            PathCompleter.suggestions(for: text, home: root.path).map { String($0.path.dropFirst(root.path.count + 1)) }
        }
        XCTAssertEqual(suggest("~/doc"), ["Docs", "Documents"])
        XCTAssertEqual(suggest("~/Documents/in"), ["Documents/Invoices", "Documents/Inbox.txt", "Documents/Old invoices"])
        XCTAssertEqual(suggest("~/Documents/"), ["Documents/Invoices", "Documents/Old invoices", "Documents/Inbox.txt"])
        XCTAssertEqual(suggest("~/Documents").count, 3) // names a folder already, so show what is inside
        XCTAssertEqual(suggest("~/Documents/.h"), ["Documents/.hidden"])
        XCTAssertEqual(suggest("documents"), [])
        XCTAssertEqual(PathCompleter.suggestions(for: "/Appl").first?.path, "/Applications")
        XCTAssertNil(PathCompleter.expand("name"))
    }

    func testLiveUpdatesAndSnapshotCatchUp() throws {
        try write("start.txt")
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).index")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        var index: FileIndex? = makeIndex(snapshot: snapshot)
        index!.start()
        waitUntil { self.names(index!, "start") == ["start.txt"] }
        try write("new/live.txt")
        waitUntil { self.names(index!, "live") == ["live.txt"] }
        index!.save()
        index!.stop(); index = nil

        try write("while-closed.txt")
        let next = makeIndex(snapshot: snapshot); next.start()
        waitUntil { self.names(next, "while-closed") == ["while-closed.txt"] }
        XCTAssertEqual(names(next, "live"), ["live.txt"])
        XCTAssertNil(next.status.lastScanSeconds, "should have loaded the snapshot instead of scanning")
        next.stop()
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline { if condition() { return }; usleep(50_000) }
        XCTFail("timed out", line: line)
    }
}
