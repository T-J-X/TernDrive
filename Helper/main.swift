import Foundation
import HelperRuntime

@main struct MacNTFSHelperMain {
    static func main() async {
        do { try await HelperDaemon.run() }
        catch {
            // No provider output, target identifiers, credentials, or user paths in this diagnostic.
            FileHandle.standardError.write(Data("TernDrive helper unavailable: local trust or runtime setup is incomplete.\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
