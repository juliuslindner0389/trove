import AppKit
import UniformTypeIdentifiers

/// The "Open With" submenu: every app that can open the files, and a question whether to keep using it.
@MainActor
final class OpenWithMenu: NSMenu, NSMenuDelegate {
    struct App: Equatable { let url: URL, name: String }
    enum Answer { case always, once, cancel }

    // Replaced by the demo, so checks never open anything or change a default app.
    static var ask: (App, [String], NSWindow?) async -> Answer = question
    static var open: ([URL], App) async throws -> Void = { files, app in
        _ = try await NSWorkspace.shared.open(files, withApplicationAt: app.url, configuration: .init())
    }
    static var makeDefault: (App, URL) async throws -> Void = { app, file in
        try await NSWorkspace.shared.setDefaultApplication(at: app.url, toOpenContentTypeOfFileAt: file)
    }

    private let files: () -> [URL]
    private let window: () -> NSWindow?

    static func item(files: @escaping () -> [URL], window: @escaping () -> NSWindow?) -> NSMenuItem {
        let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        item.submenu = OpenWithMenu(files: files, window: window)
        return item
    }

    private init(files: @escaping () -> [URL], window: @escaping () -> NSWindow?) {
        self.files = files
        self.window = window
        super.init(title: "Open With")
        delegate = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    // MARK: Apps

    private static func app(_ url: URL) -> App {
        App(url: url, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    /// Apps that open all of the files; the usual one comes first, if they share it.
    static func apps(for files: [URL]) -> (usual: App?, others: [App]) {
        guard let first = files.first else { return (nil, []) }
        // Files of one type are opened by the same apps, so each type is asked about only once.
        let samples = Dictionary(files.map { ($0.pathExtension.lowercased(), $0) }, uniquingKeysWith: { a, _ in a }).values
        let lists = samples.map { NSWorkspace.shared.urlsForApplications(toOpen: $0) }
        let shared = lists.dropFirst().reduce(Set(lists.first ?? [])) { $0.intersection($1) }
        let defaults = Set(samples.map { NSWorkspace.shared.urlForApplication(toOpen: $0) })
        let usual = defaults.count == 1 ? NSWorkspace.shared.urlForApplication(toOpen: first) : nil
        var seen = Set(usual.flatMap { Bundle(url: $0)?.bundleIdentifier }.map { [$0] } ?? [])
        let others = (lists.first ?? []).filter { url in
            guard url != usual, shared.contains(url) else { return false }
            // Some apps are on the disk more than once.
            return Bundle(url: url)?.bundleIdentifier.map { seen.insert($0).inserted } ?? true
        }
        return (usual.map(app), others.map(app).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        let files = files(), (usual, others) = Self.apps(for: files)
        func add(_ app: App, _ title: String) {
            let item = addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (files, app)
            let icon = NSWorkspace.shared.icon(forFile: app.url.path).copy() as! NSImage
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
        }
        if let usual { add(usual, "\(usual.name) (default)"); addItem(.separator()) }
        others.forEach { add($0, $0.name) }
        if !others.isEmpty { addItem(.separator()) }
        let other = addItem(withTitle: "Other…", action: #selector(chooseOther(_:)), keyEquivalent: "")
        other.target = self
        other.representedObject = files
    }

    // MARK: Choosing

    @objc private func choose(_ sender: NSMenuItem) {
        guard let (files, app) = sender.representedObject as? ([URL], App) else { return }
        Task { await Self.use(app, for: files, in: window()) }
    }

    @objc private func chooseOther(_ sender: NSMenuItem) {
        guard let files = sender.representedObject as? [URL], let window = window() else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            panel.orderOut(nil) // makes room for the question
            Task { await Self.use(Self.app(url), for: files, in: window) }
        }
    }

    static func use(_ app: App, for files: [URL], in window: NSWindow?) async {
        // Only types that do not open with this app already are worth a question. Files without an ending have no type to remember.
        let types = Dictionary(files.filter { !$0.pathExtension.isEmpty }.map { ($0.pathExtension.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
            .filter { NSWorkspace.shared.urlForApplication(toOpen: $0.value) != app.url }
        let answer = types.isEmpty ? .once : await ask(app, types.keys.sorted(), window)
        guard answer != .cancel else { return }
        do {
            if answer == .always { for file in types.values { try await makeDefault(app, file) } }
            try await open(files, app)
        } catch {
            guard let window else { return }
            _ = await NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    static func alert(_ app: App, _ types: [String]) -> NSAlert {
        let names = types.formatted(.list(type: .and))
        let alert = NSAlert()
        alert.messageText = "Always open \(names) files with \(app.name)?"
        alert.informativeText = "“Always” applies to all \(names) files on this Mac."
        alert.icon = NSWorkspace.shared.icon(forFile: app.url.path)
        for title in ["Just Once", "Always", "Cancel"] { alert.addButton(withTitle: title) }
        alert.buttons[2].keyEquivalent = "\u{1b}"
        return alert
    }

    private static func question(_ app: App, _ types: [String], _ window: NSWindow?) async -> Answer {
        guard let window else { return .cancel }
        switch await alert(app, types).beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .once
        case .alertSecondButtonReturn: return .always
        default: return .cancel
        }
    }
}
