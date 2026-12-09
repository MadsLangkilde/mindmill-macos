import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    /// The conversation kept with an item, if it has one.
    func itemChat(_ id: EntryID) -> WorkSession? { engine.sessions.attachedSession(about: id.rawValue) }

    /// Opens the item's own conversation under it, starting one when it has none.
    func openItemChat(_ id: EntryID, title: String) {
        if itemChat(id) == nil {
            newSession(project: id.project, subject: .entry(id, title: title), about: id.rawValue, show: false, space: .plan,
                       attached: true)
        }
        openItemChats.insert(id.rawValue)
    }

    /// Closes the conversation under the item; one nothing was written in goes.
    func closeItemChat(_ id: EntryID) {
        openItemChats.remove(id.rawValue)
        if let s = itemChat(id) { engine.sessions.discardIfEmpty(s) }
    }
}

/// Under an item's header: Ask Mindmill, or its conversation when it has one.
struct ItemAskButton: View {
    @Environment(AppModel.self) private var model
    let id: EntryID
    let title: String

    var body: some View {
        let chat = model.itemChat(id)
        let open = model.openItemChats.contains(id.rawValue)
        let said = chat?.chat.items.filter { $0.role == .user || $0.role == .assistant }.count ?? 0
        HStack(spacing: 8) {
            Button {
                if open { model.closeItemChat(id) } else { model.openItemChat(id, title: title) }
            } label: {
                Label(said > 0 ? (open ? "Hide the Conversation" : "Conversation · \(said)") : "Ask Mindmill",
                      systemImage: said > 0 ? "bubble.left.and.text.bubble.right" : "sparkles")
            }
            .controlSize(.small)
            .help(said > 0 ? "This item's own conversation with \(Brain.name), under it" : "Talk it over with \(Brain.name) right here; the conversation stays with this item")
            if chat?.chat.isBusy == true { ProgressView().controlSize(.mini) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An item's own conversation, under it: kept with the item, and in Plan → Sessions only when the user adds it there.
struct ItemChatPanel: View {
    @Environment(AppModel.self) private var model
    let id: EntryID
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            if let s = model.itemChat(id) {
                ChipRow(spacing: 8) {
                    Label("Mindmill on “\(title)”", systemImage: "sparkles")
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if s.attached, s.chat.items.contains(where: { $0.role == .user }) {
                        Button { model.engine.sessions.addToPlanSessions(s) } label: {
                            Label("Add to Plan Sessions", systemImage: "plus.bubble")
                        }
                        .help("Also list it with your Plan sessions; it stays here too")
                    } else if !s.attached {
                        Chip(text: "In Plan Sessions", color: .secondary, systemImage: "checkmark")
                    }
                    Button { model.closeItemChat(id) } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Hide the conversation; it stays with this item")
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.07))
                Divider()
                SessionView(session: s, compact: true).id(s.id)
            } else {
                Color.clear.onAppear { model.openItemChats.remove(id.rawValue) }
            }
        }
    }
}
