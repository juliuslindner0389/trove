import AppKit

/// Short animations for moving around. Nothing moves when macOS is set to reduce motion.
@MainActor
enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let curve = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)

    enum Direction { case into, outOf, across }

    /// Into a folder inside the old one, out to one around it, or across to an unrelated place.
    static func direction(from old: Location, to new: Location) -> Direction {
        guard let a = old.folder?.standardizedFileURL.pathComponents, let b = new.folder?.standardizedFileURL.pathComponents else { return .across }
        if b.count > a.count, b.starts(with: a) { return .into }
        if a.count > b.count, a.starts(with: b) { return .outOf }
        return .across
    }

    /// A picture of a view on top of it, to fade away while the view already shows something new.
    /// - Parameter top: this much at the upper edge stays out of it, like column titles that do not change.
    static func freeze(_ view: NSView, below top: CGFloat = 0) -> FrozenView? {
        var area = view.bounds
        area.size.height -= top
        if view.isFlipped { area.origin.y += top }
        guard !view.isHidden, area.width > 1, area.height > 1, let parent = view.superview?.superview,
              let picture = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        view.cacheDisplay(in: area, to: picture)
        let frozen = FrozenView(frame: view.convert(area, to: parent))
        frozen.wantsLayer = true
        frozen.layer?.contents = picture.cgImage
        parent.addSubview(frozen)
        return frozen
    }

    /// The old contents fade quickly, the new ones follow with a small nudge in the direction of travel.
    static func change(from old: FrozenView, to views: [NSView], _ direction: Direction) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { old.removeFromSuperview() } }
        let leave = CABasicAnimation(keyPath: "opacity")
        leave.fromValue = 1; leave.toValue = 0
        leave.duration = 0.1
        leave.timingFunction = CAMediaTimingFunction(name: .easeOut)
        old.layer?.add(leave, forKey: "leave")
        old.layer?.opacity = 0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1
        let nudge = CABasicAnimation(keyPath: "transform.translation.x")
        nudge.fromValue = switch direction { case .into: 16; case .outOf: -16; case .across: 0 }
        nudge.toValue = 0
        let arrive = CAAnimationGroup()
        arrive.animations = direction == .across ? [fade] : [fade, nudge]
        arrive.duration = direction == .across ? 0.16 : 0.22
        arrive.timingFunction = curve
        for view in views { view.layer?.add(arrive, forKey: "arrive") }
        CATransaction.commit()
    }
}

final class FrozenView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSView {
    /// Grows or shrinks around the middle, without moving anything else.
    func grow(to size: CGFloat) {
        guard let layer else { return }
        // Layers of views grow from a corner, so the middle is held in place.
        let middle = CGPoint(x: bounds.midX - layer.anchorPoint.x * bounds.width, y: bounds.midY - layer.anchorPoint.y * bounds.height)
        var next = CATransform3DMakeTranslation(middle.x, middle.y, 0)
        next = CATransform3DScale(next, size, size, 1)
        next = CATransform3DTranslate(next, -middle.x, -middle.y, 0)
        if !Motion.isReduced {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = layer.presentation()?.transform ?? layer.transform
            move.toValue = next
            move.duration = 0.14
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(move, forKey: "grow")
        }
        layer.transform = next
    }
}
