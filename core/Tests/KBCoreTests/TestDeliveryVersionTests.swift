import Foundation
import Testing
@testable import KBCore

@Suite struct TestDeliveryVersionTests {
    func build(_ kind: DeliveryKind = .apk, state: TestDelivery.State = .sent, session: String? = nil,
               name: String? = nil, code: String? = nil) -> TestDelivery {
        var d = TestDelivery(scope: "s", target: "app", kind: kind, title: "App", state: state)
        d.session = session
        d.versionName = name
        d.versionCode = code
        return d
    }

    @Test func readsTheVersionGradleWroteBesideTheAPK() throws {
        let json = #"{"version":3,"elements":[{"type":"SINGLE","versionCode":7,"versionName":"2.1","outputFile":"app-arm.apk"},{"versionCode":52,"versionName":"1.4.0","outputFile":"app-debug.apk"}]}"#
        let v = try #require(BuildVersion.fromOutputMetadata(Data(json.utf8), apk: "app-debug.apk"))
        #expect(v.name == "1.4.0" && v.code == "52")
        #expect(BuildVersion.fromOutputMetadata(Data("{}".utf8), apk: "x.apk") == nil)
    }

    @Test func readsTheVersionFromAapt() throws {
        let out = "package: name='dk.x.app' versionCode='52' versionName='1.4.0' platformBuildVersionName='15'\nsdkVersion:'26'"
        let v = try #require(BuildVersion.fromBadging(out))
        #expect(v.name == "1.4.0" && v.code == "52")
        #expect(BuildVersion.fromBadging("ERROR: dump failed") == nil)
    }

    @Test func onlyAppBuildsShowAVersion() {
        #expect(build(name: "1.4.0", code: "52").versionLabel == "Version 1.4.0 · code 52")
        #expect(build(.iosLink, name: "1.4.0", code: "52").versionLabel == "Version 1.4.0 · build 52")
        #expect(build(.preview, name: "1.4.0", code: "52").versionLabel == nil)
        #expect(build().versionLabel == nil)
        #expect(build(name: "1.4.0", code: "52").summary["versionCode"]?.string == "52")
        #expect(build(.url, name: "1", code: "1").summary["versionName"] == nil)
    }

    @Test func aNewBuildReplacesAFailedOneOrTheSameVersionFromTheSameCopy() {
        let new = build(name: "1.4.0", code: "52")
        #expect(new.replaces(build(state: .failed)))
        #expect(new.replaces(build(name: "1.4.0", code: "52")))
        #expect(!new.replaces(build(name: "1.4.0", code: "51")))
        #expect(!new.replaces(build()), "an earlier build whose version is unknown stays")
        #expect(!build().replaces(build()), "nor does an unknown version replace anything that worked")
        #expect(!new.replaces(build(state: .failed, session: "other")), "another session's copy is another version")
        #expect(!new.replaces(build(state: .building)))
        #expect(!new.replaces(new))
        #expect(build(.url).replaces(build(.url)))
        #expect(!build(.preview).replaces(build(.preview)))

        var fixing = build(state: .failed)
        fixing.fix = TestFix(session: "s1", asked: Date())
        #expect(!new.replaces(fixing), "a failed build a session is fixing stays")
        var fix = new
        fix.fixes = fixing.id
        #expect(fix.replaces(fixing), "until its fix comes")
    }
}
