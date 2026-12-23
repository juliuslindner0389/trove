import Foundation

/// A folder that was worked on with Claude.
public struct ClaudeProject: Equatable, Sendable {
    public let folder: URL
    public let name: String
    public let detail: String
    public let used: Date
    /// Code, as opposed to a few finished files.
    public let isCode: Bool
    /// The program it builds, if there is one to open.
    public let app: URL?
    /// The npm script that starts it, for projects without a program.
    public let script: String?
    public let icon: URL?
    public var canStart: Bool { app != nil || script != nil }
}

/// Finds projects through the folders Claude's sessions ran in. It only ever reads.
public enum ClaudeProjects {
    /// - Parameters:
    ///   - sessions: where the Claude app keeps a small file for each session.
    ///   - transcripts: where Claude Code keeps a folder for each project.
    ///   - programs: folders to look for finished apps with a project's name.
    public static func load(sessions: URL, transcripts: URL, programs: [URL]) -> [ClaudeProject] {
        let files = FileManager.default
        var places: [String: (used: Date, title: String)] = [:]
        func add(_ path: String, _ used: Date, _ title: String) {
            guard let folder = resolve(path) else { return }
            if let old = places[folder] { places[folder] = (max(old.used, used), old.used > used && !old.title.isEmpty ? old.title : title.isEmpty ? old.title : title) } else { places[folder] = (used, title) }
        }
        let walk = files.enumerator(at: sessions, includingPropertiesForKeys: nil)
        while let url = walk?.nextObject() as? URL {
            guard url.lastPathComponent.hasPrefix("local_"), url.pathExtension == "json", let session = json(url), let folder = session["cwd"] as? String else { continue }
            add(folder, Date(timeIntervalSince1970: (session["lastActivityAt"] as? Double ?? 0) / 1000), session["title"] as? String ?? "")
        }
        for project in (try? files.contentsOfDirectory(at: transcripts, includingPropertiesForKeys: nil)) ?? [] {
            let logs = ((try? files.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { $0.pathExtension == "jsonl" }
                .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            if let newest = logs.max(by: { $0.1 < $1.1 }), let folder = workingFolder(newest.0) { add(folder, newest.1, "") }
        }
        let apps = programs.flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "app" }
        // The same project can lie around twice, such as a first draft. The one used last counts.
        var names = Set<String>()
        return places.sorted { $0.value.used > $1.value.used }.compactMap { place in
            let project = describe(URL(fileURLWithPath: place.key, isDirectory: true), title: place.value.title, used: place.value.used, apps: apps)
            return names.insert(project.name.lowercased()).inserted ? project : nil
        }
    }

    private static func visible(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// Skips folders that are gone or empty, and steps into a folder that holds nothing but another one.
    private static func resolve(_ path: String) -> String? {
        let clean = URL(fileURLWithPath: path).standardizedFileURL.path
        guard clean != NSHomeDirectory(), clean != "/" else { return nil }
        let inside = visible(clean)
        guard let first = inside.first else { return nil }
        var isFolder: ObjCBool = false
        let only = clean + "/" + first
        if inside.count == 1, FileManager.default.fileExists(atPath: only, isDirectory: &isFolder), isFolder.boolValue, !visible(only).isEmpty { return only }
        return clean
    }

    private static func workingFolder(_ log: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? file.close() }
        let text = String(decoding: (try? file.read(upToCount: 200_000)) ?? Data(), as: UTF8.self)
        guard let start = text.range(of: "\"cwd\":\""), let end = text[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(text[start.upperBound..<end])
    }

    private static func json(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    static func describe(_ folder: URL, title: String, used: Date, apps: [URL]) -> ClaudeProject {
        let inside = visible(folder.path), files = FileManager.default
        func text(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        let package = json(folder.appendingPathComponent("package.json")), manifest = json(folder.appendingPathComponent("manifest.json"))
        let isExtension = manifest?["manifest_version"] != nil
        let isCode = package != nil || isExtension || inside.contains { ["project.yml", "Package.swift", "Cargo.toml", "pyproject.toml", "go.mod", "README.md"].contains($0) || $0.hasSuffix(".xcodeproj") }

        let lines = (text("README.md") ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let heading = lines.first { !$0.isEmpty }.flatMap { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : nil }
        let target = text("project.yml")?.components(separatedBy: .newlines).first { $0.hasPrefix("name:") }?.dropFirst(5).trimmingCharacters(in: .whitespaces)
        // A long heading is a sentence rather than a name.
        let name = (isExtension ? manifest?["name"] as? String : nil) ?? target ?? heading.flatMap { $0.count <= 30 ? $0 : nil }
            ?? (package?["name"] as? String) ?? (title.isEmpty ? folder.lastPathComponent : title)
        let about = (manifest?["description"] as? String) ?? (package?["description"] as? String)
            ?? lines.drop { $0.isEmpty || $0.hasPrefix("#") }.first { !$0.isEmpty && !$0.hasPrefix("<") && !$0.hasPrefix("!") && !$0.hasPrefix("[") }
        let detail = about.flatMap { $0.isEmpty ? nil : $0 } ?? (title == name ? "" : title)

        let app = builtApp(in: folder, name: name, isCode: isCode) ?? apps.first { $0.deletingPathExtension().lastPathComponent.lowercased() == name.lowercased() }
        let scripts = package?["scripts"] as? [String: String] ?? [:]
        let isReady = (package?["dependencies"] as? [String: Any] ?? [:]).isEmpty || files.fileExists(atPath: folder.path + "/node_modules")
        let script = app == nil && isReady ? ["dev", "start"].first { scripts[$0] != nil } : nil
        let icon = isExtension ? ["icons/icon128.png", "icon128.png", "icon.png"].map(folder.appendingPathComponent).first { files.fileExists(atPath: $0.path) } : nil
        return ClaudeProject(folder: folder, name: name, detail: detail, used: used, isCode: isCode, app: app, script: script, icon: icon)
    }

    /// The newest finished app up to two folders down, leaving out what build tools keep for themselves.
    /// Only code builds apps that go by another name; elsewhere they are just files, such as an installer.
    private static func builtApp(in folder: URL, name: String, isCode: Bool) -> URL? {
        var found: [URL] = []
        func look(_ place: URL, _ depth: Int) {
            for entry in visible(place.path) {
                let url = place.appendingPathComponent(entry)
                if entry.hasSuffix(".app") { found.append(url) } else if depth < 2, !["node_modules", "DerivedData", "Pods"].contains(entry), !entry.hasPrefix("derived"),
                    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { look(url, depth + 1) }
            }
        }
        look(folder, 0)
        let named = found.filter { $0.deletingPathExtension().lastPathComponent.lowercased() == name.lowercased() }
        func date(_ app: URL) -> Date { (try? app.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return (named.isEmpty && isCode ? found : named).max { date($0) < date($1) }
    }
}
