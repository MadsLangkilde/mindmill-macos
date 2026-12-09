import KBCore
import KBEngine
import SwiftUI

/// Under a session's header, while nothing is written in it: the incognito switch. Sessions are saved by their first
/// message; an incognito one says so in a quiet line from then on.
struct KeepSessionBar: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        let written = session.chat.items.contains { $0.role == .user }
        if !written, session.keeping == .undecided || session.keeping == .incognito {
            bar {
                Toggle(isOn: Binding(get: { session.isIncognito },
                                     set: { model.engine.sessions.setKeeping(session, $0 ? .incognito : .saved) })) {
                    Label("Incognito", systemImage: "eye.slash")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
                Text(session.isIncognito
                     ? "Not saved, nothing from it goes into the knowledge base, and it's gone when you close Mindmill."
                     : "Saved with the first message. Leave it empty and it goes.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if session.isIncognito {
            bar {
                Label("Incognito: not saved, nothing from it goes into the knowledge base, and it's gone when you close Mindmill.",
                      systemImage: "eye.slash")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            ChipRow(spacing: 10) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.06))
            Divider()
        }
    }
}
