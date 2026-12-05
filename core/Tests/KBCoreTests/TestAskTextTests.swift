import Testing
@testable import KBCore

@Suite struct TestAskTextTests {
    private func facts(_ phones: [(String, String?)]) -> TestEnvironmentFacts {
        var f = TestEnvironmentFacts()
        f.phones = phones.map { .init(name: $0.0, platform: $0.1) }
        f.companionPaired = !phones.isEmpty
        return f
    }

    @Test func androidAppNamesTheAndroidPhone() {
        #expect(TestAskText.question(.android) == "Try what this session builds on your Android phone?")
        let d = TestAskText.detail(.android, facts: facts([("Pixel 9", "android"), ("iPhone", "ios")]))
        #expect(d.hasSuffix("builds reach Pixel 9 at each checkpoint."), "\(d)")
    }

    @Test func anIPhoneAloneDoesNotCountForAnAndroidApp() {
        let f = facts([("iPhone", "ios")])
        #expect(!f.phonePaired(RemotePlatform.android))
        #expect(f.phonePaired(nil))
        #expect(TestAskText.detail(.android, facts: f).contains("No Android phone has Mindmill paired yet"))
    }

    @Test func aPhoneThatNeverSaidItsPlatformCounts() {
        #expect(facts([("Old phone", nil)]).phonePaired(RemotePlatform.android))
    }

    @Test func webAppReachesEveryPhone() {
        let d = TestAskText.detail(.web, facts: facts([("Pixel 9", "android"), ("iPhone", "ios")]))
        #expect(d.hasSuffix("builds reach Pixel 9 and iPhone at each checkpoint."), "\(d)")
        #expect(TestAskText.detail(.web, facts: facts([])).contains("No phone has Mindmill paired yet"))
    }

    @Test func androidChecklistNeedsAnAndroidPhone() {
        let target = TestTarget(id: "t", type: .android, repo: "app", path: "/x", title: "App")
        var c = TestContext(facts: facts([("iPhone", "ios")]), target: target)
        let phone = AndroidTestAdapter().checklist("companion", c).first { $0.id == "phone" }
        #expect(phone?.status == .missing)
        #expect(phone?.title == "Mindmill on an Android phone is paired")
        c.facts = facts([("Pixel", "android")])
        #expect(AndroidTestAdapter().checklist("companion", c).first { $0.id == "phone" }?.status == .ok)
    }
}
