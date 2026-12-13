// Signs ESEC updates with Ed25519, so the app only installs updates made with your private key.
//   swift Tools/update-signing.swift keygen <keyfile>   create a key (once); prints the public key for Updater.swift
//   swift Tools/update-signing.swift public <keyfile>   print the public key again
//   swift Tools/update-signing.swift sign <keyfile> <file>   print the base64 signature of <file>
// Keep the key file private and backed up: it never goes into the repository. Without it you can't ship
// updates that existing installs will accept.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("Can't read a signing key from \(path)")
    }
    return key
}

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage: keygen|public <keyfile>  or  sign <keyfile> <file>") }

switch args[1] {
case "keygen":
    let path = args[2]
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) already exists; not overwriting it") }
    let key = Curve25519.Signing.PrivateKey()
    let dir = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    FileManager.default.createFile(atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "public":
    print(loadKey(args[2]).publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard args.count >= 4, let data = FileManager.default.contents(atPath: args[3]) else { fail("Can't read the file to sign") }
    print(try loadKey(args[2]).signature(for: data).base64EncodedString())

default:
    fail("unknown command \(args[1])")
}
