import KBCore
import KBEngine
import SwiftUI

/// At the top of an entry while it is being edited, is a draft, or has unsaved changes: always in view, with Save
/// and the way out next to each other.
struct SaveBar: View {
    @Environment(AppModel.self) private var model
    let doc: EntryDocument
    @State private var confirmDiscard = false

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 150) {
            Image(systemName: doc.isDraft ? "doc.badge.ellipsis" : doc.isDirty ? "circle.fill" : "pencil")
                .font(doc.isDirty && !doc.isDraft ? .system(size: 8) : .body)
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(cancelTitle, role: doc.isDraft ? .destructive : nil) { cancel() }
                Button {
                    if model.save() { model.isEditing = false }
                } label: {
                    Text(saveTitle).frame(minWidth: 60)
                }
                .buttonStyle(.borderedProminent)
                .help(doc.isDirty || doc.isDraft ? "Save (⌘S)" : "Stop editing")
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .confirmationDialog(doc.isDraft ? "Discard the draft “\(doc.title)”?" : "Discard your changes to “\(doc.title)”?",
                            isPresented: $confirmDiscard) {
            if doc.isDraft {
                Button("Discard Draft", role: .destructive) { model.discardDraft() }
            } else {
                Button("Discard Changes", role: .destructive) { model.discardChanges() }
            }
        } message: {
            Text(doc.isDraft ? "It is deleted." : "The entry goes back to how it was saved.")
        }
    }

    private var title: String {
        doc.isDraft ? "Draft" : doc.isDirty ? "Unsaved changes" : "Editing"
    }

    private var detail: String {
        if doc.isDraft { return "Kept under Drafts until you save it. \(Brain.name) doesn't see drafts." }
        return doc.isDirty ? "Save keeps them. Cancel goes back to the saved version." : "Change the fields and the text below, then save."
    }

    private var cancelTitle: String {
        doc.isDraft ? "Discard Draft…" : "Cancel"
    }

    private var saveTitle: String {
        doc.isDirty || doc.isDraft ? "Save" : "Done"
    }

    private func cancel() {
        if doc.isDraft || doc.isDirty { confirmDiscard = true } else { model.isEditing = false }
    }
}

extension AppModel {
    func discardDraft() {
        guard let doc = document, doc.isDraft else { return }
        try? FileManager.default.removeItem(at: doc.url)
        closeDocument()
        reload()
        notice = "Draft discarded."
    }

    /// Back to what is on disk.
    func discardChanges() {
        guard let doc = document else { return }
        if doc.isNew {
            closeDocument()
        } else {
            openNow(doc.id)
        }
    }
}

/// The section's drafts, at the top of its list.
struct DraftsSection: View {
    let drafts: [KBEntry]

    var body: some View {
        if !drafts.isEmpty {
            Section {
                ForEach(drafts) { e in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.ellipsis").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).font(.headline).lineLimit(2)
                            Text(DateText.display(e.date)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Draft")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .padding(.vertical, 3)
                    .tag(e.id)
                    .entryContextMenu(e.id)
                }
            } header: {
                Text("Drafts · \(drafts.count)")
            }
        }
    }
}
