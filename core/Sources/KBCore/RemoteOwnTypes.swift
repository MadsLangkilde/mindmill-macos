import Foundation

/// A session on the owner's own Mindmill on another computer, as `sessions.list` gives it.
public struct RemoteSession: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// `plan` or `build`.
    public var space: String
    /// solo/lead/member/overseer/assistant.
    public var role: String
    public var scope: String?
    public var state: CrewSessionState
    public var busy: Bool
    public var updated: Date
    public var count: Int
    public var needsYou: Bool
    public var archived: Bool
    /// A member's lead session.
    public var lead: String?
    public var factoryName: String?
    public var waitsFor: String?
    public var keeping: SessionKeeping?

    public var isBuild: Bool { space == "build" }

    public static func decode(_ v: JSONValue) -> RemoteSession? {
        guard let id = v["id"]?.string else { return nil }
        return RemoteSession(
            id: id, title: v["title"]?.string ?? "Session", space: v["space"]?.string ?? "build",
            role: v["role"]?.string ?? "solo", scope: v["scope"]?.string,
            state: v["state"]?.string.flatMap(CrewSessionState.init(rawValue:)) ?? .stopped,
            busy: v["busy"]?.bool ?? false, updated: Date(timeIntervalSince1970: v["updated"]?.double ?? 0),
            count: v["count"]?.int ?? 0, needsYou: v["needsYou"]?.bool ?? false, archived: v["archived"]?.bool ?? false,
            lead: v["lead"]?.string, factoryName: v["factory"]?["name"]?.string, waitsFor: v["waitsFor"]?.string,
            keeping: v["keeping"]?.string.flatMap(SessionKeeping.init(rawValue:)))
    }

    /// The sessions to list in a space, newest first, members under their lead and the overview session left out.
    public static func listed(_ all: [RemoteSession], space: String, scopes: Set<String>?) -> [RemoteSession] {
        let shown = all.filter { s in
            s.space == space && !s.archived && s.role != "overseer"
                && (scopes.map { v in s.scope.map(v.contains) ?? false } ?? true)
        }
        let ids = Set(shown.map(\.id))
        let tops = shown.filter { $0.lead == nil || !ids.contains($0.lead!) }.sorted { $0.updated > $1.updated }
        return tops.flatMap { t in [t] + shown.filter { $0.lead == t.id }.sorted { $0.updated > $1.updated } }
    }
}

/// One line of a remote session's transcript (`session.get` `items[]`).
public struct RemoteSessionItem: Equatable, Sendable, Identifiable {
    /// Its place in the transcript.
    public var id: Int
    /// user/assistant/error/status/tool/limit.
    public var role: String
    public var text: String
    public var at: Date?
    /// A reply's options to look at: their folder on that Mindmill (`preview.get`) and titles.
    public var previews: Previews?

    public struct Previews: Equatable, Sendable {
        public var id: String
        public var titles: [String]
    }

    public static func decode(_ v: JSONValue, index: Int) -> RemoteSessionItem {
        RemoteSessionItem(id: index, role: v["role"]?.string ?? "status", text: v["text"]?.string ?? "",
                          at: v["at"]?.string.flatMap { ISO8601DateFormatter().date(from: $0) },
                          previews: v["previews"]?["id"]?.string.map { Previews(id: $0, titles: v["previews"]?["titles"]?.strings ?? []) })
    }
}

extension KBIndex {
    /// The other computer's projects and scopes from `projects.config.get`, as an index without entries, so the
    /// project selector and scope filters work on them as on this Mac's.
    public static func remote(_ config: JSONValue) -> KBIndex {
        var scopes: [KBProject] = []
        var groups: [KBGroup] = []
        for p in config["projects"]?.array ?? [] {
            guard let gid = p["id"]?.string else { continue }
            let mine = (p["scopes"]?.array ?? []).compactMap { s -> KBProject? in
                guard let id = s["id"]?.string else { return nil }
                return KBProject(id: id, title: s["title"]?.string ?? id, paths: s["paths"]?.strings ?? [], group: gid,
                                 wide: s["wide"]?.bool ?? false, includes: s["includes"]?.strings ?? [])
            }
            scopes += mine
            groups.append(KBGroup(id: gid, title: p["title"]?.string ?? gid, scopes: mine.map(\.id)))
        }
        var index = KBIndex(root: URL(fileURLWithPath: "/"), projects: scopes, entries: [:], groups: groups)
        // Every Mindmill that can share is on the split layout, where the project-wide scope shows everything.
        index.overviewSpansAll = true
        return index
    }
}

extension CrewSessionState {
    /// The status pill a session in this state shows.
    public var status: SessionStatus {
        switch self {
        case .working: .running
        case .waiting: .needsInput
        case .blocked: .needsPermission
        case .idle: .idle
        case .stopped: .notRunning
        }
    }
}

/// An entry in another Mindmill's `entries.list`.
public struct RemoteEntrySummary: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var date: String
    public var summary: String
    public var scope: String

    public static func decode(_ v: JSONValue) -> RemoteEntrySummary? {
        guard let id = v["id"]?.string else { return nil }
        return RemoteEntrySummary(id: id, title: v["title"]?.string ?? id, date: v["date"]?.string ?? "",
                                  summary: v["summary"]?.string ?? "", scope: v["scope"]?.string ?? "")
    }
}
