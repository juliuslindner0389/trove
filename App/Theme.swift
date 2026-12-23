import AppKit

/// A choice of colors. The greys take on a little of its hue, so the whole window fits together.
struct Palette: Sendable {
    let id: String, name: String
    /// For symbols and links; dark enough to read on white, and bright enough on charcoal.
    let accent: (light: Int, dark: Int)
    let glow: (light: Int, dark: Int)
    /// Folder icons keep Apple's drawing and take on this hue.
    let folder: Int
    /// Where the greys lean to, and how much; nil leaves them as in the logo.
    var greys: (hue: CGFloat, strength: CGFloat)?

    static let all = [
        Palette(id: "ember", name: "Ember", accent: (0xC25100, 0xFF9416), glow: (0xE56A00, 0xFF9416), folder: 0xFF8A0A),
        Palette(id: "ocean", name: "Ocean", accent: (0x0B66C3, 0x55ACFF), glow: (0x1B7FE8, 0x4AA3FF), folder: 0x2E8FF2, greys: (0.59, 1.35)),
        Palette(id: "forest", name: "Forest", accent: (0x1F7A41, 0x62CC84), glow: (0x2C9A55, 0x55C47A), folder: 0x37AE5F, greys: (0.40, 0.95)),
        Palette(id: "grape", name: "Grape", accent: (0x7440C8, 0xB792FF), glow: (0x8C57E6, 0xA97FFB), folder: 0x9464F2, greys: (0.73, 1.2)),
        Palette(id: "rose", name: "Rose", accent: (0xBF2A60, 0xFF83AA), glow: (0xE0457D, 0xFA6E9B), folder: 0xF05C8C, greys: (0.93, 0.9)),
        Palette(id: "graphite", name: "Graphite", accent: (0x55565E, 0xC4C6CE), glow: (0x6E7078, 0xB4B6BF), folder: 0x8D8F96, greys: (0, 0)),
    ]
}

/// Every color in the app. They follow the chosen palette and light and dark mode by themselves.
enum Theme {
    static let accent = color(.accent)
    static let content = color(.content)
    static let stripe = color(.stripe)
    static let toolbar = color(.toolbar)
    static let sidebar = color(.sidebar)
    static let bar = color(.bar)
    static let separator = color(.separator)
    static let inactiveSelection = color(.inactiveSelection)
    /// The bar behind the current place in the sidebar.
    static let highlight = color(.highlight)
    static let sidebarSelection = color(.sidebarSelection)
    static let notice = color(.notice)
    static let warning = color(.warning)
    /// The moving backgrounds: quiet lines and their bright parts.
    static let backdropLine = color(.backdropLine)
    static let dotCrest = color(.dotCrest)
    static let glow = color(.glow)
    static let folder = color(.folder)

    /// Tag colors keep Finder's meaning, so they are not part of the palette.
    static let tags: [Int: NSColor] = [1: .systemGray, 2: .systemGreen, 3: .systemPurple, 4: .systemBlue,
                                       5: .systemYellow, 6: .systemRed, 7: .systemOrange]

    /// The see-through color behind whatever is selected.
    static func fillHighlight(_ shape: NSBezierPath) {
        accent.withAlphaComponent(0.22).setFill()
        shape.fill()
    }

    // MARK: Choosing

    /// Nothing is saved until the first choice, which the welcome asks for.
    static var isChosen: Bool { UserDefaults.standard.string(forKey: "theme") != nil }
    nonisolated(unsafe) private(set) static var palette = Palette.all.first { $0.id == UserDefaults.standard.string(forKey: "theme") } ?? Palette.all[0]
    nonisolated(unsafe) private static var colors = Colors(palette)

    /// Posted for the few pictures that were copied and can't change by themselves.
    static let changed = Notification.Name("TroveThemeChanged")

    @MainActor static func choose(_ next: Palette, saving: Bool = true) {
        if saving { UserDefaults.standard.set(next.id, forKey: "theme") }
        guard next.id != palette.id else { return }
        palette = next
        colors = Colors(next)
        Icons.recolor()
        for window in NSApp.windows {
            if !Motion.isReduced, window.isVisible, let frame = window.contentView?.superview?.layer {
                let fade = CATransition()
                fade.duration = 0.25
                frame.add(fade, forKey: "theme")
            }
            // Everything already draws itself again when light turns into dark, so for a moment it does.
            let own = window.appearance
            window.appearance = NSAppearance(named: window.effectiveAppearance.isDark ? .aqua : .darkAqua)
            window.appearance = own
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: Colors

    enum Part: Int, CaseIterable {
        case accent, content, stripe, toolbar, sidebar, bar, separator, inactiveSelection, highlight, sidebarSelection, notice, warning, backdropLine, dotCrest, glow, folder
    }

    /// The colors of a palette, worked out once.
    struct Colors {
        private let light: [NSColor], dark: [NSColor]

        init(_ palette: Palette) {
            func grey(_ hex: Int) -> NSColor {
                let color = NSColor(hex: hex)
                guard let greys = palette.greys else { return color }
                return NSColor(colorSpace: .sRGB, hue: greys.hue, saturation: min(1, color.saturationComponent * greys.strength), brightness: color.brightnessComponent, alpha: 1)
            }
            func pair(_ part: Part) -> (NSColor, NSColor) {
                func mix(_ part: Part, _ light: CGFloat, _ dark: CGFloat) -> (NSColor, NSColor) {
                    let base = pair(part)
                    return (base.0.mixed(with: palette.accent.light, light), base.1.mixed(with: palette.accent.dark, dark))
                }
                return switch part {
                case .accent: (NSColor(hex: palette.accent.light), NSColor(hex: palette.accent.dark))
                case .glow: (NSColor(hex: palette.glow.light), NSColor(hex: palette.glow.dark))
                case .folder: (NSColor(hex: palette.folder), NSColor(hex: palette.folder))
                case .content: (grey(0xFDFDFE), grey(0x16171C))
                case .stripe: (grey(0xF3F3F6), grey(0x1D1E24))
                case .toolbar: (grey(0xF7F7F9), grey(0x1E1F26))
                case .sidebar: (grey(0xE6E7EC), grey(0x24252D))
                case .bar: (grey(0xF1F1F4), grey(0x1B1C22))
                case .separator: (grey(0xD4D5DC), grey(0x34353F))
                case .inactiveSelection: (grey(0xDCDDE4), grey(0x33343E))
                case .sidebarSelection: (grey(0xCFD0D9), grey(0x3A3B46))
                case .backdropLine: (grey(0x9A9CAB), grey(0x6A6D80))
                case .dotCrest: (grey(0x6E7080), grey(0xB9BBC8))
                case .highlight: mix(.sidebar, 0.18, 0.22)
                case .notice: mix(.content, 0.16, 0.22)
                case .warning: (NSColor(hex: 0xD02F22), NSColor(hex: 0xFF5D4D))
                }
            }
            let all = Part.allCases.map(pair)
            light = all.map(\.0)
            dark = all.map(\.1)
        }

        func color(_ part: Part, isDark: Bool) -> NSColor { (isDark ? dark : light)[part.rawValue] }
    }

    private static func color(_ part: Part) -> NSColor {
        NSColor(name: nil) { colors.color(part, isDark: $0.isDark) }
    }
}

extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    func mixed(with hex: Int, _ share: CGFloat) -> NSColor {
        let other = NSColor(hex: hex)
        func part(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * share }
        return NSColor(srgbRed: part(redComponent, other.redComponent), green: part(greenComponent, other.greenComponent), blue: part(blueComponent, other.blueComponent), alpha: 1)
    }
}

/// A plain colored area that follows light and dark mode.
final class ColorView: NSView {
    private let color: NSColor
    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }

    static func separator() -> ColorView {
        let line = ColorView(Theme.separator)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }
}
