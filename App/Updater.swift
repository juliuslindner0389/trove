import AppKit
import FileCore
import Security

/// Looks for a newer version on GitHub, and puts it in place of this one when asked to.
@MainActor
final class Updater {
    /// "owner/name", set in Config/Signing.xcconfig. Without it there is nothing to look for.
    static let repository = (Bundle.main.object(forInfoDictionaryKey: "TroveRepository") as? String).flatMap { $0.contains("/") ? $0 : nil }
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// A newer version that was found.
    private(set) var found: AppRelease?
    /// Called when a check in the background finds something.
    var onFind: (AppRelease) -> Void = { _ in }
    private let activity = NSBackgroundActivityScheduler(identifier: "local.Trove.updates")
    private var isInstalling = false
    /// The new version, checked and waiting for Trove to quit.
    private var ready: (app: URL, folder: URL, release: AppRelease)?

    /// Looks right away and then once a day.
    func start() {
        guard Self.repository != nil else { return }
        Task { await lookQuietly() }
        activity.repeats = true
        activity.interval = 24 * 3600
        activity.schedule { [weak self] done in
            Task { @MainActor in await self?.lookQuietly(); done(.finished) }
        }
    }

    private func lookQuietly() async {
        guard let release = try? await latest(from: Self.patient), release.isNewer(than: Self.current), release != found else { return }
        found = release
        onFind(release)
    }

    /// At login the network may come later than Trove.
    private static let patient: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.waitsForConnectivity = true
        return URLSession(configuration: settings)
    }()

    private func latest(from session: URLSession = .shared) async throws -> AppRelease? {
        guard let repository = Self.repository, let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Trove", forHTTPHeaderField: "User-Agent")
        let (data, answer) = try await session.data(for: request)
        let status = (answer as? HTTPURLResponse)?.statusCode
        if status == 404 { throw Problem.notPublic }
        // GitHub allows only so many questions an hour, for example. That must not look like "up to date".
        guard status == 200, let release = AppRelease(github: data) else { throw Problem.noAnswer }
        return release
    }

    /// The menu item: always answers.
    func check() async {
        do {
            guard let release = try await latest(), release.isNewer(than: Self.current) else {
                return await tell("Trove is up to date", "Version \(Self.current)")
            }
            found = release
            await offer(release)
        } catch Problem.notPublic { await tell("Can’t check for updates", "There is no public version on GitHub.") }
        catch Problem.noAnswer { await tell("Can’t check for updates", "GitHub didn’t answer. Try again later.") }
        catch { await tell("Can’t check for updates", error.localizedDescription) }
    }

    func offer(_ release: AppRelease) async {
        let alert = NSAlert()
        alert.messageText = "Trove \(release.version) is available"
        alert.informativeText = "You have \(Self.current)."
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        let answer = await Self.outside { NSApp.activate(); return alert.runModal() }
        if answer == .alertFirstButtonReturn { await install(release) }
    }

    private func tell(_ title: String, _ text: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        _ = await Self.outside { NSApp.activate(); return alert.runModal() }
    }

    /// Runs something that waits for the user. Inside a task, the sync and everything else would wait as well.
    static func outside<T>(_ work: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { done in
            RunLoop.main.perform { MainActor.assumeIsolated { done.resume(returning: work()) } }
        }
    }

    // MARK: Installing

    enum Problem: Error { case notPublic, noAnswer, noDownload, notWritable, notTrusted }

    private func install(_ release: AppRelease) async {
        guard !isInstalling else { return }
        isInstalling = true
        defer { isInstalling = false }
        do {
            let new = try await fetch(release, for: Bundle.main.bundleURL)
            ready = (new.app, new.folder, release)
            await Self.outside { NSApp.terminate(nil) }
            // Still here, so files are being copied and Trove stays open.
            ready = nil
            try? FileManager.default.removeItem(at: new.folder)
        } catch {
            // Such as a copy built at home, which nobody but its owner can replace.
            NSWorkspace.shared.open(release.page)
        }
    }

    /// Loads the new app next to this one, and makes sure that it comes from the same maker.
    private func fetch(_ release: AppRelease, for app: URL) async throws -> (app: URL, folder: URL) {
        guard let download = release.download else { throw Problem.noDownload }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path), !app.path.contains("/AppTranslocation/") else { throw Problem.notWritable }
        let (packed, answer) = try await URLSession.shared.download(from: download)
        defer { try? FileManager.default.removeItem(at: packed) }
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.noDownload }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            try await Self.unpack(packed, into: folder)
            let new = folder.appendingPathComponent("Trove.app", isDirectory: true)
            guard Self.isFromSameMaker(new), let bundle = Bundle(url: new), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version else { throw Problem.notTrusted }
            return (new, folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private nonisolated static func unpack(_ packed: URL, into folder: URL) async throws {
        try await Task.detached {
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", packed.path, folder.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw Problem.noDownload }
        }.value
    }

    /// The new app has to be intact and signed with the same certificate as this one.
    nonisolated static func isFromSameMaker(_ app: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, rule: SecRequirement?, other: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other else { return false }
        return SecStaticCodeCheckValidity(other, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), rule) == errSecSuccess
    }

    /// Called when Trove quits for certain: puts the new version in place, which opens as soon as this one is gone.
    func finish() {
        guard let ready else { return }
        let app = Bundle.main.bundleURL
        if (try? FileManager.default.replaceItemAt(app, withItemAt: ready.app)) == nil { NSWorkspace.shared.open(ready.release.page) }
        try? FileManager.default.removeItem(at: ready.folder)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        try? helper.run()
    }
}
