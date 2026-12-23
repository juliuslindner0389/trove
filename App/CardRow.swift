import AppKit

/// One row of equally wide cards. When there are more than fit, the next one peeks in and the row scrolls sideways.
final class CardRow: NSScrollView {
    private let minWidth: CGFloat, height: CGFloat
    private let gap: CGFloat = 18
    private let content = FlippedView()
    private let fade = CAGradientLayer()
    private var isSideways = false

    init(minWidth: CGFloat, height: CGFloat) {
        self.minWidth = minWidth
        self.height = height
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .allowed
        automaticallyAdjustsContentInsets = false
        documentView = content
        wantsLayer = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = fade
        setContentHuggingPriority(.required, for: .vertical)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var tiles: [NSView] = [] {
        didSet {
            // Leaves tiles alone that were there before. A set, because a view listed twice would crash.
            content.subviews = NSOrderedSet(array: tiles).array as! [NSView]
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: tiles.isEmpty ? 0 : height) }

    override func layout() {
        super.layout()
        let room = bounds.width, fitting = max(1, floor((room + gap) / (minWidth + gap)))
        let width = floor(CGFloat(tiles.count) <= fitting ? (room - (fitting - 1) * gap) / fitting : (room - fitting * gap) / (fitting + 0.3))
        for (i, tile) in tiles.enumerated() { tile.frame = NSRect(x: CGFloat(i) * (width + gap), y: 0, width: width, height: height) }
        content.setFrameSize(NSSize(width: max(room, CGFloat(tiles.count) * (width + gap) - gap), height: bounds.height))
        updateFade()
    }

    /// Cards fade out where the row goes on.
    @objc private func updateFade() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        let edge = min(0.5, 28 / max(1, bounds.width)), hidden = NSColor.clear.cgColor, shown = NSColor.black.cgColor
        let left = contentView.bounds.minX, right = content.frame.width - contentView.bounds.maxX
        fade.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        fade.colors = [left > 1 ? hidden : shown, shown, shown, right > 1 ? hidden : shown]
        CATransaction.commit()
    }

    /// Up and down still moves the page around the row.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && content.frame.width > bounds.width
        }
        if isSideways { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
