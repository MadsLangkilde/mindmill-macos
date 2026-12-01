import KBCore
import KBEngine
import SwiftUI

/// Across the top of the window while a usage limit is reached: which one, until when nothing can be sent, and that
/// the sessions it stopped carry on by themselves.
struct UsageLimitBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let limit = model.engine.usage.limit {
            let stopped = model.engine.sessions.list.filter(\.limitStopped).count
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                Image(systemName: "hourglass").foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Brain.name)'s \(limit.name.dropFirst(4)) is reached").fontWeight(.semibold)
                    Text(Self.detail(limit, stopped: stopped)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                UsageButton().fixedSize()
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    static func detail(_ limit: ClaudeLimit, stopped: Int) -> String {
        let at = ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt)
        var s = limit.resetsAt == nil ? "Messages wait until \(at), when it tries again." : "Messages can't be sent until it resets at \(at)."
        let after: String = switch stopped {
        case 0: ""
        case 1: " The session it stopped carries on by itself then."
        default: " The \(stopped) sessions it stopped carry on by themselves then."
        }
        return s + after
    }
}

/// The toolbar's usage: the fullest window in percent, and every window with when it resets in a popover.
struct UsageButton: View {
    @Environment(AppModel.self) private var model
    @State private var showing = false

    var body: some View {
        let usage = model.engine.usage
        let fullest = usage.usage?.windows.compactMap { $0.percent() }.max()
        Button { showing.toggle() } label: {
            if usage.limit != nil {
                Label("Limit reached", systemImage: "hourglass")
            } else if let fullest {
                Label("\(fullest)%", systemImage: "gauge.with.dots.needle.50percent")
            } else {
                Label("Usage", systemImage: "gauge.with.dots.needle.0percent")
            }
        }
        .help("How much of \(Brain.name)'s usage limits is used")
        .popover(isPresented: $showing, arrowEdge: .bottom) { UsageDetails().padding(16).frame(width: 320) }
    }
}

/// Every limit window: how full, and when it resets.
struct UsageDetails: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let center = model.engine.usage
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Brain.name) usage").font(.headline)
            if let limit = center.limit {
                Label(limit.text(brain: Brain.name), systemImage: "hourglass")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let usage = center.usage, !usage.windows.isEmpty {
                ForEach(usage.windows) { w in UsageWindowRow(window: w) }
                Text("As \(Brain.name) reported it at \(ClaudeLimit.when(usage.at)), with its last turn.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Nothing reported yet: it shows after \(Brain.name)'s next turn in any session.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct UsageWindowRow: View {
    let window: ClaudeUsage.Window

    var body: some View {
        let percent = window.percent() ?? 0
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.title).fontWeight(.medium)
                Spacer(minLength: 8)
                Text(window.percent().map { "\($0)%" } ?? "–").monospacedDigit()
                    .foregroundStyle(window.isRejected ? .orange : .primary)
            }
            ProgressView(value: Double(min(percent, 100)), total: 100)
                .tint(window.isRejected || percent >= 90 ? .orange : .accentColor)
            if let at = window.resetsAt, at > Date() {
                Text("Resets \(ClaudeLimit.when(at))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// In a session's transcript, where a usage limit stopped it.
struct LimitLine: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "hourglass")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
    }
}
