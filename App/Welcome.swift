import AppKit

/// Asks for the colors at the first start. The window behind it changes along.
final class WelcomeViewController: NSViewController {
    private(set) var swatches: [ThemeSwatch] = []
    private let done: () -> Void

    init(done: @escaping () -> Void) {
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: "Welcome to Trove")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        let question = NSTextField(labelWithString: "Pick your colors")
        question.textColor = .secondaryLabelColor
        swatches = Palette.all.map { palette in ThemeSwatch(palette) { [weak self] in self?.pick(palette) } }
        let grid = NSGridView(views: [Array(swatches[0..<3]), Array(swatches[3...])])
        grid.rowSpacing = 14
        grid.columnSpacing = 14
        let later = NSTextField(labelWithString: "Change them anytime in the menu bar: Trove > Theme")
        later.font = .systemFont(ofSize: 11)
        later.textColor = .secondaryLabelColor
        let start = NSButton(title: "Start", target: self, action: #selector(finish))
        start.keyEquivalent = "\r"
        start.controlSize = .large
        start.bezelColor = Theme.accent
        let stack = NSStackView(views: [title, question, grid, later, start])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.setCustomSpacing(20, after: question)
        stack.setCustomSpacing(18, after: grid)
        stack.setCustomSpacing(16, after: later)
        let root = ColorView(Theme.toolbar)
        root.translatesAutoresizingMaskIntoConstraints = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 28), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 32), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32),
            grid.leadingAnchor.constraint(equalTo: stack.leadingAnchor), grid.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
        view = root
        mark()
    }

    private func pick(_ palette: Palette) {
        Theme.choose(palette, saving: false)
        mark()
    }
    private func mark() { swatches.forEach { $0.isChosen = $0.palette.id == Theme.palette.id } }

    @objc func finish() {
        Theme.choose(Theme.palette)
        done()
    }
    override func cancelOperation(_ sender: Any?) { finish() }
}

/// A tiny window in the colors of a palette.
final class ThemeSwatch: NSView {
    let palette: Palette
    private let colors: Theme.Colors
    private let action: () -> Void
    var isChosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(isChosen)
            name.textColor = isChosen ? .labelColor : .secondaryLabelColor
        }
    }
    private let name: NSTextField

    init(_ palette: Palette, action: @escaping () -> Void) {
        self.palette = palette
        self.action = action
        colors = Theme.Colors(palette)
        name = NSTextField(labelWithString: palette.name)
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.translatesAutoresizingMaskIntoConstraints = false
        addSubview(name)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 132), heightAnchor.constraint(equalToConstant: 112),
            name.centerXAnchor.constraint(equalTo: centerXAnchor), name.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(palette.name)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { action() }
    override func keyDown(with event: NSEvent) { if event.charactersIgnoringModifiers == " " { action() } else { super.keyDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { action(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.isDark
        func color(_ part: Theme.Part) -> NSColor { colors.color(part, isDark: isDark) }
        let frame = NSRect(x: 4, y: 4, width: bounds.width - 8, height: 80), shape = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: frame.minX + x, y: frame.minY + y, width: width, height: height), xRadius: height / 2, yRadius: height / 2).fill()
        }
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        color(.content).setFill(); frame.fill()
        color(.sidebar).setFill(); NSRect(x: frame.minX, y: frame.minY, width: 40, height: frame.height).fill()
        for i in 0..<3 { bar(7 + CGFloat(i) * 7, 8, 4, 4, color(.backdropLine)) }
        bar(5, 21, 30, 11, color(.highlight))
        for i in 0..<4 {
            let y = 24 + CGFloat(i) * 13
            bar(8, y, 5, 5, color(.accent)); bar(16, y + 1, [15, 12, 16, 10][i], 3, color(.dotCrest).withAlphaComponent(0.7))
        }
        // Folders, as small as they get.
        for (i, y) in [16.0, 46].enumerated() {
            for x in [50.0, 86] {
                bar(x, y, 12, 6, color(.folder)); bar(x, y + 2, 26, 6, color(.folder))
                color(.folder).setFill(); NSBezierPath(roundedRect: NSRect(x: frame.minX + x, y: frame.minY + y + 3, width: 26, height: 14), xRadius: 2.5, yRadius: 2.5).fill()
                bar(x + 4, y + 21, i == 0 ? 18 : 14, 2.5, color(.backdropLine))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        (isChosen ? color(.accent) : color(.separator)).setStroke()
        let edge = isChosen ? NSBezierPath(roundedRect: frame.insetBy(dx: -2, dy: -2), xRadius: 11, yRadius: 11) : shape
        edge.lineWidth = isChosen ? 2.5 : 1
        edge.stroke()
    }
}
