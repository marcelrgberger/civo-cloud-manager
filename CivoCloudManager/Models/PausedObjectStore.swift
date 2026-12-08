import Foundation

struct PausedObjectStore: Codable, Identifiable, Sendable {
    let id: String
    let originalName: String
    let originalMaxSize: Int
    let credentialId: String?
    let accessKeyId: String?
    let region: String
    let endpoint: String
    let pausedAt: Date
    let fileCount: Int
    let totalSizeBytes: Int64
    let vaultPrefix: String

    var backupVerified: Bool? = nil
    var inventory: [BackupObject]? = nil

    struct BackupObject: Codable, Equatable, Sendable {
        let key: String
        let size: Int
        var security: S3ObjectSecurity? = nil
    }

    func validateBackup(_ objects: [S3Object]) throws {
        guard backupVerified != false else { throw PauseError.backupNotVerified }
        guard objects.count == fileCount,
              objects.reduce(Int64(0), { $0 + Int64($1.size) }) == totalSizeBytes else {
            throw PauseError.vaultDataIncomplete(originalName, expected: fileCount, actual: objects.count)
        }
        if let inventory {
            let expected = inventory.map { BackupObject(key: $0.key, size: $0.size) }.sorted { $0.key < $1.key }
            let actual = objects.map { BackupObject(key: String($0.key.dropFirst(vaultPrefix.count)), size: $0.size) }.sorted { $0.key < $1.key }
            guard expected == actual, objects.allSatisfy({ $0.key.hasPrefix(vaultPrefix) }) else {
                throw PauseError.backupNotVerified
            }
        }
    }

    var pausedAtDisplay: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: pausedAt, relativeTo: Date())
    }

    var totalSizeDisplay: String {
        if totalSizeBytes < 1024 { return "\(totalSizeBytes) B" }
        if totalSizeBytes < 1024 * 1024 { return "\(totalSizeBytes / 1024) KB" }
        if totalSizeBytes < 1024 * 1024 * 1024 { return "\(totalSizeBytes / (1024 * 1024)) MB" }
        return String(format: "%.1f GB", Double(totalSizeBytes) / (1024 * 1024 * 1024))
    }
}

struct PausedStoreManifest: Codable, Sendable {
    var stores: [PausedObjectStore]
}
