import KBCore
import SwiftUI

/// Meetings' notes on their own, newest first: by kind of meeting, and by a day or run of days picked on a calendar
/// that folds out of the Dates filter.
struct MeetingNotesList: View {
    @Environment(AppModel.self) private var model
    let project: KBProject
    @AppStorage("meetingNotesKind") private var kindKey = ""
    @State private var range: DayRange?
    @State private var showDates = false
    @State private var month = MonthGrid.month(of: KBDate.today())

    var body: some View {
        let every = model.index.entries(project: project.id, section: .meetings)
        let query = model.listQuery(.section(.meetings))
        let inRange = MeetingNotes.list(every, range: range, query: query)
        let kind = MeetingKind(rawValue: kindKey)
        let shown = kind.map { k in inRange.filter { $0.kind == k } } ?? inRange
        let written = Dictionary(grouping: MeetingNotes.list(every), by: \.date).mapValues(\.count)
        VStack(spacing: 0) {
            ListSearchField(key: .section(.meetings), prompt: "Search meeting notes")
            filters(kinds: MeetingNotes.kinds(inRange), total: inRange.count, picked: kind)
            if showDates {
                RangeCalendar(month: $month, range: $range, marked: written)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Divider()
            List(selection: model.entrySelection) {
                if shown.isEmpty {
                    Text(inRange.isEmpty && range == nil && query.isEmpty ? "No meeting notes yet. Notes taken in a meeting and its summary show here."
                         : "No notes match.")
                        .foregroundStyle(.secondary).font(.callout)
                } else {
                    let days = Dictionary(grouping: shown, by: \.date)
                    ForEach(days.keys.sorted(by: >), id: \.self) { d in
                        Section(d.isEmpty ? "No date" : MeetingsView.heading(d)) {
                            ForEach(days[d] ?? []) { n in
                                if let id = EntryID(n.id) {
                                    MeetingNoteRow(note: n, showScope: n.scope != project.id).tag(id).entryContextMenu(id)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .animation(.smooth(duration: 0.3), value: shown.map(\.id))
        }
        .clipped()
    }

    private func filters(kinds: [(kind: MeetingKind, count: Int)], total: Int, picked: MeetingKind?) -> some View {
        ChipRow(spacing: 6) {
            FilterPill(title: "All", count: total, on: picked == nil) { kindKey = "" }
            ForEach(kinds, id: \.kind) { k in
                FilterPill(title: k.kind.title, count: k.count, on: picked == k.kind) { kindKey = k.kind.rawValue }
            }
            if let picked, !kinds.contains(where: { $0.kind == picked }) {
                FilterPill(title: picked.title, count: 0, on: true) { kindKey = "" }
            }
            Button {
                withAnimation(.smooth(duration: 0.3)) { showDates.toggle() }
            } label: {
                Label(range?.title ?? "Dates", systemImage: showDates ? "chevron.up" : "calendar")
            }
            .buttonStyle(.bordered)
            .tint(range == nil ? nil : .accentColor)
            .controlSize(.small)
            .fixedSize()
            .help(showDates ? "Hide the calendar" : "Pick a day, or a first and a last day, on a calendar")
            if range != nil {
                Button("Any Date") { withAnimation(.smooth(duration: 0.3)) { range = nil } }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct FilterPill: View {
    let title: String
    let count: Int
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(on ? Color.white.opacity(0.85) : .secondary)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(on ? Color.accentColor : Color.secondary.opacity(0.18))
        .foregroundStyle(on ? Color.white : Color.primary)
        .controlSize(.small)
        .fixedSize()
    }
}

private struct MeetingNoteRow: View {
    let note: MeetingNote
    let showScope: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(.headline).lineLimit(3)
            ChipRow(spacing: 6) {
                if let start = note.start { Text(start).monospacedDigit() }
                Text(note.kind.title)
                if showScope { Text(note.scope) }
                if !note.summary.isEmpty { Label("Summary", systemImage: "text.alignleft").labelStyle(.titleAndIcon) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !note.preview.isEmpty {
                Text(note.preview).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 3)
    }
}

/// A month to pick a day or a run of days on: a click picks a day, a click on another makes the run between them.
struct RangeCalendar: View {
    @Binding var month: String
    @Binding var range: DayRange?
    /// Days with something on them, and how much.
    let marked: [String: Int]

    private let columns = Array(repeating: GridItem(.flexible(minimum: 26), spacing: 0), count: 7)

    var body: some View {
        let today = KBDate.today()
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button { month = MonthGrid.shift(month: month, by: -1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous month")
                Text(MonthGrid.title(month: month)).font(.headline).lineLimit(1).frame(maxWidth: .infinity)
                Button { month = MonthGrid.shift(month: month, by: 1) } label: { Image(systemName: "chevron.right") }
                    .help("Next month")
                Button("This Week") {
                    let w = MonthGrid.week(of: today)
                    range = DayRange(from: w.from, to: w.to)
                    month = MonthGrid.month(of: today)
                }
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(MonthGrid.weekdays, id: \.self) { d in
                    Text(d).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                }
                ForEach(MonthGrid.days(month: month), id: \.self) { d in
                    cell(d, today: today)
                }
            }
            Text(range == nil ? "Click a day, then another day for a period." : range!.isDay ? "Click another day for a period." : "Click a day to start again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func cell(_ d: String, today: String) -> some View {
        let inMonth = MonthGrid.month(of: d) == month
        let isEnd = range.map { d == $0.from || d == $0.to } ?? false
        let isIn = range?.contains(d) ?? false
        let count = marked[d] ?? 0
        return Button {
            range = DayRange.tapping(d, current: range)
        } label: {
            VStack(spacing: 2) {
                Text(MonthGrid.dayNumber(d))
                    .font(.callout.weight(d == today || isEnd ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(isEnd ? Color.white : d == today ? Color.accentColor : inMonth ? Color.primary : Color.secondary.opacity(0.6))
                    .frame(width: 26, height: 26)
                    .background {
                        if isEnd { Circle().fill(Color.accentColor) }
                        else if d == today { Circle().stroke(Color.accentColor, lineWidth: 1.5) }
                    }
                HStack(spacing: 2) {
                    ForEach(0..<min(count, 3), id: \.self) { _ in
                        Circle().fill(inMonth ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.5)).frame(width: 4, height: 4)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .background(isIn && !(range?.isDay ?? true) ? Color.accentColor.opacity(0.14) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(count == 0 ? MeetingsView.heading(d) : "\(MeetingsView.heading(d))\n\(count) with notes")
    }
}

/// Editing a meeting: the notes taken in it and its summary, each in its own box. The rest of the file (prep,
/// questions, transcript) stays as it is; Edit Whole File shows all of it.
struct MeetingNotesEditor: View {
    @Environment(AppModel.self) private var model
    let doc: EntryDocument
    @Binding var wholeFile: Bool
    @State private var summary = ""
    @State private var notes = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit the notes and the summary. Prep, questions and the transcript stay as they are.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Edit Whole File") { wholeFile = true }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Edit the meeting's whole Markdown file, prep, questions and transcript included")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            Divider()
            VSplitView {
                box("Notes", "What was written during the meeting", text: $notes)
                    .frame(minHeight: 120, idealHeight: 260, maxHeight: .infinity)
                box("Summary", "What came of it, written after the meeting", text: $summary)
                    .frame(minHeight: 120, idealHeight: 260, maxHeight: .infinity)
            }
        }
        .onAppear {
            let parts = MeetingNotes.split(doc.body)
            summary = parts.summary
            notes = parts.notes
            loaded = true
        }
        .onChange(of: notes) { _, new in write(summary: nil, notes: new) }
        .onChange(of: summary) { _, new in write(summary: new, notes: nil) }
    }

    private func write(summary: String?, notes: String?) {
        guard loaded, let body = model.document?.body else { return }
        let next = MeetingNotes.setting(summary: summary, notes: notes, in: body)
        if next != body { model.document?.body = next }
    }

    private func box(_ title: String, _ caption: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ChipRow(spacing: 8) {
                Text(title).font(.headline)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            TextEditor(text: text)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }
}
