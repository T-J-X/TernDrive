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

private func decoded(_ value: String, bytes: Int) -> Data? {
    guard value.utf8.count == 4 * ((bytes + 2) / 3),
          let data = Data(base64Encoded: value), data.count == bytes,
          data.contains(where: { $0 != 0 }), data.base64EncodedString() == value else { return nil }
    return data
}

private func verify() throws -> Bool {
    let args = CommandLine.arguments
    guard args.count == 5, let signature = decoded(args[4], bytes: 64) else { return false }
    let source = try publicKey(args[1])
    guard let key = decoded(source, bytes: 32),
          try publicKey(args[2]).utf8.elementsEqual(source.utf8) else { return false }

    let image = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
    let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    return !image.isEmpty && verifier.isValidSignature(signature, for: image)
}

guard (try? verify()) == true else {
    FileHandle.standardError.write(Data("Update signature verification failed.\n".utf8))
    exit(EXIT_FAILURE)
}
