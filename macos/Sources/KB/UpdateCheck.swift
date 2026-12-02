import AppKit
import KBCore
import Observation
import SwiftUI

/// Asks software.guldfisklabs.com whether a newer Mindmill is out (`UpdateCheck.feedURL`): once a few seconds after
/// launch, quietly and never about a version the user skipped, and whenever they pick Mindmill → Check for Updates….
@MainActor
@Observable
final class UpdateChecker {
    static let skippedVersionKey = "updateSkippedVersion"
    static let platform = "macos"

    /// A newer release; the update popup shows while it is set.
    var offer: UpdateOffer?
    /// What Check for Updates… found when there was nothing to offer.
    var result: UpdateCheckResult?
    private(set) var isChecking = false
    @ObservationIgnored private var launchCheckStarted = false
    /// No cookies or cache kept between checks.
    private static let session = URLSession(configuration: .ephemeral)

    static var runningVersion: String? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func checkAtLaunch() {
        guard !launchCheckStarted else { return }
        launchCheckStarted = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard case .success(let found?) = await Self.check(), offer == nil,
                  !found.isSkipped(UserDefaults.standard.string(forKey: Self.skippedVersionKey)) else { return }
            offer = found
        }
    }

    /// From the menu: shows the offer even for a skipped version, and otherwise says it's the newest or why it failed.
    func checkNow() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            let outcome = await Self.check()
            isChecking = false
            switch outcome {
            case .success(let found?): offer = found
            case .success(nil): result = .upToDate(Self.runningVersion ?? "")
            case .failure(let failure): result = .failed(failure.message)
            }
        }
    }

    func download(_ offer: UpdateOffer) {
        NSWorkspace.shared.open(offer.downloadURL ?? UpdateCheck.productPage)
        self.offer = nil
    }

    func skip(_ offer: UpdateOffer) {
        UserDefaults.standard.set(offer.newest.version, forKey: Self.skippedVersionKey)
        self.offer = nil
    }

    /// Reads the feed and finds what is newer than this Mindmill: nil when nothing is.
    static func check() async -> Result<UpdateOffer?, UpdateCheckFailure> {
        let url = UpdateCheck.feedURL
        let host = url.host ?? url.absoluteString
        guard let version = runningVersion, let running = AppVersion(version) else { return .failure(.noVersion) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(UpdateCheck.userAgent(version: version), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(.httpStatus(http.statusCode, host: host))
            }
            return .success(UpdateOffer(feed: try ReleaseFeed.decode(data), running: running, platform: platform))
        } catch {
            return .failure(UpdateCheckFailure(error, host: host))
        }
    }
}

/// What Check for Updates… says when there is nothing to offer.
enum UpdateCheckResult: Equatable {
    case upToDate(String)
    case failed(String)

    var title: String {
        switch self {
        case .upToDate(let version): "Mindmill \(version) is the newest version."
        case .failed: "Couldn't Check for Updates"
        }
    }

    var message: String? {
        if case .failed(let why) = self { return why }
        return nil
    }
}

/// The update popup and the menu check's answer, on the main window, and the check a few seconds after launch.
struct UpdatePrompts: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var updates = model.updates
        content
            .sheet(item: $updates.offer) { UpdateSheet(offer: $0) }
            .alert(
                updates.result?.title ?? "",
                isPresented: Binding(get: { updates.result != nil }, set: { if !$0 { updates.result = nil } }),
                presenting: updates.result
            ) { _ in
                Button("OK", role: .cancel) { updates.result = nil }
            } message: { result in
                if let message = result.message { Text(message) }
            }
            .onAppear { updates.checkAtLaunch() }
    }
}

/// Mindmill → Check for Updates…: brings the main window forward, where the answer shows.
struct CheckForUpdatesButton: View {
    let updates: UpdateChecker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Check for Updates…") {
            openWindow(id: "main")
            updates.checkNow()
        }
        .disabled(updates.isChecking)
    }
}

/// A newer Mindmill is out: what's new since this one, newest first, and Download, Skip This Version or Later.
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    let offer: UpdateOffer

    var body: some View {
        let updates = model.updates
        let grouped = offer.releases.count > 1
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Mindmill \(offer.newest.version) is available")
                            .font(.title2.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if offer.newest.beta { BetaChip() }
                    }
                    Text("You have \(offer.running)").foregroundStyle(.secondary)
                }
            }
            if offer.releases.contains(where: { !$0.notes.isEmpty || $0.title != nil }) {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(offer.releases, id: \.version) { ReleaseNotesView(release: $0, showsVersion: grouped) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(maxHeight: 320)
            }
            Divider()
            HStack(spacing: 10) {
                Button("Skip This Version") { updates.skip(offer) }
                    .help("Mindmill won't bring up \(offer.newest.version) again when it opens. Check for Updates… still shows it.")
                Spacer()
                Button("Later") { updates.offer = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Download") { updates.download(offer) }
                    .keyboardShortcut(.defaultAction)
                    .help("Opens the download in your browser")
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

private struct ReleaseNotesView: View {
    let release: ReleaseFeed.Release
    /// More than one release is newer, so each one's notes go under its version.
    let showsVersion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let heading {
                Text(heading).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(release.notes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var heading: String? {
        guard showsVersion else { return release.title }
        return release.version + (release.beta ? " beta" : "") + (release.title.map { " · \($0)" } ?? "")
    }
}

private struct BetaChip: View {
    var body: some View {
        Text("Beta")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}
