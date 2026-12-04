import KBCore
import SwiftUI

/// The meeting's transcript to read back, apart from the notes: every line, with a search to find what was said.
struct TranscriptReader: View {
    let lines: [MeetingTranscript.Line]
    var onClose: (() -> Void)?
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? lines : lines.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.speaker.localizedCaseInsensitiveContains(q) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("Transcript", systemImage: "waveform").font(.headline)
                Text(q.isEmpty ? "\(lines.count) lines" : "\(shown.count) of \(lines.count)").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide the transcript")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            TextField("Find in the transcript", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            Divider()
            if lines.isEmpty {
                ListEmptyState(title: "No transcript", systemImage: "waveform", message: "Nothing was transcribed in this meeting.")
            } else if shown.isEmpty {
                ListEmptyState(title: "Not in the transcript", systemImage: "magnifyingglass", message: "No line has “\(q)”.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                            TranscriptReaderRow(line: line)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct TranscriptReaderRow: View {
    let line: MeetingTranscript.Line

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(line.time).monospacedDigit()
                if !line.speaker.isEmpty { Text(line.speaker).fontWeight(.semibold) }
                if !line.language.isEmpty { Text(line.language.uppercased()) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(line.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Under a meeting entry's header: its transcript, folded away from the notes until asked for.
struct MeetingTranscriptPanel: View {
    @Environment(AppModel.self) private var model
    let doc: EntryDocument
    @State private var open = false

    var body: some View {
        let lines = MeetingTranscriptFile.lines(doc)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                FoldHeader(isExpanded: $open) {
                    Label("Transcript · \(lines.count) lines", systemImage: "waveform").font(.callout.weight(.semibold))
                }
                if open {
                    TranscriptReader(lines: lines)
                        .frame(height: 360)
                        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

extension MeetingController {
    var transcriptLines: [MeetingTranscript.Line] {
        transcript.map { MeetingTranscript.Line(time: $0.time, speaker: $0.speaker, text: $0.text, language: $0.language) }
    }
}
