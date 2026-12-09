import Foundation
import Testing
@testable import KBCore

@Suite struct GitCloneTests {
    @Test func knowsAGitURL() {
        for ok in ["https://github.com/me/app.git", "git@github.com:me/app.git", "ssh://git@host/x/app", "https://dev.azure.com/o/p/_git/app", "file:///tmp/r.git"] {
            #expect(GitClone.isRemote(ok), "\(ok)")
        }
        for bad in ["", "app", "-u https://x", "https://", "git@host:", "https://x y"] {
            #expect(!GitClone.isRemote(bad), "\(bad)")
        }
    }

    @Test func namesTheFolderAsGitDoes() {
        #expect(GitClone.folderName("https://github.com/me/app.git") == "app")
        #expect(GitClone.folderName("git@github.com:me/My%20App.git") == "My App")
        #expect(GitClone.folderName("https://dev.azure.com/o/p/_git/mobile/") == "mobile")
        #expect(GitClone.folderName("https://x/.git") == nil)
    }

    @Test func clonesOnlyIntoAFreeFolderUnderHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("kb-clone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("projects/app"), withIntermediateDirectories: true)
        let d = try GitClone.destination(url: "https://github.com/me/web.git", parent: "~/projects", name: nil, home: home.path)
        #expect(d.name == "web" && d.full.hasSuffix("/projects/web"))
        #expect(throws: (any Error).self) { try GitClone.destination(url: "https://github.com/me/app.git", parent: "~/projects", name: nil, home: home.path) }
        #expect(try GitClone.destination(url: "https://github.com/me/app.git", parent: "~/projects", name: "app2", home: home.path).name == "app2")
        #expect(throws: (any Error).self) { try GitClone.destination(url: "https://github.com/me/x.git", parent: "/etc", name: nil, home: home.path) }
        #expect(throws: (any Error).self) { try GitClone.destination(url: "not a url", parent: "~", name: nil, home: home.path) }
    }

    @Test func saysWhyACloneFailed() {
        #expect(GitClone.failure("Cloning into 'x'...\nfatal: could not read Username for 'https://github.com': terminal prompts disabled").contains("sign in"))
        #expect(GitClone.failure("ERROR: Repository not found.\nfatal: Could not read from remote repository.").contains("no repository"))
    }
}

@Suite struct GitHostTests {
    @Test func knowsTheServer() {
        #expect(GitHost.of("https://github.com/me/app.git") == .github)
        #expect(GitHost.of("git@github.com:me/app.git") == .github)
        #expect(GitHost.of("https://acme@dev.azure.com/acme/Mobile/_git/app") == .azureDevOps(organization: "acme"))
        #expect(GitHost.of("git@ssh.dev.azure.com:v3/acme/Mobile/app") == .azureDevOps(organization: "acme"))
        #expect(GitHost.of("https://acme.visualstudio.com/Mobile/_git/app") == .azureDevOps(organization: "acme"))
        #expect(GitHost.of("https://git.example.com/x.git") == .other("git.example.com"))
        #expect(GitHost.of("nonsense") == nil)
        #expect(GitHost.azureDevOps(organization: "acme").tokenPage == "https://dev.azure.com/acme/_usersSettings/tokens")
        #expect(GitHost.other("x").tokenPage == nil)
    }

    @Test func knowsWhenGitWantsASignIn() {
        #expect(GitClone.needsSignIn("fatal: could not read Username for 'https://github.com': terminal prompts disabled"))
        #expect(GitClone.needsSignIn("remote: HTTP Basic: Access denied\nfatal: Authentication failed for 'https://x'"))
        #expect(!GitClone.needsSignIn("fatal: destination path 'x' already exists and is not an empty directory."))
    }
}
