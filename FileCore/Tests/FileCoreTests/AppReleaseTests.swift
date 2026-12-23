import XCTest
@testable import FileCore

final class AppReleaseTests: XCTestCase {
    private func release(_ tag: String, zip: String = "https://github.com/someone/trove/releases/download/x/Trove.zip") -> AppRelease? {
        AppRelease(github: Data("""
        {"tag_name": "\(tag)", "html_url": "https://github.com/someone/trove/releases/tag/\(tag)", "draft": false,
         "assets": [{"name": "notes.txt", "browser_download_url": "https://github.com/a"}, {"name": "Trove.zip", "browser_download_url": "\(zip)"}]}
        """.utf8))
    }

    func testComparesVersions() throws {
        let new = try XCTUnwrap(release("v0.10"))
        XCTAssertEqual(new.version, "0.10")
        XCTAssertTrue(new.isNewer(than: "0.9")); XCTAssertTrue(new.isNewer(than: "0.9.8"))
        XCTAssertFalse(new.isNewer(than: "0.10")); XCTAssertFalse(new.isNewer(than: "0.10.0")); XCTAssertFalse(new.isNewer(than: "1.0"))
        XCTAssertEqual(new.download?.lastPathComponent, "Trove.zip")
    }

    func testRejectsOtherAnswers() {
        XCTAssertNil(release("latest"))
        XCTAssertNil(AppRelease(github: Data("{\"message\": \"Not Found\"}".utf8)))
        XCTAssertNil(release("v1.0", zip: "https://example.com/Trove.zip")?.download, "only from GitHub")
    }
}
