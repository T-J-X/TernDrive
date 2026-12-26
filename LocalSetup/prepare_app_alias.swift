#!/usr/bin/env swift
import Darwin
import Foundation

/// Builds an ordinary staging artifact. Installation into /Applications belongs to the reviewed package.
enum AliasPreparationError: Error, CustomStringConvertible {
    case invalid(String)
    var description: String { switch self { case let .invalid(message): message } }
}

do {
    guard geteuid() != 0 else { throw AliasPreparationError.invalid("Prepare the alias as the signed-in user, not root.") }
    guard CommandLine.arguments.count == 2 else {
        throw AliasPreparationError.invalid("Usage: swift LocalSetup/prepare_app_alias.swift STAGING_ALIAS_PATH")
    }
    let target = URL(fileURLWithPath: "/Library/Application Support/TernDrive/TernDrive.app", isDirectory: true)
    let output = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
    guard output.lastPathComponent == "TernDrive.app",
          !output.path.hasPrefix("/Applications/"), output.path != target.path else {
        throw AliasPreparationError.invalid("The output must be a staging path named TernDrive.app, outside /Applications.")
    }
    var targetStat = stat()
    guard lstat(target.path, &targetStat) == 0, targetStat.st_mode & S_IFMT == S_IFDIR,
          targetStat.st_uid == 0, targetStat.st_mode & 0o022 == 0 else {
        throw AliasPreparationError.invalid("The fixed protected app must already exist as a root-owned, non-writable app directory.")
    }
    let descriptor = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
    guard descriptor >= 0 else {
        throw AliasPreparationError.invalid("The staging alias must not already exist, and its parent must be writable.")
    }
    close(descriptor)
    do {
        let bookmark = try target.bookmarkData(options: [.suitableForBookmarkFile],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: output)
        var aliasStat = stat()
        guard lstat(output.path, &aliasStat) == 0, aliasStat.st_mode & S_IFMT == S_IFREG,
              try output.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile == true else {
            throw AliasPreparationError.invalid("The staging output is not a native Finder alias file.")
        }
        let resolved = try URL(resolvingAliasFileAt: output, options: [.withoutUI, .withoutMounting])
        guard resolved.standardizedFileURL.path == target.standardizedFileURL.path else {
            throw AliasPreparationError.invalid("The alias did not resolve to the fixed protected application.")
        }
        let report: [String: Any] = ["alias": output.path, "target": target.path, "nativeFinderAlias": true]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    } catch {
        try? FileManager.default.removeItem(at: output)
        throw error
    }
} catch {
    FileHandle.standardError.write(Data("Alias preparation failed: \(error)\n".utf8))
    exit(EXIT_FAILURE)
}
