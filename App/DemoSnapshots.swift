#if DEBUG
import AppKit
import FileCore

/// Draws the window with made-up files into PNGs, to check the design without any private files.
/// Usage: Trove --demo <folder of demo files> <output folder> <looks|files|media|sync|splice>
@MainActor
enum DemoSnapshots {
    static func run(root: String, output: String, part: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let suite = "local.Trove.demo." + part
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        // The real plugin folders are only read.
        for plugin in Plugins.all { defaults.set(UserDefaults.standard.string(forKey: "pluginFolder." + plugin.id), forKey: "pluginFolder." + plugin.id) }
        Plugins.settings = defaults
        let nothing = Plugins.installed.isEmpty
        print(nothing ? "ok  " : "FAIL", "no plugins at first")
        defaults.set(part == "office" ? [] : ["blender", "ableton", "splice", "claude"], forKey: "plugins")
        Theme.choose(Palette.all[0], saving: false)
        Overviews.songCache = nil
        defaults.set([root + "/Projects", root + "/Photos", root + "/Gone"], forKey: "homeFolders")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: root + "/Documents")) ?? []).sorted()
        // Two demo folders stand in for the Mac and the network drive.
        let syncBase = root + "/Sync-" + UUID().uuidString, plug = syncBase + "/scenes", drive = syncBase + "/drive"
        for folder in [plug + "/materials", drive + "/scenes"] { try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try? Data("m".utf8).write(to: URL(fileURLWithPath: plug + "/materials/wood.txt"))
        try? Data("s".utf8).write(to: URL(fileURLWithPath: drive + "/scenes/robot.blend"))
        let sync = SyncController(folder: URL(fileURLWithPath: plug), driveName: "DemoDrive", support: URL(fileURLWithPath: syncBase + "/support"),
                                  mountPoint: { FileManager.default.fileExists(atPath: drive) ? drive : nil })
        var recentFiles = files.compactMap { FileItem(url: URL(fileURLWithPath: root + "/Documents/" + $0)) }
        if part == "splice", let song = SampleLibrary.load(packs: SampleStore.packs, accounts: nil).max(by: { $0.added < $1.added }) { recentFiles.insert(contentsOf: [FileItem(url: song.url)].compactMap { $0 }, at: 0) }
        let browser = Browser(root: root, snapshotURL: nil, defaults: defaults, demoRecents: recentFiles, sync: sync)
        browser.isShown = true // its window never really is
        GoogleDrive.demoFolders = [root + "/Projects"]
        // Demo deletions go to a demo folder, not to the real Trash.
        let bin = URL(fileURLWithPath: root + "/Bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        browser.actions.transfer = FileTransfer { url in
            let target = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        BackdropView.drawsStill = true
        let controller = MainWindowController(browser: browser, remembersFrame: false)
        let window = controller.window!
        browser.places.add([URL(fileURLWithPath: root + "/Projects")], to: .favorites)
        controller.sidebar.reload()
        for card in Plugins.installed {
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: card.bundleIdentifier)
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: card.folder.path, isDirectory: &isFolder) && isFolder.boolValue
            print(app != nil && exists ? "ok  " : "FAIL", "card \(card.name): folder \(exists), logo from \(app?.lastPathComponent ?? "nowhere")")
        }
        if part != "looks" {
            switch part {
            case "files": await checkFileActions(controller, browser, root: root, output: output)
            case "pages": await checkPages(controller, browser, output: output)
            case "plugins": await checkPlugins(controller, browser, output: output)
            case "office": await checkOffice(controller, browser, root: root, output: output)
            case "splice": await checkSplice(controller, browser, root: root, output: output)
            case "media": await checkMedia(controller, browser, root: root, output: output)
            default: await checkSyncAndAudio(controller, browser, sync, plug: plug, drive: drive, output: output)
            }
            defaults.removePersistentDomain(forName: suite)
            exit(0)
        }
        // A click on the Tags title opens and closes the list of colors.
        let side = lists(in: controller.sidebar.view).last!
        window.layoutIfNeeded()
        let closed = side.numberOfRows
        for expected in [closed + 7, closed, closed + 7] {
            let area = side.rect(ofRow: 7), point = side.convert(NSPoint(x: area.minX + 40, y: area.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            side.mouseDown(with: event(.leftMouseDown))
            try? await Task.sleep(for: .milliseconds(200))
            print(side.numberOfRows == expected ? "ok  " : "FAIL", "tags click: \(side.numberOfRows) rows")
        }
        // The highlight ends up on the current place, also on a card, and folders open with a short animation.
        let bar = controller.sidebar
        func settled(_ name: String) async {
            for _ in 0..<60 where controller.content.frozen != nil || !bar.highlight.isShown { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(350))
            let good = bar.highlightTarget != nil && bar.highlight.frame == bar.highlightTarget && controller.content.frozen == nil
            print(good ? "ok  " : "FAIL", "highlight on \(name)", bar.highlight.frame, bar.highlightTarget ?? NSRect.zero, controller.content.frozen == nil)
        }
        let parent = URL(fileURLWithPath: "/a/b", isDirectory: true), child = parent.appendingPathComponent("c")
        let directions = [Motion.direction(from: .folder(parent), to: .folder(child)), Motion.direction(from: .folder(child), to: .folder(parent)), Motion.direction(from: .home, to: .folder(child))]
        print(directions == [.into, .outOf, .across] ? "ok  " : "FAIL", "directions", directions)
        let homeBefore = browser.location
        // While moving around, the app should never be held up for long.
        var longest = 0.0, last = CACurrentMediaTime()
        let pulse = Timer(timeInterval: 0.002, repeats: true) { _ in let now = CACurrentMediaTime(); longest = max(longest, now - last); last = now }
        RunLoop.main.add(pulse, forMode: .common)
        for place in [Location.home, .folder(SampleStore.packs), .folder(SampleStore.packs.deletingLastPathComponent()), .splice, .ableton, .claude, .blender, .recents, .home] {
            longest = 0; last = CACurrentMediaTime()
            browser.go(to: place)
            try? await Task.sleep(for: .milliseconds(450))
            print(longest < 0.15 ? "ok  " : "FAIL", "longest wait going to \(place.title): \(Int(longest * 1000)) ms")
        }
        pulse.invalidate()
        browser.go(to: .home); await settled("Home")
        browser.go(to: .recents)
        try? await Task.sleep(for: .milliseconds(90))
        print(Motion.isReduced || bar.highlight.layer?.animationKeys()?.isEmpty == false ? "ok  " : "FAIL", "highlight is on its way", bar.highlight.layer?.presentation()?.frame ?? NSRect.zero, bar.highlight.layer?.animationKeys() ?? [])
        await settled("Recents")
        browser.showsAllTags = false; bar.reload(); window.layoutIfNeeded() // keeps the cards in view
        // Favorites and app cards can be dragged into another order, but not out of their part.
        let list = lists(in: bar.view).last!
        func move(_ part: String, _ from: Int, over to: Int, y: CGFloat? = nil, keep: Bool = true) async {
            let first = part == "apps" ? list.numberOfRows - 1 - Plugins.installed.count : 1
            let drag = DemoDrag([], .move, window)
            drag.draggingPasteboard.clearContents()
            drag.draggingPasteboard.writeObjects([bar.tableView(list, pasteboardWriterForRow: first + from)!])
            let spot = list.rect(ofRow: first + to)
            drag.draggingLocation = list.convert(NSPoint(x: spot.midX, y: y ?? spot.midY), to: nil)
            bar.lift(first + from)
            _ = bar.tableView(list, validateDrop: drag, proposedRow: 0, proposedDropOperation: .on)
            try? await Task.sleep(for: .milliseconds(300))
            bar.drop(keep: keep)
            window.layoutIfNeeded()
        }
        let apps = bar.order(of: "apps"), favorites = bar.order(of: "favorites")
        await move("apps", 3, over: 0)
        let movedApps = bar.order(of: "apps")
        await move("favorites", 3, over: 1); await move("favorites", 0, over: 0, y: 9999)
        let movedFavorites = bar.order(of: "favorites")
        await save(window, "\(output)/order-dark.png")
        bar.reload()
        print(movedApps == [apps[3], apps[0], apps[1], apps[2]] && bar.order(of: "apps") == movedApps ? "ok  " : "FAIL", "app cards keep their new order", movedApps)
        print(movedFavorites == [favorites[3], favorites[1], favorites[2], favorites[4], favorites[0]] && bar.order(of: "favorites") == movedFavorites ? "ok  " : "FAIL", "favorites keep theirs, below stays inside", movedFavorites)
        print(list.selectedRow >= 0 && bar.highlight.target == bar.highlightTarget ? "ok  " : "FAIL", "the highlight moved along")
        await move("apps", 0, over: 2, keep: false)
        print(bar.order(of: "apps") == movedApps ? "ok  " : "FAIL", "a cancelled move changes nothing")
        print(bar.tableView(list, pasteboardWriterForRow: 0) == nil ? "ok  " : "FAIL", "titles stay put")
        browser.go(to: Plugins.all[1].location); try? await Task.sleep(for: .milliseconds(600))
        print(bar.highlightedCard == "Ableton" && !bar.highlight.isShown && bar.highlightTarget == nil ? "ok  " : "FAIL", "only the card is highlighted", bar.highlightedCard ?? "-")
        await save(window, "\(output)/card-dark.png")
        let clock = ContinuousClock()
        let whole = clock.measure { controller.content.update(reset: false) }
        print(whole < .milliseconds(60) ? "ok  " : "FAIL", "updating the page takes", whole)
        print("freezing the old view took", clock.measure { Motion.freeze(controller.content.list.view)?.removeFromSuperview() })
        browser.go(to: .home); await settled("Home again")
        print(bar.highlightedCard == nil ? "ok  " : "FAIL", "the card is dark again")
        browser.go(to: homeBefore)
        try? await Task.sleep(for: .milliseconds(400))
        // The dots of the closed section work as buttons, and a click really reaches them.
        browser.showsAllTags = false; controller.sidebar.reload()
        window.layoutIfNeeded()
        let dots = tagDots(in: controller.sidebar.view)
        for dot in dots {
            let center = dot.convert(NSPoint(x: dot.bounds.midX, y: dot.bounds.midY), to: nil)
            let hit = window.contentView!.superview!.hitTest(center)
            dot.performClick(nil)
            for _ in 0..<40 where !dot.isCurrent { try? await Task.sleep(for: .milliseconds(50)) }
            print(hit === dot && browser.location == .tag(dot.tag) && dot.isCurrent && dots.filter(\.isCurrent).count == 1 ? "ok  " : "FAIL", "tag dot opens", browser.location.title, "hit", hit === dot, "place", browser.location == .tag(dot.tag), "ring", dot.isCurrent, "rings", dots.filter(\.isCurrent).count)
        }
        print(dots.count == 4 ? "ok  " : "FAIL", "four dots")
        await save(window, "\(output)/dots-dark.png")
        browser.showsAllTags = true; controller.sidebar.reload()
        for dark in [true, false] {
            if !dark { browser.showsAllTags = false; controller.sidebar.reload() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let suffix = dark ? "dark" : "light"
            browser.go(to: .home); await save(window, "\(output)/home-\(suffix).png")
            browser.go(to: .folder(URL(fileURLWithPath: root + "/Documents"))); await save(window, "\(output)/folder-\(suffix).png")
            browser.search("report"); await save(window, "\(output)/search-\(suffix).png")
            browser.go(to: .tag(6)); await save(window, "\(output)/tag-\(suffix).png")
            browser.go(to: .recents); await save(window, "\(output)/recents-\(suffix).png")
        }
        // Sideways scrolling must not be needed at any of these widths.
        for width in [960.0, 1300, 860, 960] {
            window.setContentSize(NSSize(width: width, height: 600))
            for (name, location) in [("recents", Location.recents), ("folder", .folder(URL(fileURLWithPath: root + "/Many"))), ("home", .home)] {
                browser.go(to: location)
                try? await Task.sleep(for: .milliseconds(250))
                window.layoutIfNeeded()
                guard name != "home", let table = lists(in: window.contentView!).last, let clip = table.enclosingScrollView?.contentView else { continue }
                print("width \(Int(width)) \(name): table \(Int(table.frame.width)), visible \(Int(clip.bounds.width))", table.frame.width <= clip.bounds.width + 0.5 ? "ok" : "SCROLLS")
            }
        }
        browser.go(to: .folder(URL(fileURLWithPath: root + "/Documents")))
        window.appearance = NSAppearance(named: .darkAqua)
        let path = controller.pathField
        path.beginEditing()
        await save(window, "\(output)/path-dark.png")
        let panel = path.demoType(root + "/P")
        try? await Task.sleep(for: .milliseconds(400))
        print("down:", (path.demoCommand(#selector(NSResponder.moveDown(_:))) as NSString).lastPathComponent)
        await save(panel, "\(output)/suggestions-dark.png")
        print("tab ends with slash:", path.demoCommand(#selector(NSResponder.insertTab(_:))).hasSuffix("Photos/"))
        _ = path.demoType("photos")
        try? await Task.sleep(for: .milliseconds(600))
        _ = path.demoType("website")
        _ = path.demoCommand(#selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(600))
        print(browser.location.title == "Website" && !path.isEditing ? "ok  " : "FAIL", "Return opens what was typed last:", browser.location.title)
        path.beginEditing(); _ = path.demoType("/nope/nothing")
        _ = path.demoCommand(#selector(NSResponder.insertNewline(_:)))
        print("wrong path keeps editing:", path.isEditing, browser.location.title)
        _ = path.demoCommand(#selector(NSResponder.cancelOperation(_:)))
        print("after escape editing:", path.isEditing)
        browser.go(to: .home)
        window.setContentSize(NSSize(width: 640, height: 480)); await save(window, "\(output)/home-small.png")
        browser.places.add([URL(fileURLWithPath: root + "/Documents")], to: .home)
        browser.places.remove(URL(fileURLWithPath: root + "/Gone"), from: .home)
        print("folders after add and remove:", browser.places.folders(in: .home).map { ($0 as NSString).lastPathComponent })
        defaults.removePersistentDomain(forName: suite)
        exit(0)
    }

    private static func checkSyncAndAudio(_ controller: MainWindowController, _ browser: Browser, _ sync: SyncController, plug: String, drive: String, output: String) async {
        let files = FileManager.default, window = controller.window!, list = controller.content.list
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        func wait(_ limit: Double = 8, _ done: () -> Bool) async -> Bool {
            let start = Date()
            while !done(), Date().timeIntervalSince(start) < limit { try? await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        check("sync merged both folders", await wait { files.fileExists(atPath: plug + "/robot.blend") && files.fileExists(atPath: drive + "/scenes/materials/wood.txt") })
        browser.go(to: .folder(URL(fileURLWithPath: plug)))
        try? Data("new".utf8).write(to: URL(fileURLWithPath: plug + "/materials/new.txt"))
        check("a change further down is uploaded by itself", await wait { files.fileExists(atPath: drive + "/scenes/materials/new.txt") })
        try? files.removeItem(atPath: plug + "/materials/wood.txt")
        let waits = await wait { sync.goneCount == 1 && sync.summary == "1 deletion to review" }
        check("a deletion waits for an answer: \(sync.summary)", waits && files.fileExists(atPath: drive + "/scenes/materials/wood.txt"))
        window.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(300))
        check("sync bar shows in the synced folder", !controller.content.syncBar.isHidden)
        await save(window, "\(output)/sync-dark.png")
        sync.decide(.bringBack, for: sync.report.goneHere)
        check("brought back", await wait { files.fileExists(atPath: plug + "/materials/wood.txt") && sync.goneCount == 0 })
        try? files.moveItem(atPath: drive, toPath: drive + "-off")
        sync.syncNow()
        check("drive gone: \(sync.summary)", await wait { sync.state == .notConnected } && files.fileExists(atPath: plug + "/robot.blend"))
        try? files.moveItem(atPath: drive + "-off", toPath: drive)
        sync.syncNow()
        check("drive back", await wait { if case .done = sync.state { true } else { false } })
        chflags(plug + "/robot.blend", UInt32(UF_IMMUTABLE))
        try? Data("newer".utf8).write(to: URL(fileURLWithPath: drive + "/scenes/robot.blend"))
        sync.syncNow()
        check("a locked file is reported", await wait { sync.report.failures.count == 1 })
        chflags(plug + "/robot.blend", 0)
        sync.syncNow()
        check("Sync Now tries it again", await wait { files.contents(atPath: plug + "/robot.blend") == Data("newer".utf8) && sync.report.failures.isEmpty })

        // Two seconds of a quiet tone, played without sound.
        var wave = Data("RIFF".utf8)
        func add<T>(_ value: T) { withUnsafeBytes(of: value) { wave.append(contentsOf: $0) } }
        let count = 16000
        add(UInt32(36 + count * 2)); wave.append(Data("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(8000)); add(UInt32(16000)); add(UInt16(2)); add(UInt16(16))
        wave.append(Data("data".utf8)); add(UInt32(count * 2))
        for i in 0..<count { add(Int16(sin(Double(i) * 0.3) * 1000)) }
        let song = URL(fileURLWithPath: plug + "/song.wav"), audio = AudioPlayer.shared
        try? wave.write(to: song)
        audio.player.isMuted = true
        try? await Task.sleep(for: .milliseconds(500))
        audio.toggle(song)
        check("audio plays: \(audio.summary ?? "")", await wait(3) { audio.player.currentTime().seconds > 0.3 })
        await save(window, "\(output)/audio-dark.png")
        audio.toggle(song); check("pauses", !audio.isPlaying && audio.url == song)
        audio.toggle(song); check("stops at the end", await wait(4) { audio.url == nil })
        audio.toggle(song); browser.go(to: .recents); check("leaving the folder stops it", audio.url == nil)
        _ = list

        // After an update the notes still have their old name, and a deletion must not look like a new file on the drive.
        sync.stop(); try? await Task.sleep(for: .milliseconds(500))
        let folder = URL(fileURLWithPath: plug), support = folder.deletingLastPathComponent().appendingPathComponent("support"), notes = support.path + "/Sync/"
        try? files.moveItem(atPath: notes + FolderSync.stateName(folder, drive: "DemoDrive"), toPath: notes + "DemoDrive-scenes.json")
        try? files.removeItem(atPath: plug + "/materials/new.txt")
        let next = SyncController(folder: folder, driveName: "DemoDrive", support: support, mountPoint: { drive })
        next.syncNow()
        check("old notes are taken over", await wait { next.goneCount == 1 } && files.fileExists(atPath: notes + FolderSync.stateName(folder, drive: "DemoDrive")) && !files.fileExists(atPath: notes + "DemoDrive-scenes.json"))
        try? Data("late".utf8).write(to: URL(fileURLWithPath: plug + "/late.txt"))
        next.syncNow(); next.stop(); try? await Task.sleep(for: .seconds(1))
        check("turned off, a running sync stops too", !files.fileExists(atPath: drive + "/scenes/late.txt"))
    }

    /// The mode with pictures and videos in a grid below the list.
    private static func checkMedia(_ controller: MainWindowController, _ browser: Browser, root: String, output: String) async {
        let base = root + "/Media-" + UUID().uuidString, files = FileManager.default
        try? files.createDirectory(atPath: base + "/Footage", withIntermediateDirectories: true)
        try? files.createDirectory(atPath: base + "/Only", withIntermediateDirectories: true)
        func picture(_ path: String, _ width: Int, _ height: Int, _ hue: CGFloat) {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSGradient(starting: NSColor(hue: hue, saturation: 0.7, brightness: 0.9, alpha: 1), ending: NSColor(hue: hue + 0.12, saturation: 0.8, brightness: 0.35, alpha: 1))!
                .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 60)
            NSGraphicsContext.restoreGraphicsState()
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        for (i, name) in ["beach", "city", "forest", "harbour", "mountains", "portrait", "sunset"].enumerated() {
            picture("\(base)/\(name).png", name == "portrait" ? 400 : 800, 600, CGFloat(i) * 0.12)
        }
        for name in ["notes.txt", "script.ts", "song.mp3", "clip.mov"] { try? Data("x".utf8).write(to: URL(fileURLWithPath: "\(base)/\(name)")) }
        picture(base + "/Only/one.png", 300, 300, 0.5)

        let window = controller.window!, list = controller.content.list, grid = list.grid
        func pause(_ time: Int = 500) async { try? await Task.sleep(for: .milliseconds(time)); window.layoutIfNeeded() }
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        func names() -> [String] { ((try? files.contentsOfDirectory(atPath: base)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 960, height: 600))
        browser.go(to: .folder(URL(fileURLWithPath: base, isDirectory: true))); await pause()
        let table = lists(in: window.contentView!).last!
        for _ in 0..<50 where table.numberOfRows == 0 { await pause(100) }
        check("list mode shows all \(table.numberOfRows)", table.numberOfRows == 13 && grid.scroll.isHidden)
        let extra = ["a.zip", "b.app.txt", "deck.pptx", "font.otf", "paper.pdf", "sheet.xlsx", "table.csv", "letter.docx", "page.html"]
        for name in extra { try? Data("x".utf8).write(to: URL(fileURLWithPath: "\(base)/\(name)")) }
        await pause()
        for ascending in [true, false] {
            table.sortDescriptors = [NSSortDescriptor(key: "kind", ascending: ascending)]; await pause(200)
            let order = (0..<table.numberOfRows).compactMap { (list.tableView(table, pasteboardWriterForRow: $0) as? NSURL)?.lastPathComponent }
            print("by kind:", order.joined(separator: " "))
            let groups = order.compactMap { FileItem(url: URL(fileURLWithPath: base + "/" + $0))?.group.rawValue }.drop { $0 == 0 }
            check("kind order, folders first", order.first == "Footage" && Array(groups) == groups.sorted { ascending ? $0 < $1 : $0 > $1 })
            if ascending { await save(window, "\(output)/kind-dark.png") }
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        for name in extra { try? files.removeItem(atPath: "\(base)/\(name)") }
        await pause()
        browser.viewMode = .listAndMedia; await pause(1200)
        check("list without media: \(table.numberOfRows), grid: \(grid.items.count)", table.numberOfRows == 5 && grid.items.count == 8)
        check("both halves visible: \(Int(table.enclosingScrollView!.frame.height)) + \(Int(grid.scroll.frame.height))",
              table.enclosingScrollView!.frame.height > 99 && grid.scroll.frame.height > 99)
        check("only previews in the grid", grid.items.allSatisfy { [.images, .movies].contains($0.group) } && !grid.items.contains { $0.url.pathExtension == "ts" })
        list.focus(selectingFirst: true)
        check("list selection", list.selection.count == 1)
        await save(window, "\(output)/media-dark.png")

        grid.view.item(at: 0)?.view.toolTip = "kept"
        picture(base + "/added.png", 500, 500, 0.9)
        for _ in 0..<50 where grid.items.count != 9 { await pause(100) }
        check("new picture appears in the grid", grid.items.count == 9)
        check("and the others are left alone", grid.view.item(at: 1)?.view.toolTip == "kept")
        try? files.removeItem(atPath: base + "/added.png"); await pause()

        browser.gridKinds = [.audio]; await pause()
        check("only audio in the grid: \(grid.items.map(\.name)), list \(table.numberOfRows)", grid.items.map(\.name) == ["song.mp3"] && table.numberOfRows == 12)
        browser.gridKinds = Set(GridKind.allCases); await pause()
        check("all kinds: grid \(grid.items.count), list \(table.numberOfRows)", grid.items.count == 11 && table.numberOfRows == 2)
        let line = grid.scroll.subviews.first { $0 is ColorView }!
        check("divider line at the top of the grid: \(line.frame)", line.frame.height == 1 && line.frame.width == grid.scroll.frame.width && !line.isHidden)
        await save(window, "\(output)/kinds-dark.png")
        browser.gridKinds = [.pictures, .videos]; await pause()
        // A recent file keeps its date when it is edited.
        let edited = URL(fileURLWithPath: base + "/edited.png"), opened = Date(), tile = CGSize(width: 108, height: 72)
        picture(edited.path, 300, 200, 0.1)
        let old = FileItem(url: edited, date: opened)!, preview = await Thumbnails.make(old, size: tile)
        picture(edited.path, 600, 500, 0.6)
        let new = FileItem(url: edited, date: opened)!
        check("an edited file gets a new preview", preview != nil && Thumbnails.ready(old, size: tile) != nil && Thumbnails.ready(new, size: tile) == nil)
        try? files.removeItem(at: edited); await pause()

        // Open With: which apps, what is asked, and what happens then. Nothing is really opened or changed.
        let picture = grid.items.first { $0.url.pathExtension == "png" }!.url
        let apps = OpenWithMenu.apps(for: [picture])
        check("apps for a picture: \(apps.usual?.name ?? "-"), \(apps.others.prefix(4).map(\.name)) of \(apps.others.count)", apps.usual != nil && !apps.others.isEmpty && !apps.others.contains(apps.usual!))
        let entry = grid.view.menu!.items[1]
        grid.select([picture])
        (entry.submenu as? OpenWithMenu)?.menuNeedsUpdate(entry.submenu!)
        check("Open With menu: \(entry.submenu!.items.count) entries", entry.title == "Open With" && entry.submenu!.items.first!.title.hasSuffix("(default)") && entry.submenu!.items.last!.title == "Other…")
        let sheet = OpenWithMenu.alert(apps.others[0], ["PNG"])
        check("question: \(sheet.messageText)", sheet.messageText == "Always open PNG files with \(apps.others[0].name)?" && sheet.buttons.map(\.title) == ["Just Once", "Always", "Cancel"])
        var events: [String] = [], answer = OpenWithMenu.Answer.once
        OpenWithMenu.ask = { _, types, _ in events.append("ask " + types.joined()); return answer }
        OpenWithMenu.open = { files, app in events.append("open \(files.count) \(app.name)") }
        OpenWithMenu.makeDefault = { app, _ in events.append("default " + app.name) }
        let other = apps.others[0]
        for (next, expected) in [(OpenWithMenu.Answer.once, ["ask PNG", "open 1 \(other.name)"]), (.always, ["ask PNG", "default \(other.name)", "open 1 \(other.name)"]), (.cancel, ["ask PNG"])] {
            events = []; answer = next
            await OpenWithMenu.use(other, for: [picture], in: window)
            check("\(next): \(events)", events == expected)
        }
        events = []
        await OpenWithMenu.use(apps.usual!, for: [picture], in: window)
        check("no question for the default app: \(events)", events == ["open 1 \(apps.usual!.name)"])
        grid.select([])

        // The close button leaves the app running, and the Dock icon brings the same window back. Invisible, so nothing flashes on screen.
        if let delegate = NSApp.delegate as? AppDelegate {
            window.alphaValue = 0
            delegate.main = controller
            window.orderFront(nil); window.performClose(nil); await pause(600)
            let closed = !window.isVisible
            _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false); await pause()
            check("closing keeps Trove running and the Dock reopens it", closed && window.isVisible)

            // A second window goes its own way, shares the index and favorites, and is gone after closing.
            window.alphaValue = 0; window.orderFront(nil)
            let here = browser.location
            delegate.openWindow(visibly: false); await pause(600)
            weak var second = delegate.others.first
            weak var secondBrowser = second?.browser
            if let other = second, let its = other.window {
                check("a new window opens at Home, beside the first: \(its.frame.origin) \(window.frame.origin)", delegate.others.count == 1 && other.browser.location == .home && its.frame.size == window.frame.size && its.frame.origin != window.frame.origin)
                other.browser.go(to: .folder(URL(fileURLWithPath: base + "/Only", isDirectory: true))); await pause()
                check("each window has its own place and the same index", browser.location == here && other.browser.items.count == 1 && other.browser.status.itemCount == browser.status.itemCount)
                let rows = lists(in: other.sidebar.view).last!, before = rows.numberOfRows, extra = URL(fileURLWithPath: base + "/Only").standardizedFileURL
                browser.places.add([extra], to: .favorites); await pause(200)
                let added = rows.numberOfRows
                browser.places.remove(extra, from: .favorites); await pause(200)
                check("favorites follow in the other window: \(before) \(added) \(rows.numberOfRows)", added == before + 1 && rows.numberOfRows == before)
                other.browser.viewMode = .listAndMedia; await pause(200)
                let inGrid = other.content.list.grid.items.count
                browser.gridKinds = [.audio]; await pause(200)
                check("so does what the grid shows", inGrid == 1 && other.content.list.grid.items.isEmpty)
                browser.gridKinds = [.pictures, .videos]
                var told = 0
                let reload = other.browser.onSidebar, folders = GoogleDrive.demoFolders
                other.browser.onSidebar = { told += 1; reload?() }
                GoogleDrive.demoFolders = [base]; delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification)); await pause(200)
                check("and Drive's folders: \(told)", told == 1)
                GoogleDrive.demoFolders = folders
                for its in [browser, other.browser] { its.go(to: .blender) }
                other.browser.go(to: .home)
                check("a library is watched while any window shows it", browser.blender.isWatching && browser.blender === other.browser.blender)
                browser.goBack(); check("and no longer than that", !browser.blender.isWatching)
                its.performClose(nil)
            } else { check("a new window opens", false) }
            await pause(1500)
            check("a closed window is let go: \(second == nil) \(secondBrowser == nil)", delegate.others.isEmpty && secondBrowser == nil && window.isVisible)

            // A finished download brings the card, and a click on it the folder. The card stays off the screen here.
            let place = URL(fileURLWithPath: root + "/Downloads-" + UUID().uuidString)
            try? files.createDirectory(at: place, withIntermediateDirectories: true)
            var arrived: [URL] = []
            let watcher = DownloadWatcher(place) { arrived += $0 }
            await pause(700)
            let mark = "0081;" + String(Int(Date().timeIntervalSince1970), radix: 16) + ";Chrome;"
            let growing = place.appendingPathComponent("Holiday pictures from the coast.png.crdownload"), done = growing.deletingPathExtension()
            try? files.copyItem(at: URL(fileURLWithPath: base + "/city.png"), to: growing)
            setxattr(growing.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0); await pause(1200)
            let early = arrived.count
            try? files.moveItem(at: growing, to: done)
            let start = Date()
            for _ in 0..<60 where arrived.isEmpty { await pause(50) }
            check("a download is noticed when it is finished, after \(Int(Date().timeIntervalSince(start) * 1000)) ms", early == 0 && arrived.map(\.lastPathComponent) == [done.lastPathComponent])
            watcher.stop()
            delegate.card.stay = 0.6
            delegate.card.show([done], visibly: false); await pause(400)
            if let panel = delegate.card.panel, let view = panel.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                panel.appearance = NSAppearance(named: .darkAqua); view.layoutSubtreeIfNeeded(); view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)/download-card.png"))
            }
            await pause(600)
            check("the card leaves by itself", delegate.card.panel == nil)
            delegate.card.stay = 5
            let before = browser.location
            delegate.card.show([done], visibly: false)
            _ = delegate.card.tile?.accessibilityPerformPress(); await pause(700)
            check("a click opens the folder with the file selected", browser.location.folder?.path == place.path && list.selection.map(\.url.lastPathComponent) == [done.lastPathComponent] && delegate.card.panel == nil)
            browser.go(to: before); await pause()
            window.orderOut(nil); window.alphaValue = 1
        }

        let toggle = controller.viewSwitch
        func hidden() -> [Bool] { [controller.viewItem.isHidden, controller.kindsButton.isHidden, controller.selectItem.isHidden] }
        toggle.buttons[0].performClick(nil); await pause()
        check("list view hides only the grid options: \(hidden())", hidden() == [false, true, false])
        let isList = browser.viewMode == .list && toggle.selected == 0
        func place() -> [NSRect] { [toggle.convert(toggle.bounds, to: nil), controller.selectItem.view!.convert(controller.selectItem.view!.bounds, to: nil)] }
        let home = place()
        toggle.buttons[1].performClick(nil); await pause(600)
        check("the type selector fades in and nothing moves: \(home.map(\.minX))", place() == home && !controller.kindsButton.isHidden && controller.kindsButton.alphaValue == 1)
        await save(window, "\(output)/media-toolbar.png")
        func fields(in view: NSView) -> [NSSearchField] { view.subviews.flatMap { (($0 as? NSSearchField).map { [$0] } ?? []) + fields(in: $0) } }
        let search = fields(in: window.contentView!.superview!).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.frame.width)
        check("search field stays open next to a long name: \(search)", search.contains { $0 > 100 })
        check("toolbar buttons switch the view", isList && browser.viewMode == .listAndMedia && toggle.selected == 1)

        // One click selects only in the grid; in select mode both halves add up.
        func click(_ view: NSView, _ area: NSRect, _ flags: NSEvent.ModifierFlags = []) {
            let point = view.convert(NSPoint(x: area.midX, y: area.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            view.mouseDown(with: event(.leftMouseDown))
        }
        click(grid.view, grid.view.frameForItem(at: 1))
        check("click in grid: " + list.selection.map(\.name).joined(separator: ", "), list.selection.map(\.url.lastPathComponent) == ["city.png"])
        click(grid.view, grid.view.frameForItem(at: 3))
        check("next click replaces it", list.selection.map(\.url.lastPathComponent) == ["forest.png"])
        grid.select([grid.items[4].url])
        click(grid.view, grid.view.frameForItem(at: 6), .shift)
        check("Shift extends from the selected one: \(list.selection.map(\.name))", list.selection == Array(grid.items[4...6]))
        table.selectRowIndexes([1], byExtendingSelection: false); await pause()
        check("selecting in the list clears the grid", list.selection.map(\.url.lastPathComponent) == ["notes.txt"])
        controller.toggleSelecting(nil); await pause()
        list.tickAll(nil); check("select all: \(list.selection.count)", list.selection.count == 13)
        list.tickAll(nil); check("select none", list.selection.isEmpty)
        let note = (0..<table.numberOfRows).first { row in (table.view(atColumn: 1, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue.hasPrefix("notes") == true }!
        click(table, table.rect(ofRow: note))
        for i in [0, 2, 3, 2] { click(grid.view, grid.view.frameForItem(at: i)) }
        check("ticks in both: " + list.selection.map(\.name).joined(separator: ", "), list.selection.count == 3)
        click(grid.view, grid.view.frameForItem(at: 0).offsetBy(dx: 80, dy: 0))
        check("a click beside a picture keeps the ticks: \(list.selection.count)", list.selection.count == 3 && grid.view.indexPathForItem(at: NSPoint(x: grid.view.frameForItem(at: 0).midX + 80, y: 60)) == nil)
        check("drag takes all: \(grid.view.dragItems(grid.view).count)", grid.view.dragItems(grid.view).count == 3)
        window.appearance = NSAppearance(named: .aqua)
        await save(window, "\(output)/media-select-light.png")
        window.appearance = NSAppearance(named: .darkAqua)
        let before = names()
        list.moveToTrash(nil); await pause()
        check("deleted from both: \(names().count)", names().count == before.count - 3 && !names().contains("notes.txt") && !names().contains("beach.png"))
        window.undoManager?.undo(); await pause()
        check("undo", names() == before)

        browser.go(to: .folder(URL(fileURLWithPath: base + "/Only", isDirectory: true))); await pause()
        check("only pictures: grid fills the window", table.enclosingScrollView!.isHidden && grid.items.count == 1 && grid.scroll.frame.height > 300)
        let drag = DemoDrag([URL(fileURLWithPath: base + "/city.png")], [.copy, .move, .generic], window)
        check("drop on grid moves", grid.view.draggingEntered(drag) == .move)
        _ = grid.view.performDragOperation(drag); await pause()
        check("dropped picture shows", grid.items.count == 2)
        browser.go(to: .folder(URL(fileURLWithPath: base + "/Footage", isDirectory: true))); await pause()
        check("empty folder shows the list", !table.enclosingScrollView!.isHidden && grid.scroll.isHidden)
        browser.goBack(); await pause()
        browser.viewMode = .list; await pause()
        check("back to one list", table.numberOfRows == 2 && grid.scroll.isHidden && !table.enclosingScrollView!.isHidden)
    }

    /// Runs real drops, ticks, deletion and undo on fresh demo files.
    private static func checkFileActions(_ controller: MainWindowController, _ browser: Browser, root: String, output: String) async {
        let base = root + "/Drops-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: base + "/Target", withIntermediateDirectories: true)
        for name in ["a", "b", "c"] { try? Data(name.utf8).write(to: URL(fileURLWithPath: "\(base)/\(name).txt")) }
        let window = controller.window!, list = controller.content.list
        func pause() async { try? await Task.sleep(for: .milliseconds(500)) }
        func names(_ folder: String) -> String {
            ((try? FileManager.default.contentsOfDirectory(atPath: base + folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted().joined(separator: ", ")
        }
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        window.appearance = NSAppearance(named: .darkAqua)
        browser.go(to: .folder(URL(fileURLWithPath: base))); await pause()
        window.layoutIfNeeded()
        let table = lists(in: window.contentView!).last!
        func drag(_ file: String, _ mask: NSDragOperation) -> DemoDrag { DemoDrag([URL(fileURLWithPath: base + file)], mask, window) }
        let everything: NSDragOperation = [.copy, .move, .generic]

        // Rows by name: a.txt, b.txt, c.txt, Target
        check("option copies", list.tableView(table, validateDrop: drag("/a.txt", .copy), proposedRow: 3, proposedDropOperation: .on) == .copy)
        check("same folder does nothing", list.tableView(table, validateDrop: drag("/a.txt", everything), proposedRow: 1, proposedDropOperation: .on) == [])
        check("folder into itself refused", browser.actions.operation(for: drag("", everything), into: URL(fileURLWithPath: base + "/Target")) == [])
        let move = drag("/a.txt", everything)
        check("dropping on a folder row moves", list.tableView(table, validateDrop: move, proposedRow: 3, proposedDropOperation: .on) == .move)
        _ = list.tableView(table, acceptDrop: move, row: 3, dropOperation: .on); await pause()
        check("moved: " + names("/Target"), names("/Target") == "a.txt" && names("") == "Target, b.txt, c.txt")
        window.undoManager?.undo(); await pause()
        check("undo restores: " + names(""), names("") == "Target, a.txt, b.txt, c.txt" && names("/Target") == "")
        browser.actions.put([URL(fileURLWithPath: base + "/a.txt")], into: URL(fileURLWithPath: base + "/Target"), move: true)
        check("busy from the start", browser.actions.running == 1); await pause()
        browser.actions.trash([URL(fileURLWithPath: base + "/Target/a.txt")]); await pause()
        window.undoManager?.undo(); window.undoManager?.undo(); await pause()
        check("two undos in a row: " + names(""), names("") == "Target, a.txt, b.txt, c.txt" && names("/Target") == "" && browser.actions.running == 0 && browser.actions.activity == nil)

        // How long until an outside change is on screen?
        for (what, count, change) in [("new file", 5, { try Data("d".utf8).write(to: URL(fileURLWithPath: base + "/d.txt")) }),
                                      ("removed file", 4, { try FileManager.default.removeItem(atPath: base + "/d.txt") })] as [(String, Int, () throws -> Void)] {
            let start = Date()
            try? change()
            while browser.items.count != count, Date().timeIntervalSince(start) < 5 { try? await Task.sleep(for: .milliseconds(2)) }
            check("\(what) on screen after \(Int(Date().timeIntervalSince(start) * 1000)) ms", browser.items.count == count)
            await pause()
        }

        // A window nobody can see reads nothing, and catches up as soon as it can be seen.
        browser.isShown = false
        try? Data("e".utf8).write(to: URL(fileURLWithPath: base + "/e.txt")); await pause()
        let asleep = browser.items.count
        browser.isShown = true; await pause()
        check("a hidden window waits: \(asleep), then \(browser.items.count)", asleep == 4 && browser.items.count == 5)
        try? FileManager.default.removeItem(atPath: base + "/e.txt"); await pause()

        controller.toggleSelecting(nil); await pause()
        window.layoutIfNeeded()
        func click(_ row: Int) {
            let area = table.rect(ofRow: row), point = table.convert(NSPoint(x: area.minX + 25, y: area.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            table.mouseDown(with: event(.leftMouseDown))
        }
        click(0); click(1); click(2); click(1)
        check("ticks: " + list.selection.map(\.name).joined(separator: ", "), list.selection.map(\.url.lastPathComponent) == ["a.txt", "c.txt"])
        await save(window, "\(output)/select-dark.png")
        list.moveToTrash(nil); await pause()
        check("deleted ticked: " + names(""), names("") == "Target, b.txt")
        window.undoManager?.undo(); await pause()
        check("undo delete: " + names(""), names("") == "Target, a.txt, b.txt, c.txt")
        browser.go(to: .folder(URL(fileURLWithPath: base + "/Target"))); await pause()
        check("leaving the folder ends selecting", !browser.isSelecting)

        // The menu, a press and a drop stay with what is on screen, even if the folder changes meanwhile.
        browser.go(to: .folder(URL(fileURLWithPath: base))); await pause(); window.layoutIfNeeded()
        func add(_ name: String, _ text: String = "x") { try? Data(text.utf8).write(to: URL(fileURLWithPath: "\(base)/\(name)"), options: .atomic) }
        func mouse(_ type: NSEvent.EventType, _ row: Int) -> NSEvent {
            let y = row < 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY + 20 : table.rect(ofRow: row).midY
            return NSEvent.mouseEvent(with: type, location: table.convert(NSPoint(x: 90, y: y), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        table.selectRowIndexes([2], byExtendingSelection: false)
        check("no menu below the rows", table.menu(for: mouse(.rightMouseDown, -1)) == nil)
        if let menu = table.menu(for: mouse(.rightMouseDown, 1)), let trash = menu.items.last {
            menu.delegate?.menuNeedsUpdate?(menu)
            add("0.txt")
            for _ in 0..<10 where table.numberOfRows != 5 { await pause() }
            let shown = table.numberOfRows
            list.moveToTrash(trash); await pause()
            check("the menu keeps its file: " + names(""), shown == 5 && names("") == "0.txt, Target, a.txt, c.txt")
            window.undoManager?.undo(); await pause()
        } else { check("a menu on rows", false) }
        table.selectRowIndexes([1], byExtendingSelection: false)
        RunLoop.main.perform { MainActor.assumeIsolated { table.mouseDown(with: mouse(.leftMouseDown, 1)) } }
        await pause()
        add("00.txt"); await pause()
        let held = table.numberOfRows, pressed = (list.tableView(table, pasteboardWriterForRow: 1) as? NSURL)?.lastPathComponent
        NSApp.postEvent(mouse(.leftMouseUp, 1), atStart: false); await pause()
        check("the list waits for the mouse button: \(held) \(pressed ?? "-") \(table.numberOfRows)", held == 5 && pressed == "a.txt" && table.numberOfRows == 6 && list.selection.map(\.name) == ["a.txt"])
        check("no file past the end", list.tableView(table, pasteboardWriterForRow: 99) == nil)
        func path() -> [String] { (paths(in: window.contentView!).first?.pathItems ?? []).suffix(2).map(\.title) }
        let folder = (base as NSString).lastPathComponent
        check("path bar of a file: \(path())", path() == [folder, "a.txt"])
        let kept = table.view(atColumn: 1, row: 2, makeIfNecessary: true)
        check("names have their tooltip", kept?.trackingAreas.count == 2)
        kept?.toolTip = "kept"
        add("b.txt", "longer"); await pause()
        let size = (table.view(atColumn: 4, row: 3, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
        check("only the changed row is new: \(size ?? "-")", size == "6 bytes" && table.view(atColumn: 1, row: 2, makeIfNecessary: false)?.toolTip == "kept" && list.selection.map(\.name) == ["a.txt"])
        browser.go(to: .folder(URL(fileURLWithPath: base + "/Target")))
        _ = list.tableView(table, acceptDrop: DemoDrag([URL(fileURLWithPath: root + "/Documents/Contract.txt")], .copy, window), row: -1, dropOperation: .on); await pause()
        check("a drop goes to the folder still on screen: " + names("/Target"), names("").contains("Contract.txt") && names("/Target") == "")
        check("path bar of a folder: \(path())", path() == [folder, "Target"])

        browser.go(to: .folder(URL(fileURLWithPath: base)), selecting: URL(fileURLWithPath: base + "/b.txt")); browser.becameActive(); browser.reload(); await pause()
        check("another load on the way still selects the file", list.selection.map(\.url.lastPathComponent) == ["b.txt"])
        browser.goBack(); await pause()
        try? FileManager.default.moveItem(atPath: base + "/Target", toPath: base + "/Renamed")
        for _ in 0..<8 where browser.message == "Empty" { await pause() }
        check("the open folder is gone: \(browser.message ?? "-")", browser.message?.contains("Target") == true)
    }

    private static func paths(in view: NSView) -> [NSPathControl] { (view as? NSPathControl).map { [$0] } ?? view.subviews.flatMap(paths) }

    /// Uses the real samples, which are only read.
    private static func checkSplice(_ controller: MainWindowController, _ browser: Browser, root: String, output: String) async {
        func check(_ name: String, _ good: Bool) { print(good ? "ok  " : "FAIL", name) }
        func pause(_ time: Int = 400) async { try? await Task.sleep(for: .milliseconds(time)) }
        let window = controller.window!, page = controller.content.splice, table = page.table
        window.appearance = NSAppearance(named: .darkAqua)
        AudioPlayer.shared.player.isMuted = true
        browser.go(to: .home); await pause(600)
        // Audio on Home: the button shows under the mouse, takes the click itself, and Space works too.
        let cards = all(RecentTile.self, in: controller.content.view)
        if let title = all(DropHeader.self, in: controller.content.view).first, let file = browser.recentItems.first?.url {
            func drop(_ url: URL) -> Bool { let drag = DemoDrag([url], [.copy, .generic], window); return title.draggingEntered(drag) != [] && title.performDragOperation(drag) }
            let folder = file.deletingLastPathComponent(), took = drop(folder)
            check("a folder dropped on Locations is pinned, a file is not", took && browser.places.folders(in: .home).contains(folder.path) && !drop(file))
            title.draggingExited(nil)
            browser.places.remove(folder, from: .home)
        } else { check("Locations takes folders", false) }
        if let tile = cards.first(where: { $0.audio == nil }), let move = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
            func picture() -> Data? {
                guard let image = tile.bitmapImageRepForCachingDisplay(in: tile.bounds) else { return nil }
                tile.cacheDisplay(in: tile.bounds, to: image)
                return image.tiffRepresentation
            }
            let before = picture()
            tile.mouseEntered(with: move)
            check("Home cards don't light up", tile.isHovered && before != nil && picture() == before)
            tile.mouseExited(with: move)
        }
        if let card = cards.first(where: { $0.audio != nil }), let button = card.button {
            let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
            let before = button.isHidden
            card.mouseEntered(with: enter)
            let hit = window.contentView!.superview!.hitTest(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
            button.performClick(nil); await pause(700)
            check("play button on a Home card", before && !button.isHidden && hit === button && AudioPlayer.shared.isPlaying && AudioPlayer.shared.progress > 0)
            await save(window, "\(output)/home-playing.png")
            let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
            NSApp.postEvent(space, atStart: false); await pause()
            check("Space pauses it", !AudioPlayer.shared.isPlaying && AudioPlayer.shared.url == card.audio)
        } else { check("play button on a Home card", false) }
        let long = cards.map(\.nameLabel).first { $0.stringValue.count > 24 && $0.stringValue.hasSuffix(".wav") }
        check("two lines for a long name", long.map { $0.frame.height > 25 && $0.frame.width <= cards[0].bounds.width - 24 } == true)
        cards.first?.enclosingScrollView.map { $0.contentView.scroll(to: NSPoint(x: 200, y: 0)) }; await pause(); await save(window, "\(output)/home-scrolled.png")
        let offsets = cards.filter { $0.audio == nil }.map { card in
            (name: card.nameLabel.stringValue, width: Int(card.bounds.width), label: Int(card.nameLabel.frame.width), hidden: card.isHiddenOrHasHiddenAncestor, tagged: card.nameLabel.superview!.subviews.contains { $0 is TagDotsView && !$0.isHidden },
             off: Int(card.nameLabel.convert(card.nameLabel.bounds, to: card).midX - card.bounds.midX))
        }
        let plain = offsets.filter { !$0.hidden && !$0.tagged }
        check("wrapped names are centered: \(offsets.map(\.off))", !plain.isEmpty && plain.allSatisfy { abs($0.off) < 2 })
        check("no play button on other cards", cards.filter { $0.audio == nil }.allSatisfy { $0.button?.isHidden == true })
        browser.go(to: .splice)
        for _ in 0..<100 where !browser.samples.isLoaded || table.numberOfRows == 0 { await pause(100) }
        await pause()
        let samples = browser.samples.items, genres = Set(samples.map(\.genre)).count
        check("splice page: \(samples.count) samples in \(genres) genres, \(table.numberOfRows) rows", !page.view.isHidden && samples.count > 0 && table.numberOfRows == samples.count + genres)
        let tiles = all(SampleTile.self, in: page.view), newest = samples.sorted { $0.added > $1.added }.prefix(20).map(\.url)
        for _ in 0..<40 where !tiles.allSatisfy(\.hasWaveform) { await pause(100) }
        check("newest cards with waveforms", tiles.compactMap { $0.dragged?.url } == Array(newest) && tiles.allSatisfy(\.hasWaveform) && tiles.allSatisfy { !$0.isHidden })
        check("no sideways scrolling: \(table.frame.width) in \(table.enclosingScrollView!.contentSize.width)", table.frame.width <= table.enclosingScrollView!.contentSize.width + 0.5)
        check("rows can be dragged as files", (table.dataSource?.tableView?(table, pasteboardWriterForRow: 1) as? NSURL).map { FileManager.default.fileExists(atPath: $0.path!) } == true)
        check("no Select button or grid here", !browser.canSelect)
        await save(window, "\(output)/splice-dark.png")
        AudioPlayer.shared.player.isMuted = true
        _ = tiles[0].accessibilityPerformPress(); await pause()
        check("a click on a card plays it", AudioPlayer.shared.url == newest[0] && AudioPlayer.shared.isPlaying)
        let first = tiles[0].progress ?? 0
        nonisolated(unsafe) let posts = NSCountedSet()
        let watch = [AudioPlayer.changed, AudioPlayer.progressed].map { NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { posts.add($0.name) } }
        await pause(1500)
        watch.forEach(NotificationCenter.default.removeObserver)
        check("buttons rest while the time goes on", posts.count(for: AudioPlayer.changed) == 0 && posts.count(for: AudioPlayer.progressed) > 1)
        tiles[0].updatePlaying() // hidden windows get no screen refreshes
        let second = tiles[0].progress ?? 0
        check("the playhead moves: \(first) to \(second)", first < second && second < 1 && tiles[1].progress == nil)
        await save(window, "\(output)/splice-playing.png")
        let chips = all(NSButton.self, in: page.view).filter { $0.title == "Beats" }
        chips.first?.performClick(nil); await pause()
        let beats = samples.filter { $0.kind == .beats }
        check("only beats: \(table.numberOfRows) rows", table.numberOfRows == beats.count + Set(beats.map(\.genre)).count)
        window.appearance = NSAppearance(named: .aqua); await pause()
        await save(window, "\(output)/splice-light.png")
        browser.go(to: .folder(SampleStore.packs)); await pause(800)
        check("folder button leads to the packs, sound stops", !controller.content.list.view.isHidden && page.view.isHidden && AudioPlayer.shared.url == nil && !browser.items.isEmpty)
        controller.arrows[0].performClick(nil); await pause(700)
        check("back leads to the page", !page.view.isHidden && controller.content.list.view.isHidden && browser.location == .splice)
        check("menu of a sample: \(menu(of: table, row: 1))", menu(of: table, row: 1) == ["Open With", "Show in Folder", "Copy"])

        // Made-up samples in a folder of their own: a new one leaves the other cards alone.
        let place = URL(fileURLWithPath: root + "/Samples-" + UUID().uuidString)
        func add(_ name: String) { try? Data("x".utf8).write(to: place.appendingPathComponent(name + ".wav")) }
        func wait(for count: Int) async -> [SampleTile] {
            for _ in 0..<80 where all(SampleTile.self, in: page.view).count != count { await pause(50) }
            return all(SampleTile.self, in: page.view)
        }
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        add("one"); add("two")
        Plugins.setFolder("splice", place)
        let old = await wait(for: 2); add("three")
        let new = await wait(for: 3)
        check("a new sample leaves the other cards alone: \(old.count), \(new.count)", old.count == 2 && new.count == 3 && Set(old).isSubset(of: new))
        try? FileManager.default.removeItem(at: place)
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads(), busy = OverviewStore<Int>(watching: { nil }) { reads.count += 1; usleep(100_000); return [] }
        for _ in 0..<15 { busy.load(); await pause(50) }
        check("a folder that keeps changing is read with pauses: \(reads.count)", reads.count == 1)
        if let item = FileItem(url: URL(fileURLWithPath: root), date: Date(timeIntervalSinceNow: -5)) {
            let tile = RecentTile(item) { _ in }
            func texts() -> [String] { all(NSTextField.self, in: tile).map(\.stringValue) }
            let before = texts(); await pause(1500); tile.updateAge()
            check("ages go on: \(before.last ?? "-"), \(texts().last ?? "-")", before.count == texts().count && before.last != texts().last)
        }
    }

    /// What a right-click on a row offers.
    private static func menu(of table: NSTableView, row: Int) -> [String] {
        let area = table.rect(ofRow: row), event = NSEvent.mouseEvent(with: .rightMouseDown, location: table.convert(NSPoint(x: 90, y: area.midY), to: nil), modifierFlags: [], timestamp: 0,
                                                                      windowNumber: table.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        guard let menu = table.menu(for: event) else { return [] }
        menu.delegate?.menuNeedsUpdate?(menu)
        table.didCloseMenu(menu, with: nil) // else the table goes on marking the row, also when it is gone
        return menu.items.map(\.title)
    }

    private static func checkPages(_ controller: MainWindowController, _ browser: Browser, output: String) async {
        let window = controller.window!, songs = controller.content.songs, claude = controller.content.claude, table = songs.table
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        func pause(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)); window.layoutIfNeeded() }
        window.appearance = NSAppearance(named: .darkAqua)
        AudioPlayer.shared.player.isMuted = true
        var opened: [URL] = [], started: [String] = []
        SongsViewController.open = { opened.append($0) }
        ProjectTile.start = { started.append($0.name) }
        browser.go(to: .ableton); await pause()
        check("no file buttons on pages", controller.viewItem.isHidden && controller.kindsButton.isHidden && controller.selectItem.isHidden)
        for _ in 0..<100 where !browser.songs.isLoaded || table.numberOfRows == 0 { await pause(100) }
        await pause()
        let items = browser.songs.items, archived = items.filter { $0.genre == LiveSetLibrary.archive }.count
        let genres = Set(items.map(\.genre)).count
        check("songs page: \(items.count) songs in \(genres) genres, \(table.numberOfRows) rows", items.count > 0 && table.numberOfRows == items.count - archived + genres)
        check("no song misses a sample: \(items.filter { !$0.missing.isEmpty }.count)", items.allSatisfy { $0.missing.isEmpty })
        let tiles = all(SongTile.self, in: songs.view), newest = items.sorted { $0.modified > $1.modified }.prefix(20).map(\.url)
        tiles.forEach { _ = $0.accessibilityPerformPress() }
        check("cards open the three latest songs", opened == Array(newest))
        await save(window, "\(output)/ableton-dark.png")
        if let cell = all(SampleNameCell.self, in: table).first(where: { cell in cell.subviews.contains { $0 is NSButton && !$0.isHidden } }) {
            all(NSButton.self, in: cell).first?.performClick(nil); await pause()
            check("a rendered song plays", AudioPlayer.shared.isPlaying)
            AudioPlayer.shared.stop()
        } else { check("a rendered song plays", false) }
        all(NSButton.self, in: songs.view).first { $0.title == "Archive" }?.performClick(nil); await pause()
        check("archive chip", table.numberOfRows == archived + 1)
        check("menu of a song: \(menu(of: table, row: 1))", menu(of: table, row: 1) == ["Open", "Open With", "Show in Folder"])
        window.appearance = NSAppearance(named: .aqua); await pause()
        await save(window, "\(output)/ableton-light.png")

        browser.go(to: .claude); window.appearance = NSAppearance(named: .darkAqua)
        for _ in 0..<100 where !browser.projects.isLoaded { await pause(100) }
        await pause()
        let parts = claude.tiles
        check("claude page: \(parts.map(\.count))", !claude.view.isHidden && parts[0].count > 0 && parts[1].count > 0)
        await save(window, "\(output)/claude-dark.png")
        _ = parts[0][0].accessibilityPerformPress()
        check("an app card starts it", started == [parts[0][0].project.name])
        for project in parts[0].map(\.project) where project.app == nil {
            let command = Starter.command(for: project) ?? ""
            let shell = Process(); shell.executableURL = URL(fileURLWithPath: "/bin/zsh"); shell.arguments = ["-n", "-c", command]
            try? shell.run(); shell.waitUntilExit()
            check("a project starts with npm run \(project.script ?? "-")", shell.terminationStatus == 0 && command.contains("npm run"))
        }
        for count in 1...2 {
            func mouse(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)! }
            parts[0][0].mouseDown(with: mouse(.leftMouseDown)); parts[0][0].mouseUp(with: mouse(.leftMouseUp))
        }
        check("a double-click starts it once", started.count == 2)
        let target = parts[1][0]
        _ = target.accessibilityPerformPress(); await pause(700)
        check("a project card opens its folder", browser.location.folder?.path == target.project.folder.path && !controller.content.list.view.isHidden)
        browser.goBack(); await pause(500)
        check("back leads to Claude", !claude.view.isHidden && browser.location == .claude)

    }

    private static func checkPlugins(_ controller: MainWindowController, _ browser: Browser, output: String) async {
        let window = controller.window!, songs = controller.content.songs
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        func pause(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)); window.layoutIfNeeded() }
        window.appearance = NSAppearance(named: .darkAqua)
        for _ in 0..<100 where !browser.songs.isLoaded { await pause(100) }
        // Blender: projects with their pictures, materials as spheres that can be spun.
        var inBlender: [URL] = []
        BlenderViewController.open = { inBlender.append($0) }
        let blender = controller.content.blender
        browser.go(to: .blender)
        for _ in 0..<100 where !browser.blender.isLoaded || blender.materialTiles.contains(where: { $0.picture.image == nil }) { await pause(100) }
        await pause()
        let scenes = blender.projectTiles, balls = blender.materialTiles
        check("blender page: \(scenes.count) projects, \(balls.count) materials", !blender.view.isHidden && !scenes.isEmpty && !balls.isEmpty)
        await save(window, "\(output)/blender-dark.png")
        window.appearance = NSAppearance(named: .aqua); await pause(); await save(window, "\(output)/blender-light.png"); window.appearance = NSAppearance(named: .darkAqua)
        _ = scenes.first?.accessibilityPerformPress()
        check("a project opens in Blender", inBlender == [scenes.first?.project.url].compactMap { $0 })
        if let ball = balls.first {
            let before = ball.picture.image, turn = ball.turn
            func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: 400 + x, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            ball.mouseDown(with: mouse(.leftMouseDown, 0))
            for x in stride(from: 10.0, through: 80, by: 10) { ball.mouseDragged(with: mouse(.leftMouseDragged, x)); await pause(30) }
            await pause(500)
            check("dragging spins the sphere live", ball.turn != turn && ball.isLive)
            ball.mouseUp(with: mouse(.leftMouseUp, 80))
            for _ in 0..<150 where ball.isLive { ball.step(); await pause(20) } // hidden windows get no screen refreshes
            check("then it comes to rest as a picture", !ball.isLive && !ball.picture.isHidden && ball.picture.image !== before && browser.location == .blender)
            await save(window, "\(output)/blender-spun.png")
            ball.mouseDown(with: mouse(.leftMouseDown, 0)); ball.mouseDragged(with: mouse(.leftMouseDragged, 60))
            for _ in 0..<50 where !ball.isLive { await pause(20) }
            ball.mouseUp(with: mouse(.leftMouseUp, 60)); ball.step()
            ball.mouseDown(with: mouse(.leftMouseDown, 0)); ball.step(); ball.mouseUp(with: mouse(.leftMouseUp, 0))
            let wasLive = ball.isLive
            for _ in 0..<150 where ball.isLive { ball.step(); await pause(20) }
            check("a click only stops a rolling sphere", wasLive && !ball.isLive && !ball.picture.isHidden && browser.location == .blender)
            ball.mouseDown(with: mouse(.leftMouseDown, 0)); ball.mouseUp(with: mouse(.leftMouseUp, 0)); await pause(500)
            check("a click shows its files", browser.location.folder?.path == ball.material.folder.path)
        }
        // Rows of cards scroll sideways, and leave up and down to the page.
        browser.go(to: .ableton); await pause()
        if let row = all(CardRow.self, in: songs.view).first {
            func wheel(_ down: Int32, _ side: Int32) { if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down, wheel2: side, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) { row.scrollWheel(with: event) } }
            wheel(-80, 0); await pause()
            let still = row.contentView.bounds.minX
            wheel(0, -300); await pause()
            check("cards scroll sideways: \(still) to \(row.contentView.bounds.minX), \(row.tiles.count) cards", still == 0 && row.contentView.bounds.minX > 100)
            await save(window, "\(output)/ableton-scrolled.png")
        }

        browser.showsAllTags = false; controller.sidebar.reload(); await pause()
        if let dot = tagDots(in: controller.sidebar.view).first, let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
            dot.mouseEntered(with: event); let grown = dot.layer?.transform.m11 ?? 0
            dot.mouseExited(with: event)
            if let scroll = lists(in: controller.sidebar.view).last?.enclosingScrollView {
                let height = window.frame.height
                window.setContentSize(NSSize(width: 960, height: 420)); await pause()
                scroll.contentView.scroll(to: .zero); await pause()
                let atTop = controller.sidebar.topEdge.alphaValue
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 70)); scroll.reflectScrolledClipView(scroll.contentView); await pause()
                check("a line covers the scrolled sidebar: \(atTop) to \(controller.sidebar.topEdge.alphaValue)", atTop == 0 && controller.sidebar.topEdge.alphaValue == 1)
                await save(window, "\(output)/sidebar-scrolled.png")
                scroll.contentView.scroll(to: .zero)
                window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: window.frame.width, height: height)), display: false); await pause()
            }
            let cards = (0..<40).map { controller.sidebar.hoverSizes(of: $0, event) }.filter { $0 == [1.025, 1] }
            check("the four plugin cards grow a little: \(cards.count)", cards.count == 4)
            if let backdrop = all(BackdropView.self, in: controller.sidebar.view).first {
                backdrop.attract(to: CGPoint(x: 75, y: backdrop.bounds.height - 420))
                for _ in 0..<60 { backdrop.follow(1.0 / 60) }
                backdrop.needsDisplay = true
                await save(window, "\(output)/magnet-dark.png")
                backdrop.attract(to: nil)
                for _ in 0..<180 { backdrop.follow(1.0 / 60) }
                check("the waves come to rest again", backdrop.isAtRest)
                backdrop.needsDisplay = true
            } else { check("waves follow the mouse", false) }
            check("tag dots grow under the mouse", grown > 1.3 && dot.layer?.transform.m11 == 1)
        } else { check("tag dots grow under the mouse", false) }
        let known = ["/", "/Volumes/Disk", "/Applications", "/Applications/Utilities"] + ["", "/Desktop", "/Documents", "/Downloads", "/Movies", "/Music", "/Pictures", "/Public", "/Library"].map { NSHomeDirectory() + $0 }
        check("known folders have their own symbols", known.allSatisfy { Icons.symbol(for: $0) != "folder" && NSImage(systemSymbolName: Icons.symbol(for: $0), accessibilityDescription: nil) != nil } && Icons.symbol(for: "/Volumes/Disk/Music") == "folder")
        let pinned = ["/Applications", NSHomeDirectory() + "/Desktop", "/Volumes/Disk"].map { URL(fileURLWithPath: $0) }
        browser.places.add(pinned, to: .favorites)
        // Google Drive goes by its name, never by the account's address.
        let mine = NSHomeDirectory(), drive = mine + "/Library/CloudStorage/GoogleDrive-someone@example.com"
        let names = [drive, drive + "/My Drive/Beats", mine + "/Google Drive", mine + "/Google Drives", mine + "/Documents"].map { GoogleDrive.readable($0) }
        check("Drive paths: \(names)", names == ["Google Drive", "Google Drive/My Drive/Beats", "Google Drive", "~/Google Drives", "~/Documents"] && GoogleDrive.name(of: drive) == "Google Drive")
        for list in [Places.List.home, .favorites] { browser.places.add([URL(fileURLWithPath: drive), URL(fileURLWithPath: drive + "/My Drive")], to: list) }
        browser.go(to: .home); controller.sidebar.reload(); await pause(900)
        let texts = all(NSTextField.self, in: window.contentView!).map(\.stringValue), tips = all(NSView.self, in: window.contentView!).compactMap(\.toolTip)
        check("no address on Home or in the sidebar", texts.filter { $0 == "Google Drive" }.count >= 2 && !(texts + tips).contains { $0.contains("example.com") })
        await save(window, "\(output)/drive-dark.png")
        pinned.forEach { browser.places.remove($0, from: .favorites) }
        for list in [Places.List.home, .favorites] { for path in [drive, drive + "/My Drive"] { browser.places.remove(URL(fileURLWithPath: path), from: list) } }
        controller.sidebar.reload()

        browser.go(to: .claude); await pause()
        // The Plugins pane: the page and its card go and come back, files stay.
        let pane = PluginsViewController(window: { window }, show: { _ in }), bar = controller.sidebar
        let frame = NSWindow(contentViewController: pane)
        frame.appearance = window.appearance
        frame.layoutIfNeeded()
        func press(_ title: String) { all(NSButton.self, in: pane.view).first { $0.accessibilityLabel() == title }?.performClick(nil) }
        check("all four installed", bar.order(of: "apps") == ["Blender", "Ableton", "Splice", "Claude"])
        press("Uninstall Claude"); await pause()
        check("uninstalling the open plugin leads Home", browser.location == .home && bar.order(of: "apps") == ["Blender", "Ableton", "Splice"])
        browser.goBack()
        check("Back leads away from Home: \(browser.location.title)", browser.location != .home)
        browser.goForward()
        await save(frame, "\(output)/plugins-dark.png")
        await save(window, "\(output)/sidebar-dark.png")
        for name in ["Blender", "Ableton", "Splice"] { press("Uninstall " + name); await pause(100) }
        check("none installed", bar.order(of: "apps").isEmpty && FileManager.default.fileExists(atPath: Overviews.liveFolder.path))
        check("the Plugins button stays below", all(NSButton.self, in: bar.view).filter { $0.title == "Plugins" }.count == 1)
        PluginsViewController.ask = { plugin, _, answer in answer(plugin.folder) }
        press("Install Claude"); press("Install Splice"); await pause()
        check("installed again", bar.order(of: "apps") == ["Splice", "Claude"])
        let options = pane.menu(for: Plugins.all[0])
        check("Blender settings: \(options.items.map(\.title)), \(options.items.last!.submenu?.items.count ?? 0) sync choices", options.items.map(\.title) == ["Show Folder", "Change Folder…", "Sync With"])
    }

    /// First setup, the Office pages, the colors, the welcome and the card for a new version.
    private static func checkOffice(_ controller: MainWindowController, _ browser: Browser, root: String, output: String) async {
        let window = controller.window!, bar = controller.sidebar, base = URL(fileURLWithPath: root + "/Office")
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", what) }
        func pause(_ time: Int = 250) async { try? await Task.sleep(for: .milliseconds(time)) }
        func wait(_ limit: Double = 10, _ done: () -> Bool) async -> Bool {
            let start = Date()
            while !done(), Date().timeIntervalSince(start) < limit { await pause(50) }
            return done()
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1180, height: 760))
        let pane = PluginsViewController(window: { window }, show: { _ in })
        let frame = NSWindow(contentViewController: pane)
        frame.appearance = window.appearance
        frame.layoutIfNeeded()
        func press(_ title: String) { all(NSButton.self, in: pane.view).first { $0.accessibilityLabel() == title }?.performClick(nil) }
        await save(frame, "\(output)/plugins-none-dark.png")
        var asked: [String] = [], answer: URL?
        PluginsViewController.ask = { plugin, _, done in asked.append(plugin.id); done(answer) }
        press("Install Word"); await pause()
        check("cancelled: not installed", asked == ["word"] && bar.order(of: "apps").isEmpty)
        for (name, id) in [("Word", "word"), ("PowerPoint", "powerpoint"), ("Excel", "excel")] { answer = base.appendingPathComponent(name); press("Install " + name); await pause(100); _ = id }
        check("installed after choosing a folder: \(bar.order(of: "apps"))", bar.order(of: "apps") == ["Word", "PowerPoint", "Excel"] && asked == ["word", "word", "powerpoint", "excel"])
        press("Uninstall Word"); press("Install Word"); await pause()
        check("the folder is asked for only once", asked.count == 4 && Plugins.isInstalled("word"))

        var opened: [String] = []
        OfficeViewController.open = { opened.append($1.name) }
        for (app, count) in [(OfficeApp.word, 6), (.powerpoint, 4), (.excel, 4)] {
            let page = controller.content.office[app]!
            browser.go(to: .office(app))
            let found = await wait { page.documents.items.count == count }
            check("\(app.name): \(page.summary)", found && !page.view.isHidden && !page.documents.items.contains { $0.name.hasPrefix("~$") })
            window.layoutIfNeeded()
            func cells() -> [PageCell] { page.documents.view.visibleItems().compactMap { $0 as? PageCell } }
            check("\(app.name) shows pages", await wait { !cells().isEmpty && cells().allSatisfy(\.hasPage) })
            let widths = Set(cells().map { Int($0.view.frame.width) })
            check("\(app.name) pages are big: \(widths)", widths.count == 1 && widths.first! >= 280)
            await save(window, "\(output)/\(app.rawValue)-dark.png")
        }
        let word = controller.content.office[.word]!
        browser.go(to: .office(.word)); await pause(500)
        word.documents.view.openItem(0)
        word.documents.view.selectionIndexPaths = [IndexPath(item: 0, section: 0), IndexPath(item: 2, section: 0)]
        check("opens a document, drags two", opened == [word.documents.items[0].name] && word.documents.dragItems().count == 2)
        await save(window, "\(output)/word-selected-dark.png")
        word.chips[1].performClick(nil); await pause(900)
        check("Files has pictures and documents: \(word.files.items.count)", word.files.items.count == 11 && word.documents.scroll.isHidden && !word.files.scroll.isHidden)
        await save(window, "\(output)/word-files-dark.png")
        word.chips[1].performClick(nil)
        check("a second click keeps the view", word.showsFiles && word.chips.map(\.state) == [.off, .on])
        word.chips[0].performClick(nil); await pause()
        let new = base.appendingPathComponent("Word/New.docx")
        try? FileManager.default.copyItem(at: base.appendingPathComponent("Word/Cover letter.docx"), to: new)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: new.path)
        let picked = word.documents.selection.map(\.name)
        check("a new document shows by itself", await wait { word.documents.items.first?.name.hasPrefix("New") == true })
        check("the selection stays: \(picked)", picked.count == 2 && word.documents.selection.map(\.name) == picked)
        try? FileManager.default.removeItem(at: new)
        check("and goes again", await wait { word.documents.items.count == 6 })
        let many = (0..<60).map { base.appendingPathComponent("Word/Many \($0).txt") }
        word.files.select([word.files.items[3].url])
        let one = word.files.selection.map(\.name)
        for file in many { try? Data("m".utf8).write(to: file) }
        check("also when many files come at once", await wait { word.files.items.count == 71 } && one.count == 1 && word.files.selection.map(\.name) == one)
        for file in many { try? FileManager.default.removeItem(at: file) }
        _ = await wait { word.files.items.count == 11 }

        // Without the page between them, two places in the history are one.
        for place in [Location.home, .folder(base), .office(.excel), .folder(base), .recents] { browser.go(to: place) }
        Plugins.setInstalled("excel", false); await pause()
        browser.goBack()
        let back = browser.location
        browser.goBack()
        check("each step back leads somewhere else", back == .folder(base) && browser.location == .home)
        Plugins.setInstalled("excel", true)
        browser.go(to: .office(.word)); await pause()
        Plugins.setFolder("word", base.appendingPathComponent("Empty"))
        check("another folder shows its own documents", await wait { word.documents.items.isEmpty })
        await save(window, "\(output)/word-empty-dark.png")
        Plugins.setFolder("word", base.appendingPathComponent("Word"))
        _ = await wait { word.documents.items.count == 6 }

        // Colors: readable everywhere, and what is on screen follows at once.
        func light(_ color: NSColor) -> Double {
            let c = color.usingColorSpace(.sRGB)!
            func part(_ v: CGFloat) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * part(c.redComponent) + 0.7152 * part(c.greenComponent) + 0.0722 * part(c.blueComponent)
        }
        for palette in Palette.all {
            let colors = Theme.Colors(palette)
            var worst = 99.0
            for isDark in [false, true] { for back in [Theme.Part.content, .toolbar, .sidebar] {
                let a = light(colors.color(.accent, isDark: isDark)), b = light(colors.color(back, isDark: isDark))
                worst = min(worst, (max(a, b) + 0.05) / (min(a, b) + 0.05))
            } }
            check("\(palette.name) is readable: \(String(format: "%.1f", worst))", worst >= 3.8)
        }
        /// What is really in the layers, unlike the saved pictures, which draw everything again.
        func onScreen(_ view: NSView, _ x: CGFloat, _ y: CGFloat) -> NSColor? {
            guard let layer = view.layer, let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: map)?.cgContext else { return nil }
            context.translateBy(x: -x, y: -y)
            layer.render(in: context)
            return map.colorAt(x: 1, y: 1)
        }
        browser.go(to: .home); await pause(700)
        controller.content.notice.isHidden = true
        await save(window, "\(output)/readme-home.png")
        browser.go(to: .office(.word)); await pause(900)
        await save(window, "\(output)/readme-word.png")
        browser.go(to: .home); await pause(700)
        let side = bar.view
        window.displayIfNeeded()
        let before = onScreen(side, 6, 6)
        Theme.choose(Palette.all[1], saving: false); await pause()
        window.displayIfNeeded()
        let after = onScreen(side, 6, 6)
        check("what is on screen takes the new color: \(before?.description ?? "-") \(after?.description ?? "-")", before != nil && before != after)
        browser.go(to: .folder(base)); await pause()
        func steps() -> [Data] { controller.content.pathControl.pathItems.compactMap { $0.image?.tiffRepresentation } }
        let ocean = steps()
        Theme.choose(Palette.all[2], saving: false); await pause()
        let forest = steps() // all but the disk, which keeps its own color
        check("so does the path at the bottom: \(ocean.count) steps", ocean.count > 3 && ocean.count == forest.count && !zip(ocean, forest).dropFirst().contains(where: ==))
        browser.go(to: .home)
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: look)
            for palette in Palette.all {
                Theme.choose(palette, saving: false)
                await pause(60)
                await save(window, "\(output)/theme-\(palette.id)-\(look == .aqua ? "light" : "dark").png")
            }
        }
        window.appearance = NSAppearance(named: .darkAqua)
        Theme.choose(Palette.all[0], saving: false)

        var isDone = false
        let welcome = WelcomeViewController { isDone = true }, sheet = NSWindow(contentViewController: welcome)
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            sheet.appearance = NSAppearance(named: look)
            await save(sheet, "\(output)/welcome-\(look == .aqua ? "light" : "dark").png")
        }
        sheet.appearance = NSAppearance(named: .darkAqua)
        _ = welcome.swatches[1].accessibilityPerformPress(); await pause()
        check("a click tries the colors", Theme.palette.id == "ocean" && welcome.swatches.map(\.isChosen) == [false, true, false, false, false, false] && !isDone)
        await save(sheet, "\(output)/welcome-ocean-dark.png")

        let card = DownloadCard { _ in }
        var wanted = false
        card.show("Trove 0.2 is available", detail: "Update", icon: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage, visibly: false) { wanted = true }
        if let panel = card.panel, let tile = card.tile {
            panel.appearance = NSAppearance(named: .darkAqua)
            await save(panel, "\(output)/update-card-dark.png")
            _ = tile.accessibilityPerformPress()
        }
        check("the card for a new version", wanted && card.panel == nil)
        Theme.choose(Palette.all[0], saving: false)
    }

    private static func all<T: NSView>(_ kind: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + all(kind, in: $0) }
    }

    private static func tagDots(in view: NSView) -> [TagDotButton] {
        view.subviews.flatMap { ($0 as? TagDotButton).map { [$0] } ?? tagDots(in: $0) }
    }

    private static func lists(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.filter { !$0.isHidden || !($0.subviews.contains { $0 is TileGrid || $0 is CardRow }) }.flatMap(lists)
    }

    private static func save(_ window: NSWindow, _ path: String) async {
        try? await Task.sleep(for: .seconds(1))
        guard let frame = window.contentView?.superview ?? window.contentView, let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.layoutSubtreeIfNeeded()
        frame.cacheDisplay(in: frame.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
