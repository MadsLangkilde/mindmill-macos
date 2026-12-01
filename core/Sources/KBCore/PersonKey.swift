import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// This person's Mindmill identity: a P-256 key pair made once, with the name and email they go by. Other Mindmills
/// know them by the key; joining one means signing its challenge. P-256 with SHA-256 and DER signatures, so phones
/// can keep the key in their own key stores (Android Keystore, the Secure Enclave).
public struct PersonKey: Sendable {
    public var name: String
    public var email: String
    /// The public key as SubjectPublicKeyInfo DER, base64.
    public let publicKey: String
    #if canImport(CryptoKit)
    private let privateKey: P256.Signing.PrivateKey
    #endif

    public var keyID: String { Self.keyID(publicKey: publicKey) ?? "" }

    /// Four words both sides can compare to be sure they talk to the same key.
    public var words: String { Self.words(keyID: keyID) }

    /// The text a guest signs to join: the host's challenge and the certificate it saw, so a challenge relayed
    /// through someone else's connection is useless.
    public static func joinMessage(nonce: String, fingerprint: String) -> Data {
        Data("mindmill-join-v1\n\(nonce)\n\(fingerprint.lowercased())".utf8)
    }

    public static func keyID(publicKey base64: String) -> String? {
        guard let der = Data(base64Encoded: base64), !der.isEmpty else { return nil }
        return KBCore.Digest.sha256Hex(der)
    }

    public static func words(keyID: String) -> String {
        let bytes = stride(from: 0, to: min(8, keyID.count), by: 2).compactMap { i -> UInt8? in
            let s = keyID.index(keyID.startIndex, offsetBy: i)
            return UInt8(keyID[s..<keyID.index(s, offsetBy: 2)], radix: 16)
        }
        return bytes.map { KeyWords.list[Int($0) % KeyWords.list.count] }.joined(separator: " ")
    }

    #if canImport(CryptoKit)
    init(name: String, email: String, privateKey: P256.Signing.PrivateKey) {
        self.name = name
        self.email = email
        self.privateKey = privateKey
        self.publicKey = privateKey.publicKey.derRepresentation.base64EncodedString()
    }

    /// The signature (DER, base64) of `message`.
    public func sign(_ message: Data) -> String {
        ((try? privateKey.signature(for: message))?.derRepresentation ?? Data()).base64EncodedString()
    }

    public static func verify(publicKey: String, message: Data, signature: String) -> Bool {
        guard let der = Data(base64Encoded: publicKey), let sig = Data(base64Encoded: signature),
              let key = try? P256.Signing.PublicKey(derRepresentation: der),
              let s = try? P256.Signing.ECDSASignature(derRepresentation: sig) else { return false }
        return key.isValidSignature(s, for: message)
    }

    /// The key kept in `url` (made the first time), with the name and email stored next to it.
    public static func load(_ url: URL, defaultName: @autoclosure () -> String, defaultEmail: @autoclosure () -> String) throws -> PersonKey {
        if let data = try? Data(contentsOf: url),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let raw = o["privateKey"].flatMap({ Data(base64Encoded: $0) }),
           let k = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return PersonKey(name: o["name"] ?? "", email: o["email"] ?? "", privateKey: k)
        }
        let key = PersonKey(name: defaultName(), email: defaultEmail(), privateKey: P256.Signing.PrivateKey())
        try key.save(url)
        return key
    }

    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let o = ["name": name, "email": email, "privateKey": privateKey.rawRepresentation.base64EncodedString()]
        let data = try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// A new key, not saved: for tests.
    public static func make(name: String, email: String) -> PersonKey {
        PersonKey(name: name, email: email, privateKey: P256.Signing.PrivateKey())
    }
    #else
    /// No P-256 on this platform yet: nobody can join from here, and joins can't be checked.
    public static func verify(publicKey: String, message: Data, signature: String) -> Bool { false }
    #endif
}

enum KeyWords {
    static let list = [
        "acorn", "anchor", "apple", "arrow", "badge", "basil", "beach", "bell", "berry", "birch", "bison", "blade",
        "bloom", "board", "boat", "bolt", "bread", "brick", "bridge", "brook", "cabin", "cactus", "camel", "candle",
        "canoe", "cedar", "chalk", "cherry", "cliff", "clock", "cloud", "clover", "coast", "comet", "coral", "crane",
        "crown", "daisy", "delta", "desk", "dove", "dune", "eagle", "ember", "fern", "field", "flame", "flute",
        "forest", "fox", "frost", "garden", "gecko", "ginger", "glacier", "globe", "grape", "harbor", "hazel", "heron",
        "hill", "honey", "island", "ivy", "jade", "jungle", "kayak", "kettle", "kiwi", "ladder", "lake", "lantern",
        "lemon", "lily", "lime", "lotus", "maple", "marble", "meadow", "melon", "mint", "moon", "moss", "nest",
        "oak", "ocean", "olive", "orbit", "otter", "owl", "palm", "panda", "pearl", "pebble", "pepper", "pine",
        "planet", "plum", "pond", "poppy", "prism", "quartz", "rabbit", "rain", "raven", "reef", "ridge", "river",
        "robin", "rose", "ruby", "sage", "salmon", "sand", "shell", "silver", "sky", "slate", "snow", "spark",
        "spruce", "star", "stone", "storm", "sun", "swan", "thistle", "tiger", "trail", "tulip", "valley", "violet",
        "wave", "whale", "willow", "wind", "wolf", "zebra",
    ]
}
