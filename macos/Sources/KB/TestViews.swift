import AppKit
import KBCore
import KBEngine
import SwiftUI

/// Build's sidebar: Test, with whether the current project is set up.
struct TestSidebarRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let scope = model.testScope
        let plan = scope.map { model.testing.store[$0] } ?? ScopeTestPlan()
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal").foregroundStyle(plan.isSetUp ? Color.green : Color.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("Test").font(.body.weight(.medium))
                Text(!model.testing.working.isEmpty ? "Delivering…" : plan.isSetUp ? "Set up" : "Set up testing")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !plan.suggestions.isEmpty { NeedsBadge(count: plan.suggestions.count).help("Suggestions from sessions") }
        }
        .padding(.vertical, 3)
    }
}

/// Set up, check and run testing of what sessions and factories build: one place per project.
struct TestView: View {
    @Environment(AppModel.self) private var model
    @State private var moreOptions: Set<String> = []

    private var scope: String? { model.testScope }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let scope {
                    BuildFromRow(scope: scope)
                    CompatibilityCard(scope: scope)
                    SuggestionsCard(scope: scope)
                    let plan = model.testing.store[scope]
                    if plan.targets.isEmpty {
                        ListEmptyState(title: "Nothing to test found", systemImage: "magnifyingglass",
                                       message: model.repositories(of: scope).work.contains { $0.checkout != nil }
                                        ? "Mindmill didn't recognise an app, site, service or firmware in this project's repositories."
                                        : "This project has no repository on this Mac. Add a location in Edit Projects and Scopes.") {
                            Button("Look Again") { model.detectTestTargets(scope) }
                        }
                    } else {
                        ForEach(ordered(plan.targets)) { t in
                            TargetCard(scope: scope, target: t, moreOptions: binding(t.id))
                        }
                        DeliverWhenRow(scope: scope)
                    }
                    RecentDeliveries(scope: scope)
                    TroubleshootingCard(scope: scope)
                } else {
                    ListEmptyState(title: "No project", systemImage: "folder", message: "Open a project to set up its testing.")
                }
            }
            .frame(maxWidth: 760, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(18)
        }
        .task(id: scope) {
            guard let scope else { return }
            model.detectTestTargets(scope)
            if model.testing.facts.gathered == nil { await model.gatherTestFacts() }
            await model.runCompatibilityCheck(scope)
        }
    }

    private var header: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Test").font(.title2.weight(.semibold))
                Text("How builds from sessions and factories reach you to try, on this Mac and on your phone.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                let choices = model.testScopeChoices
                if choices.count > 1 {
                    Picker("Project", selection: Binding(get: { scope ?? "" }, set: { model.testing.selectedScope = $0.isEmpty ? nil : $0 })) {
                        ForEach(choices, id: \.self) { Text(model.index.project($0)?.title ?? $0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } else if let scope {
                    Text(model.index.project(scope)?.title ?? scope).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        await model.gatherTestFacts()
                        if let scope {
                            model.detectTestTargets(scope)
                            await model.runCompatibilityCheck(scope)
                        }
                    }
                } label: { Label(model.testing.gathering ? "Checking…" : "Check Again", systemImage: "arrow.clockwise") }
                .disabled(model.testing.gathering)
            }
            .fixedSize()
        }
    }

    private func ordered(_ targets: [TestTarget]) -> [TestTarget] {
        guard let first = model.testing.preselectType else { return targets }
        return targets.filter { $0.type == first } + targets.filter { $0.type != first }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { moreOptions.contains(id) }, set: { if $0 { moreOptions.insert(id) } else { moreOptions.remove(id) } })
    }
}

private struct CompatibilityCard: View {
    @Environment(AppModel.self) private var model
    let scope: String

    var body: some View {
        let result = model.testing.store[scope].compatibility
        let checking = model.testing.checking.contains(scope)
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if checking {
                        ProgressView().controlSize(.small)
                        Text("Checking what this Mac can build and test…").font(.callout)
                    } else if let result, result.good {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Good to go").font(.callout.weight(.semibold))
                        Text("Checked \(result.checked.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    } else if let result {
                        Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.orange)
                        Text("This Mac can't do everything for this project").font(.callout.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(result.checked.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                        Text(model.claudeAvailable ? "Not checked yet" : "\(Brain.name) isn't available to check").font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Check Again") { Task { await model.runCompatibilityCheck(scope, force: true) } }
                    .disabled(checking || !model.claudeAvailable)
                    .fixedSize()
            }
            if let result, !result.good, !checking {
                ForEach(result.findings) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.title).font(.callout.weight(.semibold))
                        if !f.detail.isEmpty { Text(f.detail).font(.callout) }
                        if !f.canStill.isEmpty { Label(f.canStill, systemImage: "checkmark").font(.caption) }
                        if !f.cannot.isEmpty { Label(f.cannot, systemImage: "xmark").font(.caption).foregroundStyle(.orange) }
                        if let fix = f.fix { Label(fix, systemImage: "wrench.and.screwdriver").font(.caption).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
    }
}

private struct SuggestionsCard: View {
    @Environment(AppModel.self) private var model
    let scope: String

    var body: some View {
        let list = model.testing.store[scope].suggestions
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Suggested by sessions").font(.headline)
                ForEach(list) { s in
                    AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                            if !s.set.isEmpty {
                                Text(s.set.keys.sorted().map { "\($0): \(s.set[$0] ?? "")" }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Button("Dismiss") { model.testing.edit(scope) { $0.dismiss(s.id) } }
                            Button("Accept") { model.testing.edit(scope) { $0.accept(s.id) } }.buttonStyle(.borderedProminent)
                        }
                        .fixedSize()
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.07)))
        }
    }
}

private struct TargetCard: View {
    @Environment(AppModel.self) private var model
    let scope: String
    let target: TestTarget
    @Binding var moreOptions: Bool

    var body: some View {
        let facts = model.currentTestFacts
        let adapter = target.adapter
        let chosen = target.method ?? adapter.recommended(facts)
        let method = adapter.method(chosen) ?? TestAdapters.preview
        let items = model.testChecklist(target, method: chosen)
        let ready = target.method != nil && ChecklistItem.ready(items)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: target.type.icon).foregroundStyle(.secondary)
                Text(target.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if ready {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(method.title).font(.callout.weight(.semibold))
                    if chosen == adapter.recommended(facts) {
                        Text("Recommended").font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                    }
                }
                Text(method.why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if target.method == nil {
                    Button("Use This") { model.testing.editTarget(scope, target.id) { $0.method = chosen } }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 2)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { ChecklistRow(scope: scope, target: target, item: $0) }
            }
            if let working = model.testing.working[target.id] {
                BuildingRow(targetID: target.id, step: working)
            } else {
                ChipRow(spacing: 8) {
                    Button { Task { await model.deliverTest(scope: scope, targetID: target.id, session: model.testBuildFrom[scope]) } } label: {
                        Label(deliverTitle(method), systemImage: "paperplane")
                    }
                    .disabled(!ready)
                    .help(ready ? "Build, test and deliver it now" : "Finish the checklist first")
                    if target.type == .web || target.type == .backend, model.testing.servers[target.id]?.isRunning == true {
                        Button { model.stopDevServer(target.id) } label: { Label("Stop Server", systemImage: "stop.circle") }
                    }
                    Button(moreOptions ? "Fewer Options" : "More Options") { moreOptions.toggle() }
                        .buttonStyle(.borderless)
                }
            }
            if let latest = model.testing.deliveries.first(where: { $0.scope == scope && $0.target == target.id }) {
                Divider()
                DeliveryRow(delivery: latest, heading: "Last build")
            }
            if let link = model.testing.deliveries.first(where: { $0.target == target.id && $0.kind == .iosLink && $0.url != nil })?.url {
                InstallLinkView(link: link)
            }
            if moreOptions { TargetOptions(scope: scope, target: target, chosen: chosen) }
            ModulesSection(scope: scope, app: target)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.25)))
    }

    private func deliverTitle(_ m: TestMethod) -> String {
        switch m.kind {
        case .apk, .url, .preview: return "Deliver to Phone"
        case .iosDevice: return "Install on iPhone"
        case .iosLink: return "Make Install Link"
        case .testflight: return "Upload to TestFlight"
        }
    }
}

/// An app's modules (Swift packages, Gradle modules), folded under it: each built and tested on its own here.
private struct ModulesSection: View {
    @Environment(AppModel.self) private var model
    let scope: String
    let app: TestTarget

    var body: some View {
        let modules = model.testing.store[scope].modules(of: app.id)
        if !modules.isEmpty {
            let key = "test.modules.\(app.id)"
            let open = model.foldStates[key] ?? false
            let failing = modules.filter { $0.lastRun?.ok == false }.count
            let busy = modules.contains { model.testing.working[$0.id] != nil }
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Button { model.foldStates[key] = !open } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Text("Modules").font(.callout.weight(.semibold))
                        Text("\(modules.count)").font(.callout).foregroundStyle(.secondary)
                        if failing > 0 {
                            Text("\(failing) failing").font(.caption).foregroundStyle(.red)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("The parts of \(app.title) that build and test on their own")
                if open {
                    AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                        Text("Build and test one part of the app on its own, on this Mac.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Build & Test All") {
                            Task { for m in modules { await model.runTestModule(scope, m.id) } }
                        }
                        .controlSize(.small)
                        .disabled(busy)
                        .fixedSize()
                    }
                    ForEach(modules) { ModuleRow(scope: scope, module: $0) }
                }
            }
        }
    }
}

private struct ModuleRow: View {
    @Environment(AppModel.self) private var model
    let scope: String
    let module: TestTarget
    @State private var showLog = false

    var body: some View {
        let working = model.testing.working[module.id]
        let log = model.testing.logs[module.id] ?? ""
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 180) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    status(working)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if !log.isEmpty && working == nil {
                        Button(showLog ? "Hide Log" : "Log") { showLog.toggle() }.buttonStyle(.borderless).controlSize(.small)
                    }
                    Button("Build & Test") { Task { await model.runTestModule(scope, module.id) } }
                        .controlSize(.small)
                        .disabled(working != nil)
                }
                .fixedSize()
            }
            if showLog && !log.isEmpty {
                ScrollView {
                    Text(String(log.suffix(8000))).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(.leading, 18)
    }

    @ViewBuilder private func status(_ working: String?) -> some View {
        if let working {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(working).font(.caption).foregroundStyle(.secondary)
            }
        } else if let run = module.lastRun {
            let time = run.at.formatted(date: .abbreviated, time: .shortened)
            if !run.built {
                Label("Didn't build · \(time)", systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
            } else if let t = run.tests, !t.ok {
                Label("\(t.failed) failed, \(t.passed) passed · \(time)", systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
            } else if let t = run.tests, t.passed > 0 {
                Label("\(t.passed) passed · \(time)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            } else {
                Label("Built\(run.tests == nil ? "" : ", tests ran") · \(time)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            }
        } else {
            Text(module.type == .android ? module.path : "Swift package").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ChecklistRow: View {
    @Environment(AppModel.self) private var model
    let scope: String
    let target: TestTarget
    let item: ChecklistItem
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 16)
                Text(item.title + (item.required ? "" : " (optional)")).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if item.confirmable {
                    Toggle("Done", isOn: Binding(get: { item.status == .ok },
                                                 set: { on in model.testing.editTarget(scope, target.id) { $0.confirm(item.id, on) } }))
                        .toggleStyle(.checkbox)
                        .fixedSize()
                }
                if item.status != .ok, !item.help.isEmpty {
                    Button(open ? "Hide Steps" : "How") { open.toggle() }.buttonStyle(.borderless).fixedSize()
                }
            }
            if open && item.status != .ok {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(item.help.enumerated()), id: \.offset) { i, step in
                        Text("\(i + 1). \(step)").font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Button("Check Again") { Task { await model.gatherTestFacts() } }.controlSize(.small).padding(.top, 2)
                }
                .padding(.leading, 24)
            }
        }
    }

    private var icon: String {
        switch item.status {
        case .ok: return "checkmark.circle.fill"
        case .missing: return "xmark.circle"
        case .unknown: return "circle.dashed"
        }
    }

    private var color: Color {
        switch item.status {
        case .ok: return .green
        case .missing: return item.required ? .orange : .secondary
        case .unknown: return .secondary
        }
    }
}

private struct TargetOptions: View {
    @Environment(AppModel.self) private var model
    let scope: String
    let target: TestTarget
    let chosen: String

    var body: some View {
        let others = target.adapter.ordered(model.currentTestFacts).filter { $0.id != chosen }
            + (target.adapter.method(TestAdapters.preview.id) == nil && chosen != TestAdapters.preview.id ? [TestAdapters.preview] : [])
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            if !others.isEmpty {
                Text("Other ways").font(.callout.weight(.semibold))
                ForEach(others) { m in
                    AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.callout)
                            Text(m.why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Use") { model.testing.editTarget(scope, target.id) { $0.method = m.id } }.fixedSize()
                    }
                }
            }
            Text("Settings").font(.callout.weight(.semibold))
            field("Start command", \.startCommand, "e.g. npm run dev -- --host")
            field("Build command", \.buildCommand, target.type == .android ? "./gradlew assembleDebug" : "optional")
            field("Test command", \.testCommand, "e.g. npm test")
            if target.type == .web || target.type == .backend {
                field("Local URL", \.url, "e.g. http://localhost:3000")
                TextField("Port", text: Binding(get: { target.port.map(String.init) ?? "" },
                                                set: { v in model.testing.editTarget(scope, target.id) { $0.port = Int(v) } }))
                ListField(placeholder: target.type == .backend ? "Endpoints to call, one per line (GET /health)" : "Pages to open first, one per line",
                          items: Binding(get: { target.pages },
                                         set: { v in model.testing.editTarget(scope, target.id) { $0.set("pages", v.joined(separator: "\n")) } }),
                          perLine: true)
                    .lineLimit(2...6)
            }
            if target.type == .ios {
                field("Scheme", \.scheme, "found automatically")
                field("App Store Connect key ID", \.ascKeyID, "for TestFlight")
                field("App Store Connect issuer ID", \.ascIssuer, "for TestFlight")
            }
            if target.type == .embedded { field("Serial output command", \.serialCommand, "e.g. pio device monitor") }
            let devices = model.currentTestFacts.devices
            if !devices.isEmpty, target.type == .ios || target.type == .android {
                Picker("Device", selection: Binding(get: { target.devices.first ?? "" },
                                                    set: { v in model.testing.editTarget(scope, target.id) { $0.devices = v.isEmpty ? [] : [v] } })) {
                    Text("Automatic").tag("")
                    ForEach(devices) { Text("\($0.name) (\($0.kind.rawValue))").tag($0.id) }
                }
            }
            Text("\(target.repo)\(target.path.isEmpty ? "" : "/" + target.path)").font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let log = model.testing.logs[target.id], !log.isEmpty {
                FoldingDisclosure("Last run") {
                    ScrollView { Text(String(log.suffix(8000))).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 220)
                }
                .font(.callout)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func field(_ title: String, _ key: WritableKeyPath<TestTarget, String?>, _ prompt: String) -> some View {
        LabeledContent(title) {
            TextField(title, text: Binding(get: { target[keyPath: key] ?? "" },
                                           set: { v in model.testing.editTarget(scope, target.id) { $0[keyPath: key] = v.isEmpty ? nil : v } }),
                      prompt: Text(prompt))
                .labelsHidden()
        }
    }
}

private struct DeliverWhenRow: View {
    @Environment(AppModel.self) private var model
    let scope: String

    var body: some View {
        LabeledContent("Deliver to the phone") {
            Picker("Deliver", selection: Binding(get: { model.testing.store[scope].deliverWhen },
                                                 set: { v in model.testing.edit(scope) { $0.deliverWhen = v } })) {
                ForEach(DeliverWhen.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        Toggle("Build the latest main", isOn: Binding(get: { model.testing.store[scope].latestMain },
                                                     set: { v in model.testing.edit(scope) { $0.latestMain = v } }))
            .help("A build no session asked for fetches the latest commit of the main branch and builds it in a copy of its own; your folder, its branch and uncommitted work stay as they are. Off: builds the folder as it is.")
        Toggle("Ask about testing in this project's sessions", isOn: Binding(get: { !model.testing.store[scope].dontAsk },
                                                                            set: { v in model.testing.edit(scope) { $0.dontAsk = !v } }))
    }
}

/// A target building now: what it does and for how long, what it has printed so far, and a way to stop it.
private struct BuildingRow: View {
    @Environment(AppModel.self) private var model
    let targetID: String
    let step: String
    @State private var showOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ProgressView().controlSize(.small)
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(step + Self.elapsed(since: model.testing.started[targetID], now: context.date))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ChipRow(spacing: 8) {
                Button { model.stopTestBuild(targetID) } label: { Label("Stop", systemImage: "stop.circle") }
                    .help("Stop this build: what it runs ends now, and nothing is delivered")
                Button(showOutput ? "Hide Output" : "Show Output") { showOutput.toggle() }
                    .buttonStyle(.borderless)
            }
            if showOutput {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
                    LogBox(text: model.testing.controls[targetID]?.output ?? "", followsEnd: true)
                }
            }
        }
    }

    static func elapsed(since: Date?, now: Date) -> String {
        guard let since else { return "" }
        return " · " + Duration.seconds(max(0, Int(now.timeIntervalSince(since)))).formatted(.time(pattern: .minuteSecond))
    }
}

/// A build's output, its end in view.
private struct LogBox: View {
    let text: String
    var followsEnd = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing printed yet." : String(text.suffix(20000)))
                .font(.caption.monospaced()).textSelection(.enabled)
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(followsEnd ? .bottom : .top)
        .frame(maxHeight: 260)
        .padding(6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// For when testing misbehaves in a way it can't tell: Fix Testing and Restart Mindmill, always at hand.
private struct TroubleshootingCard: View {
    @Environment(AppModel.self) private var model
    let scope: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Troubleshooting").font(.headline)
            Text("When builds keep failing for no clear reason, or one never ends: Fix Testing stops what hangs (builds, Gradle's background processes, dev servers), reads your shell's settings again and looks at this Mac's tools again. If that doesn't help, restart Mindmill.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ChipRow(spacing: 8) {
                FixButtons(scope: scope, fixes: [.repair, .restart])
            }
            if let did = model.testRepairDone {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(did.isEmpty ? ["Nothing needed fixing."] : did, id: \.self) {
                        Label($0, systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// The buttons for a failed build's fixes, in the diagnosis's order.
private struct FixButtons: View {
    @Environment(AppModel.self) private var model
    let scope: String
    var delivery: TestDelivery?
    let fixes: [TestDiagnosis.Fix]

    var body: some View {
        ForEach(fixes, id: \.self) { fix in
            switch fix {
            case .retry:
                if let d = delivery {
                    Button { Task { await model.deliverTest(scope: d.scope, targetID: d.target, session: d.session) } } label: {
                        Label(fix.title, systemImage: "arrow.clockwise")
                    }
                    .disabled(model.testing.working[d.target] != nil)
                }
            case .repair:
                Button { Task { await model.repairTesting(scope: scope) } } label: {
                    Label(model.testRepairing ? "Fixing…" : fix.title, systemImage: "stethoscope")
                }
                .disabled(model.testRepairing)
                .help("Stop what hangs, read your shell's settings again and look at this Mac's tools again")
            case .restart:
                Button { model.restartApp() } label: { Label(fix.title, systemImage: "power") }
                    .help("Quit Mindmill and open it again")
            }
        }
    }
}

/// The builds before each target's last one, which its card shows.
private struct RecentDeliveries: View {
    @Environment(AppModel.self) private var model
    let scope: String

    var body: some View {
        let mine = model.testing.deliveries.filter { $0.scope == scope }
        let latest = Set(model.testing.store[scope].targets.compactMap { t in mine.first { $0.target == t.id }?.id })
        let list = mine.filter { !latest.contains($0.id) }.prefix(8)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Earlier builds").font(.headline)
                ForEach(Array(list)) { DeliveryRow(delivery: $0) }
            }
        }
    }
}

/// One build: how it went and why it failed, its log, and having a session fix it, which then builds it again.
private struct DeliveryRow: View {
    @Environment(AppModel.self) private var model
    let delivery: TestDelivery
    var heading: String?
    @State private var log: String?
    @State private var asking = false
    @State private var note = ""

    /// Only the latest delivery of its target offers fixes; older failures are history.
    private var isLatest: Bool { model.testing.deliveries.first { $0.target == delivery.target }?.id == delivery.id }

    var body: some View {
        let d = delivery
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if d.state == .building {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: d.wentWrong ? "xmark.circle" : "checkmark.circle")
                        .foregroundStyle(d.wentWrong ? Color.orange : Color.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let heading { Text(heading).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    Text("\(d.title) · \(d.label())").font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let version = d.versionLabel {
                        Text(version).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if d.state == .building, heading == nil {
                        Text(model.testing.working[d.target] ?? "Building…").font(.caption).foregroundStyle(.secondary)
                    }
                    if d.state == .failed, let dx = d.diagnosis {
                        Text(dx.title).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        if let m = d.message, m != dx.detail, m != dx.title {
                            Text(m).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        Text(dx.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    } else if let m = d.message {
                        Text(m).font(.caption).foregroundStyle(d.wentWrong ? Color.primary : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let fixes = d.fixes, let old = model.testing.deliveries.first(where: { $0.id == fixes }) {
                        Text("The fixed version of " + (old.number.map { "build \($0)" } ?? "the build before"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let fix = d.fix { FixStatusRow(fix: fix) }
            ChipRow(spacing: 8) {
                if d.wentWrong, d.fix?.pending != true, !asking {
                    Button { asking = true } label: { Label("Fix It", systemImage: "wrench.and.screwdriver") }
                        .help("Have a session fix it; Mindmill then builds and delivers it again")
                }
                if d.state == .failed, let dx = d.diagnosis, isLatest {
                    FixButtons(scope: d.scope, delivery: d, fixes: dx.fixes)
                }
                if d.state != .building, model.testing.log(d.id) != nil {
                    Button(log == nil ? "Show Log" : "Hide Log") { log = log == nil ? model.testing.log(d.id) : nil }
                        .buttonStyle(.borderless)
                }
                if d.state != .building {
                    Button("Remove", role: .destructive) { model.engine.tests.remove(d.id) }
                        .buttonStyle(.borderless)
                        .help("Remove this build and its files from the list, here and on the phones")
                }
            }
            .controlSize(.small)
            if asking { fixComposer(d) }
            if let log {
                LogBox(text: log, followsEnd: true)
                HStack(spacing: 8) {
                    Button("Copy Log") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(log, forType: .string)
                    }
                    Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.testing.folder(d.id).appendingPathComponent(TestCenter.logFile)]) }
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
        }
    }

    /// What to tell the session, and whether its own session goes on or a new one starts.
    @ViewBuilder private func fixComposer(_ d: TestDelivery) -> some View {
        let own = d.session.flatMap { model.session($0) }.flatMap { $0.space == .build ? $0 : nil }
        VStack(alignment: .leading, spacing: 6) {
            Text(own.map { "“\(SessionTitle.split($0.title).text)” is asked to fix it, with the build's log. When it's done, Mindmill builds it again and delivers it." }
                 ?? "A new Build session is asked to fix it, with the build's log. When it's done, Mindmill builds it again and delivers it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Anything to add (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
            ChipRow(spacing: 8) {
                Button("Fix It") { fix(d, newSession: false) }.buttonStyle(.borderedProminent)
                if own != nil { Button("Fix in a New Session") { fix(d, newSession: true) } }
                Button("Cancel") { asking = false; note = "" }.buttonStyle(.borderless)
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func fix(_ d: TestDelivery, newSession: Bool) {
        do {
            let r = try model.engine.tests.fix(d.id, note: note, newSession: newSession, show: true)
            model.notice = model.engine.tests.fixSpeech(r.session, continued: r.continued)
            asking = false
            note = ""
        } catch {
            model.notice = error.localizedDescription
        }
    }
}

/// How a session's fix of a build goes, with the way to its session.
private struct FixStatusRow: View {
    @Environment(AppModel.self) private var model
    let fix: TestFix

    var body: some View {
        let (state, title) = model.engine.tests.fixStatus(fix)
        let name = title.map { "“\($0)”" } ?? "The session"
        AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 200) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                switch state {
                case .working, .building: ProgressView().controlSize(.mini)
                case .needsYou, .stopped, .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                case .fixed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Text(text(state, name)).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let s = model.session(fix.session) {
                Button("Open Session") { model.engine.sessions.show(s) }.controlSize(.small).fixedSize()
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func text(_ state: TestFix.State, _ name: String) -> String {
        let next = fix.next.flatMap { id in model.testing.deliveries.first { $0.id == id } }
        switch state {
        case .working: return "\(name) is fixing it. When it's done, Mindmill builds it again and delivers it."
        case .needsYou: return "\(name) asks you something before it can finish. Answer it; the build follows."
        case .stopped: return "\(name) stopped before it finished. Tell it to go on, and the build follows."
        case .building: return "Building the fixed version…"
        case .fixed: return "Fixed" + (next.map { ": \($0.label())" } ?? "") + "."
        case .failed: return "The fixed version failed too" + (next.map { " (\($0.label()))" } ?? "") + "."
        }
    }
}

private struct InstallLinkView: View {
    let link: String

    var body: some View {
        AdaptiveCardLayout(spacing: 12, stackedSpacing: 8, minInfoWidth: 180) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Scan with the iPhone's camera to install").font(.callout)
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            QRCodeImage(text: link).frame(width: 120, height: 120)
        }
    }
}

/// Under a Build session (or a factory's) that changed code in a project without testing: asked once.
struct TestAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        let scope = session.project ?? ""
        let type = model.testing.store[scope].targets.first?.type
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
            Image(systemName: "checkmark.seal").foregroundStyle(.green).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(TestAskText.question(type)).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(TestAskText.detail(type, facts: model.currentTestFacts))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ChipRow(spacing: 8) {
                Button("Don't Ask for This Project") { model.testAnswer(session, scope: scope, "never") }
                Button("Not Now") { model.testAnswer(session, scope: scope, "later") }
                Button("Set Up Testing") { model.testAnswer(session, scope: scope, "setup") }.buttonStyle(.borderedProminent)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color.green.opacity(0.07))
        Divider()
    }
}

/// The session header's Test menu: deliver what the session builds to the phone, a preview or a link, or set it up.
struct TestHeaderButton: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        let scope = session.project ?? ""
        let plan = model.testing.store[scope]
        let busy = plan.targets.contains { model.testing.working[$0.id] != nil }
        Menu {
            if plan.isSetUp {
                ForEach(plan.targets.filter { $0.method != nil }) { t in
                    Button(plan.targets.count > 1 ? "Deliver \(t.title)" : "Deliver to Phone") {
                        Task { await model.deliverTest(scope: scope, targetID: t.id, session: session.id) }
                    }
                    .disabled(model.testing.working[t.id] != nil || !model.testTargetReady(t))
                }
                if let broken = model.testing.deliveries.first(where: { $0.session == session.id && $0.state != .building }),
                   broken.wentWrong, broken.fix?.pending != true {
                    Button("Fix the Failed Build") {
                        do {
                            let r = try model.engine.tests.fix(broken.id, show: true)
                            model.notice = model.engine.tests.fixSpeech(r.session, continued: r.continued)
                        } catch {
                            model.notice = error.localizedDescription
                        }
                    }
                }
                Divider()
                Button("Open Test…") {
                    model.testBuildFrom[scope] = session.id
                    model.openTestMenu(scope: scope)
                }
            } else {
                Button("Set Up Testing…") {
                    model.testBuildFrom[scope] = session.id
                    model.openTestMenu(scope: scope)
                }
            }
        } label: {
            Label(busy ? "Delivering…" : "Test", systemImage: "iphone.and.arrow.forward")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Build this session's version and deliver it to your phone, a preview or a link")
    }
}

/// Which version a test builds: the latest main (or this Mac's own copy of the project), or the version a session
/// is working on.
struct BuildFromRow: View {
    @Environment(AppModel.self) private var model
    let scope: String
    @State private var sessions: [(id: String, title: String, branch: String?)] = []
    @State private var own: String?
    @State private var loading = false

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Build from").font(.callout.weight(.medium))
                Text("Build the latest main, or the version a Build session works on in a copy of its own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if loading { ProgressView().controlSize(.small) }
                Picker("Build from", selection: Binding(get: { model.testBuildFrom[scope] ?? "" },
                                                        set: { model.testBuildFrom[scope] = $0.isEmpty ? nil : $0 })) {
                    Text(Self.short(own ?? Self.ownCopy, 40)).tag("")
                    ForEach(sessions, id: \.id) { s in
                        Text("“\(Self.short(SessionTitle.split(s.title).text, 40))”" + (s.branch.map { " (\(Self.short(Self.lastPart($0), 24)))" } ?? ""))
                            .tag(s.id)
                    }
                }
                .labelsHidden()
                .frame(minWidth: 160, maxWidth: 300)
                .help(choiceHelp)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .task(id: "\(scope)/\(model.testing.store[scope].latestMain)") { await load() }
    }

    /// The full title and branch of what's picked, since the menu shortens them.
    private var choiceHelp: String {
        guard let id = model.testBuildFrom[scope], let s = sessions.first(where: { $0.id == id }) else {
            return own ?? Self.ownCopy
        }
        return "“\(SessionTitle.split(s.title).text)”" + (s.branch.map { ", on \($0)" } ?? "")
    }

    static let ownCopy = "The project's own copy"

    static func short(_ s: String, _ limit: Int) -> String {
        s.count > limit ? String(s.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : s
    }

    /// `feature/team/1234-login-flow` → `1234-login-flow`.
    static func lastPart(_ branch: String) -> String {
        branch.split(separator: "/").last.map(String.init) ?? branch
    }

    private func load() async {
        loading = true
        own = await model.engine.tests.ownSource(scope).title
        sessions = await model.engine.tests.sessionsWithCopies(scope).map { ($0.session.id, $0.session.title, $0.branch) }
        if let picked = model.testBuildFrom[scope], !sessions.contains(where: { $0.id == picked }),
           model.session(picked) == nil {
            model.testBuildFrom[scope] = nil
        }
        loading = false
    }
}
