import Foundation
import KBCore
import Observation

/// A session on the owner's own Mindmill on another computer, open on screen: its transcript, kept up to date, and
/// replies to it.
@MainActor
@Observable
public final class RemoteTranscript {
    public let sessionID: String
    public private(set) var items: [RemoteSessionItem] = []
    public private(set) var session: RemoteSession?
    /// What the AI was refused in its last turn, while the session is blocked.
    public private(set) var denials: [String] = []
    public private(set) var loaded = false
    public private(set) var problem: String?

    @ObservationIgnored private weak var mindmill: RemoteMindmill?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var loading = false

    public init(sessionID: String, mindmill: RemoteMindmill) {
        self.sessionID = sessionID
        self.mindmill = mindmill
    }

    /// Loads it and keeps asking for what's new: often while it works, now and then otherwise.
    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.load()
                let busy = self.session?.busy == true || self.session?.state == .working
                try? await Task.sleep(for: .seconds(busy ? 2 : 6))
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// Loads the items not seen yet; the whole transcript again when it got shorter (a new conversation).
    public func load() async {
        guard let m = mindmill, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            var r = try await m.call("session.get", ["id": .string(sessionID), "since": .number(Double(items.count))])
            if (r["count"]?.int ?? 0) < items.count {
                items = []
                r = try await m.call("session.get", ["id": .string(sessionID), "since": 0])
            }
            let start = items.count
            items += (r["items"]?.array ?? []).enumerated().map { RemoteSessionItem.decode($1, index: start + $0) }
            session = r["session"].flatMap(RemoteSession.decode)
            denials = r["denials"]?.strings ?? []
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }

    public func send(_ text: String) async throws {
        guard let m = mindmill else { throw RemoteError.unavailable("Not connected.") }
        _ = try await m.call("session.send", ["id": .string(sessionID), "text": .string(text)])
        await load()
    }

    /// Saves it, or makes it incognito.
    public func setKeeping(_ k: SessionKeeping) async throws {
        guard let m = mindmill else { throw RemoteError.unavailable("Not connected.") }
        _ = try await m.call("session.keeping", ["id": .string(sessionID), "keeping": .string(k.rawValue)])
        await load()
    }

    /// Stops what the session is doing now.
    public func interrupt() async throws {
        guard let m = mindmill else { throw RemoteError.unavailable("Not connected.") }
        _ = try await m.call("session.stop", ["id": .string(sessionID)])
        await load()
    }
}
