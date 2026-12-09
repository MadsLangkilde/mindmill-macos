import Foundation
import KBCore

/// Tasks in Mindmill's own tracker (`work.json`), by voice and the other action channels. A project whose work
/// lives in Azure DevOps, Jira or GitHub says so, pointing at the backlog actions instead.
extension MindmillEngine {
    func registerTaskActions() {
        let a = actions

        a.register("tasks.list") { [unowned self] p in
            let scope = try ownTrackerScope(p)
            let kind = p["kind"]?.string ?? "task"
            let t = LocalTracker.load(scope: scope, root: rootURL)
            let items = t.items
                .filter { kind == "all" || $0.kind.rawValue == kind }
                .filter { p["done"]?.bool == true || $0.isOpen }
                .sorted { $0.order < $1.order }
            let noun = kind == "all" ? "item" : kind == "pbi" ? "PBI" : kind
            let speech = items.isEmpty ? "No open \(noun)s."
                : "\(ActionText.count(items.count, noun)): " + ActionText.list(items.prefix(3).map { "\($0.title), \($0.state)" }) + "."
            return ActionResult(speech, data: ["items": .array(items.prefix(40).map(Self.taskJSON))])
        }

        a.register("task.create") { [unowned self] p in
            let scope = try ownTrackerScope(p)
            guard let title = p["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                throw ActionError("What should the task be called?")
            }
            let kind = LocalTracker.Kind(rawValue: p["kind"]?.string ?? "task") ?? .task
            var made = 0
            tracker.editLocal(scope) { t in
                made = t.add(kind, title: title, parent: p["parent"]?.int)
                if let d = p["description"]?.string, !d.isEmpty, var item = t.item(made) {
                    item.description = d
                    t.update(item)
                }
            }
            onTrackerChanged?()
            return ActionResult("Added \(kind == .pbi ? "the PBI" : "the \(kind.rawValue)") “\(title)”, number \(made).",
                                data: ["id": .number(Double(made))])
        }

        a.register("task.update") { [unowned self] p in
            let scope = try ownTrackerScope(p)
            guard let id = p["id"]?.int else { throw ActionError("Which task? Say its number.") }
            guard var item = LocalTracker.load(scope: scope, root: rootURL).item(id) else { throw ActionError("There's no item \(id).") }
            var changed: [String] = []
            if let state = p["state"]?.string, !state.isEmpty {
                guard let match = item.kind.states.first(where: { $0.caseInsensitiveCompare(state) == .orderedSame }) else {
                    throw ActionError("A \(item.kind.short) can be " + ActionText.list(item.kind.states, or: true) + ".")
                }
                item.state = match
                changed.append("set to \(match)")
            }
            if let title = p["title"]?.string, !title.isEmpty {
                item.title = title
                changed.append("renamed")
            }
            if let d = p["description"]?.string {
                item.description = d
                changed.append("described")
            }
            guard !changed.isEmpty else { throw ActionError("What should change: its state, title or description?") }
            let next = item
            tracker.editLocal(scope) { $0.update(next) }
            onTrackerChanged?()
            return ActionResult("“\(item.title)” \(ActionText.list(changed)).", data: ["item": Self.taskJSON(item)])
        }
    }

    /// The scope a task action names, when its work is in Mindmill's own tracker.
    private func ownTrackerScope(_ p: JSONValue) throws -> String {
        let scope = try scopeParam(p)
        let kind = tracker.kind(scope)
        guard kind == "local" || kind == "none" || kind.isEmpty else {
            throw ActionError("This project's work is in its own tracker (\(kind)); use the backlog actions for it.")
        }
        return scope
    }

    static func taskJSON(_ i: LocalTracker.Item) -> JSONValue {
        ["id": .number(Double(i.id)), "kind": .string(i.kind.rawValue), "title": .string(i.title), "state": .string(i.state),
         "parent": i.parent.map { .number(Double($0)) } ?? .null]
    }
}
