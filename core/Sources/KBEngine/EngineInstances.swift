import Foundation
import KBCore

/// Instances in the engine (docs/remote-api.md, Instances): the list, a new one, a new project in one, and switching,
/// which the host does.
extension MindmillEngine {
    /// The config's instances, with this engine's open one as current even when it started on `--root`.
    public func instanceList() -> InstanceList {
        var list = InstanceList.load(configURL: configURL)
        if let instance, list.instance(instance.id) != nil { list.current = instance.id }
        return list
    }

    public func instancesJSON() -> JSONValue {
        let list = instanceList()
        return ["current": .string(list.current), "instances": .array(list.instances.map { i in
            let registry = KBLayout.home(root: i.rootURL).appendingPathComponent("kb.json")
            let projects = (try? Registry.load(registry))?.projects.count ?? 0
            return ["id": .string(i.id), "name": .string(i.name), "path": .string(KBConfig.abbreviateTilde(i.rootURL.path)),
                    "exists": .bool(FileManager.default.fileExists(atPath: registry.path)), "projects": .number(Double(projects))]
        })]
    }

    /// Adds an instance for `folder`, making its knowledge base unless it has one.
    @discardableResult
    public func createInstance(name: String, folder: URL) throws -> MindmillInstance {
        var list = instanceList()
        let made = try list.add(name: name, root: folder.path)
        try InstanceFolder.prepare(folder)
        try list.save(configURL: configURL)
        return made
    }

    /// A new project in another instance's knowledge base; the open one's projects don't change.
    public func addProject(_ draft: ProjectDraft, to target: MindmillInstance) throws -> (project: String, scopes: [String]) {
        let url = KBLayout.home(root: target.rootURL).appendingPathComponent("kb.json")
        let r = (try? Registry.load(url)) ?? Registry()
        if let problem = draft.problem(in: r) { throw InstanceError(problem) }
        let out = try draft.apply(to: r)
        try out.registry.save(root: target.rootURL)
        return (out.project, out.scopes)
    }

    func registerInstanceMethods() {
        methods.register("instances.list") { [unowned self] _, _ in instancesJSON() }

        methods.register("instance.create") { [unowned self] _, p in
            guard let name = p["name"]?.string, let path = p["path"]?.string, !path.isEmpty else {
                throw RemoteError.badParams("Give the instance a name and a folder.")
            }
            let made: MindmillInstance
            do {
                made = try createInstance(name: name, folder: URL(fileURLWithPath: try FolderListing.underHome(path).full))
            } catch {
                throw RemoteError.badParams(error.localizedDescription)
            }
            let switching = p["open"]?.bool == true ? try switchInstance(made.id) : false
            return ["id": .string(made.id), "switching": .bool(switching)]
        }

        methods.register("app.restart") { [unowned self] _, p in
            guard let host = onRestart else {
                throw RemoteError.unavailable("Mindmill on this \(platform.machineWord) can't restart itself; restart it there.")
            }
            if let reason = host(p["force"]?.bool == true) { return ["restarting": false, "reason": .string(reason)] }
            return ["restarting": true]
        }

        methods.register("instance.switch") { [unowned self] _, p in
            guard let id = p["id"]?.string, !id.isEmpty else { throw RemoteError.badParams("Which instance?") }
            return ["switching": .bool(try switchInstance(id))]
        }

        methods.register("folders.clone") { [unowned self] _, p in
            do {
                return ["folder": try await cloneRepository(url: p["url"]?.string ?? "", into: p["parent"]?.string ?? "~", name: p["name"]?.string,
                                                            username: p["username"]?.string, token: p["token"]?.string)]
            } catch let e as CloneSignInNeeded {
                throw RemoteError(code: "sign_in", message: e.localizedDescription)
            } catch {
                throw RemoteError.badParams(error.localizedDescription)
            }
        }

        methods.register("folders.create") { _, p in
            do {
                return ["folder": try FolderListing.create(in: p["parent"]?.string ?? "~", name: p["name"]?.string ?? "")]
            } catch {
                throw RemoteError.badParams(error.localizedDescription)
            }
        }
    }

    /// Clones `url` into a new folder in `parent` (named `name`, else as git names it), for a project's location.
    /// Git never asks for a password here. It tries the user's own git credentials, then the GitHub CLI's or Azure
    /// CLI's sign-in for those servers; a repository cloned with one of those keeps using it. With `token` it clones
    /// with that user name and token and saves them in git's credentials. When the server still wants a sign-in it
    /// throws `CloneSignInNeeded`.
    public func cloneRepository(url: String, into parent: String, name: String?, username: String? = nil, token: String? = nil,
                                home: String = NSHomeDirectory()) async throws -> JSONValue {
        let dest = try GitClone.destination(url: url, parent: parent, name: name, home: home)
        let remote = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = GitHost.of(remote)
        var env = tests.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_SSH_COMMAND"] = env["GIT_SSH_COMMAND"] ?? "ssh -o BatchMode=yes"
        let secret = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var helpers: [String?] = []
        if !secret.isEmpty {
            let user = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            env["MINDMILL_GIT_USER"] = user.isEmpty ? "mindmill" : user
            env["MINDMILL_GIT_SECRET"] = secret
            helpers = [GitCredentialHelper.fromEnvironment]
        } else {
            helpers = [nil]
            if case .github? = host, let gh = Self.executable("gh", in: env),
               await TestShell.run("\(TestShell.quote(gh)) auth token -h github.com", environment: env, timeout: 20).code == 0 {
                helpers.append(GitCredentialHelper.githubCLI(gh))
            }
            if case .azureDevOps? = host, let az = Self.executable("az", in: env),
               await TestShell.run("\(TestShell.quote(az)) account get-access-token --resource \(AzureSignIn.devOpsResource) --query expiresOn -o tsv",
                                   environment: env, timeout: 60).code == 0 {
                helpers.append(GitCredentialHelper.azureCLI(az))
            }
        }
        var output = ""
        for helper in helpers {
            let config = helper.map { "-c credential.helper= -c credential.helper=\(TestShell.quote($0)) " } ?? ""
            let r = await TestShell.run("git \(config)clone -- \(TestShell.quote(remote)) \(TestShell.quote(dest.full)) 2>&1", environment: env, timeout: 900)
            output = r.output
            if r.code == 0, FileManager.default.fileExists(atPath: dest.full + "/.git") {
                await keepSignIn(helper, tokenGiven: !secret.isEmpty, remote: remote, in: dest.full, environment: env)
                return ["name": .string(dest.name), "path": .string(Registry.tildePath(dest.full, home: dest.home)), "repository": true]
            }
            if FileManager.default.fileExists(atPath: dest.full) { try? FileManager.default.removeItem(atPath: dest.full) }
            guard GitClone.needsSignIn(output) else { break }
        }
        if GitClone.needsSignIn(output) { throw CloneSignInNeeded(host: host, tokenTried: !secret.isEmpty) }
        throw NSError(domain: "KB", code: 2, userInfo: [NSLocalizedDescriptionKey: GitClone.failure(output)])
    }

    /// After a clone: a CLI sign-in stays the repository's way in; a token goes into git's own credentials (the
    /// keychain on a Mac), so later pulls and pushes work.
    private func keepSignIn(_ helper: String?, tokenGiven: Bool, remote: String, in dir: String, environment env: [String: String]) async {
        guard let helper else { return }
        let git = "git -C \(TestShell.quote(dir)) "
        if !tokenGiven {
            _ = await TestShell.run(git + "config --local --add credential.helper '' && " + git + "config --local --add credential.helper \(TestShell.quote(helper))",
                                    environment: env, timeout: 20)
            return
        }
        guard let c = URLComponents(string: remote), let scheme = c.scheme, scheme.hasPrefix("http"), let host = c.host else { return }
        var env = env
        env["MINDMILL_GIT_PROTOCOL"] = scheme
        env["MINDMILL_GIT_HOST"] = host + (c.port.map { ":\($0)" } ?? "")
        if await TestShell.output(git + "config --get-all credential.helper", environment: env) == nil {
            #if os(macOS)
            _ = await TestShell.run(git + "config --local credential.helper osxkeychain", environment: env, timeout: 20)
            #else
            _ = await TestShell.run(git + "config --local credential.helper manager", environment: env, timeout: 20)
            #endif
        }
        _ = await TestShell.run("printf 'protocol=%s\\nhost=%s\\nusername=%s\\npassword=%s\\n\\n' \"$MINDMILL_GIT_PROTOCOL\" \"$MINDMILL_GIT_HOST\" "
                                + "\"$MINDMILL_GIT_USER\" \"$MINDMILL_GIT_SECRET\" | " + git + "credential approve", environment: env, timeout: 30)
    }

    /// The full path of `name` on the PATH in `env`.
    static func executable(_ name: String, in env: [String: String]) -> String? {
        (env["PATH"] ?? "").split(separator: ":").map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Asks the host to open the instance, a moment after this answer has gone out. False: it is open already.
    func switchInstance(_ id: String) throws -> Bool {
        let list = instanceList()
        guard let target = list.instance(id) else { throw RemoteError.notFound("There's no such instance on this \(platform.machineWord).") }
        guard id != list.current else { return false }
        guard let host = onSwitchInstance else {
            throw RemoteError.unavailable("This \(platform.machineWord) can't switch instances from the phone yet.")
        }
        guard FileManager.default.fileExists(atPath: KBLayout.home(root: target.rootURL).appendingPathComponent("kb.json").path) else {
            throw RemoteError.badParams("\(target.name)'s folder (\(target.root)) isn't there any more.")
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            host(target)
        }
        return true
    }
}

/// The server wants a sign-in to clone: what to tell the user, and where they can make a token.
public struct CloneSignInNeeded: LocalizedError {
    public var host: GitHost?
    /// A token was given and the server still said no.
    public var tokenTried: Bool

    public var errorDescription: String? {
        let name = host?.name ?? "The server"
        return tokenTried ? "\(name) didn't accept that user name and token. Check the token can read the repository."
            : "\(name) wants you to sign in to clone it."
    }
}
