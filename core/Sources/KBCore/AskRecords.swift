import Foundation

/// One of the Ask window's conversations (questions and cited answers in a scope), kept so it can be read and
/// continued after Mindmill restarts. An incognito conversation is never kept.
public struct AskRecord: Codable, Identifiable, Equatable, Sendable {
    public struct Turn: Codable, Equatable, Sendable {
        public var question: String
        /// The sources it was limited to, when not all.
        public var sources: [String]?
        /// The answer as it came, with its citations; nil while it was being answered.
        public var raw: String?
        public var error: String?
        /// The inbox fact it was proposed as.
        public var savedAs: String?
        /// Asked by picking one of the previous answer's choices.
        public var viaChoice: Bool?
        /// The choices picked from this answer.
        public var picked: [String]?

        public init(question: String, sources: [String]? = nil, raw: String? = nil, error: String? = nil, savedAs: String? = nil,
                    viaChoice: Bool? = nil, picked: [String]? = nil) {
            self.question = question
            self.sources = sources
            self.raw = raw
            self.error = error
            self.savedAs = savedAs
            self.viaChoice = viaChoice
            self.picked = picked
        }
    }

    public var id: String
    public var project: String
    /// Claude's own session, for `--resume`.
    public var claudeSessionID: String?
    public var created: Date
    public var updated: Date
    public var turns: [Turn]

    public init(id: String = UUID().uuidString.lowercased(), project: String, claudeSessionID: String? = nil,
                created: Date = Date(), updated: Date = Date(), turns: [Turn] = []) {
        self.id = id
        self.project = project
        self.claudeSessionID = claudeSessionID
        self.created = created
        self.updated = updated
        self.turns = turns
    }

    /// The last question asked, for lists.
    public var title: String {
        let q = (turns.last { $0.viaChoice != true } ?? turns.last)?.question ?? ""
        return q.count > 80 ? String(q.prefix(77)) + "…" : q
    }

    /// What a turn that was cut off says once it is read back.
    public static let unanswered = "Mindmill closed before this was answered. Ask it again."
}

public enum AskStore {
    /// Conversations not touched for this long are dropped when the list is saved.
    public static let keepDays = 60
    public static let maxConversations = 100

    public static func load(from url: URL) -> [AskRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([AskRecord].self, from: data)) ?? []).sorted { $0.updated > $1.updated }
    }

    /// Keeps the conversations that have questions, newest first, without the old ones.
    public static func pruned(_ records: [AskRecord], now: Date = Date()) -> [AskRecord] {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        return Array(records.filter { !$0.turns.isEmpty && $0.updated >= cutoff }.sorted { $0.updated > $1.updated }.prefix(maxConversations))
    }

    public static func save(_ records: [AskRecord], to url: URL, now: Date = Date()) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(pruned(records, now: now)).write(to: url, options: .atomic)
    }

    /// Puts `record` in the list in place of the one with its id, or adds it.
    public static func upsert(_ record: AskRecord, into list: inout [AskRecord]) {
        if let i = list.firstIndex(where: { $0.id == record.id }) { list[i] = record } else { list.insert(record, at: 0) }
    }
}
