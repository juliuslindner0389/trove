import XCTest
@testable import FileCore

final class OverviewTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("overview-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testGenres() {
        func genre(_ title: String, _ folder: String = "My Beats", _ bpm: Int? = 140) -> String { LiveSetLibrary.genre(title: title, folders: [folder], bpm: bpm) }
        XCTAssertEqual(genre("nightbeat"), "Rap")
        XCTAssertEqual(genre("dub house"), "House & Techno")
        XCTAssertEqual(genre("beatbox", "House & Techno", 96), "Rap")
        XCTAssertEqual(genre("song three", "House & Techno", 120), "House & Techno")
        XCTAssertEqual(genre("song three", "My Beats", 120), "Rap")
        XCTAssertEqual(genre("dnb#2"), "Bass & Breaks")
        XCTAssertEqual(genre("trap", "Archive"), "Archive")
        XCTAssertEqual(genre("Untitled"), "Archive")
    }

    private func writeSong(_ xml: String, _ path: String) throws {
        try write(xml, "song.xml")
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = [root.path + "/song.xml"] // stores the name in the header
        try gzip.run(); gzip.waitUntilExit()
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: root.appendingPathComponent("song.xml.gz"))
    }

    func testReadsASongAndNoticesMissingSamples() throws {
        try write("x", "Rap/a Project/Samples/in side.wav")
        try write("x", "Rap/next & near.wav")
        try write("x", "Exports/Song.wav")
        try write("", "Rap/a Project/Ableton Project Info/x.cfg")
        func ref(_ path: String, _ relative: String, _ type: Int) -> String {
            "<FileRef><RelativePathType Value=\"\(type)\" /><RelativePath Value=\"\(relative)\" /><Path Value=\"\(path)\" /></FileRef>"
        }
        let xml = "<Ableton><MidiTrack Id=\"1\"></MidiTrack><AudioTrack Id=\"2\"></AudioTrack><Tempo><LomId Value=\"0\" /><Manual Value=\"139.6\" /></Tempo>"
            + ref("/old/in side.wav", "Samples/in side.wav", 3) + ref("/old/next &amp; near.wav", "../next &amp; near.wav", 1)
            + ref("/old/lost.wav", "../lost.wav", 1) + ref("/old/library.wav", "Samples/library.wav", 5) + "</Ableton>"
        try writeSong(xml, "Rap/a Project/song.als")
        let songs = LiveSetLibrary.load(root)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].bpm, 140)
        XCTAssertEqual(songs[0].tracks, 2)
        XCTAssertEqual(songs[0].project, "a")
        XCTAssertEqual(songs[0].missing, ["lost.wav"])
        XCTAssertEqual(songs[0].audio?.lastPathComponent, "Song.wav")
    }

    func testDamagedTempo() throws {
        for (i, tempo) in ["nan", "1e30", "1e400", "-inf"].enumerated() { try writeSong("<Tempo><Manual Value=\"\(tempo)\" /></Tempo>", "\(i).als") }
        XCTAssertEqual(LiveSetLibrary.load(root).map(\.bpm), [nil, nil, nil, nil])
    }

    /// What was read once is still known after a launch, for as long as the file stays the same.
    func testSongsAreKeptOnDisk() throws {
        let cache = root.appendingPathComponent("caches/new/songs.plist"), song = root.appendingPathComponent("a.als"), date = Date(timeIntervalSinceReferenceDate: 800_000_000.123_456)
        func write(_ xml: String, at date: Date) throws {
            try writeSong(xml, "a.als")
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: song.path)
        }
        func load() -> [LiveSet] { LiveSetLibrary.forget(); return LiveSetLibrary.load(root, cache: cache) }
        try write("<Tempo><Manual Value=\"100\" /></Tempo><FileRef><Path Value=\"/gone/x.wav\" /></FileRef>", at: date)
        try writeSong("<MidiTrack Id=\"1\">", "b.als")
        let first = load()
        XCTAssertEqual(first.first { $0.title == "a" }?.missing, ["x.wav"])
        XCTAssertEqual(load().sorted { $0.title < $1.title }, first.sorted { $0.title < $1.title })

        // The same date and size, so nothing is read again.
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: song.path)[.size] as? Int)
        try Data(count: size).write(to: song)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: song.path)
        XCTAssertEqual(load().first { $0.title == "a" }?.bpm, 100)
        // Another date, then another size.
        try write("<Tempo><Manual Value=\"120\" /></Tempo>", at: date + 1)
        XCTAssertEqual(load().first { $0.title == "a" }?.bpm, 120)
        try write("<Tempo><Manual Value=\"90\" /></Tempo><MidiTrack Id=\"1\">", at: date + 1)
        XCTAssertEqual(load().first { $0.title == "a" }?.bpm, 90)

        // Songs that are gone leave the file with the next change, and a damaged file is made again.
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.als"))
        try write("<Tempo><Manual Value=\"80\" /></Tempo>", at: date + 2)
        XCTAssertEqual(load().map(\.bpm), [80])
        XCTAssertFalse(String(decoding: try Data(contentsOf: cache), as: UTF8.self).contains("b.als"))
        try Data("damaged".utf8).write(to: cache)
        XCTAssertEqual(load().map(\.bpm), [80])
        XCTAssertGreaterThan(try Data(contentsOf: cache).count, 50)
    }

    func testClaudeProjects() throws {
        let session = { (folder: String, title: String, time: Int) in "{\"cwd\":\"\(self.root.path)/\(folder)\",\"title\":\"\(title)\",\"lastActivityAt\":\(time)}" }
        try write("name: Tool\ntargets:", "tool/project.yml"); try write("", "tool/build/Tool.app/Contents/x"); try write("", "tool/build/derived/Other.app/x")
        try write("# Draft\n\nAn old idea.", "wrap/inner/README.md")
        try write("{\"name\":\"web\",\"description\":\"A site\",\"scripts\":{\"start\":\"x\"},\"dependencies\":{\"a\":\"1\"}}", "web/package.json")
        try write("x", "loose/list.html")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        for (i, folder) in ["tool", "wrap", "web", "loose", "empty", "gone"].enumerated() { try write(session(folder, "Title \(i)", 9000 - i * 1000), "sessions/a/local_\(i).json") }
        let found = ClaudeProjects.load(sessions: root.appendingPathComponent("sessions"), transcripts: root.appendingPathComponent("none"), programs: [])
        XCTAssertEqual(found.map(\.name), ["Tool", "Draft", "web", "Title 3"])
        XCTAssertEqual(found[0].app?.lastPathComponent, "Tool.app")
        XCTAssertEqual(found[1].detail, "An old idea.")
        XCTAssertNil(found[2].script, "its packages are not installed")
        XCTAssertEqual(found.map(\.isCode), [true, true, true, false])
    }

    /// Only code builds apps under other names, and of several builds the newest one counts.
    func testBuiltApps() throws {
        func project(_ folder: String, title: String = "") -> ClaudeProject { ClaudeProjects.describe(root.appendingPathComponent(folder), title: title, used: .now, apps: []) }
        try write("x", "papers/list.pdf"); try write("", "papers/Installer/Random Tool.app/x")
        XCTAssertNil(project("papers").app)
        XCTAssertFalse(project("papers").canStart)
        XCTAssertEqual(project("papers", title: "Random Tool").app?.lastPathComponent, "Random Tool.app")

        try write("name: Tool", "code/project.yml")
        for (i, build) in ["Adhoc", "Beta", "Debug", "Release"].enumerated() {
            try write("", "code/build/\(build)/Tool.app/x")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: build == "Debug" ? 9_000 : Double(i))], ofItemAtPath: root.path + "/code/build/\(build)/Tool.app")
        }
        try write("", "code/Helper.app/x")
        XCTAssertEqual(project("code").app?.path, root.path + "/code/build/Debug/Tool.app")
        try FileManager.default.removeItem(at: root.appendingPathComponent("code/build"))
        XCTAssertEqual(project("code").app?.lastPathComponent, "Helper.app")
    }

    func testFilesOnThisMacAreNotOnlyInTheCloud() throws {
        try write("x", "a.txt")
        XCTAssertFalse(root.appendingPathComponent("a.txt").isOnlyInCloud)
        XCTAssertFalse(root.appendingPathComponent("none").isOnlyInCloud)
    }

    /// Counts what is found on this Mac, without any names.
    func testRealOverview() throws {
        guard let path = ProcessInfo.processInfo.environment["SONGS"] else { throw XCTSkip("Set SONGS to a folder") }
        let folder = URL(fileURLWithPath: path)
        let home = URL(fileURLWithPath: NSHomeDirectory()), start = Date()
        let songs = LiveSetLibrary.load(folder)
        print("songs", songs.count, "in", Date().timeIntervalSince(start), "s, with missing samples:", songs.filter { !$0.missing.isEmpty }.count)
        for genre in LiveSetLibrary.genres { let found = songs.filter { $0.genre == genre }; print("##", genre, found.count, "with tempo", found.filter { $0.bpm != nil }.count, "rendered", found.filter { $0.audio != nil }.count) }
        let again = Date(); _ = LiveSetLibrary.load(folder); print("again", Date().timeIntervalSince(again))
        let then = Date()
        let projects = ClaudeProjects.load(sessions: home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions"), transcripts: home.appendingPathComponent(".claude/projects"),
                                           programs: [home.appendingPathComponent("Desktop"), URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")])
        print("projects", projects.count, "in", Date().timeIntervalSince(then), "code", projects.filter(\.isCode).count, "apps", projects.filter { $0.app != nil }.count, "scripts", projects.filter { $0.script != nil }.count)
    }
}
