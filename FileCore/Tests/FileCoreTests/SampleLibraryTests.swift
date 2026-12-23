import SQLite3
import XCTest
@testable import FileCore

final class SampleLibraryTests: XCTestCase {
    func testPreciseGenresWinAndThePackSettlesCloseCalls() {
        XCTAssertEqual(SampleLibrary.genre(tags: ["hip hop", "trap", "keys"], packGenre: nil), "Trap")
        XCTAssertEqual(SampleLibrary.genre(tags: ["hip hop", "drums"], packGenre: nil), "Hip Hop")
        XCTAssertEqual(SampleLibrary.genre(tags: ["techno", "trance"], packGenre: "trance"), "Trance & Hard Dance")
        XCTAssertEqual(SampleLibrary.genre(tags: ["house", "deep house", "techno"], packGenre: nil), "House")
        XCTAssertEqual(SampleLibrary.genre(tags: ["synth"], packGenre: nil), "Other")
    }

    func testKinds() {
        XCTAssertEqual(SampleLibrary.kind(tags: ["drums", "trap"], isLoop: true), .beats)
        XCTAssertEqual(SampleLibrary.kind(tags: ["kicks"], isLoop: false), .hits)
        XCTAssertEqual(SampleLibrary.kind(tags: ["synth", "bass"], isLoop: true), .bass)
        XCTAssertEqual(SampleLibrary.kind(tags: ["synth", "risers"], isLoop: false), .effects)
        XCTAssertEqual(SampleLibrary.kind(tags: ["vocals", "drums"], isLoop: true), .vocals)
        XCTAssertEqual(SampleLibrary.kind(tags: [], isLoop: true), .other)
        XCTAssertEqual(SampleLibrary.kind(tags: ["bass", "drums"], isLoop: true, name: "XY_77_bass_loop_green.wav"), .bass)
        XCTAssertEqual(SampleLibrary.kind(tags: ["bass", "drums"], isLoop: true, name: "XY_drum_loop.wav"), .beats)
        XCTAssertEqual(SampleLibrary.kind(tags: ["vocals", "scratches"], isLoop: true, name: "XY_90_scratch_loop_old.wav"), .effects)
        XCTAssertEqual(SampleLibrary.kind(tags: ["drums"], isLoop: true, name: "bass.wav"), .beats)
    }

    func testTitles() {
        func title(_ name: String) -> String {
            Sample(url: URL(fileURLWithPath: "/x/" + name), pack: "", tags: [], genre: "", kind: .other, added: .now).title
        }
        XCTAssertEqual(title("XY_NIGHT_140_bass_loop_dusty_grime_Ebmin.wav"), "Bass loop dusty grime")
        XCTAssertEqual(title("XYZ_AB12_70_songstarter_loop_dust.wav"), "Songstarter loop dust")
        XCTAssertEqual(title("XY_Bass_Shot_D#.wav"), "Bass Shot")
        XCTAssertEqual(title("808.wav"), "808")
        XCTAssertEqual(title("KICK_A.wav"), "KICK")
        XCTAssertEqual(title("deep_pad_90bpm_Gbmaj.wav"), "Deep pad")
        XCTAssertEqual(title("take_1234_5_Hmin.wav"), "Take 1234 5 Hmin")
    }

    /// Tags count only as whole words, also when they have several.
    func testGuessesTagsFromNames() {
        XCTAssertEqual(SampleLibrary.guessTags("Lo-Fi Hip Hop/AB_big_room_house_kick.wav"), ["big room house", "hip hop", "house", "kicks", "lo-fi", "lo-fi hip hop"])
        XCTAssertEqual(SampleLibrary.guessTags("Brass & Woodwinds/R&B_vox.wav"), ["brass & woodwinds", "rnb", "vocals"])
        XCTAssertEqual(SampleLibrary.guessTags("trappy_housekeeping_drumkit"), [])
        XCTAssertEqual(SampleLibrary.guessTags(""), [])
    }

    func testReadsSpliceAndFillsGapsFromNames() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let packs = base.appendingPathComponent("packs"), accounts = base.appendingPathComponent("users/default/user-1")
        try FileManager.default.createDirectory(at: packs.appendingPathComponent("Dark Trap/One_Shots"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: true)
        let tagged = packs.appendingPathComponent("Dark Trap/AB_140_ké'y_Fmin.wav"), untagged = packs.appendingPathComponent("Dark Trap/One_Shots/AB_kick_hard.wav")
        for file in [tagged, untagged, packs.appendingPathComponent("Dark Trap/AB.wav.asd")] { try Data("x".utf8).write(to: file) }

        var db: OpaquePointer?
        let path = accounts.appendingPathComponent("sounds.db")
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        // Newest rows sit in a separate file while Splice is running.
        let local = tagged.standardizedFileURL.path.replacingOccurrences(of: "'", with: "''")
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE samples (local_path TEXT, tags TEXT, sample_type TEXT, bpm INTEGER, audio_key TEXT, chord_type TEXT, duration INTEGER, pack_uuid TEXT);
            CREATE TABLE packs (uuid TEXT, name TEXT, genre TEXT);
            INSERT INTO packs VALUES ('p', 'Dark Trap', 'trap');
            INSERT INTO samples VALUES ('\(local)', 'keys,hip hop', 'loop', 140, 'f', 'minor', 13714, 'p');
            INSERT INTO samples VALUES ('/gone/file.wav', 'keys', 'loop', 0, '', '', 0, 'p');
            """, nil, nil, nil), SQLITE_OK)
        let before = try FileManager.default.contentsOfDirectory(atPath: accounts.path).sorted(), bytes = try Data(contentsOf: path)
        let samples = SampleLibrary.load(packs: packs, accounts: base.appendingPathComponent("users")).sorted { $0.url.path < $1.url.path }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: accounts.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: path), bytes)
        sqlite3_close(db)

        XCTAssertEqual(samples.count, 2)
        let first = try XCTUnwrap(samples.first { $0.bpm != nil })
        XCTAssertEqual([first.genre, first.kind.rawValue, first.key, first.pack], ["Trap", "Melodies", "F min", "Dark Trap"])
        let second = try XCTUnwrap(samples.first { $0.bpm == nil })
        XCTAssertEqual([second.genre, second.kind.rawValue], ["Trap", "Drum Hits"])
        XCTAssertEqual(SampleLibrary.load(packs: packs, accounts: nil).count, 2)
        XCTAssertEqual(SampleLibrary.load(packs: base.appendingPathComponent("none"), accounts: nil).count, 0)
    }

    /// Counts how the real library is sorted, without any names. Only runs when asked to: SAMPLES=1
    func testShowRealLibrary() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SAMPLES"] == "1")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let clock = ContinuousClock(), start = clock.now
        let samples = SampleLibrary.load(packs: home.appendingPathComponent("Splice/sounds/packs"), accounts: home.appendingPathComponent("Library/Application Support/com.splice.Splice/users"))
        print("REAL", samples.count, clock.now - start)
        for (genre, list) in Dictionary(grouping: samples, by: \.genre).sorted(by: { $0.value.count > $1.value.count }) {
            print("REAL", genre, list.count, Dictionary(grouping: list, by: \.kind).map { "\($0.key.rawValue) \($0.value.count)" }.sorted().joined(separator: ", "))
        }
        print("REAL other:", samples.filter { $0.kind == .other || $0.genre == "Other" }.count)
    }
}
