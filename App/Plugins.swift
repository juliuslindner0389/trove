import AppKit
import FileCore

/// An app that gets a card in the sidebar, and maybe a page of its own.
struct Plugin: Equatable {
    let id: String
    let name: String
    let summary: String
    let bundleIdentifier: String
    /// Where its files usually are, inside the home folder. Empty when it needs no folder.
    var usualFolders: [String] = []
    /// Its page; without one the card opens the folder.
    var page: Location?
    /// Its folder can be kept the same on a network drive.
    var canSync = false

    var folder: URL { Plugins.folder(id) }
    var location: Location { page ?? .folder(folder) }

    @MainActor var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) }
    /// The icon of the installed app, or a plain symbol when it is missing.
    @MainActor var logo: NSImage {
        app.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)!
    }
}

/// Which plugins are installed, and their settings.
/// To add one, describe it in `all`. If it has a page, add that to `Location` and `ContentViewController` too.
enum Plugins {
    static let all = [
        Plugin(id: "blender", name: "Blender", summary: "Projects and materials", bundleIdentifier: "org.blenderfoundation.blender",
               usualFolders: ["Documents/Blender"], page: .blender, canSync: true),
        Plugin(id: "ableton", name: "Ableton", summary: "Songs by genre", bundleIdentifier: "com.ableton.live",
               usualFolders: ["Documents/Ableton", "Music/Ableton"], page: .ableton),
        Plugin(id: "splice", name: "Splice", summary: "Samples by genre", bundleIdentifier: "com.splice.Splice",
               usualFolders: ["Splice/sounds/packs"], page: .splice),
        Plugin(id: "word", name: "Word", summary: "Documents and their files", bundleIdentifier: "com.microsoft.Word", usualFolders: ["Documents/Word"], page: .office(.word)),
        Plugin(id: "powerpoint", name: "PowerPoint", summary: "Presentations and their files", bundleIdentifier: "com.microsoft.Powerpoint",
               usualFolders: ["Documents/PowerPoint"], page: .office(.powerpoint)),
        Plugin(id: "excel", name: "Excel", summary: "Spreadsheets and their files", bundleIdentifier: "com.microsoft.Excel", usualFolders: ["Documents/Excel"], page: .office(.excel)),
        Plugin(id: "claude", name: "Claude", summary: "Projects and apps", bundleIdentifier: "com.anthropic.claudefordesktop", page: .claude),
    ]

    static let changed = Notification.Name("PluginsChanged")
    /// The demo uses settings of its own.
    nonisolated(unsafe) static var settings = UserDefaults.standard
    private static func tellOthers() { NotificationCenter.default.post(name: changed, object: nil) }

    /// None at first; everyone installs their own.
    @MainActor static var installed: [Plugin] {
        let ids = settings.stringArray(forKey: "plugins") ?? []
        return all.filter { ids.contains($0.id) }
    }
    @MainActor static func isInstalled(_ id: String) -> Bool { installed.contains { $0.id == id } }

    /// Only the card and its page come and go. The files stay where they are.
    @MainActor static func setInstalled(_ id: String, _ on: Bool) {
        settings.set(installed.map(\.id).filter { $0 != id } + (on ? [id] : []), forKey: "plugins")
        tellOthers()
    }

    // MARK: Folders

    private static func usual(_ id: String) -> [URL] {
        (all.first { $0.id == id }?.usualFolders ?? []).map { URL(fileURLWithPath: NSHomeDirectory() + "/" + $0, isDirectory: true) }
    }
    /// The chosen folder, or a usual one that exists.
    static func knownFolder(_ id: String) -> URL? {
        if let path = settings.string(forKey: "pluginFolder." + id) { return URL(fileURLWithPath: path, isDirectory: true) }
        return usual(id).first { FileManager.default.fileExists(atPath: $0.path) }
    }
    /// Whether the user has said where its files are.
    static func hasChosenFolder(_ id: String) -> Bool {
        settings.string(forKey: "pluginFolder." + id).map { FileManager.default.fileExists(atPath: $0) } ?? false
    }
    static func folder(_ id: String) -> URL { knownFolder(id) ?? usual(id).first ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    static func setFolder(_ id: String, _ folder: URL) {
        settings.set(folder.standardizedFileURL.path, forKey: "pluginFolder." + id)
        tellOthers()
    }

    // MARK: Sync

    /// The share the folder is kept the same on.
    static var syncDrive: String? {
        get { settings.string(forKey: "syncDrive") }
        set { settings.set(newValue, forKey: "syncDrive"); tellOthers() }
    }
}

/// The little pane behind the Plugins button.
final class PluginsViewController: NSViewController {
    private let list = NSStackView()
    private let window: () -> NSWindow?
    private let show: (URL) -> Void

    init(window: @escaping () -> NSWindow?, show: @escaping (URL) -> Void) {
        self.window = window
        self.show = show
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: Plugins.changed, object: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 14
        list.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        list.widthAnchor.constraint(equalToConstant: 320).isActive = true
        view = list
        update()
    }

    @objc private func update() {
        guard isViewLoaded else { return }
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let title = NSTextField(labelWithString: "Plugins")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        list.addArrangedSubview(title)
        for plugin in Plugins.all {
            let row = row(plugin)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
        }
        preferredContentSize = list.fittingSize
    }

    private func row(_ plugin: Plugin) -> NSView {
        let isInstalled = Plugins.isInstalled(plugin.id)
        let logo = NSImageView(image: plugin.logo)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.contentTintColor = Theme.accent
        logo.widthAnchor.constraint(equalToConstant: 32).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let name = NSTextField(labelWithString: plugin.name)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        let summary = NSTextField(labelWithString: plugin.app == nil ? "App not found" : plugin.summary)
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [name, summary])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setHuggingPriority(.init(1), for: .horizontal)

        let button = NSButton(title: isInstalled ? "Uninstall" : "Install", target: self, action: #selector(toggle(_:)))
        button.identifier = .init(plugin.id)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        if !isInstalled { button.contentTintColor = Theme.accent }
        button.setAccessibilityLabel("\(button.title) \(plugin.name)")
        var parts: [NSView] = [logo, text]
        if isInstalled, !plugin.usualFolders.isEmpty {
            let more = NSButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "\(plugin.name) settings")!, target: self, action: #selector(openMenu(_:)))
            more.isBordered = false
            more.contentTintColor = .secondaryLabelColor
            more.identifier = .init(plugin.id)
            more.toolTip = "Settings"
            parts.append(more)
        }
        let row = NSStackView(views: parts + [button])
        row.spacing = 10
        return row
    }

    // MARK: Actions

    @objc private func toggle(_ sender: NSButton) {
        guard let plugin = Plugins.all.first(where: { $0.id == sender.identifier?.rawValue }) else { return }
        if Plugins.isInstalled(plugin.id) { return Plugins.setInstalled(plugin.id, false) }
        // The first time, everyone says where their files are, or makes a folder for them.
        if plugin.usualFolders.isEmpty || Plugins.hasChosenFolder(plugin.id) { return Plugins.setInstalled(plugin.id, true) }
        chooseFolder(plugin) { Plugins.setInstalled(plugin.id, true) }
    }

    private func chooseFolder(_ plugin: Plugin, then done: @escaping () -> Void = {}) {
        guard let window = window() else { return }
        Self.ask(plugin, window) { folder in
            guard let folder else { return }
            Plugins.setFolder(plugin.id, folder)
            done()
        }
    }

    /// Replaced by the demo, so checks never open a panel.
    static var ask: (Plugin, NSWindow, @escaping (URL?) -> Void) -> Void = { plugin, window, answer in
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = Plugins.knownFolder(plugin.id) ?? Location.documents.folder
        panel.prompt = "Choose"
        panel.message = "Choose or create the folder for \(plugin.name)"
        panel.beginSheetModal(for: window) { answer($0 == .OK ? panel.url : nil) }
    }

    func menu(for plugin: Plugin) -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [("Show Folder", #selector(showFolder(_:))), ("Change Folder…", #selector(changeFolder(_:)))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = plugin.id
        }
        if plugin.canSync {
            let sync = NSMenu(), current = Plugins.syncDrive
            for name in [nil] + Set(NetworkDrive.shares() + [current].compactMap { $0 }).sorted().map(Optional.some) {
                let item = sync.addItem(withTitle: name ?? "Off", action: #selector(chooseDrive(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                item.state = name == current ? .on : .off
            }
            menu.addItem(withTitle: "Sync With", action: nil, keyEquivalent: "").submenu = sync
        }
        return menu
    }

    @objc private func openMenu(_ sender: NSButton) {
        guard let plugin = Plugins.all.first(where: { $0.id == sender.identifier?.rawValue }) else { return }
        menu(for: plugin).popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }
    @objc private func showFolder(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { show(Plugins.folder(id)) } }
    @objc private func changeFolder(_ sender: NSMenuItem) {
        if let plugin = Plugins.all.first(where: { $0.id == sender.representedObject as? String }) { chooseFolder(plugin) }
    }

    @objc private func chooseDrive(_ sender: NSMenuItem) {
        guard let drive = sender.representedObject as? String else { return Plugins.syncDrive = nil }
        guard drive != Plugins.syncDrive, let window = window(), let plugin = Plugins.all.first(where: \.canSync) else { return }
        let alert = NSAlert()
        alert.messageText = "Sync “\(plugin.folder.lastPathComponent)” with \(drive)?"
        alert.informativeText = "Files are copied in both directions."
        alert.addButton(withTitle: "Sync")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Plugins.syncDrive = drive } }
    }
}
