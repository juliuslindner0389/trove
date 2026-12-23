import XCTest
@testable import FileCore

final class BlenderLibraryTests: XCTestCase {
    func testNames() {
        func check(_ file: String, _ name: String, _ map: TextureSet.Map, line: UInt = #line) {
            let found = BlenderLibrary.split(file)
            XCTAssertEqual(found?.name, name, line: line); XCTAssertEqual(found?.map, map, line: line)
        }
        check("Wood_Wicker_011_basecolor", "Wood Wicker 011", .color)
        check("Asphalt_004_NRM", "Asphalt 004", .normal)
        check("Wood_Wicker_011_ambientOcclusion", "Wood Wicker 011", .occlusion)
        check("oak_veneer_nor_gl_2k", "oak veneer", .normal)
        check("Wood049_2K-JPG_Color", "Wood049", .color)
        check("Brick_Base_Color", "Brick", .color)
        for other in ["customer", "untitled1", "photo-by-someone-1234567", "color"] { XCTAssertNil(BlenderLibrary.split(other), other) }
    }

    func testLibraryAndPicture() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base.appendingPathComponent("a/Tool.app"), withIntermediateDirectories: true)
        func write(_ name: String, _ data: Data = Data("x".utf8)) throws { try data.write(to: base.appendingPathComponent(name)) }
        for name in ["a/Oak_01_color.png", "a/Oak_01_normal.png", "Oak_02_color.png", "Steel_1_Albedo.jpg", "Clay_rough.png", "photo.jpg", "a/Tool.app/Icon_color.png", "old.blend1"] { try write(name) }
        func number(_ n: Int32) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        func block(_ code: String, _ body: Data) -> Data { Data(code.utf8) + number(Int32(body.count)) + Data(count: 8) + number(0) + number(1) + body }
        // One column: the lower pixel is red, the upper one blue.
        let picture = number(1) + number(2) + Data([255, 0, 0, 255, 0, 0, 255, 255])
        try write("scene.blend", Data("BLENDER-v401".utf8) + block("REND", Data(count: 72)) + block("TEST", picture) + Data(count: 40))
        try write("packed.blend", Data([0x28, 0xB5, 0x2F, 0xFD]) + Data(count: 60))

        let items = BlenderLibrary.load(base)
        let projects = items.compactMap { if case .project(let p) = $0 { p } else { nil } }, materials = items.compactMap { if case .material(let m) = $0 { m } else { nil } }
        XCTAssertEqual(Set(projects.map { "\($0.title) \($0.version ?? "-")" }), ["scene 4.1", "packed -"])
        XCTAssertEqual(materials.map(\.title), ["Oak 01", "Oak 02", "Steel"])
        XCTAssertEqual(materials[0].maps.count, 2)
        let image = try XCTUnwrap(BlendFile(base.appendingPathComponent("scene.blend"))?.picture)
        XCTAssertEqual([image.width, image.height], [1, 2])
        XCTAssertEqual([UInt8](image.dataProvider!.data! as Data).prefix(4), [0, 0, 255, 255])
        XCTAssertNil(BlendFile(base.appendingPathComponent("packed.blend")))
    }
}
