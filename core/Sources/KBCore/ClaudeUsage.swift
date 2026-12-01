import Foundation

/// How much of the plan's usage limits is used, from the `rate_limit_event` lines Claude Code writes with each turn
/// (`--output-format stream-json`), and whether a limit is reached.
public struct ClaudeUsage: Codable, Equatable, Sendable {
    /// One limit window: the 5-hour one, the weekly one, the weekly one for a model.
    public struct Window: Codable, Equatable, Sendable, Identifiable {
        /// `five_hour`, `seven_day`, `seven_day_opus`, …
        public var id: String
        /// 0…1; nil when Claude Code didn't say.
        public var utilization: Double?
        public var resetsAt: Date?
        /// `allowed`, `allowed_warning` or `rejected`.
        public var status: String?

        public init(id: String, utilization: Double? = nil, resetsAt: Date? = nil, status: String? = nil) {
            self.id = id
            self.utilization = utilization
            self.resetsAt = resetsAt
            self.status = status
        }

        public var title: String { ClaudeUsage.title(id) }
        public var isRejected: Bool { status == "rejected" }

        /// Used so far, in whole percent; 0 once the window has reset.
        public func percent(now: Date = Date()) -> Int? {
            if let resetsAt, resetsAt <= now { return 0 }
            return utilization.map { Int(($0 * 100).rounded()) }
        }
    }

    /// `allowed`, `allowed_warning` or `rejected` for the window that binds now.
    public var status: String
    /// The window that binds now, as `Window.id`.
    public var limitType: String?
    public var resetsAt: Date?
    public var windows: [Window]
    /// When Claude Code said so.
    public var at: Date

    public init(status: String, limitType: String? = nil, resetsAt: Date? = nil, windows: [Window] = [], at: Date = Date()) {
        self.status = status
        self.limitType = limitType
        self.resetsAt = resetsAt
        self.windows = windows
        self.at = at
    }

    public var isRejected: Bool { status == "rejected" || windows.contains(where: \.isRejected) }

    /// The `rate_limit_info` of a `rate_limit_event` line.
    public static func parse(_ info: [String: Any], at: Date = Date()) -> ClaudeUsage? {
        func date(_ v: Any?) -> Date? {
            guard let n = (v as? NSNumber)?.doubleValue, n > 0 else { return nil }
            return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n)
        }
        guard let status = info["status"] as? String else { return nil }
        let type = info["rateLimitType"] as? String
        var windows: [Window] = []
        for (id, value) in info["unifiedWindows"] as? [String: Any] ?? [:] {
            guard let w = value as? [String: Any] else { continue }
            windows.append(Window(id: id, utilization: (w["utilization"] as? NSNumber)?.doubleValue, resetsAt: date(w["resetsAt"]),
                                  status: w["status"] as? String))
        }
        if windows.isEmpty, let type {
            windows = [Window(id: type, utilization: (info["utilization"] as? NSNumber)?.doubleValue, resetsAt: date(info["resetsAt"]),
                              status: status)]
        }
        windows.sort { order($0.id) < order($1.id) }
        return ClaudeUsage(status: status, limitType: type, resetsAt: date(info["resetsAt"]), windows: windows, at: at)
    }

    static func order(_ id: String) -> Int {
        switch id {
        case "five_hour": return 0
        case "seven_day": return 1
        default: return 2
        }
    }

    public static func title(_ id: String) -> String {
        switch id {
        case "five_hour": return "5-hour"
        case "seven_day": return "Weekly"
        case "seven_day_opus": return "Weekly Opus"
        case "seven_day_sonnet": return "Weekly Sonnet"
        default:
            if id.hasPrefix("seven_day_") { return "Weekly " + id.dropFirst(10).capitalized }
            return id.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// The limit that is reached, and when it resets; nil while there's room.
    public var limit: ClaudeLimit? {
        guard isRejected else { return nil }
        let w = windows.first { $0.isRejected } ?? windows.first { $0.id == limitType }
        return ClaudeLimit(kind: w?.id ?? limitType, resetsAt: w?.resetsAt ?? resetsAt, since: at)
    }
}

/// A usage limit that is reached: what it is, and when work can go on.
public struct ClaudeLimit: Codable, Equatable, Sendable {
    /// `five_hour`, `seven_day`, …; nil when only the message said so and it named none.
    public var kind: String?
    public var resetsAt: Date?
    public var since: Date

    public init(kind: String?, resetsAt: Date?, since: Date = Date()) {
        self.kind = kind
        self.resetsAt = resetsAt
        self.since = since
    }

    /// Without a reset time, work is tried again this long after the limit was hit.
    public static let retryWithoutReset: TimeInterval = 30 * 60
    /// Sessions resume this long after the reset, so the first message doesn't arrive a moment too early.
    public static let margin: TimeInterval = 60

    /// When sessions stopped by it carry on.
    public var resumeAt: Date { resetsAt.map { $0.addingTimeInterval(Self.margin) } ?? since.addingTimeInterval(Self.retryWithoutReset) }

    public func isOver(now: Date = Date()) -> Bool { now >= resumeAt }

    /// "the 5-hour limit", "the weekly limit", "the usage limit".
    public var name: String {
        guard let kind else { return "the usage limit" }
        let title = ClaudeUsage.title(kind)
        return "the \(title.prefix(1).lowercased() + title.dropFirst()) limit"
    }

    /// The time it resets: "19:30" today, "Thu 09:00" this week, else the date.
    public static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_GB")
        if calendar.isDate(date, inSameDayAs: now) {
            f.dateFormat = "HH:mm"
        } else if date.timeIntervalSince(now) < 6 * 86_400 {
            f.dateFormat = "EEE HH:mm"
        } else {
            f.dateFormat = "d MMM HH:mm"
        }
        return f.string(from: date)
    }

    /// One line for banners and the session: what is reached and when work goes on.
    public func text(brain: String = "Claude", now: Date = Date(), calendar: Calendar = .current) -> String {
        let reached = "\(brain)'s \(name.dropFirst(4)) is reached."
        guard let resetsAt else {
            return reached + " Stopped sessions try again at \(Self.when(resumeAt, now: now, calendar: calendar))."
        }
        return reached + " Stopped sessions carry on by themselves when it resets at \(Self.when(resetsAt, now: now, calendar: calendar))."
    }

    // MARK: The message Claude Code writes when a limit is hit

    /// Claude Code's own words when a turn hits a limit: "You've hit your 5-hour limit · resets 7:30pm
    /// (Europe/Copenhagen)", or "Claude AI usage limit reached|1764000000" from older versions.
    public static func isLimitMessage(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.count < 300 else { return false }
        if (t.hasPrefix("you've hit your") || t.hasPrefix("you have hit your")) && t.contains("limit") { return true }
        if t.hasPrefix("claude ai usage limit reached") || t.hasPrefix("usage limit reached") { return true }
        if t.hasPrefix("5-hour limit reached") || t.hasPrefix("weekly limit reached") { return true }
        return false
    }

    /// The limit a message names, with when it resets as the message says.
    public static func from(message text: String, now: Date = Date()) -> ClaudeLimit? {
        guard isLimitMessage(text) else { return nil }
        let t = text.lowercased()
        let kind: String? = t.contains("5-hour") || t.contains("five-hour") ? "five_hour"
            : t.contains("opus") ? "seven_day_opus" : t.contains("weekly") ? "seven_day" : nil
        return ClaudeLimit(kind: kind, resetsAt: resetTime(text, now: now), since: now)
    }

    /// "resets 7:30pm (Europe/Copenhagen)", "resets 12am", "resets Dec 3, 9am (UTC)", or "…|<unix seconds>".
    public static func resetTime(_ text: String, now: Date = Date()) -> Date? {
        if let bar = text.lastIndex(of: "|"), let n = Double(text[text.index(after: bar)...].trimmingCharacters(in: .whitespaces)), n > 1e9 {
            return Date(timeIntervalSince1970: n)
        }
        let pattern = #"resets\s+(?:([A-Za-z]{3,9})\s+(\d{1,2}),?\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s*\(([^)]+)\))?"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: text).map { String(text[$0]) } }
        guard var hour = group(3).flatMap(Int.init) else { return nil }
        let minute = group(4).flatMap(Int.init) ?? 0
        if let ampm = group(5)?.lowercased() {
            if ampm == "pm", hour < 12 { hour += 12 }
            if ampm == "am", hour == 12 { hour = 0 }
        }
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = group(6).flatMap { TimeZone(identifier: $0.trimmingCharacters(in: .whitespaces)) } ?? .current
        if let monthName = group(1), let day = group(2).flatMap(Int.init) {
            let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            guard let month = months.firstIndex(of: String(monthName.lowercased().prefix(3))).map({ $0 + 1 }) else { return nil }
            var c = cal.dateComponents([.year], from: now)
            c.month = month
            c.day = day
            c.hour = hour
            c.minute = minute
            guard var d = cal.date(from: c) else { return nil }
            if d < now.addingTimeInterval(-86_400), let next = cal.date(byAdding: .year, value: 1, to: d) { d = next }
            return d
        }
        guard let today = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        return today > now ? today : cal.date(byAdding: .day, value: 1, to: today)
    }
}
