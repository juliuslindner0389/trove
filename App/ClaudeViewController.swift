import AppKit
import FileCore

/// The Claude page: apps that can be started, the code behind them, and folders with finished files.
final class ClaudeViewController: NSViewController {
    private let browser: Browser
    private var shown: [ClaudeProject]?
    private let message = NSTextField(labelWithString: "")
    private let sections = ["Apps", "Projects", "Files"].map { (title: $0, grid: TileGrid(minWidth: 230, height: 84)) }
    private var headers: [NSTextField] = []
    var tiles: [[ProjectTile]] { sections.map { $0.grid.tiles.compactMap { $0 as? ProjectTile } } }

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        message.textColor = .secondaryLabelColor
        let stack = FlippedStack(views: [message])
        for (title, grid) in sections {
            let header = NSTextField.heading(title)
            headers.append(header)
            stack.addArrangedSubview(header)
            stack.addArrangedSubview(grid)
            stack.setCustomSpacing(32, after: grid)
        }
        view = NSScrollView.page(stack)
    }

    func update() {
        let projects = browser.projects.items
        message.stringValue = !browser.projects.isLoaded ? "Loading…" : "No projects"
        message.isHidden = !projects.isEmpty
        tiles.joined().forEach { $0.updateAge() }
        guard projects != shown else { return }
        shown = projects
        let parts = [projects.filter(\.canStart), projects.filter(\.isCode), projects.filter { !$0.isCode }]
        for (i, part) in parts.enumerated() {
            sections[i].grid.tiles = part.map { project in
                ProjectTile(project, starts: i == 0, show: { [browser] in browser.go(to: .folder(project.folder)) })
            }
            sections[i].grid.isHidden = part.isEmpty
            headers[i].isHidden = part.isEmpty
        }
    }
}

/// One project. Among the apps a click starts it, elsewhere it opens the folder.
final class ProjectTile: Tile {
    let project: ClaudeProject
    private let show: () -> Void
    /// Replaced by the demo, so checks never start anything.
    static var start: (ClaudeProject) -> Void = Starter.start

    init(_ project: ClaudeProject, starts: Bool, show: @escaping () -> Void) {
        self.project = project
        self.show = show
        super.init(label: (starts ? "Open " : "") + project.name) { if starts { Self.start(project) } else { show() } }
        toolTip = project.detail.isEmpty ? project.name : project.detail
        let picture: NSImage = if starts, let app = project.app { NSWorkspace.shared.icon(forFile: app.path) }
            else if let icon = project.icon.flatMap(NSImage.init(contentsOf:)) { icon }
            else if starts { NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)! } else { Icons.folder(project.folder.path) }
        let icon = NSImageView(image: picture)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = Theme.accent
        icon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let text = NSStackView(views: [label(project.name, size: 13, color: .labelColor, weight: .medium)])
        if !project.detail.isEmpty {
            let detail = label(project.detail, size: 11, color: .secondaryLabelColor)
            detail.lineBreakMode = .byTruncatingTail
            text.addArrangedSubview(detail)
        }
        text.addArrangedSubview(age(project.used))
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [icon, text])
        row.spacing = 12
        fill(with: row, inset: 14)

        let menu = NSMenu()
        if project.canStart { menu.addItem(withTitle: project.app == nil ? "Start in Terminal" : "Open", action: #selector(startProject), keyEquivalent: "").target = self }
        menu.addItem(withTitle: "Show Folder", action: #selector(showFolder), keyEquivalent: "").target = self
        self.menu = menu
    }
    @objc private func startProject() { Self.start(project) }
    @objc private func showFolder() { show() }
}

/// Opens finished apps, and starts the others with their own npm script in a Terminal window, where they can be watched and stopped.
@MainActor
enum Starter {
    static func start(_ project: ClaudeProject) {
        if let app = project.app {
            // Trove itself is already open.
            if app.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL { return NSApp.activate() }
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
            return
        }
        guard let command = command(for: project) else { return }
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Trove/Start")
        let name = project.name.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
        let file = folder.appendingPathComponent("\(name).command")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(command.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch { NSSound.beep() }
    }

    static func command(for project: ClaudeProject) -> String? {
        guard let script = project.script else { return nil }
        let folder = "'" + project.folder.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "#!/bin/zsh -li\ncd \(folder) && npm run \(script)\n"
    }
}
