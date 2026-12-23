import AppKit
import FileCore

/// The Blender page: projects in a row, and below them every material as a sphere.
final class BlenderViewController: NSViewController {
    private let browser: Browser
    private let projects = CardRow(minWidth: 190, height: 168)
    private let materials = TileGrid(minWidth: 150, height: 172)
    private let message = NSTextField(labelWithString: "")
    private var shown: [BlenderItem]?
    private var projectParts: [NSView] = [], materialParts: [NSView] = []
    /// Replaced by the demo, so checks never open Blender.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var projectTiles: [BlendTile] { projects.tiles.compactMap { $0 as? BlendTile } }
    var materialTiles: [MaterialTile] { materials.tiles.compactMap { $0 as? MaterialTile } }

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        message.textColor = .secondaryLabelColor
        let folder = NSButton.link("Show Folder", self, #selector(showFolder))
        let resources = NSTextField.heading("Resources")
        projectParts = [projects]
        materialParts = [resources, materials]
        let stack = FlippedStack(views: [NSStackView(views: [NSTextField.heading("Projects"), NSView(), folder]), message, projects, resources, materials])
        stack.setCustomSpacing(36, after: projects)
        view = NSScrollView.page(stack)
    }

    func update() {
        let items = browser.blender.items
        let found = items.compactMap { if case .project(let project) = $0 { project } else { nil } }
        let sets = items.compactMap { if case .material(let set) = $0 { set } else { nil } }
        message.stringValue = !browser.blender.isLoaded ? "Loading…" : "No projects"
        message.isHidden = !found.isEmpty
        projectParts.forEach { $0.isHidden = found.isEmpty }
        materialParts.forEach { $0.isHidden = sets.isEmpty }
        projectTiles.forEach { $0.updateAge() }
        guard items != shown else { return materialTiles.forEach { $0.loadIfArrived() } }
        shown = items
        // Unchanged tiles stay, so a sphere keeps its place when something else is saved.
        let oldProjects = projectTiles, oldSets = materialTiles
        projects.tiles = found.map { project in
            oldProjects.first { $0.project == project } ?? BlendTile(project, show: { [browser] in browser.go(to: .folder(project.url.deletingLastPathComponent()), selecting: project.url) })
        }
        materials.tiles = sets.map { set in
            oldSets.first { $0.material == set } ?? MaterialTile(set, show: { [browser] in browser.go(to: .folder(set.folder), selecting: set.color) })
        }
    }

    @objc private func showFolder() { browser.go(to: .folder(Overviews.blenderFolder)) }
}

/// A project with the picture Blender saved in it. A click opens it in Blender.
final class BlendTile: Tile {
    let project: BlendProject
    let picture = NSImageView()
    private let show: () -> Void

    init(_ project: BlendProject, show: @escaping () -> Void) {
        self.project = project
        self.show = show
        super.init(label: project.title) { BlenderViewController.open(project.url) }
        toolTip = project.url.path
        let icon = NSWorkspace.shared.icon(forFile: project.url.path)
        dragged = (project.url, icon)
        picture.image = icon
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.heightAnchor.constraint(equalToConstant: 92).isActive = true
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [picture, label(project.title, size: 13, color: .labelColor, weight: .medium),
                                        age(project.modified, after: [project.version.map { "Blender \($0)" }])])
        stack.orientation = .vertical
        stack.spacing = 3
        stack.setCustomSpacing(10, after: picture)
        for part in stack.arrangedSubviews { part.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true }
        fill(with: stack, inset: 14, fromTop: true)

        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(openFile), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Folder", action: #selector(showFolder), keyEquivalent: "").target = self
        self.menu = menu

        Task { [weak self] in
            let found = await Task.detached { BlendFile(project.url)?.picture }.value
            if let found { self?.picture.image = NSImage(cgImage: found, size: .zero) }
        }
    }
    @objc private func openFile() { _ = accessibilityPerformPress() }
    @objc private func showFolder() { show() }
}
