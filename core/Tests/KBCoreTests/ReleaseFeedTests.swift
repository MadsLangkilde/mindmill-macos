import Foundation
import Testing
@testable import KBCore

struct ReleaseFeedTests {
    static let sample = """
    {
      "schema": 1,
      "product": "mindmill",
      "name": "Mindmill",
      "page": "https://software.guldfisklabs.com/mindmill/",
      "releases": [
        {
          "version": "0.1.0",
          "build": 1,
          "date": "2026-12-01",
          "beta": true,
          "title": "First public beta",
          "notes": ["What is new, one plain-text line per entry."],
          "platforms": {
            "macos": {
              "url": "https://software.guldfisklabs.com/downloads/mindmill/0.1.0/Mindmill-0.1.0.dmg",
              "size": 48234567,
              "sha256": "…",
              "minimumSystem": "14.0",
              "architectures": ["arm64"]
            },
            "android": {
              "url": "https://software.guldfisklabs.com/downloads/mindmill/0.1.0/Mindmill-0.1.0.apk",
              "size": 30123456,
              "sha256": "…",
              "minimumSystem": "10"
            }
          }
        }
      ]
    }
    """

    static func feed(_ json: String) throws -> ReleaseFeed {
        try ReleaseFeed.decode(Data(json.utf8))
    }

    static func release(_ version: String, platforms: [String] = ["macos"], beta: Bool = false, notes: [String] = []) -> ReleaseFeed.Release {
        let downloads = Dictionary(uniqueKeysWithValues: platforms.map {
            ($0, ReleaseFeed.Download(url: URL(string: "https://example.com/\(version)/\($0)")))
        })
        return ReleaseFeed.Release(version: version, beta: beta, notes: notes, platforms: downloads)
    }

    static func v(_ s: String) throws -> AppVersion {
        try #require(AppVersion(s))
    }

    // MARK: Reading the feed

    @Test func readsTheDocumentedFeed() throws {
        let feed = try Self.feed(Self.sample)
        #expect(feed.page?.absoluteString == "https://software.guldfisklabs.com/mindmill/")
        #expect(feed.releases.count == 1)
        let r = feed.releases[0]
        #expect(r.version == "0.1.0")
        #expect(r.beta)
        #expect(r.title == "First public beta")
        #expect(r.notes == ["What is new, one plain-text line per entry."])
        #expect(Set(r.platforms.keys) == ["macos", "android"])
        #expect(r.platforms["macos"]?.url?.absoluteString == "https://software.guldfisklabs.com/downloads/mindmill/0.1.0/Mindmill-0.1.0.dmg")
    }

    @Test func optionalFieldsMayBeMissing() throws {
        let feed = try Self.feed(#"{"releases": [{"version": "0.2", "platforms": {"macos": {}}}]}"#)
        #expect(feed.page == nil)
        let r = try #require(feed.releases.first)
        #expect(r.version == "0.2")
        #expect(!r.beta)
        #expect(r.title == nil)
        #expect(r.notes.isEmpty)
        #expect(r.platforms["macos"] == ReleaseFeed.Download())
    }

    @Test func unknownFieldsAndWrongTypesAreIgnored() throws {
        let feed = try Self.feed("""
        {"schema": 1, "future": {"x": [1, 2]}, "page": 42,
         "releases": [{"version": "1.0", "beta": "yes", "title": 7, "notes": ["One", 3, "  ", "Two"],
                       "channel": "stable", "platforms": {"macos": {"store": "https://apps.apple.com/app/1", "delta": true}, "linux": "soon"}}]}
        """)
        #expect(feed.page == nil)
        let r = try #require(feed.releases.first)
        #expect(!r.beta)
        #expect(r.title == nil)
        #expect(r.notes == ["One", "Two"])
        #expect(r.platforms.keys.sorted() == ["macos"])
        #expect(r.platforms["macos"]?.url == nil)
        #expect(r.platforms["macos"]?.store?.absoluteString == "https://apps.apple.com/app/1")
    }

    @Test func aReleaseWithoutAVersionIsLeftOut() throws {
        let feed = try Self.feed(#"{"releases": [{"title": "No version"}, "junk", {"version": "0.3.0", "platforms": {"macos": {}}}]}"#)
        #expect(feed.releases.map(\.version) == ["0.3.0"])
    }

    @Test func onlyWebLinksAreKept() throws {
        let feed = try Self.feed(#"{"page": "file:///etc/passwd", "releases": [{"version": "1", "platforms": {"macos": {"url": "javascript:alert(1)"}}}]}"#)
        #expect(feed.page == nil)
        #expect(feed.releases[0].platforms["macos"]?.url == nil)
    }

    @Test func aFeedWithoutReleasesCantBeRead() {
        #expect(throws: (any Error).self) { try Self.feed(#"{"schema": 1}"#) }
        #expect(throws: (any Error).self) { try Self.feed("<html>Not found</html>") }
    }

    // MARK: Versions

    @Test func versionsCompareAsDottedNumbers() throws {
        let v = Self.v
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("1.2.0.0") == v("1.2"))
        #expect(try v("0.10.0") > v("0.9.9"))
        #expect(try v("0.2.0") > v("0.1.0"))
        #expect(try v("1") > v("0.99.99"))
        #expect(try v("1.0.1") > v("1"))
        #expect(try !(v("1.2") < v("1.2.0")))
        #expect(try Set([v("1.2"), v("1.2.0")]).count == 1)
        #expect(try v(" 0.1.0 ").description == "0.1.0")
    }

    @Test func onlyDottedNumbersAreVersions() {
        for bad in ["", "dev", "1.2-beta", "v1.2", "1..2", "1.2.", ".1", "1.-2", "+1", "1.2 beta"] {
            #expect(AppVersion(bad) == nil, "\(bad)")
        }
    }

    // MARK: Picking a release

    @Test func theNewestReleaseIsTheHighestVersionOnThePlatform() {
        let feed = ReleaseFeed(releases: [
            Self.release("0.4.0", platforms: ["android"]),
            Self.release("0.2.0"),
            Self.release("0.10.0"),
            Self.release("0.9.0", platforms: ["macos", "windows"]),
        ])
        #expect(feed.newest(for: "macos")?.version == "0.10.0")
        #expect(feed.newest(for: "windows")?.version == "0.9.0")
        #expect(feed.newest(for: "android")?.version == "0.4.0")
        #expect(feed.newest(for: "ios") == nil)
    }

    @Test func releasesWithoutAVersionNumberArePassedOver() {
        let feed = ReleaseFeed(releases: [Self.release("next"), Self.release("0.1.0")])
        #expect(feed.newest(for: "macos")?.version == "0.1.0")
    }

    @Test func theReleasesBetweenTheRunningVersionAndTheNewest() throws {
        let feed = ReleaseFeed(releases: [
            Self.release("0.4.0"),
            Self.release("0.3.1", platforms: ["android"]),
            Self.release("0.3.0"),
            Self.release("0.2.0"),
            Self.release("0.1.0"),
        ])
        let running = try Self.v("0.2")
        #expect(feed.releases(for: "macos", newerThan: running).map(\.version) == ["0.4.0", "0.3.0"])
        #expect(feed.releases(for: "macos", newerThan: try Self.v("0.4.0")).isEmpty)
    }

    @Test func aRepeatedVersionCountsOnce() throws {
        let feed = ReleaseFeed(releases: [Self.release("0.2.0", notes: ["First"]), Self.release("0.2", notes: ["Second"])])
        let newer = feed.releases(for: "macos", newerThan: try Self.v("0.1.0"))
        #expect(newer.map(\.notes) == [["First"]])
    }

    // MARK: The offer

    @Test func offersTheNewestReleaseWithItsDownload() throws {
        let feed = ReleaseFeed(page: URL(string: "https://example.com/page"), releases: [
            Self.release("0.3.0", beta: true, notes: ["Three"]),
            Self.release("0.2.0", notes: ["Two"]),
        ])
        let offer = try #require(UpdateOffer(feed: feed, running: try Self.v("0.1.0"), platform: "macos"))
        #expect(offer.running == "0.1.0")
        #expect(offer.newest.version == "0.3.0")
        #expect(offer.newest.beta)
        #expect(offer.releases.map(\.notes) == [["Three"], ["Two"]])
        #expect(offer.downloadURL?.absoluteString == "https://example.com/0.3.0/macos")
    }

    @Test func withoutADownloadLinkTheOfferPointsAtThePage() throws {
        let feed = ReleaseFeed(page: URL(string: "https://example.com/page"),
                               releases: [ReleaseFeed.Release(version: "0.2.0", platforms: ["macos": ReleaseFeed.Download()])])
        let offer = try #require(UpdateOffer(feed: feed, running: try Self.v("0.1.0"), platform: "macos"))
        #expect(offer.downloadURL?.absoluteString == "https://example.com/page")
    }

    @Test func nothingIsOfferedWhenTheAppIsUpToDate() throws {
        let feed = ReleaseFeed(releases: [Self.release("0.2.0"), Self.release("0.3.0", platforms: ["android"])])
        #expect(UpdateOffer(feed: feed, running: try Self.v("0.2"), platform: "macos") == nil)
        #expect(UpdateOffer(feed: feed, running: try Self.v("0.5.0"), platform: "macos") == nil)
        #expect(UpdateOffer(feed: ReleaseFeed(releases: []), running: try Self.v("0.1.0"), platform: "macos") == nil)
    }

    @Test func aSkippedVersionStaysQuietUntilANewerOneComes() throws {
        let running = try Self.v("0.1.0")
        let first = try #require(UpdateOffer(feed: ReleaseFeed(releases: [Self.release("0.2.0")]), running: running, platform: "macos"))
        #expect(first.isSkipped("0.2.0"))
        #expect(first.isSkipped("0.2"))
        #expect(!first.isSkipped(nil))
        #expect(!first.isSkipped("0.1.5"))
        let later = try #require(UpdateOffer(feed: ReleaseFeed(releases: [Self.release("0.3.0"), Self.release("0.2.0")]), running: running, platform: "macos"))
        #expect(!later.isSkipped("0.2.0"))
    }

    // MARK: Failures

    @Test func failuresSayWhy() {
        let host = "software.guldfisklabs.com"
        #expect(UpdateCheckFailure(URLError(.cannotFindHost), host: host) == .unreachable(host: host))
        #expect(UpdateCheckFailure(URLError(.timedOut), host: host) == .unreachable(host: host))
        #expect(UpdateCheckFailure(URLError(.notConnectedToInternet), host: host) == .offline)
        #expect(UpdateCheckFailure(URLError(.cannotParseResponse), host: host) == .unreadable(host: host))
        #expect(UpdateCheckFailure(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "")), host: host) == .unreadable(host: host))
        #expect(UpdateCheckFailure(UpdateCheckFailure.httpStatus(500, host: host), host: host) == .httpStatus(500, host: host))
        #expect(UpdateCheckFailure.unreachable(host: host).message == "Mindmill couldn't reach software.guldfisklabs.com.")
        #expect(UpdateCheckFailure.httpStatus(404, host: host).message.contains("HTTP 404"))
    }

    @Test func theUserAgentIsJustTheAppAndItsVersion() {
        #expect(UpdateCheck.userAgent(version: "0.1.0") == "Mindmill/0.1.0")
        #expect(UpdateCheck.userAgent(version: nil) == "Mindmill/0")
    }
}
