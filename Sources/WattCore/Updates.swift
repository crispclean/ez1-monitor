import Foundation

/// A published WattBar version, from GitHub Releases.
public struct Release: Sendable, Equatable {
    public let version: String
    public let page: URL
    /// The release notes (the CHANGELOG section), in Markdown.
    public let notes: String
}

/// Looking for a newer WattBar. Only the app asks, at most a few times a day; GitHub
/// sees the request, nothing is sent about you or your devices.
public enum Updates {
    static let latestRelease = URL(string: "https://api.github.com/repos/crispclean/wattbar/releases/latest")!

    /// The latest release, or nil when GitHub can't be reached.
    public static func latest() async -> Release? {
        var request = URLRequest(url: latestRelease, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WattBar/\(wattBarVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> Release? {
        struct Payload: Decodable {
            let tagName: String
            let htmlUrl: URL
            let body: String?
            let draft: Bool?
            let prerelease: Bool?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let p = try? decoder.decode(Payload.self, from: data), p.draft != true, p.prerelease != true else { return nil }
        let version = p.tagName.hasPrefix("v") ? String(p.tagName.dropFirst()) : p.tagName
        return Release(version: version, page: p.htmlUrl, notes: p.body ?? "")
    }

    /// "2.10.0" is newer than "2.9.1": compared number by number.
    public static func isNewer(_ version: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let a = parts(version), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Homebrew's `brew`, when WattBar was installed with `brew install --cask`.
    public static var homebrew: String? {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let brew = "\(prefix)/bin/brew"
            if FileManager.default.isExecutableFile(atPath: brew),
               FileManager.default.fileExists(atPath: "\(prefix)/Caskroom/wattbar") { return brew }
        }
        return nil
    }
}
