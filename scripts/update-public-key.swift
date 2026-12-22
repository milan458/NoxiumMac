// Prints the public half of the update key: swift scripts/update-public-key.swift KEY_FILE
// The key file holds 32 random bytes as base64, the format Sparkle's own tools use.
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 2,
      let text = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8),
      let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), seed.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
    FileHandle.standardError.write(Data("error: the update key must be 32 bytes as base64\n".utf8))
    exit(1)
}
print(key.publicKey.rawRepresentation.base64EncodedString())
