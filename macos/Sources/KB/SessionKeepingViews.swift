import KBCore
import KBEngine
import SwiftUI

/// Under a session's header: whether it is kept. Until the user chooses, Save Session or Incognito; while incognito,
/// a quiet line saying so, with Save Instead.
struct KeepSessionBar: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        switch session.keeping {
        case .undecided?:
            bar(icon: "tray.and.arrow.down", text: "Not saved yet. Save it to keep it with your sessions, or go incognito: nothing of it is kept, and archiving deletes it.") {
                Button("Save Session") { model.engine.sessions.setKeeping(session, .saved) }
                    .buttonStyle(.borderedProminent)
                Button { model.engine.sessions.setKeeping(session, .incognito) } label: {
                    Label("Incognito", systemImage: "eye.slash")
                }
            }
        case .incognito?:
            bar(icon: "eye.slash", text: "Incognito: this session isn't saved and nothing from it goes into the knowledge base. Archive it to delete it.") {
                Button("Save Instead") { model.engine.sessions.setKeeping(session, .saved) }
            }
        default:
            EmptyView()
        }
    }

    private func bar<Buttons: View>(icon: String, text: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(spacing: 0) {
            AdaptiveCardLayout(spacing: 10, minInfoWidth: 240) {
                Label(text, systemImage: icon)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ChipRow(spacing: 8) { buttons() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.06))
            Divider()
        }
    }
}
