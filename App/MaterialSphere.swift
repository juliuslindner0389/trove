import AppKit
import FileCore
import SceneKit

/// Wraps materials around spheres. Pictures are drawn in the background; only a sphere being turned is live.
enum MaterialSphere {
    struct Turn: Equatable { var x: CGFloat = 0.28, y: CGFloat = -0.5 }

    private static let queue = DispatchQueue(label: "Trove.spheres", qos: .userInitiated)
    private static let renderer = SCNRenderer(device: nil, options: nil)
    nonisolated(unsafe) private static let pictures: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 400; return c }()

    @MainActor static func picture(of material: TextureSet, side: CGFloat, turn: Turn = Turn()) async -> NSImage? {
        let key = "\(material.color.path) \(material.modified.timeIntervalSince1970) \(side) \(turn.x) \(turn.y)"
        if let done = pictures.object(forKey: key as NSString) { return done }
        return await withCheckedContinuation { result in
            queue.async {
                let image: NSImage? = autoreleasepool {
                    guard let (scene, ball) = scene(material) else { return nil }
                    apply(turn, to: ball)
                    renderer.scene = scene
                    defer { renderer.scene = nil }
                    let image = renderer.snapshot(atTime: 0, with: CGSize(width: side * 2, height: side * 2), antialiasingMode: .multisampling4X)
                    image.size = NSSize(width: side, height: side)
                    return image
                }
                // A turned sphere never stops at the same angle again.
                if let image, turn == Turn() { pictures.setObject(image, forKey: key as NSString) }
                result.resume(returning: image)
            }
        }
    }

    /// Does not wait for the pictures, so a sphere can be turned while others are still being drawn.
    @MainActor static func live(_ material: TextureSet) async -> (SCNScene, SCNNode)? {
        await withCheckedContinuation { result in DispatchQueue.global(qos: .userInitiated).async { result.resume(returning: scene(material)) } }
    }

    static func apply(_ turn: Turn, to ball: SCNNode) {
        ball.simdOrientation = simd_quatf(angle: Float(turn.x), axis: [1, 0, 0]) * simd_quatf(angle: Float(turn.y), axis: [0, 1, 0])
    }

    private static func scene(_ material: TextureSet) -> (SCNScene, SCNNode)? {
        guard let color = load(material.color) else { return nil }
        let surface = SCNMaterial()
        surface.lightingModel = .physicallyBased
        surface.diffuse.contents = color
        surface.normal.contents = material.maps[.normal].flatMap(load)
        surface.roughness.contents = material.maps[.roughness].flatMap(load) ?? NSNumber(value: 0.6)
        surface.metalness.contents = material.maps[.metalness].flatMap(load) ?? NSNumber(value: 0)
        if let shade = material.maps[.occlusion].flatMap(load) { surface.ambientOcclusion.contents = shade }
        // Twice around and once from top to bottom keeps square pictures square.
        for part in [surface.diffuse, surface.normal, surface.roughness, surface.metalness, surface.ambientOcclusion] {
            part.contentsTransform = SCNMatrix4MakeScale(2, 1, 1)
            part.wrapS = .repeat
            part.wrapT = .repeat
            part.mipFilter = .linear
            part.maxAnisotropy = 8
        }
        let sphere = SCNSphere(radius: 1)
        sphere.segmentCount = 96
        sphere.materials = [surface]
        let ball = SCNNode(geometry: sphere), scene = SCNScene()
        scene.rootNode.addChildNode(ball)
        scene.lightingEnvironment.contents = studio
        scene.lightingEnvironment.intensity = 1.3

        let lamp = SCNNode()
        lamp.light = SCNLight()
        lamp.light!.type = .directional
        lamp.light!.intensity = 900
        lamp.eulerAngles = SCNVector3(-0.75, -0.65, 0)
        scene.rootNode.addChildNode(lamp)

        let eye = SCNNode()
        eye.camera = SCNCamera()
        eye.camera!.fieldOfView = 30
        eye.position = SCNVector3(0, 0, 4.1)
        scene.rootNode.addChildNode(eye)
        return (scene, ball)
    }

    /// Spheres are small, so textures are read small as well.
    private static func load(_ url: URL) -> CGImage? {
        guard !url.isOnlyInCloud, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 768] as CFDictionary),
              let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return canvas.makeImage()
    }

    /// The room the spheres reflect: dim, with a large soft lamp above and a small one at the side.
    private static let studio: CGImage? = {
        let size = CGSize(width: 512, height: 256), space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let canvas = CGContext(data: nil, width: 512, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [white, white, white, alpha])! }
        canvas.drawLinearGradient(CGGradient(colorsSpace: space, colors: [gray(0.16), gray(0.42), gray(0.62)] as CFArray, locations: [0, 0.5, 1])!,
                                  start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        for (x, y, radius, strength) in [(150.0, 195.0, 90.0, 1.0), (400.0, 140.0, 50.0, 0.7)] {
            canvas.drawRadialGradient(CGGradient(colorsSpace: space, colors: [gray(1, strength), gray(1, 0)] as CFArray, locations: [0.25, 1])!,
                                      startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: radius, options: [])
        }
        return canvas.makeImage()
    }()
}

/// A material as a sphere that can be spun with the mouse. A click shows its files.
final class MaterialTile: Tile {
    static let side: CGFloat = 136
    let material: TextureSet
    let picture = NSImageView()
    private(set) var turn = MaterialSphere.Turn()
    var isLive: Bool { live != nil }
    private var live: (view: SCNView, ball: SCNNode)?
    private var isPreparing = false, isHeld = false, hasMoved = false, wasRolling = false, isWaiting = false
    private var last = NSPoint.zero, speed = CGPoint.zero
    private var link: CADisplayLink?

    init(_ material: TextureSet, show: @escaping () -> Void) {
        self.material = material
        super.init(label: material.title, action: show)
        toolTip = material.title
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        picture.heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        let stack = NSStackView(views: [picture, label(material.title, size: 12, color: .labelColor)])
        stack.orientation = .vertical
        stack.spacing = 8
        fill(with: stack, inset: 4, fromTop: true)
        load()
    }

    private func load() {
        isWaiting = false
        Task { [weak self, material] in
            let image = await MaterialSphere.picture(of: material, side: Self.side)
            self?.picture.image = image ?? NSImage(systemSymbolName: "circle.dashed", accessibilityDescription: nil)
            self?.isWaiting = image == nil && material.color.isOnlyInCloud
        }
    }

    /// Tries again once a texture that was only in the cloud has arrived.
    func loadIfArrived() { if isWaiting, !material.color.isOnlyInCloud { load() } }

    /// Only the sphere and its name, no panel around them.
    override func draw(_ dirtyRect: NSRect) {}

    // MARK: Spinning

    override func mouseDown(with event: NSEvent) {
        isHeld = true
        hasMoved = false
        wasRolling = link != nil
        speed = .zero
        last = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow, move = CGPoint(x: point.x - last.x, y: point.y - last.y)
        guard hasMoved || hypot(move.x, move.y) > 3 else { return }
        hasMoved = true
        last = point
        speed = CGPoint(x: move.x / (Self.side / 2), y: move.y / (Self.side / 2))
        spin(by: speed)
    }
    override func mouseUp(with event: NSEvent) {
        isHeld = false
        roll()
        // A click on a sphere that still rolls only stops it.
        if !hasMoved, !wasRolling { _ = accessibilityPerformPress() }
    }

    func spin(by move: CGPoint) {
        turn.y += move.x
        turn.x = min(1.3, max(-1.3, turn.x - move.y))
        if let live { MaterialSphere.apply(turn, to: live.ball) } else { goLive() }
    }

    private func goLive() {
        guard !isPreparing else { return }
        isPreparing = true
        Task { [weak self, material] in
            let made = await MaterialSphere.live(material)
            guard let self else { return }
            isPreparing = false
            guard let (scene, ball) = made, window != nil else { return }
            MaterialSphere.apply(turn, to: ball)
            let view = SCNView(frame: picture.frame)
            view.scene = scene
            view.backgroundColor = .clear
            view.antialiasingMode = .multisampling4X
            view.frame = convert(picture.bounds, from: picture)
            addSubview(view)
            live = (view, ball)
            // The picture stays below until the live sphere had time for its first frame.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in if self?.live != nil { self?.picture.isHidden = true } }
            if !isHeld { roll() }
        }
    }

    /// Lets go: the sphere rolls on for a moment, then becomes a picture again.
    private func roll() {
        guard live != nil, link == nil else { return }
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }
    @objc func step() {
        guard !isHeld, window != nil else { return stopRolling() }
        speed = CGPoint(x: speed.x * 0.95, y: speed.y * 0.95)
        guard hypot(speed.x, speed.y) > 0.002, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { stopRolling(); return rest() }
        spin(by: speed)
    }
    private func stopRolling() { link?.invalidate(); link = nil }
    private func rest() {
        let turn = turn
        Task { [weak self, material] in
            let image = await MaterialSphere.picture(of: material, side: Self.side, turn: turn)
            guard let self, !isHeld, turn == self.turn, let image else { return }
            picture.image = image
            picture.isHidden = false
            live?.view.removeFromSuperview()
            live = nil
        }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { stopRolling() } }
}
