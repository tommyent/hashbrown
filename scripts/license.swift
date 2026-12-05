import CryptoKit
import Foundation
import Security

// Built with Sources/HashbrownCore/LicenseKey.swift by scripts/license.sh. See there for usage.

let service = "Hashbrown license signing key"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// The Keychain item holding the private key, read and written through the Security API so the key is
/// never on a command line.
let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "hashbrown"]

func readStored() -> Data? {
    var query = item
    query[kSecReturnData as String] = true
    var result: AnyObject?
    return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
}

func storedKey() -> Curve25519.Signing.PrivateKey {
    guard let raw = readStored(), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("No signing key in the Keychain. Run: scripts/license.sh new-signing-key")
    }
    return key
}

@main enum LicenseTool {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "new-signing-key":
            guard readStored() == nil else {
                fail("A signing key is already in the Keychain. Replacing it would invalidate every key sold.")
            }
            let key = Curve25519.Signing.PrivateKey()
            var add = item
            add[kSecValueData as String] = key.rawRepresentation
            add[kSecAttrLabel as String] = service
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
                fail("Couldn't save the signing key to the Keychain.")
            }
            print("Saved the private key to the Keychain as “\(service)”. Back it up in 1Password.")
            print("Public key for LicenseKey.publicKey:")
            print(key.publicKey.rawRepresentation.base64EncodedString())
        case "public-key":
            print(storedKey().publicKey.rawRepresentation.base64EncodedString())
        case "issue":
            guard arguments.count == 3 else { fail("Usage: scripts/license.sh issue \"Buyer name or email\" ORDER-ID") }
            let key = storedKey()
            guard key.publicKey.rawRepresentation.base64EncodedString() == LicenseKey.publicKey else {
                fail("The Keychain's signing key doesn't match LicenseKey.publicKey in this build.")
            }
            let license = try LicenseKey.issue(name: arguments[1], order: arguments[2], privateKey: key)
            guard LicenseKey.verify(license) != nil else { fail("The new key didn't verify.") }
            var link = URLComponents(string: "hashbrown://activate")!
            link.queryItems = [URLQueryItem(name: "key", value: license)]
            print(license)
            print(link.url!.absoluteString)
        default:
            fail("""
            Usage:
              scripts/license.sh new-signing-key      once: makes the signing key, prints its public half
              scripts/license.sh issue NAME ORDER     prints a key and a one-click activation link
              scripts/license.sh public-key           prints the public half of the Keychain's key
            """)
        }
    }
}
