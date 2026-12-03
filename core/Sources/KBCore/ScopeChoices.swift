import Foundation

extension KBProject {
    /// A scope set up to show several projects together, such as Mobile showing Android and iOS. Every other scope
    /// that isn't project-wide is a project's own.
    public var combines: Bool { !wide && !includes.isEmpty }
}

/// What the project selector offers: All, each project on its own, and the scopes that show several projects.
public struct ScopeChoices: Equatable, Sendable {
    public struct Group: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// The group's project-wide scope, when it shows this group only (the legacy layout).
        public let all: String?
        public let projects: [KBProject]
        public let combined: [KBProject]
    }

    /// The scope that shows everything, when one does (the split layout's Overview).
    public let all: String?
    public let groups: [Group]

    public init(_ index: KBIndex) {
        let spansAll = index.overviewSpansAll
        all = spansAll ? index.projects.first(where: \.wide)?.id : nil
        groups = index.groups.map { g in
            let scopes = g.scopes.compactMap(index.project)
            return Group(id: g.id, title: g.title,
                         all: spansAll ? nil : scopes.first(where: \.wide)?.id,
                         projects: scopes.filter { !$0.wide && !$0.combines },
                         combined: scopes.filter(\.combines))
        }
    }

    /// Every choice in the order the menu shows them, for ⌃⌘1–9.
    public var ordered: [String] {
        [all].compactMap { $0 } + groups.flatMap { g in [g.all].compactMap { $0 } + g.projects.map(\.id) + g.combined.map(\.id) }
    }

    public var isEmpty: Bool { ordered.isEmpty }
}

extension KBIndex {
    /// Whether choosing `scope` shows everything: nothing chosen, or the Overview that spans every scope.
    public func showsEverything(_ scope: String?) -> Bool {
        guard let scope, let s = project(scope) else { return true }
        return s.wide && overviewSpansAll
    }

    /// The scopes whose sessions and factories show while `scope` is chosen; nil when everything shows.
    public func visibleScopes(_ scope: String?) -> Set<String>? {
        guard !showsEverything(scope), let scope else { return nil }
        return members(of: scope)
    }
}
