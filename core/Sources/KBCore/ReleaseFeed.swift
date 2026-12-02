import Foundation

/// A product's `releases.json` on software.guldfisklabs.com: its releases, newest first, each with a download per
/// platform (`macos`, `windows`, `android`, `ios`). Reading is lenient, as the feed's readers must be: unknown fields
/// are ignored, optional ones may be missing or of the wrong type, and a release without a version is left out.
public struct ReleaseFeed: Decodable, Equatable, Sendable {
    /// The product page, for when a release has no download of its own.
    public var page: URL?
    public var releases: [Release]

    public struct Release: Decodable, Equatable, Sendable {
        public var version: String
        public var beta: Bool
        public var title: String?
        /// What is new, one plain-text line per entry.
        public var notes: [String]
        public var platforms: [String: Download]

        public init(version: String, beta: Bool = false, title: String? = nil, notes: [String] = [], platforms: [String: Download] = [:]) {
            self.version = version
            self.beta = beta
            self.title = title
            self.notes = notes
            self.platforms = platforms
        }

        enum CodingKeys: String, CodingKey { case version, beta, title, notes, platforms }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(String.self, forKey: .version).trimmingCharacters(in: .whitespaces)
            beta = (try? c.decodeIfPresent(Bool.self, forKey: .beta)) ?? false
            title = (try? c.decodeIfPresent(String.self, forKey: .title)).flatMap(ReleaseFeed.nonEmpty)
            notes = (try? c.decodeIfPresent([Lenient<String>].self, forKey: .notes))?
                .compactMap { $0.value.flatMap(ReleaseFeed.nonEmpty) } ?? []
            platforms = (try? c.decodeIfPresent([String: Lenient<Download>].self, forKey: .platforms))?
                .compactMapValues(\.value) ?? [:]
        }
    }

    /// One platform's download. A platform may have a store link instead of, or as well as, a file to download.
    public struct Download: Decodable, Equatable, Sendable {
        public var url: URL?
        public var store: URL?

        public init(url: URL? = nil, store: URL? = nil) {
            self.url = url
            self.store = store
        }

        enum CodingKeys: String, CodingKey { case url, store }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .url))
            store = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .store))
        }
    }

    public init(page: URL? = nil, releases: [Release]) {
        self.page = page
        self.releases = releases
    }

    enum CodingKeys: String, CodingKey { case page, releases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .page))
        releases = try c.decode([Lenient<Release>].self, forKey: .releases).compactMap(\.value)
    }

    public static func decode(_ data: Data) throws -> ReleaseFeed {
        try JSONDecoder().decode(ReleaseFeed.self, from: data)
    }

    /// The newest release for `platform`: the highest version that ships on it, whatever order the feed lists them in.
    public func newest(for platform: String) -> Release? {
        releases(for: platform).first?.release
    }

    /// The releases for `platform` newer than `version`, newest first, one per version.
    public func releases(for platform: String, newerThan version: AppVersion) -> [Release] {
        releases(for: platform).filter { $0.version > version }.map(\.release)
    }

    private func releases(for platform: String) -> [(release: Release, version: AppVersion)] {
        var seen: Set<AppVersion> = []
        return releases.compactMap { r -> (release: Release, version: AppVersion)? in
            guard r.platforms[platform] != nil, let v = AppVersion(r.version), seen.insert(v).inserted else { return nil }
            return (r, v)
        }
        .sorted { $0.version > $1.version }
    }

    static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Only web links: a download is opened in the browser.
    static func webURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}

/// Decodes `T`, or nothing when that value can't be read, so one bad element doesn't fail the whole list.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A dotted version number such as `0.1.0` or `1.2`. Missing parts count as 0, so `1.2` and `1.2.0` are the same
/// version, and each part compares as a number, so `0.10.0` is newer than `0.9.9`.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]
    public let description: String

    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        var parts: [Int] = []
        for piece in t.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(piece) else { return nil }
            parts.append(n)
        }
        guard !parts.isEmpty else { return nil }
        self.parts = parts
        description = t
    }

    private var significant: ArraySlice<Int> {
        let end = parts.lastIndex { $0 != 0 }.map { $0 + 1 } ?? 0
        return parts[..<end]
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { a.significant == b.significant }

    public func hash(into hasher: inout Hasher) { hasher.combine(Array(significant)) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }
}

/// What an update check offers: the newest release for this platform, when it is newer than the running app.
public struct UpdateOffer: Equatable, Sendable, Identifiable {
    /// The running app's version, as it gives it.
    public let running: String
    /// Every release newer than the running app, newest first. Never empty; the first is the one offered.
    public let releases: [ReleaseFeed.Release]
    /// The offered release's download for the platform, or the product page when it has none.
    public let downloadURL: URL?

    public var newest: ReleaseFeed.Release { releases[0] }
    public var id: String { newest.version }

    /// The newest release for `platform` in `feed`, with the ones between it and `running`; nil when nothing is newer.
    public init?(feed: ReleaseFeed, running: AppVersion, platform: String) {
        let newer = feed.releases(for: platform, newerThan: running)
        guard let newest = newer.first else { return nil }
        self.running = running.description
        releases = newer
        downloadURL = newest.platforms[platform]?.url ?? feed.page
    }

    /// The user chose Skip This Version for this release (`skipped` is what they skipped), so the check at launch
    /// stays quiet about it. A newer release than the skipped one is offered again.
    public func isSkipped(_ skipped: String?) -> Bool {
        guard let skipped, let s = AppVersion(skipped), let v = AppVersion(newest.version) else { return false }
        return s == v
    }
}

/// Why an update check failed, in words for the person who asked for it.
public enum UpdateCheckFailure: Error, Equatable, Sendable {
    case offline
    case unreachable(host: String)
    case httpStatus(Int, host: String)
    case unreadable(host: String)
    /// The running app has no version to compare, as when it runs from `swift run`.
    case noVersion

    /// What went wrong asking `host`: a network error, or anything else, which means the answer couldn't be read.
    public init(_ error: Error, host: String) {
        if let failure = error as? UpdateCheckFailure {
            self = failure
            return
        }
        guard let urlError = error as? URLError else {
            self = .unreadable(host: host)
            return
        }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: self = .offline
        case .badServerResponse, .cannotDecodeContentData, .cannotDecodeRawData, .cannotParseResponse, .zeroByteResource:
            self = .unreadable(host: host)
        default: self = .unreachable(host: host)
        }
    }

    public var message: String {
        switch self {
        case .offline: "This Mac isn't connected to the internet."
        case .unreachable(let host): "Mindmill couldn't reach \(host)."
        case .httpStatus(404, let host): "\(host) has no update information for Mindmill (HTTP 404)."
        case .httpStatus(let code, let host): "\(host) answered with an error (HTTP \(code))."
        case .unreadable(let host): "The update information from \(host) couldn't be read."
        case .noVersion: "This build of Mindmill has no version number to compare."
        }
    }
}

public enum UpdateCheck {
    public static let feedURL = URL(string: "https://software.guldfisklabs.com/mindmill/releases.json")!
    public static let productPage = URL(string: "https://software.guldfisklabs.com/mindmill/")!

    /// A plain User-Agent: the app and its version, nothing about the person or the Mac.
    public static func userAgent(version: String?) -> String {
        "Mindmill/\(version.flatMap(ReleaseFeed.nonEmpty) ?? "0")"
    }
}
