// Run once on the release Mac with --create-key, then pin the printed public
// key in Packaging/Info.plist. Never publish the private Keychain item.
import CryptoKit
import Foundation
import Security

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 2 else { fail("Usage: swift Scripts/SignUpdate.swift --create-key | Riai-<version>.dmg") }
let identity: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "local.matsuri.Riai.release-signing",
    kSecAttrAccount as String: "Ed25519"
]
if args[1] == "--create-key" {
    let key = Curve25519.Signing.PrivateKey()
    var item = identity
    item[kSecValueData as String] = key.rawRepresentation
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { fail("Cannot add release key (\(status)). Existing keys are never overwritten.") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}
var query = identity
query[kSecReturnData as String] = true
var result: CFTypeRef?
guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
    fail("The Riai release key is unavailable in this Mac’s Keychain.")
}
let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: "Packaging/Info.plist")), format: nil) as? [String: Any]
guard let version = plist?["CFBundleShortVersionString"] as? String,
      (plist?["RiaiUpdatePublicKey"] as? String) == key.publicKey.rawRepresentation.base64EncodedString()
else { fail("The release key does not match the pinned public key.") }
let file = URL(fileURLWithPath: args[1])
guard file.lastPathComponent == "Riai-\(version).dmg" else { fail("Incorrect release filename.") }
let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
let signature = try key.signature(for: Data(file.lastPathComponent.utf8) + Data(digest))
try signature.write(to: file.appendingPathExtension("sig"), options: .atomic)
