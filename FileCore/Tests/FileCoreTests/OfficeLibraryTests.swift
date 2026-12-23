import XCTest
@testable import FileCore

final class OfficeLibraryTests: XCTestCase {
    func testFindsDocumentsAndTheirFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["Letter.docx", "Trip/Plan.DOC", "Trip/photo.jpg", "~$Letter.docx", ".hidden.docx", "Budget.xlsx", "Talk.pptx", "Tool.app/Contents/inside.docx"]
        for (i, name) in names.enumerated() {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000 + Double(i))], ofItemAtPath: url.path)
        }
        let files = OfficeLibrary.files(in: folder, for: .word)
        XCTAssertEqual(files.map(\.lastPathComponent).filter { $0 != "Tool.app" }, ["Talk.pptx", "Budget.xlsx", "photo.jpg", "Plan.DOC", "Letter.docx"])
        XCTAssertEqual(files.filter(OfficeApp.word.isDocument).map(\.lastPathComponent), ["Plan.DOC", "Letter.docx"])
        XCTAssertEqual(files.filter(OfficeApp.excel.isDocument).count, 1)
        XCTAssertEqual(OfficeLibrary.files(in: folder, for: .word, limit: 1).map(\.lastPathComponent).filter { $0 != "Tool.app" }.suffix(2), ["Plan.DOC", "Letter.docx"], "old documents stay")
        XCTAssertEqual(OfficeLibrary.files(in: folder.appendingPathComponent("missing"), for: .word), [])
    }
}
