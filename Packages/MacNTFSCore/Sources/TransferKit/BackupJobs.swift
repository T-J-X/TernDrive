import Foundation

/// A completed rename may already be visible. Reload the list before retrying a save.
public enum BackupJobStoreError: Error, Equatable, Sendable {
    case publicationUncertain
}

/// The on-disk format remains an array of BackupJob. Source order identifies
/// each root in the backup manifest and must survive a load and save unchanged.
public enum BackupJobList {
    public static let maximumJobs = 100
    public static let maximumSources = 32
    public static let maximumBytes = 1_048_576

    /// Check structure and URL syntax only. The worker must still open and
    /// verify each directory and check for overlaps when a backup is requested.
    public static func validate(_ jobs: [BackupJob]) throws(BackupFailure) {
        guard jobs.count <= maximumJobs else { throw .invalidJob }
        var ids = Set<UUID>()
        for job in jobs {
            guard ids.insert(job.id).inserted, (1...maximumSources).contains(job.sources.count) else {
                throw .invalidJob
            }
            for source in job.sources {
                guard (try? TransferPath.directoryComponents(source)) != nil else { throw .invalidJob }
            }
        }
    }

    public static func encode(_ jobs: [BackupJob]) throws(BackupFailure) -> Data {
        try validate(jobs)
        guard let data = try? JSONEncoder().encode(jobs), data.count <= maximumBytes else { throw .invalidJob }
        return data
    }

    public static func decode(_ data: Data) throws(BackupFailure) -> [BackupJob] {
        guard data.count <= maximumBytes,
              let jobs = try? JSONDecoder().decode([BackupJob].self, from: data) else { throw .invalidJob }
        try validate(jobs)
        return jobs
    }
}
