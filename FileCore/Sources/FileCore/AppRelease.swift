import Foundation

/// A version of the app published on GitHub.
public struct AppRelease: Equatable, Sendable {
    public let version: String
    /// Its page, for people to read.
    public let page: URL
    /// The packed app.
    public let download: URL?

    /// Reads GitHub's answer about the latest release.
    public init?(github data: Data) {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String, html_url: URL, assets: [Asset]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), !Self.numbers(answer.tag_name).isEmpty,
              Self.isGitHub(answer.html_url) else { return nil }
        version = String(answer.tag_name.drop { !$0.isNumber })
        page = answer.html_url
        download = answer.assets.first { $0.name.lowercased().hasSuffix(".zip") && Self.isGitHub($0.browser_download_url) }?.browser_download_url
    }

    public func isNewer(than current: String) -> Bool {
        let new = Self.numbers(version), old = Self.numbers(current)
        for i in 0..<max(new.count, old.count) {
            let a = i < new.count ? new[i] : 0, b = i < old.count ? old[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int] {
        version.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
    }
    private static func isGitHub(_ url: URL) -> Bool { url.scheme == "https" && url.host() == "github.com" }
}
