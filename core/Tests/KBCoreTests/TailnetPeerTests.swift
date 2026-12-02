import Foundation
import Testing
@testable import KBCore

struct TailnetPeerTests {
    @Test func onlyOnlineComputersWithAnAddress() {
        let json = """
        {"Self": {"HostName": "me"},
         "Peer": {
          "a": {"HostName": "studio", "DNSName": "studio.tail1.ts.net.", "TailscaleIPs": ["fd7a::1", "100.64.0.2"], "OS": "macOS", "Online": true},
          "b": {"HostName": "pixel", "DNSName": "pixel.tail1.ts.net.", "TailscaleIPs": ["100.64.0.3"], "OS": "android", "Online": true},
          "c": {"HostName": "Build box", "DNSName": "", "TailscaleIPs": ["100.64.0.4"], "OS": "linux", "Online": true},
          "d": {"HostName": "laptop", "DNSName": "laptop.tail1.ts.net.", "TailscaleIPs": ["100.64.0.5"], "OS": "windows", "Online": false}
         }}
        """
        let peers = TailnetPeer.computers(statusJSON: json)
        #expect(peers.map(\.name) == ["Build box", "studio"])
        #expect(peers[1].hosts == ["100.64.0.2", "studio.tail1.ts.net"])
        #expect(peers[0].hosts == ["100.64.0.4"])
        #expect(TailnetPeer.computers(statusJSON: "not json").isEmpty)
        #expect(TailnetPeer.phones(statusJSON: json).map(\.name) == ["pixel"])
    }

    @Test func aPairingOfferIsOneLineWithoutTheCode() throws {
        let o = PairingOffer(name: "Studio", owner: "Bo", hosts: ["100.64.0.2", "studio.ts.net"], port: 7878,
                             fingerprint: "ab", expiresIn: 540)
        #expect(o.line.hasSuffix("\n") && o.line.filter { $0 == "\n" }.count == 1)
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(o.line.utf8))
        #expect(v["kind"]?.string == "mindmill.pair" && v["fp"]?.string == "ab" && v["expiresIn"]?.int == 540)
        #expect(v["code"] == nil && v["open"]?.bool == false)
        #expect(PairingOffer(name: "S", owner: "", hosts: ["h"], port: 1, fingerprint: "ab", expiresIn: 60, open: true).line.contains(#""open":true"#))
        #expect(PairingOffer.device(fromReply: #"{"ok":true,"device":"Pixel 10"}"#) == "Pixel 10")
        #expect(PairingOffer.device(fromReply: #"{"ok":false}"#) == nil)
        #expect(PairingOffer.device(fromReply: "nope") == nil)
    }
}
