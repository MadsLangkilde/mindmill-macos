import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    func refreshDonePRs(force: Bool = false) {
        guard !donePRsLoading else { return }
        if !force, donePRs != nil { return }
        donePRsLoading = true
        let cli = cli
        Task {
            if let out = try? await cli.run(["pr", "done", "--json"]), let list = try? CompletedPRs.decode(out) {
                donePRs = list
                autoCleanUp(list)
            }
            donePRsLoading = false
        }
    }

    func linkedPRs(_ s: WorkSession) -> [PullRequest] { engine.sessions.linkedPRs(s) }

    func linkedPR(_ s: WorkSession) -> PullRequest? { engine.sessions.linkedPR(s) }

    func readyPRs(_ s: WorkSession) -> [(pr: PullRequest, session: WorkSession)] {
        engine.sessions.readyPRs(s).filter { !prsCompletedHere.contains($0.pr.id) }
    }

    var stuckPRs: [PullRequest] { engine.sessions.stuckPRs }

    var prRescueSession: WorkSession? { engine.sessions.prRescueSession }

    /// Tells the overview session when an approved PR gets stuck; `force` (My Work's button) also opens it.
    func reportStuckPRs(force: Bool = false) {
        if engine.sessions.reportStuckPRs(force: force), force {
            mode = .build
            buildSelection = nil
        }
    }

    func fixBlockers(_ pr: PullRequest, in s: WorkSession) { engine.sessions.fixBlockers(pr, in: s) }

    func isWorkDone(_ s: WorkSession) -> Bool { engine.sessions.isWorkDone(s) }

    func prProblem(_ s: WorkSession) -> PRProblem? { engine.sessions.prProblem(s) }

    func badges(_ s: WorkSession) -> SessionBadges { engine.sessions.badges(s) }

    /// Claude works in the session now, or in one under it.
    func isWorking(_ s: WorkSession) -> Bool {
        s.chat.isBusy || (s.role == .lead && members(of: s).contains { $0.chat.isBusy })
    }

    func status(_ s: WorkSession) -> SessionStatus { engine.sessions.status(s) }

    func isArchived(_ s: WorkSession) -> Bool { engine.sessions.isArchived(s) }

    func asksToArchive(_ s: WorkSession) -> Bool { engine.sessions.asksToArchive(s) }

    func noteDoneSessions() { engine.sessions.noteDoneSessions() }

    func doneReason(_ s: WorkSession) -> String { engine.sessions.doneReason(s) }

    func setArchived(_ s: WorkSession, _ on: Bool) { engine.sessions.setArchived(s, on) }

    var buildStatusKnown: Bool { engine.sessions.buildStatusKnown }

    var archivedBuildSessions: [WorkSession] { engine.sessions.archivedBuildSessions }

    static func number(_ key: String, _ prefix: String) -> Int? { SessionHub.number(key, prefix) }
}

/// The session's status as a coloured label; it pulses while the session needs the user.
struct StatusPill: View {
    let status: SessionStatus
    var compact = false
    /// In place of the status's own label.
    var label: String? = nil

    var body: some View {
        Pulsing(active: status.needsUser) { pulse in
            Text(label ?? status.label)
                .font((compact ? Font.caption2 : .caption).weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .foregroundStyle(Self.foreground(status))
                .background(Self.color(status).opacity(status.needsUser ? (pulse ? 0.95 : 0.55) : 0.16), in: Capsule())
                .scaleEffect(pulse ? 1.06 : 1)
        }
    }

    static func color(_ s: SessionStatus) -> Color {
        switch s {
        case .needsInput, .needsPermission: return .orange
        case .running: return .green
        case .readyToComplete, .completing: return .green
        case .building, .buildQueued: return .mint
        case .comments: return .purple
        case .approved: return .mint
        case .inReview, .draft, .inPR: return .blue
        case .inProgress: return .indigo
        case .resolved: return .green
        case .idle: return .teal
        case .notStarted, .checking, .notRunning, .done: return .gray
        }
    }

    static func foreground(_ s: SessionStatus) -> Color {
        s.needsUser ? .white : ([.notRunning, .done, .checking, .notStarted].contains(s) ? .secondary : color(s))
    }
}

/// What holds up the session's pull request, beside its status; it pulses while it needs fixing.
struct ProblemPill: View {
    let problem: PRProblem
    var compact = false

    var body: some View {
        let color: Color = problem.needsFixing ? .red : .orange
        Pulsing(active: problem.needsFixing) { pulse in
            Label(problem.label, systemImage: problem.icon)
                .font((compact ? Font.caption2 : .caption).weight(.semibold))
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .foregroundStyle(problem.needsFixing ? .white : color)
                .background(color.opacity(problem.needsFixing ? (pulse ? 0.95 : 0.55) : 0.16), in: Capsule())
        }
    }
}

/// What the session is doing, where its work stands, and what holds up its PR, as separate pills.
struct SessionBadgePills: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let badges: SessionBadges
    var compact = false
    /// Where its code is (in main, in a pull request, on a branch); the factory's board shows that itself.
    var showsLanding = true

    var body: some View {
        if session.limitStopped, let limit = model.engine.usage.limit {
            Chip(text: "Limit · carries on \(ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt))", color: .orange, systemImage: "hourglass")
                .help(limit.text(brain: Brain.name))
        } else if let activity = badges.activity, activity != .running {
            // Working shows as the row's green glow and its corner word, not as a pill.
            StatusPill(status: activity, compact: compact)
        }
        if session.chat.isBusy, let ask = session.overviewAsk {
            StatusPill(status: .needsInput, compact: compact).help("Asks you: \(ask.question)")
        }
        if !session.chat.isBusy, !badges.needsUser, model.asksToArchive(session) {
            StatusPill(status: .needsInput, compact: compact, label: "Needs you")
                .help("Its work is done: open it to archive it or keep it")
        }
        if let work = badges.work {
            StatusPill(status: work, compact: compact)
                .help(workHelp(work))
        }
        if showsLanding, session.space == .build, !isSpike, let l = model.engine.sessions.landing(session) {
            Chip(text: l.title, color: FactoryLaneStyle.landingColor(l), systemImage: "arrow.triangle.branch")
                .help(l.detail)
        }
        if let problem = model.prProblem(session) { ProblemPill(problem: problem, compact: compact) }
    }

    /// A spike's code isn't meant for main, so where it is says nothing.
    private var isSpike: Bool {
        guard let about = session.about else { return false }
        return model.myWork?.items.first { $0.sessionKey == about }?.start == .investigate
    }

    private func workHelp(_ work: SessionStatus) -> String {
        if let pr = model.linkedPR(session) { return "!\(pr.id): \(work.label)" }
        if let id = AppModel.number(session.about ?? "", "wi:") { return "#\(id): \(work.label)" }
        return work.label
    }
}

/// A session's readable title, with what it is about and when underneath, and its status.
struct SessionTitleBlock: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    var detail: String?
    var bold = false
    var showScope = true

    var body: some View {
        let split = SessionTitle.split(session.title)
        let badges = model.badges(session)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                (session.isIncognito ? Text(Image(systemName: "eye.slash")).foregroundStyle(.secondary) + Text(" ") + Text(split.text) : Text(split.text))
                    .font(.callout.weight(bold ? .semibold : .regular))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.isWorking(session) { WorkingWord() }
            }
            ChipRow(spacing: 5) {
                SessionBadgePills(session: session, badges: badges, compact: true, showsLanding: false)
                Text(caption(ref: split.ref))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let detail, !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(badges.needsUser ? .orange : .secondary).lineLimit(2)
            }
        }
    }

    private func caption(ref: String?) -> String {
        var parts: [String] = []
        if let ref { parts.append(ref) }
        if showScope, session.role != .member, let p = session.project.flatMap({ model.index.project($0)?.title }) { parts.append(p) }
        parts.append(RelativeTime.short(session.stateSince > session.updated ? session.stateSince : session.updated))
        return parts.joined(separator: " · ")
    }
}

/// "Working", small and green, in the corner of a session that is working.
struct WorkingWord: View {
    var body: some View {
        Pulsing(duration: 1.1) { pulse in
            Text("Working")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.green.opacity(pulse ? 1 : 0.55))
                .fixedSize()
        }
        .help("\(Brain.name) is working in this session now")
    }
}

/// A row in a session list: it fills the whole row, so its marks have the selection's shape. The list keeps 6 pt of
/// its own at the sides, which the marks reach over.
///
/// The list's own selection colour (the system blue) is turned off; the row marks itself: grey when selected, green
/// waves while it works, on a stronger green when it is also selected.
struct SidebarRow: ViewModifier {
    let active: Bool
    let selected: Bool
    var vertical: CGFloat = 8
    /// Clear space under each row, so the coloured ones (selected, working) don't run into each other.
    static let gap: CGFloat = 4

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.backgroundProminence, .standard)
            .background {
                Group {
                    if active {
                        RunningShimmer(selected: selected)
                    } else if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(RunningShimmer.selectedFill)
                    }
                }
                .padding(.horizontal, -6)
            }
            .padding(.bottom, Self.gap)
            .background(NoSystemSelection())
            .listRowInsets(EdgeInsets())
    }
}

/// A session's row: selected when Build or Plan has it selected.
private struct SessionListRow: ViewModifier {
    @Environment(AppModel.self) private var model
    let active: Bool
    let id: String?

    func body(content: Content) -> some View {
        let selected = id.map { model.shownBuildSelection == $0 || model.shownSessionSelection == $0 } ?? false
        content.modifier(SidebarRow(active: active, selected: selected))
    }
}

/// Turns off the selection colour of the list it is in: rows marked with `SidebarRow` show their selection themselves.
struct NoSystemSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                var v = self?.superview
                while let view = v, !(view is NSTableView) { v = view.superview }
                if let table = v as? NSTableView, table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            }
        }
    }
}

/// Waves of green light that start at the left edge and fade as they run across.
struct RunningShimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var selected = false
    private static let period = 2.6
    /// The system's grey for a selected row, solid.
    static let selectedFill = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)

    var body: some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .allowsHitTesting(false)
    }

    @ViewBuilder private var content: some View {
        if reduceMotion {
            base
        } else {
            SwiftUI.TimelineView(.animation) { tl in
                wave(Self.phase(tl.date))
            }
        }
    }

    private static func phase(_ date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
    }

    private func wave(_ t: Double) -> some View {
        GeometryReader { g in
            let band = max(g.size.width * 0.55, 80)
            ZStack(alignment: .leading) {
                base
                let light = Color.green.opacity(selected ? 0.34 : 0.26)
                LinearGradient(stops: [Gradient.Stop(color: light.opacity(0), location: 0),
                                       Gradient.Stop(color: light, location: 0.5),
                                       Gradient.Stop(color: light.opacity(0), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: -band + (g.size.width + band) * t)
                    .opacity(1 - t * 0.75)
            }
        }
    }

    @ViewBuilder private var base: some View {
        if selected {
            ZStack {
                Self.selectedFill
                LinearGradient(colors: [.green.opacity(0.32), .green.opacity(0.16)], startPoint: .leading, endPoint: .trailing)
            }
        } else {
            LinearGradient(colors: [.green.opacity(0.13), .green.opacity(0.03)], startPoint: .leading, endPoint: .trailing)
        }
    }
}

extension View {
    /// `id` is the row's session, so it shows when it is selected.
    func runningRow(_ active: Bool, id: String? = nil) -> some View { modifier(SessionListRow(active: active, id: id)) }

    /// A list row that isn't a session, in a list whose session rows mark their own selection.
    func sidebarRow(selected: Bool) -> some View { modifier(SidebarRow(active: false, selected: selected, vertical: 4)) }
}
