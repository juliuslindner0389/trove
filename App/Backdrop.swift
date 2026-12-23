import AppKit
import Metal
import QuartzCore

/// The moving backgrounds. The graphics chip draws them, slowly and only while Trove is in front,
/// so they cost very little. Speed and strength are set in the shader at the end of this file.
final class BackdropView: NSView {
    enum Style: String {
        /// Dotted paper with waves rolling through it.
        case dots
        /// Large pools of soft light that drift into each other.
        case mist
    }

    static let settingChanged = Notification.Name("BackdropSettingChanged")
    static var isMoving: Bool {
        get { UserDefaults.standard.object(forKey: "movingBackground") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "movingBackground"); NotificationCenter.default.post(name: settingChanged, object: nil) }
    }
    /// For pictures of the window, which can't include what the graphics chip shows directly.
    static var drawsStill = false

    private let style: Style
    private let base: NSColor
    private var link: CADisplayLink?
    private var time = 20.0
    /// Where the dots are pulled to and how much, both following the mouse with a little delay.
    private var magnet = CGPoint.zero, pull = 0.0
    private var mouse: CGPoint?
    private var area: NSTrackingArea?
    private var lastFrame: CFTimeInterval?
    /// Frames are drawn off the main thread, so waiting for the screen never holds up the app.
    private static let queue = DispatchQueue(label: "Trove.backdrop", qos: .userInitiated)
    private var isDrawing = false, needsAnother = false
    private var colors: [SIMD4<Float>]?
    private var isDark = false

    init(_ style: Style, base: NSColor) {
        self.style = style
        self.base = base
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = Self.drawsStill ? .onSetNeedsDisplay : .never
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSWindow.didChangeOcclusionStateNotification, Self.settingChanged] {
            center.addObserver(self, selector: #selector(updateMotion), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMotion), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func makeBackingLayer() -> CALayer {
        guard !Self.drawsStill, let gpu = GPU.shared else { return super.makeBackingLayer() }
        let layer = CAMetalLayer()
        layer.device = gpu.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = true
        return layer
    }

    // MARK: Magnet

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard style == .dots, area == nil else { return }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { attract(to: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { attract(to: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { attract(to: nil) }

    func attract(to point: CGPoint?) {
        mouse = point.map { CGPoint(x: $0.x, y: isFlipped ? $0.y : bounds.height - $0.y) }
        // Starts right there instead of travelling across from where it was last.
        if let mouse, pull < 0.02 { magnet = mouse }
        setRate()
    }

    var isAtRest: Bool { pull == 0 }
    /// One step of the way to the mouse, or back to rest.
    func follow(_ seconds: Double) {
        let near = 1 - exp(-seconds * 11)
        if let mouse { magnet = CGPoint(x: magnet.x + (mouse.x - magnet.x) * near, y: magnet.y + (mouse.y - magnet.y) * near) }
        pull += ((mouse == nil ? 0 : 1) - pull) * (1 - exp(-seconds * (mouse == nil ? 3.5 : 6)))
        if mouse == nil, pull < 0.005 { pull = 0 }
        setRate()
    }

    /// Catching up with the mouse needs more pictures a second than the slow waves alone. The mist is slower still:
    /// in a tenth of a second no color in it changes by more than one step.
    private func setRate() {
        let isQuick = mouse.map { hypot($0.x - magnet.x, $0.y - magnet.y) > 1 || pull < 0.98 } ?? (pull > 0)
        let rate: CAFrameRateRange = isQuick ? .init(minimum: 30, maximum: 60, preferred: 60)
            : style == .mist ? .init(minimum: 8, maximum: 12, preferred: 10) : .init(minimum: 15, maximum: 30, preferred: 30)
        if let link, link.preferredFrameRateRange != rate { link.preferredFrameRateRange = rate }
    }

    // MARK: Motion

    @objc private func updateMotion() {
        let runs = Self.isMoving && !Self.drawsStill && NSApp.isActive && window?.occlusionState.contains(.visible) == true
            && !isHiddenOrHasHiddenAncestor && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if runs, link == nil {
            lastFrame = nil
            link = displayLink(target: self, selector: #selector(step(_:)))
            setRate()
            link?.add(to: .main, forMode: .common)
        } else if !runs {
            link?.invalidate()
            link = nil
        }
        render()
    }

    @objc private func step(_ link: CADisplayLink) {
        let passed = min(0.2, link.timestamp - (lastFrame ?? link.timestamp))
        time += passed
        if style == .dots { follow(passed) }
        lastFrame = link.timestamp
        render()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateMotion() }
    override func viewDidHide() { super.viewDidHide(); updateMotion() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateMotion() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colors = nil
        needsDisplay = true
        // A new theme switches the look there and back, and only the last one should be seen.
        DispatchQueue.main.async { [weak self] in self?.render() }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); render() }
    override func layout() { super.layout(); render() }

    // MARK: Drawing

    /// The mist has no detail, so one pixel per point looks the same.
    private var scale: CGFloat { style == .mist ? 1 : window?.backingScaleFactor ?? 2 }

    private func uniforms() -> Uniforms {
        func vector(_ color: NSColor) -> SIMD4<Float> {
            var result = SIMD4<Float>(0, 0, 0, 1)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                if let c = color.usingColorSpace(.sRGB) { result = .init(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1) }
            }
            return result
        }
        if colors == nil {
            colors = [vector(base), vector(Theme.backdropLine), vector(style == .dots ? Theme.dotCrest : Theme.glow)]
            isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        return Uniforms(base: colors![0], line: colors![1], accent: colors![2], size: .init(Float(bounds.width), Float(bounds.height)),
                        time: Float(time), scale: Float(scale), strength: isDark ? 1 : 0.75, pull: Float(pull), magnet: .init(Float(magnet.x), Float(magnet.y)))
    }

    private func render() {
        guard let layer = layer as? CAMetalLayer, let gpu = GPU.shared, bounds.width > 1, bounds.height > 1, window != nil else { return }
        layer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if layer.drawableSize != size { layer.drawableSize = size }
        guard !isDrawing else { return needsAnother = true }
        isDrawing = true
        let style = style, uniforms = uniforms()
        Self.queue.async {
            if let drawable = layer.nextDrawable(), let commands = gpu.queue.makeCommandBuffer() {
                gpu.encode(style, uniforms, into: drawable.texture, commands)
                commands.present(drawable)
                commands.commit()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isDrawing = false
                // A change of size or color still has to be drawn. With quick motion the next frame does it.
                if needsAnother { needsAnother = false; if link == nil || style == .mist { render() } }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard Self.drawsStill, let image = GPU.shared?.picture(style, uniforms()) else { return }
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
    }

    fileprivate struct Uniforms {
        var base, line, accent: SIMD4<Float>
        var size: SIMD2<Float>
        var time, scale, strength: Float
        var pull: Float
        var magnet: SIMD2<Float>
    }
}

private final class GPU {
    static let shared = GPU()
    let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipelines: [BackdropView.Style: MTLRenderPipelineState] = [:]

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: shader, options: nil)
            for style in [BackdropView.Style.dots, .mist] {
                let description = MTLRenderPipelineDescriptor()
                description.vertexFunction = library.makeFunction(name: "cover")
                description.fragmentFunction = library.makeFunction(name: style.rawValue)
                description.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipelines[style] = try device.makeRenderPipelineState(descriptor: description)
            }
        } catch { NSLog("Backdrop unavailable: \(error)"); return nil }
    }

    func encode(_ style: BackdropView.Style, _ uniforms: BackdropView.Uniforms, into texture: MTLTexture, _ commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipelines[style]!)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BackdropView.Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    func picture(_ style: BackdropView.Style, _ uniforms: BackdropView.Uniforms) -> CGImage? {
        let width = Int(uniforms.size.x * uniforms.scale), height = Int(uniforms.size.y * uniforms.scale)
        guard width > 0, height > 0 else { return nil }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: description), let commands = queue.makeCommandBuffer() else { return nil }
        encode(style, uniforms, into: texture, commands)
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                       provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

private let shader = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms { float4 base, line, accent; float2 size; float time, scale, strength, pull; float2 magnet; };

vertex float4 cover(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }

float hash(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
// Hides the steps that slow dark fades would show.
float grain(float2 p) { return (hash(p) - 0.5) / 255; }

fragment float4 dots(float4 at [[position]], constant Uniforms &u [[buffer(0)]]) {
    float2 p = at.xy / u.scale;
    float t = u.time;
    const float gap = 13;
    float2 cell = floor(p / gap);
    float ink = 0, crestHere = 0;
    // Dots near the mouse leave their own square, so the squares around are looked at as well.
    int reach = u.pull > 0 ? 1 : 0;
    for (int y = -reach; y <= reach; y++) for (int x = -reach; x <= reach; x++) {
        float2 c = (cell + float2(x, y) + 0.5) * gap;
        float2 way = u.magnet - c;
        float force = u.pull * exp(-dot(way, way) / 9000);
        // The waves themselves lean toward the mouse, and rise there.
        float2 w = c - way * 0.45 * force;
        float wave = 0.50 * sin(w.y * 0.020 + 1.7 * sin(w.x * 0.016 + t * 0.33) - t * 0.75)
                   + 0.30 * sin(w.x * 0.031 + w.y * 0.013 + t * 0.48)
                   + 0.20 * sin(length(w - float2(u.size.x * 0.5, u.size.y * 0.85)) * 0.034 - t * 0.95);
        wave += 0.55 * force;
        float crest = smoothstep(0.05, 0.85, wave);
        float2 middle = c + float2(1.2 * cos(t * 0.5 + c.y * 0.03), 3.0 * wave * (1 - 0.6 * force)) + way * 0.26 * force;
        float radius = 0.65 + 0.85 * crest;
        float dot = smoothstep(radius + 0.55, radius - 0.55, length(p - middle));
        if (dot > ink) { ink = dot; crestHere = crest; }
        if (x == 0 && y == 0 && ink == 0) crestHere = crest;
    }
    float3 color = mix(u.base.rgb, u.accent.rgb, 0.045 * crestHere * u.strength);
    // Quiet behind the names in the upper part, livelier in the open space below.
    float open = mix(0.45, 1.0, smoothstep(0.50, 0.80, p.y / u.size.y));
    color = mix(color, mix(u.line.rgb, u.accent.rgb, crestHere), ink * (0.34 + 0.42 * crestHere) * open * u.strength);
    return float4(color + grain(at.xy), 1);
}

// One wide, soft pool of light around a slowly wandering point.
float pool(float2 p, float2 middle, float size) { float2 d = (p - middle) / size; return exp(-dot(d, d) * 1.6); }

fragment float4 mist(float4 at [[position]], constant Uniforms &u [[buffer(0)]]) {
    float2 p = at.xy / u.scale;
    float t = u.time * 0.10;
    float reach = max(u.size.x, u.size.y);
    // Bending the plane first keeps the pools from looking like circles.
    float2 q = p + 0.10 * reach * float2(sin(p.y / reach * 4.2 + t * 1.3) + 0.5 * sin(p.x / reach * 3.1 - t),
                                         sin(p.x / reach * 3.7 - t * 1.1) + 0.5 * sin(p.y / reach * 2.9 + t * 0.8));
    float warm = 0.90 * pool(q, u.size * float2(0.80 + 0.12 * sin(t * 0.9), 0.88 + 0.10 * cos(t * 0.7)), reach * 0.46)
               + 0.45 * pool(q, u.size * float2(0.12 + 0.10 * cos(t * 0.6), 0.62 + 0.16 * sin(t * 0.8)), reach * 0.34);
    float cool = 0.80 * pool(q, u.size * float2(0.38 + 0.16 * sin(t * 0.5 + 2.0), 0.95 + 0.08 * sin(t)), reach * 0.44)
               + 0.50 * pool(q, u.size * float2(0.92 + 0.06 * cos(t * 0.7), 0.25 + 0.14 * sin(t * 0.6 + 1.0)), reach * 0.38);
    // Broad folds, like light through cloth.
    float fold = 0.5 + 0.5 * sin((q.x * 0.55 + q.y) / reach * 7.0 + 1.4 * sin(q.x / reach * 3.0 + t) - t * 1.2);
    float3 color = mix(u.base.rgb, u.line.rgb, 0.17 * cool * mix(0.65, 1.0, fold) * u.strength);
    color = mix(color, u.accent.rgb, 0.115 * warm * mix(0.55, 1.0, fold) * u.strength);
    return float4(color + 1.5 * grain(at.xy), 1);
}
"""
