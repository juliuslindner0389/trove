import AppKit
import FileCore

/// The Splice page: the newest samples as cards, and below them all samples by genre and type.
/// Samples are only ever copied out, so Splice keeps finding its files.
final class SpliceViewController: ShelfViewController<Sample> {
    init(browser: Browser) {
        super.init(browser: browser, store: browser.samples, folder: { SampleStore.packs }, heading: "Newest Samples", noun: "samples", cardHeight: 122, columns: [
            .init(name: "Name", min: 200, max: 900), .init(name: "Type", min: 78, max: 78), .init(name: "BPM", min: 44, max: 44, isNumber: true),
            .init(name: "Key", min: 58, max: 58), .init(name: "Tags", min: 120, max: 700),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        super.loadView()
        updateChips()
        table.allowsMultipleSelection = true
        for isLocal in [true, false] { table.setDraggingSourceOperationMask(.copy, forLocal: isLocal) }
    }

    override var chipNames: [String] { Sample.Kind.allCases.map(\.rawValue) }
    override func chip(of sample: Sample) -> String { sample.kind.rawValue }

    /// Genres with the most samples come first; inside a genre samples are ordered by type, then name.
    override func shelves(_ samples: [Sample]) -> [(genre: String, items: [Sample])] {
        let order = Dictionary(uniqueKeysWithValues: Sample.Kind.allCases.enumerated().map { ($1, $0) })
        return Dictionary(grouping: samples, by: \.genre).sorted { a, b in
            if (a.key == SampleLibrary.otherGenre) != (b.key == SampleLibrary.otherGenre) { return b.key == SampleLibrary.otherGenre }
            return a.value.count == b.value.count ? a.key < b.key : a.value.count > b.value.count
        }.map { genre, samples in
            (genre, samples.sorted { $0.kind == $1.kind ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : order[$0.kind]! < order[$1.kind]! })
        }
    }

    override func card(for sample: Sample) -> Tile { SampleTile(sample) }
    override func show(_ sample: Sample, in cell: SampleNameCell) {
        cell.show(title: sample.title, audio: sample.url, tip: "\(sample.url.lastPathComponent)\nPack: \(sample.pack)")
    }
    override func text(_ column: String, of sample: Sample) -> String {
        switch column {
        case "Type": sample.kind.rawValue
        case "BPM": sample.bpm.map(String.init) ?? ""
        case "Key": sample.key ?? ""
        default: sample.tags.joined(separator: ", ")
        }
    }
    override func open(_ sample: Sample) { AudioPlayer.shared.toggle(sample.url) }

    override func menuNeedsUpdate(_ menu: NSMenu) {
        super.menuNeedsUpdate(menu)
        if let sample = item(at: table.clickedRow) { menu.addItem(entry("Copy", #selector(copySample(_:)), sample)) }
    }
    @objc private func copySample(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    /// Named for the table, which would not find it otherwise.
    @objc(tableView:pasteboardWriterForRow:) func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { item(at: row).map { $0.url as NSURL } }
}

final class SampleTableView: NSTableView {
    var play: () -> Void = {}
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { play() } else { super.keyDown(with: event) }
    }
}

/// Genre titles sit right on the moving background.
final class GenreRowView: NSTableRowView {
    static func title(_ name: String, _ count: Int, isClosed: Bool) -> NSView {
        let arrow = NSImageView(image: NSImage(systemSymbolName: isClosed ? "chevron.right" : "chevron.down", accessibilityDescription: isClosed ? "Closed" : "Open")!)
        arrow.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        arrow.contentTintColor = Theme.accent
        arrow.widthAnchor.constraint(equalToConstant: 14).isActive = true
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        let number = NSTextField(labelWithString: count.formatted())
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [arrow, title, number])
        stack.spacing = 6
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 18), stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 3),
        ])
        return cell
    }
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

@MainActor func playImage(_ url: URL?, size: CGFloat, style: NSImage.SymbolConfiguration = .init()) -> NSImage? {
    let isPlaying = url != nil && AudioPlayer.shared.url == url && AudioPlayer.shared.isPlaying
    return NSImage(systemSymbolName: isPlaying ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: isPlaying ? "Pause" : "Play")?
        .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(style))
}

/// The name of a sample behind its play button.
final class SampleNameCell: NSTableCellView, Playable {
    static let identifier = NSUserInterfaceItemIdentifier("sample name")
    private let button = NSButton(image: NSImage(), target: nil, action: nil)
    private var url: URL?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        button.isBordered = false
        button.contentTintColor = Theme.accent
        button.target = self
        button.action = #selector(toggle)
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        textField = label
        for part in [button, label] { part.translatesAutoresizingMaskIntoConstraints = false; addSubview(part) }
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22), button.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 7), label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Without audio there is no button; `isBroken` marks files that miss something.
    func show(title: String, audio: URL?, tip: String, isBroken: Bool = false) {
        url = audio
        button.isHidden = audio == nil
        textField?.stringValue = title
        textField?.textColor = isBroken ? .systemRed : .labelColor
        toolTip = tip
        updatePlaying()
    }
    func updatePlaying() { if let url { button.image = playImage(url, size: 16) } }
    @objc private func toggle() { if let url { AudioPlayer.shared.toggle(url) } }
}

/// One of the newest samples: click to listen, drag to use it.
final class SampleTile: Tile, Playable {
    private let sample: Sample
    private let play = NSImageView()
    private let wave = WaveformView()

    init(_ sample: Sample) {
        self.sample = sample
        super.init(label: "\(sample.title), \(sample.genre), \(sample.kind.rawValue)") { AudioPlayer.shared.toggle(sample.url) }
        toolTip = "\(sample.url.lastPathComponent)\nPack: \(sample.pack)"
        dragged = (sample.url, NSWorkspace.shared.icon(forFile: sample.url.path))
        play.contentTintColor = Theme.accent
        play.setContentHuggingPriority(.required, for: .horizontal)
        wave.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let top = NSStackView(views: [play, wave])
        top.spacing = 10
        let stack = NSStackView(views: [
            top, label(sample.title, size: 12, color: .labelColor, weight: .medium),
            label("\(sample.genre) · \(sample.kind.rawValue)", size: 11, color: .secondaryLabelColor),
            age(sample.added, after: [sample.bpm.map { "\($0) BPM" }, sample.key]),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(8, after: top)
        for part in stack.arrangedSubviews { part.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true }
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        fill(with: stack, inset: 14)
        updatePlaying()
        Task { [weak wave] in
            let bars = await SampleStore.waveform(of: sample.url, bars: 48)
            wave?.bars = bars
        }
    }

    var hasWaveform: Bool { !wave.bars.isEmpty }
    var progress: Double? { wave.progress }

    /// Splice's own files stay where they are.
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    /// The wave only moves in a window, so a card whose sample is already playing catches up here.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { updatePlaying() } }

    func updatePlaying() {
        play.image = playImage(sample.url, size: 24)
        let isCurrent = AudioPlayer.shared.url == sample.url
        wave.show(progress: isCurrent ? AudioPlayer.shared.progress : nil, moving: isCurrent && AudioPlayer.shared.isPlaying)
    }
}

/// A waveform that lights up as it plays.
final class WaveformView: NSView {
    var bars: [Float] = [] { didSet { needsDisplay = true } }
    /// Where playback is, or nil when this sample is not the current one.
    private(set) var progress: Double?
    private var link: CADisplayLink?

    func show(progress: Double?, moving: Bool) {
        self.progress = progress
        needsDisplay = true
        if moving, link == nil, window != nil {
            link = displayLink(target: self, selector: #selector(step))
            // The edge moves only a few points a second.
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            link?.add(to: .main, forMode: .common)
        } else if !moving { stop() }
    }

    @objc private func step() {
        progress = AudioPlayer.shared.progress
        needsDisplay = true
    }

    private func stop() { link?.invalidate(); link = nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { stop() } }

    override func draw(_ dirtyRect: NSRect) {
        guard !bars.isEmpty else { return }
        let step = bounds.width / CGFloat(bars.count), shape = NSBezierPath()
        for (i, bar) in bars.enumerated() {
            let height = max(2, CGFloat(bar) * bounds.height), width = max(1, step * 0.6)
            shape.appendRoundedRect(NSRect(x: CGFloat(i) * step, y: (bounds.height - height) / 2, width: width, height: height), xRadius: width / 2, yRadius: width / 2)
        }
        Theme.accent.withAlphaComponent(progress == nil ? 0.55 : 0.3).setFill()
        shape.fill()
        guard let progress else { return }
        // The edge cuts through the bars, so it glides instead of jumping from bar to bar.
        let x = bounds.width * progress
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: 0, y: 0, width: x, height: bounds.height).clip()
        Theme.glow.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
