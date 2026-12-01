import Foundation
import KBCore
import Observation

/// The plan's usage as Claude Code last reported it, and the limit while one is reached. Every window and phone shows
/// it; while a limit holds nobody can send a session a message and the factories start nothing new, and once it
/// resets the sessions it stopped carry on by themselves (`SessionHub.resumeAfterLimit`).
@MainActor
@Observable
public final class UsageCenter {
    public private(set) var usage: ClaudeUsage?
    /// The limit that is reached, until sessions may carry on (`ClaudeLimit.resumeAt`).
    public private(set) var limit: ClaudeLimit?

    @ObservationIgnored unowned let engine: MindmillEngine
    @ObservationIgnored var storeURL: URL
    @ObservationIgnored private var loaded = false
    /// Called after usage or the limit changes.
    @ObservationIgnored public var onChange: [() -> Void] = []

    init(engine: MindmillEngine, storeURL: URL) {
        self.engine = engine
        self.storeURL = storeURL
        loadIfNeeded()
    }

    public var isLimited: Bool {
        loadIfNeeded()
        return limit != nil
    }

    private struct Stored: Codable {
        var usage: ClaudeUsage?
        var limit: ClaudeLimit?
    }

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: storeURL), let s = try? d.decode(Stored.self, from: data) else { return }
        usage = s.usage
        limit = s.limit
    }

    private func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(Stored(usage: usage, limit: limit)) else { return }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: .atomic)
    }

    /// What Claude Code reported with a turn.
    public func record(_ u: ClaudeUsage) {
        loadIfNeeded()
        usage = u
        if let l = u.limit {
            reached(l)
            return
        }
        // A turn went through: the limit is over, unless this report is older news than the reset it waits for.
        if let l = limit, l.resetsAt.map({ Date() >= $0 }) ?? true {
            lifted()
            return
        }
        save()
        changed()
    }

    /// A turn stopped at a limit.
    public func reached(_ l: ClaudeLimit) {
        loadIfNeeded()
        var l = l
        if l.resetsAt == nil {
            l.resetsAt = limit?.resetsAt ?? usage?.windows.first { $0.id == l.kind || $0.isRejected }?.resetsAt
        }
        if l.kind == nil { l.kind = limit?.kind ?? usage?.limit?.kind }
        let isNew = limit == nil
        if let old = limit { l.since = min(old.since, l.since) }
        guard l != limit else { return }
        limit = l
        save()
        changed()
        if isNew {
            engine.platform.notifier?.notify(title: "\(Brain.name)'s limit is reached", body: l.text(brain: Brain.name), action: nil)
        }
    }

    /// The crew tick: once the limit has reset, the sessions it stopped carry on.
    func tick(now: Date = Date()) {
        guard let l = limit, l.isOver(now: now) else { return }
        lifted()
    }

    private func lifted() {
        limit = nil
        save()
        changed()
        engine.sessions.resumeAfterLimit()
    }

    private func changed() {
        for hook in onChange { hook() }
        let remote = engine.remote
        if !remote.connected.isEmpty || !remote.desktops.isEmpty { remote.broadcast("usage.changed", json()) }
    }

    /// `usage.get` and the `usage.changed` event, per docs/remote-api.md.
    public func json(now: Date = Date()) -> JSONValue {
        loadIfNeeded()
        var o: [String: JSONValue] = ["limited": .bool(limit != nil)]
        if let limit {
            var l: [String: JSONValue] = ["title": .string(ClaudeUsage.title(limit.kind ?? "usage")),
                                          "text": .string(limit.text(brain: Brain.name, now: now)),
                                          "resumeAt": .number(limit.resumeAt.timeIntervalSince1970),
                                          "since": .number(limit.since.timeIntervalSince1970)]
            if let at = limit.resetsAt { l["resetsAt"] = .number(at.timeIntervalSince1970) }
            o["limit"] = .object(l)
        }
        if let usage {
            o["checked"] = .number(usage.at.timeIntervalSince1970)
            o["windows"] = .array(usage.windows.map { w in
                var x: [String: JSONValue] = ["id": .string(w.id), "title": .string(w.title), "status": .string(w.status ?? "allowed")]
                if let p = w.percent(now: now) { x["percent"] = .number(Double(p)) }
                if let r = w.resetsAt, r > now { x["resetsAt"] = .number(r.timeIntervalSince1970) }
                return .object(x)
            })
        } else {
            o["windows"] = []
        }
        o["brain"] = .string(Brain.name)
        return .object(o)
    }
}
