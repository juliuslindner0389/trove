import XCTest
@testable import FileCore

final class DownloadDetectorTests: XCTestCase {
    func testDownloads() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func path(_ name: String) -> URL { base.appendingPathComponent(name) }
        func write(_ name: String, _ text: String = "x", ago: Double? = 0, id: String = "") throws {
            try Data(text.utf8).write(to: path(name))
            guard let ago else { return }
            let mark = "0081;" + String(Int(Date().timeIntervalSince1970 - ago), radix: 16) + ";Chrome;" + id
            XCTAssertEqual(setxattr(path(name).path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0), 0)
        }
        let detector = DownloadDetector(base)
        func names() -> [String] { detector.scan().finished.map(\.lastPathComponent) }

        try write("before.zip")
        try write("half.pdf.crdownload")
        XCTAssertEqual(names(), []); XCTAssertEqual(names(), [], "what was there is not new")

        // Chrome: grows under another name, then gets its own.
        try write("half.pdf.crdownload", "more")
        XCTAssertEqual(names(), [])
        try FileManager.default.moveItem(at: path("half.pdf.crdownload"), to: path("half.pdf"))
        XCTAssertTrue(detector.scan().isWaiting)
        XCTAssertEqual(names(), ["half.pdf"]); XCTAssertEqual(names(), [], "only once")

        // Still growing under its own name.
        try write("song.mp3", "a"); XCTAssertEqual(names(), [])
        try write("song.mp3", "ab"); XCTAssertEqual(names(), [])
        XCTAssertEqual(names(), ["song.mp3"])

        // Firefox: an empty file beside the growing one.
        try write("film.mov", ""); try write("film.mov.part", "a")
        _ = names(); XCTAssertEqual(names(), [])

        // Renaming, saving by hand and old files moved here are no downloads.
        try FileManager.default.moveItem(at: path("before.zip"), to: path("renamed.zip"))
        try write("notes.txt", ago: nil); try write("old.dmg", ago: 3 * 86400)
        _ = names(); XCTAssertEqual(names(), [])
        XCTAssertFalse(detector.scan().isWaiting)

        // Neither is a copy of a download, but files without an identifier may all have the same mark.
        try write("a.pdf", id: "A"); _ = names(); XCTAssertEqual(names(), ["a.pdf"])
        try FileManager.default.copyItem(at: path("a.pdf"), to: path("a 2.pdf")); try write("b.pdf", id: "B"); try write("c.pdf"); try write("d.pdf")
        _ = names(); XCTAssertEqual(names(), ["b.pdf", "c.pdf", "d.pdf"])
        let later = DownloadDetector(base)
        _ = later.scan(); try FileManager.default.copyItem(at: path("b.pdf"), to: path("b 2.pdf"))
        _ = later.scan(); XCTAssertEqual(later.scan().finished, [])
    }
}
