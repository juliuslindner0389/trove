import AppKit
import FileCore

/// The Ableton page: the songs worked on last, and below them all songs by genre.
final class SongsViewController: ShelfViewController<LiveSet> {
    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX") // else a Mac set to 12 hours changes the format
        formatter.dateFormat = "dd.MM.yy HH:mm"
        return formatter
    }()
    /// Replaced by the demo, so checks never open Live.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(browser: Browser) {
        super.init(browser: browser, store: browser.songs, folder: { Overviews.liveFolder }, heading: "Latest Songs", noun: "songs", cardHeight: 92, columns: [
            .init(name: "Name", min: 200, max: 900), .init(name: "BPM", min: 44, max: 44, isNumber: true), .init(name: "Tracks", min: 48, max: 48, isNumber: true),
            .init(name: "Project", min: 130, max: 500), .init(name: "Date Modified", min: 112, max: 112),
        ])
        closed = [LiveSetLibrary.archive]
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        super.loadView()
        chips.heightAnchor.constraint(equalToConstant: 20).isActive = true // also before there are any
    }

    override var chipNames: [String] { LiveSetLibrary.genres.filter { genre in shown?.contains { $0.genre == genre } == true } }
    /// A genre chosen above the list is always open.
    override var canClose: Bool { choice == nil }

    /// The songs worked on last come first in each genre.
    override func shelves(_ songs: [LiveSet]) -> [(genre: String, items: [LiveSet])] {
        let groups = Dictionary(grouping: songs, by: \.genre)
        return LiveSetLibrary.genres.compactMap { genre in groups[genre].map { (genre, $0.sorted { $0.modified > $1.modified }) } }
    }

    override func card(for song: LiveSet) -> Tile { SongTile(song) { Self.open(song.url) } }
    override func show(_ song: LiveSet, in cell: SampleNameCell) {
        let missing = song.missing.isEmpty ? "" : "\nMissing: " + song.missing.joined(separator: ", ")
        cell.show(title: song.title, audio: song.audio, tip: song.url.lastPathComponent + missing, isBroken: !song.missing.isEmpty)
    }
    override func text(_ column: String, of song: LiveSet) -> String {
        switch column {
        case "BPM": song.bpm.map(String.init) ?? ""
        case "Tracks": "\(song.tracks)"
        case "Project": song.project
        default: Self.dates.string(from: song.modified)
        }
    }
    override func open(_ song: LiveSet) { Self.open(song.url) }

    override func menuNeedsUpdate(_ menu: NSMenu) {
        super.menuNeedsUpdate(menu)
        if let song = item(at: table.clickedRow) { menu.insertItem(entry("Open", #selector(openSong(_:)), song), at: 0) }
    }
    @objc private func openSong(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { Self.open(url) } }
}

/// One of the songs worked on last. A click opens it in Live; its rendered version plays right here.
final class SongTile: Tile, Playable {
    private let song: LiveSet
    private let listen = NSButton(image: NSImage(), target: nil, action: nil)

    init(_ song: LiveSet, open: @escaping () -> Void) {
        self.song = song
        super.init(label: "Open \(song.title), \(song.genre)", action: open)
        toolTip = song.url.lastPathComponent
        let stack = NSStackView(views: [
            label(song.title, size: 13, color: .labelColor, weight: .medium),
            label([song.genre, song.bpm.map { "\($0) BPM" }].compactMap { $0 }.joined(separator: " · "), size: 11, color: .secondaryLabelColor),
            age(song.modified),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        fill(with: stack, inset: 14)
        guard song.audio != nil else { return }
        listen.isBordered = false
        listen.contentTintColor = Theme.accent
        listen.target = self
        listen.action = #selector(toggle)
        listen.translatesAutoresizingMaskIntoConstraints = false
        addSubview(listen)
        button = listen
        NSLayoutConstraint.activate([listen.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10), listen.centerYAnchor.constraint(equalTo: centerYAnchor)])
        updatePlaying()
    }
    @objc private func toggle() { if let audio = song.audio { AudioPlayer.shared.toggle(audio) } }
    func updatePlaying() { if let audio = song.audio { listen.image = playImage(audio, size: 22) } }
}
