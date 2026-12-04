import CryptoKit
import Foundation

/// Who a key was sold to. Hashbrown is free; a key only hides the supporter's spot in the toolbar.
public struct License: Equatable, Sendable {
    public let name: String
    public let order: String
}

/// Keys are `HB1.<payload>.<signature>`, signed with Hashbrown's private key. The app holds only the public
/// half, so it can check a key but can't make one. `scripts/license.sh` makes keys with the private half,
/// which lives in the seller's Keychain and never in this repository.
public enum LicenseKey {
    /// The public half of the signing key.
    public static let publicKey = "g0Do76E/BQpnR2wT63+PGTVrSdPgEXp0G4/nlBTzgx4="

    /// Keys arrive wrapped across lines in emails; whitespace is never part of one.
    public static func normalize(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace }
    }

    public static func verify(_ raw: String, publicKey: String = publicKey) -> License? {
        let parts = normalize(raw).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "HB1",
              let payload = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              key.isValidSignature(signature, for: payload),
              let fields = try? JSONDecoder().decode([String: String].self, from: payload) else { return nil }
        return License(name: fields["n"] ?? "", order: fields["o"] ?? "")
    }

    public static func issue(name: String, order: String, privateKey: Curve25519.Signing.PrivateKey) throws -> String {
        let payload = try JSONEncoder().encode(["n": name, "o": order])
        let signature = try privateKey.signature(for: payload)
        return "HB1.\(payload.base64URL).\(signature.base64URL)"
    }
}

extension Data {
    init?(base64URL text: Substring) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
