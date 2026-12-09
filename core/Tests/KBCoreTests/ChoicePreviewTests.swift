import Foundation
import Testing
@testable import KBCore

@Suite struct ChoicePreviewTests {
    let reply = """
    **Which button style?**

    ```previews
    Rounded | /tmp/a.png
    - Square | ~/designs/b.html
    /tmp/c.webp
    ```

    ```choices
    Rounded (Recommended)
    Square
    c.webp
    ```
    """

    @Test func aPreviewsBlockListsEachOptionAndStillEndsWithChoices() {
        let list = ChoicePreview.all(in: reply)
        #expect(list.map(\.title) == ["Rounded", "Square", "c.webp"])
        #expect(list.map(\.path) == ["/tmp/a.png", "~/designs/b.html", "/tmp/c.webp"])
        #expect(list.map(\.kind) == [.image, .page, .image])
        #expect(MarkdownBlocks.trailingChoices(reply)?.options.count == 3, "previews before the choices don't hide them")
        #expect(!ChoiceAnswer.withoutChoices(reply).contains("```"))
        #expect(ChoicePreview.kind(of: "notes.txt") == nil)
    }

    @Test func folderIDsAreStableAndSafeForPreviewGet() {
        let id = ChoicePreview.folderID(session: "s1", item: "i1")
        #expect(id == ChoicePreview.folderID(session: "s1", item: "i1"))
        #expect(id != ChoicePreview.folderID(session: "s1", item: "i2"))
        #expect(id.hasPrefix("pv-") && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" })
    }

    @Test func aPageTakesOnlyItsOwnRelativeAssetsAlong() {
        let html = #"<link href="style.css"><img src="img/a.png"><img src='https://x.y/b.png'><script src="../up.js"></script><div style="background:url('bg.jpg')"></div><a href="other.html">x</a>"#
        #expect(Set(ChoicePreview.pageAssets(html)) == ["style.css", "img/a.png", "bg.jpg"])
    }

    @Test func theSlideshowCarriesEverySlideSafely() {
        let page = ChoicePreview.slideshow([
            .init(title: "A </script>", src: "slide1.png", kind: .image),
            .init(title: "B", src: nil, kind: .page, missing: "Couldn't find b.html."),
        ])
        #expect(page.contains("slide1.png"))
        #expect(page.contains("Couldn't find b.html."))
        #expect(!page.contains("A </script>"), "a title can't end the script")
        #expect(!page.contains("{{SLIDES}}") && !page.contains("{{TITLE}}"))
    }
}

@Suite struct LatestMainTests {
    @Test func theDefaultBranchComesFromOriginHeadElseMainOrMaster() {
        #expect(TestSources.defaultBranch(originHead: "origin/develop\n", remoteBranches: ["origin/main"]) == "develop")
        #expect(TestSources.defaultBranch(originHead: nil, remoteBranches: ["origin/feature/x", "origin/master"]) == "master")
        #expect(TestSources.defaultBranch(originHead: nil, remoteBranches: ["origin/main", "origin/master"]) == "main")
        #expect(TestSources.defaultBranch(originHead: nil, remoteBranches: ["origin/feature"]) == nil)
    }

    @Test func onlySmallLocalFilesAreCarriedToTheCopy() {
        let listing = "local.properties\napp/google-services.json\nbuild/\napp/build/\n.gradle/\nnode_modules/\n.env\nlogs/run.log\n"
        #expect(TestSources.carriedFiles(listing) == ["local.properties", "app/google-services.json", ".env"])
    }

    @Test func mindmillsOwnCopiesAreNobodysWork() {
        let porcelain = """
        worktree /repo
        branch refs/heads/main

        worktree /data/\(TestSources.snapshotFolder)/repo-1a2b
        detached

        worktree /repo-wt
        branch refs/heads/feature
        """
        #expect(TestSources.checkouts(porcelain: porcelain).map(\.path) == ["/repo", "/repo-wt"])
        #expect(TestSources.snapshotName(repo: "/a/my app") == TestSources.snapshotName(repo: "/a/my app"))
        #expect(TestSources.snapshotName(repo: "/a/app") != TestSources.snapshotName(repo: "/b/app"))
    }

    @Test func latestMainIsOnByDefaultAndKept() throws {
        var plan = ScopeTestPlan()
        #expect(plan.latestMain)
        let old = try JSONDecoder().decode(ScopeTestPlan.self, from: Data(#"{"targets": []}"#.utf8))
        #expect(old.latestMain)
        plan.latestMain = false
        let again = try JSONDecoder().decode(ScopeTestPlan.self, from: JSONEncoder().encode(plan))
        #expect(!again.latestMain)
    }
}
