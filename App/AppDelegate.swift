import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// The first window. It is kept when closed, so Trove is back at once.
    var main: MainWindowController?
    /// Windows opened besides it, gone once they are closed.
    private(set) var others: [MainWindowController] = []
    private var all: [MainWindowController] { [main].compactMap { $0 } + others }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--demo"), arguments.count > i + 2 {
            NSApp.setActivationPolicy(.prohibited)
            Task { await DemoSnapshots.run(root: arguments[i + 1], output: arguments[i + 2], part: arguments.count > i + 3 ? arguments[i + 3] : "looks") }
            return
        }
        #endif
        NSApp.mainMenu = makeMenu()
        // macOS can keep showing an outdated icon for an app that was rebuilt in place.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        main = MainWindowController(browser: Browser(syncSupport: .applicationSupportDirectory.appendingPathComponent("Trove")))
        // Asked for once; after that the switch in the Trove menu decides.
        if !UserDefaults.standard.bool(forKey: "askedForLogin") {
            UserDefaults.standard.set(true, forKey: "askedForLogin")
            setOpensAtLogin(true)
        }
        updater.onFind = { [weak self] release in
            self?.card.show("Trove \(release.version) is available", detail: "Update", icon: NSApp.applicationIconImage) { Task { await self?.updater.offer(release) } }
        }
        updater.start()
        downloads = DownloadWatcher(Location.downloads.folder!) { [weak self] files in if DownloadCard.isOn { self?.card.show(files) } }
        // At login Trove gets ready in the background; the Dock icon opens its window.
        if launchedAtLogin { return }
        main?.showWindow(nil)
        NSApp.activate()
        welcome()
    }

    // MARK: Colors and updates

    private let updater = Updater()

    @objc private func checkForUpdates(_ sender: Any?) { Task { await updater.check() } }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        if let palette = Palette.all.first(where: { $0.id == sender.representedObject as? String }) { Theme.choose(palette) }
    }

    /// Asks for the colors once, over the first window that is opened.
    private func welcome() {
        guard !Theme.isChosen, let window = main?.window, window.isVisible, window.attachedSheet == nil else { return }
        let sheet = NSWindow()
        sheet.styleMask = [.titled]
        sheet.preventsApplicationTerminationWhenModal = false
        sheet.contentViewController = WelcomeViewController { [weak window, weak sheet] in if let sheet { window?.endSheet(sheet) } }
        window.beginSheet(sheet)
    }

    private func themeMenu() -> NSMenuItem {
        let holder = NSMenuItem(title: "Theme", action: nil, keyEquivalent: ""), menu = NSMenu(title: "Theme")
        for palette in Palette.all {
            let item = item(palette.name, #selector(chooseTheme(_:)))
            item.representedObject = palette.id
            item.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                NSColor(hex: palette.glow.dark).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            menu.addItem(item)
        }
        holder.submenu = menu
        return holder
    }

    // MARK: Windows

    @objc private func newWindow(_ sender: Any?) { openWindow() }

    /// - Parameter visibly: the checks keep it transparent.
    func openWindow(visibly: Bool = true) {
        guard let main, let first = main.window else { return }
        if visibly { NSApp.activate() }
        // The first window waits unseen after it was closed.
        if visibly, !first.isVisible, !first.isMiniaturized, !NSApp.isHidden {
            main.browser.viewMode = .list
            main.browser.go(to: .home)
            return main.showWindow(nil)
        }
        let front = frontWindow?.window ?? first
        let next = MainWindowController(browser: Browser(sharing: main.browser), remembersFrame: false)
        guard let window = next.window else { return }
        window.setFrame(front.frame, display: false)
        window.cascadeTopLeft(from: front.cascadeTopLeft(from: .zero))
        window.alphaValue = visibly ? 1 : 0
        others.append(next)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)), name: NSWindow.willCloseNotification, object: window)
        next.showWindow(nil)
    }

    private var frontWindow: MainWindowController? {
        NSApp.orderedWindows.lazy.filter(\.isVisible).compactMap { $0.windowController as? MainWindowController }.first
    }

    /// Lets go of a closed window, but not before its files are moved or copied.
    @objc private func windowClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let closed = others.first(where: { $0.window === window }) else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        Task {
            // A message about files that failed brings the window back until it is answered.
            while closed.isBusy || closed.window?.attachedSheet != nil { try? await Task.sleep(for: .seconds(1)) }
            closed.window?.orderOut(nil)
            closed.browser.close()
            others.removeAll { $0 === closed }
        }
    }

    // MARK: Downloads

    private var downloads: DownloadWatcher?
    private(set) lazy var card = DownloadCard { [weak self] in self?.reveal($0) }

    /// Brings the window up at the file, also when it was closed or minimized.
    func reveal(_ file: URL) {
        let target = frontWindow ?? main
        target?.browser.go(to: .folder(file.deletingLastPathComponent()), selecting: file)
        target?.showWindow(nil)
        target?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func toggleDownloadCard(_ sender: Any?) { DownloadCard.isOn.toggle() }

    // MARK: Always running

    /// Closing the window leaves Trove, its index and the sync running, as in Finder.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    private func setOpensAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSLog("Open at Login: \(error)") }
    }

    @objc private func toggleOpensAtLogin(_ sender: Any?) {
        setOpensAtLogin(SMAppService.mainApp.status != .enabled)
        // Switched off in System Settings, it can only be allowed again there.
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleOpensAtLogin(_:)) { item.state = SMAppService.mainApp.status == .enabled ? .on : .off }
        if item.action == #selector(chooseTheme(_:)) { item.state = item.representedObject as? String == Theme.palette.id ? .on : .off }
        if item.action == #selector(toggleDownloadCard(_:)) { item.state = DownloadCard.isOn ? .on : .off }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        main?.browser.shared.refreshDrive()
        all.forEach { $0.refresh() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard all.contains(where: \.isBusy) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Files are still being moved or copied"
        alert.informativeText = "If you quit now, the remaining files stay where they are."
        alert.addButton(withTitle: "Keep Trove Open")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        main?.stop()
        updater.finish()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { main?.showWindow(nil); welcome() }
        return true
    }

    private func makeMenu() -> NSMenu {
        typealias W = MainWindowController
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let bar = NSMenu()
        add("Trove", to: bar, [
            item("About Trove", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))]
            + (Updater.repository == nil ? [] : [item("Check for Updates…", #selector(checkForUpdates(_:)))]) + [
            .separator(), themeMenu(),
            item("Open at Login", #selector(toggleOpensAtLogin(_:))), item("Show New Downloads", #selector(toggleDownloadCard(_:))), .separator(),
            item("Hide Trove", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
            item("Quit Trove", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("File", to: bar, [
            item("Open", #selector(FileListViewController.openSelection(_:)), "o"),
            item("Show in Finder", #selector(FileListViewController.revealInFinder(_:)), "r"), .separator(),
            item("Move to Trash", #selector(FileListViewController.moveToTrash(_:)), "\u{8}"), .separator(),
            item("Find", #selector(W.find(_:)), "f"), .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        add("Edit", to: bar, [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
            item("Copy Path", #selector(FileListViewController.copyPath(_:)), "c", [.command, .option]),
        ])
        add("View", to: bar, [
            item("List", #selector(W.showList(_:)), ""), item("List and Grid", #selector(W.showListAndMedia(_:)), ""), .separator(),
            item("Moving Background", #selector(W.toggleMotion(_:)), ""),
            item("Show Hidden Files", #selector(W.toggleHidden(_:)), ".", [.command, .shift]),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
        ])
        add("Go", to: bar, [
            item("Back", #selector(W.goBack(_:)), "["), item("Forward", #selector(W.goForward(_:)), "]"),
            item("Enclosing Folder", #selector(W.goUp(_:)), up),
            item("Open Selected Item", #selector(FileListViewController.openSelection(_:)), down), .separator(),
            item("Home", #selector(W.goHome(_:)), "1"),
            item("Recents", #selector(W.goRecents(_:)), "f", [.command, .shift]),
            item("Documents", #selector(W.goDocuments(_:)), "o", [.command, .shift]),
            item("Downloads", #selector(W.goDownloads(_:)), "l", [.command, .option]),
            item("Home Folder", #selector(W.goHomeFolder(_:)), "h", [.command, .shift]),
            item("Computer", #selector(W.goComputer(_:)), "c", [.command, .shift]), .separator(),
            item("Go to Folder…", #selector(W.goToFolder(_:)), "g", [.command, .shift]),
        ])
        NSApp.windowsMenu = add("Window", to: bar, [
            item("New Trove Window", #selector(newWindow(_:)), "n"), .separator(),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        return bar
    }

    @discardableResult
    private func add(_ title: String, to bar: NSMenu, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        bar.addItem(holder)
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
