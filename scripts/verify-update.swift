// Verify the local sign_update result before changing either update channel.
import CryptoKit
import Foundation

private struct UpdateInfo: Decodable {
    let SUPublicEDKey: String
}

private func publicKey(_ path: String) throws -> String {
    let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
    return try PropertyListDecoder().decode(UpdateInfo.self, from: bytes).SUPublicEDKey
}

private func verify() throws -> Bool {
    let args = CommandLine.arguments
    guard args.count == 5,
          let signature = Data(base64Encoded: args[4]), signature.count == 64,
          signature.base64EncodedString() == args[4] else { return false }
    let source = try publicKey(args[1])
    guard try publicKey(args[2]) == source,
          let key = Data(base64Encoded: source), key.count == 32 else { return false }

    let image = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
    let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    return !image.isEmpty && verifier.isValidSignature(signature, for: image)
}

guard (try? verify()) == true else {
    FileHandle.standardError.write(Data("Update signature verification failed.\n".utf8))
    exit(EXIT_FAILURE)
}
