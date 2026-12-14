// Signs release archives so that the app takes updates only from the holder of the key.
//   swift tools/sign.swift keygen        makes the key once, prints the public half
//   swift tools/sign.swift public        prints the public half again
//   swift tools/sign.swift sign <file>   prints the file's signature
// The private key lives in ~/.config/tellyou/release-key, outside the repository. Keep a copy
// somewhere safe: without it no installed copy will accept a new version.
import CryptoKit
import Foundation

let keyURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tellyou/release-key")

func key() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: keyURL, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        FileHandle.standardError.write(Data("No release key at \(keyURL.path). Run: swift tools/sign.swift keygen\n".utf8))
        exit(1)
    }
    return key
}

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "keygen":
    guard !FileManager.default.fileExists(atPath: keyURL.path) else {
        FileHandle.standardError.write(Data("A release key already exists at \(keyURL.path). It is left as it is.\n".utf8))
        exit(1)
    }
    let new = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(
        atPath: keyURL.path, contents: Data(new.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600])
    print(new.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(key().publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count > 2:
    let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    print(try key().signature(for: data).base64EncodedString())
default:
    FileHandle.standardError.write(Data("usage: swift tools/sign.swift keygen | public | sign <file>\n".utf8))
    exit(1)
}
