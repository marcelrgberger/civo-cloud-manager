import Foundation
import CryptoKit

struct PauseProgress: Sendable {
    let phase: Phase
    let currentFile: Int
    let totalFiles: Int
    let currentFileName: String
    let bytesCopied: Int64
    let bytesTotal: Int64
    var copyStartTime: Date?

    enum Phase: String, Sendable {
        case preparing = "Preparing"
        case copying = "Copying"
        case verifying = "Verifying"
        case deleting = "Deleting"
        case resizing = "Resizing Vault"
        case completed = "Completed"
    }

    var fraction: Double {
        guard totalFiles > 0 else { return 0 }
        return Double(currentFile) / Double(totalFiles)
    }

    var estimatedTimeRemaining: String? {
        guard phase == .copying, bytesCopied > 0, bytesTotal > bytesCopied,
              let start = copyStartTime else { return nil }
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed > 2 else { return nil }
        let bytesPerSecond = Double(bytesCopied) / elapsed
        guard bytesPerSecond > 0 else { return nil }
        let remainingSeconds = Int(Double(bytesTotal - bytesCopied) / bytesPerSecond)
        if remainingSeconds < 60 { return "~\(remainingSeconds)s remaining" }
        let minutes = remainingSeconds / 60
        if minutes < 60 { return "~\(minutes)m \(remainingSeconds % 60)s remaining" }
        return "~\(minutes / 60)h \(minutes % 60)m remaining"
    }
}

final class ObjectStorePauseService: Sendable {
    static let vaultName = "civo-cloud-manager"
    static let vaultCredentialName = "civo-cloud-manager-vault"

    static func newVaultName(credentialID: String, region: String) -> String {
        let identity = SHA256.hash(data: Data(credentialID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(vaultName)-\(identity)-\(region.lowercased())"
    }
    static func isVaultName(_ name: String) -> Bool {
        name == vaultName || name.count <= 63 && name.range(of: "^civo-cloud-manager-[a-f0-9]{24}-[a-z0-9-]+$", options: .regularExpression) != nil
    }

    private static let manifestKey = "paused/manifest.json"
    private static let pausedPrefix = "paused/"
    private static let defaultVaultSize = 500
    private static let maxConcurrentTransfers = 4

    private let storeService: CivoObjectStoreService
    private let session: URLSession
    private let manifestDirectory: URL
    private var region: String { storeService.region }

    init(storeService: CivoObjectStoreService = CivoObjectStoreService(), session: URLSession = DemoNetwork.sharedSession, manifestDirectory: URL = AppEnvironment.supportDirectory.appending(path: "CivoCloudManager/PausedStores", directoryHint: .isDirectory)) {
        self.storeService = storeService.scoped()
        self.session = session
        self.manifestDirectory = manifestDirectory
    }

    // MARK: - Vault Setup

    func findVault() async throws -> CivoObjectStore? {
        let stores = try await storeService.listObjectStores().completeItems()
        // Preserve existing vaults after a key rotation as well as the original fixed-name vault.
        return stores.first { $0.name == Self.vaultName } ?? stores.first { store in
            guard let credentialID = store.credentialId else { return false }
            return store.name == Self.newVaultName(credentialID: credentialID, region: region)
        }
    }

    func findVaultCredential() async throws -> CivoObjectStoreCredential? {
        let creds = try await storeService.listCredentials().completeItems()
        return creds.first { $0.name == Self.vaultCredentialName }
    }

    func setupVault() async throws -> (store: CivoObjectStore, credential: CivoObjectStoreCredential) {
        // Check if vault already exists — resolve credential via store's credential_id
        if let vault = try await findVault() {
            if let credId = vault.credentialId {
                let cred = try await storeService.showCredential(credId)
                return (vault, try await waitForCredentialReady(cred))
            }
            // Vault exists but no credential linked — fall through to create
        }

        // Create credential first
        var credential: CivoObjectStoreCredential
        if let existing = try await findVaultCredential() {
            credential = existing
        } else {
            credential = try await storeService.createCredential(["name": Self.vaultCredentialName])
            Log.info("Created vault credential: \(credential.displayName)")
        }

        credential = try await waitForCredentialReady(credential)
        try Task.checkCancellation()

        // Create vault store with that credential
        var vault: CivoObjectStore
        if let existing = try await findVault() {
            vault = existing
        } else {
            vault = try await storeService.createObjectStore(
                name: Self.newVaultName(credentialID: credential.id, region: region),
                maxSizeGB: Self.defaultVaultSize,
                accessKeyId: credential.accessKeyId
            )
            Log.info("Created vault store: \(vault.name)")

            try await waitForStoreReady(vault.id)
            vault = try await storeService.showObjectStore(vault.id)
        }

        // Resolve the actual credential linked to the store
        let resolvedCredential: CivoObjectStoreCredential
        if let credId = vault.credentialId {
            resolvedCredential = try await storeService.showCredential(credId)
        } else {
            resolvedCredential = credential
        }

        return (vault, try await waitForCredentialReady(resolvedCredential))
    }

    // MARK: - Pause

    func pauseStore(
        _ store: CivoObjectStore,
        credential: CivoObjectStoreCredential,
        progress: @Sendable @escaping (PauseProgress) -> Void
    ) async throws {
        guard !Self.isVaultName(store.name) else { throw PauseError.protectedVault }
        // 1. Setup vault
        progress(PauseProgress(phase: .preparing, currentFile: 0, totalFiles: 0, currentFileName: "Setting up vault...", bytesCopied: 0, bytesTotal: 0))
        let (vault, vaultCred) = try await setupVault()

        // 2. Create S3 clients
        guard let sourceEndpoint = store.objectstoreEndpoint,
              let sourceAccessKey = credential.accessKeyId,
              let sourceSecretKey = credential.secretAccessKeyId else {
            throw PauseError.missingCredentials
        }

        guard let vaultEndpoint = vault.objectstoreEndpoint,
              let vaultAccessKey = vaultCred.accessKeyId,
              let vaultSecretKey = vaultCred.secretAccessKeyId else {
            throw PauseError.missingVaultCredentials
        }

        let sourceClient = S3Client(endpoint: sourceEndpoint, accessKey: sourceAccessKey, secretKey: sourceSecretKey, region: region, session: session)
        let vaultClient = S3Client(endpoint: vaultEndpoint, accessKey: vaultAccessKey, secretKey: vaultSecretKey, region: region, session: session)

        let vaultPrefix = "\(Self.pausedPrefix)\(store.name)/"
        let manifest = try await loadManifest(vaultClient: vaultClient, vaultBucket: vault.name)
        guard !manifest.stores.contains(where: { $0.vaultPrefix == vaultPrefix }),
              try await vaultClient.listAllObjects(bucket: vault.name, prefix: vaultPrefix).isEmpty else {
            throw PauseError.backupAlreadyExists(store.name)
        }

        // 3. List all files in source store
        progress(PauseProgress(phase: .preparing, currentFile: 0, totalFiles: 0, currentFileName: "Listing files...", bytesCopied: 0, bytesTotal: 0))
        let allObjects = try await sourceClient.listAllObjects(bucket: store.name, prefix: "")
        try S3Client.validateCopySizes(allObjects)
        let totalFiles = allObjects.count
        let totalBytes = Int64(allObjects.reduce(0) { $0 + $1.size })

        if totalFiles == 0 {
            // Persist recovery metadata before deleting even an empty store.
            let entry = PausedObjectStore(
                id: UUID().uuidString,
                originalName: store.name,
                originalMaxSize: store.maxSize ?? Self.defaultVaultSize,
                credentialId: credential.id,
                accessKeyId: credential.accessKeyId,
                region: region,
                endpoint: sourceEndpoint,
                pausedAt: Date(),
                fileCount: 0,
                totalSizeBytes: 0,
                vaultPrefix: "\(Self.pausedPrefix)\(store.name)/"
            )
            try await savePausedMetadata(vaultClient: vaultClient, vaultBucket: vault.name, entry: entry)
            try await verifySourceUnchanged(client: sourceClient, bucket: store.name, snapshot: allObjects)
            try Task.checkCancellation()

            progress(PauseProgress(phase: .deleting, currentFile: 0, totalFiles: 0, currentFileName: store.name, bytesCopied: 0, bytesTotal: 0))
            try await storeService.removeObjectStore(store.id)
            progress(PauseProgress(phase: .completed, currentFile: 0, totalFiles: 0, currentFileName: "", bytesCopied: 0, bytesTotal: 0))
            return
        }

        // 4. Ensure vault has enough space
        let requiredGB = Int(totalBytes / (1024 * 1024 * 1024)) + 1
        try await ensureVaultCapacity(vault: vault, additionalGB: requiredGB, vaultClient: vaultClient)

        // 5. Copy files to vault (parallel, max 4 concurrent)
        let pauseCounter = TransferCounter()
        let pauseCopyStart = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            var inflight = 0
            for object in allObjects {
                if inflight >= Self.maxConcurrentTransfers {
                    try await group.next()
                    inflight -= 1
                }
                group.addTask {
                    try Task.checkCancellation()
                    let destKey = "\(vaultPrefix)\(object.key)"
                    let copiedBytes = try await sourceClient.copyObject(bucket: store.name, key: object.key, to: vaultClient, destinationBucket: vault.name, destinationKey: destKey)
                    let (files, bytes) = await pauseCounter.add(bytes: Int64(copiedBytes))
                    progress(PauseProgress(phase: .copying, currentFile: files, totalFiles: totalFiles, currentFileName: object.key, bytesCopied: bytes, bytesTotal: totalBytes, copyStartTime: pauseCopyStart))
                }
                inflight += 1
            }
            try await group.waitForAll()
        }
        let bytesCopied = await pauseCounter.totalBytes

        // 6. Verify — compare keys and sizes, not just count
        progress(PauseProgress(phase: .verifying, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "Verifying copy...", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        let vaultObjects = try await vaultClient.listAllObjects(bucket: vault.name, prefix: vaultPrefix)
        try verifyObjects(source: allObjects, copied: vaultObjects, sourcePrefix: "", copiedPrefix: vaultPrefix)

        // Recovery metadata must be durable before the original store is removed.
        let entry = PausedObjectStore(
            id: UUID().uuidString,
            originalName: store.name,
            originalMaxSize: store.maxSize ?? Self.defaultVaultSize,
            credentialId: store.credentialId,
            accessKeyId: store.accessKeyId,
            region: region,
            endpoint: sourceEndpoint,
            pausedAt: Date(),
            fileCount: totalFiles,
            totalSizeBytes: totalBytes,
            vaultPrefix: vaultPrefix
        )
        try await savePausedMetadata(vaultClient: vaultClient, vaultBucket: vault.name, entry: entry)
        try await verifySourceUnchanged(client: sourceClient, bucket: store.name, snapshot: allObjects)
        try Task.checkCancellation()

        // 8. Delete original store
        progress(PauseProgress(phase: .deleting, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: store.name, bytesCopied: bytesCopied, bytesTotal: totalBytes))
        try await storeService.removeObjectStore(store.id)

        progress(PauseProgress(phase: .completed, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        Log.info("Paused object store '\(store.name)': \(totalFiles) files, \(entry.totalSizeDisplay)")
    }

    // MARK: - Resume

    func resumeStore(
        _ paused: PausedObjectStore,
        progress: @Sendable @escaping (PauseProgress) -> Void
    ) async throws {
        guard paused.region == region else { throw CivoAPIError.noRegion }
        try Task.checkCancellation()
        // 1. Get vault — resolve credential via store's credential_id
        progress(PauseProgress(phase: .preparing, currentFile: 0, totalFiles: 0, currentFileName: "Connecting to vault...", bytesCopied: 0, bytesTotal: 0))
        guard let vault = try await findVault(), let credId = vault.credentialId else {
            throw PauseError.vaultNotFound
        }
        let vaultCred = try await storeService.showCredential(credId)

        guard let vaultEndpoint = vault.objectstoreEndpoint,
              let vaultAccessKey = vaultCred.accessKeyId,
              let vaultSecretKey = vaultCred.secretAccessKeyId else {
            throw PauseError.missingVaultCredentials
        }

        let vaultClient = S3Client(endpoint: vaultEndpoint, accessKey: vaultAccessKey, secretKey: vaultSecretKey, region: region, session: session)

        // 2. List files in vault and validate BEFORE creating a new store
        progress(PauseProgress(phase: .preparing, currentFile: 0, totalFiles: 0, currentFileName: "Validating vault data...", bytesCopied: 0, bytesTotal: 0))
        let restoredFlag = "restored/\(paused.id)"
        let vaultObjects = try await vaultClient.listAllObjects(bucket: vault.name, prefix: paused.vaultPrefix)
        try S3Client.validateCopySizes(vaultObjects)
        let totalFiles = vaultObjects.count
        let totalBytes = Int64(vaultObjects.reduce(0) { $0 + $1.size })

        // Validate vault contents match manifest metadata
        if paused.fileCount > 0 && totalFiles == 0 {
            throw PauseError.vaultDataMissing(paused.originalName)
        }
        if paused.fileCount > 0 && totalFiles < paused.fileCount {
            throw PauseError.vaultDataIncomplete(paused.originalName, expected: paused.fileCount, actual: totalFiles)
        }

        // 3. Recreate the original store only when its name is unoccupied.
        progress(PauseProgress(phase: .preparing, currentFile: 0, totalFiles: 0, currentFileName: "Creating \(paused.originalName)...", bytesCopied: 0, bytesTotal: 0))
        let existingStores = try await storeService.listObjectStores().completeItems()
        guard !existingStores.contains(where: { $0.name == paused.originalName }) else {
            // Ownership may be unknown after orphan recovery; never overwrite a separately active store.
            throw PauseError.storeAlreadyExists(paused.originalName)
        }
        let readyStore = try await createStoreWithCredential(paused)

        // 4. Get the credential for the new store to build S3 client
        guard let destEndpoint = readyStore.objectstoreEndpoint else {
            throw PauseError.missingCredentials
        }

        // Find the credential used by the new store
        let destCredential: CivoObjectStoreCredential?
        if let credId = readyStore.credentialId {
            destCredential = try await storeService.showCredential(credId)
        } else {
            // Fallback: use the credential referenced in paused metadata
            if let credId = paused.credentialId {
                destCredential = try await storeService.showCredential(credId)
            } else {
                destCredential = nil
            }
        }

        guard let destAccessKey = destCredential?.accessKeyId,
              let destSecretKey = destCredential?.secretAccessKeyId else {
            throw PauseError.missingCredentials
        }

        let destClient = S3Client(endpoint: destEndpoint, accessKey: destAccessKey, secretKey: destSecretKey, region: region, session: session)

        // 5. Copy files back (parallel, max 4 concurrent)
        let resumeCounter = TransferCounter()
        let resumeCopyStart = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            var inflight = 0
            for object in vaultObjects {
                let originalKey = String(object.key.dropFirst(paused.vaultPrefix.count))
                guard !originalKey.isEmpty else { continue }

                if inflight >= Self.maxConcurrentTransfers {
                    try await group.next()
                    inflight -= 1
                }
                group.addTask {
                    try Task.checkCancellation()
                    let copiedBytes = try await vaultClient.copyObject(bucket: vault.name, key: object.key, to: destClient, destinationBucket: paused.originalName, destinationKey: originalKey)
                    let (files, bytes) = await resumeCounter.add(bytes: Int64(copiedBytes))
                    progress(PauseProgress(phase: .copying, currentFile: files, totalFiles: totalFiles, currentFileName: originalKey, bytesCopied: bytes, bytesTotal: totalBytes, copyStartTime: resumeCopyStart))
                }
                inflight += 1
            }
            try await group.waitForAll()
        }
        let bytesCopied = await resumeCounter.totalBytes

        // 6. Verify — compare keys and sizes
        progress(PauseProgress(phase: .verifying, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "Verifying restore...", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        if totalFiles > 0 {
            let restoredObjects = try await destClient.listAllObjects(bucket: paused.originalName, prefix: "")
            try verifyObjects(source: vaultObjects, copied: restoredObjects, sourcePrefix: paused.vaultPrefix, copiedPrefix: "")
        }

        // 7. Mark as fully restored in vault (safety flag for auto-recovery)
        try await vaultClient.uploadObject(bucket: vault.name, key: restoredFlag, data: Data(), contentType: "text/plain")

        // 8. Delete vault data files (keep .restored flag as recovery marker)
        progress(PauseProgress(phase: .deleting, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "Cleaning up vault...", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        let keysToDelete = vaultObjects.map(\.key)
        if !keysToDelete.isEmpty {
            try await vaultClient.deleteObjects(bucket: vault.name, keys: keysToDelete)
        }

        // 9. Remove from manifest (safe: .restored flag still present for auto-recovery)
        try await removePausedMetadata(vaultClient: vaultClient, vaultBucket: vault.name, pausedId: paused.id)

        // 10. Delete .restored flag (manifest already updated, flag no longer needed)
        do {
            try await vaultClient.deleteObject(bucket: vault.name, key: restoredFlag)
        } catch {
            Log.warning("Could not delete .restored flag for '\(paused.originalName)': \(error.localizedDescription)")
        }

        // 11. Shrink vault if possible
        progress(PauseProgress(phase: .resizing, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "Optimizing vault size...", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        try await shrinkVaultIfPossible(vault: vault, vaultClient: vaultClient)

        progress(PauseProgress(phase: .completed, currentFile: totalFiles, totalFiles: totalFiles, currentFileName: "", bytesCopied: bytesCopied, bytesTotal: totalBytes))
        Log.info("Resumed object store '\(paused.originalName)': \(totalFiles) files restored")
    }

    private func createStoreWithCredential(_ paused: PausedObjectStore) async throws -> CivoObjectStore {
        let resolvedAccessKey = try await resolveAccessKey(for: paused)
        if let ak = resolvedAccessKey {
            Log.info("Resume: resolved access_key_id=***\(ak.suffix(4)) for '\(paused.originalName)'")
        } else {
            Log.error("Resume: could not resolve access key for '\(paused.originalName)' — API will create new credential!")
        }

        let newStore = try await storeService.createObjectStore(
            name: paused.originalName,
            maxSizeGB: paused.originalMaxSize,
            accessKeyId: resolvedAccessKey
        )
        try await waitForStoreReady(newStore.id)
        return try await storeService.showObjectStore(newStore.id)
    }

    private func resolveAccessKey(for paused: PausedObjectStore) async throws -> String? {
        // Strategy 1: Fetch fresh from API using credentialId
        if let credId = paused.credentialId {
            let cred = try await storeService.showCredential(credId)
            if let ak = cred.accessKeyId {
                Log.info("Resume: resolved via credentialId → '\(cred.name ?? credId)'")
                return ak
            }
        }
        // Strategy 2: Use stored accessKeyId as fallback
        if let ak = paused.accessKeyId {
            Log.info("Resume: using stored accessKeyId")
            return ak
        }
        // Strategy 3: Search all credentials for one matching the store name
        let allCreds = try await storeService.listCredentials().completeItems()
        if let match = allCreds.first(where: { $0.name == paused.originalName }) {
            Log.info("Resume: matched credential by name '\(match.name ?? "")'")
            return match.accessKeyId
        }
        Log.error("Resume: all 3 strategies failed — credentialId=\(paused.credentialId ?? "nil"), accessKeyId=\(paused.accessKeyId.map { "***\($0.suffix(4))" } ?? "nil"), no name match")
        return nil
    }

    // MARK: - Manifest

    func loadManifest(vaultClient: S3Client, vaultBucket: String) async throws -> PausedStoreManifest {
        do {
            let data = try await vaultClient.downloadObject(bucket: vaultBucket, key: Self.manifestKey)
            return try JSONDecoder.pauseDecoder.decode(PausedStoreManifest.self, from: data)
        } catch let error as S3Error {
            // Only treat 404 (file not found) as empty manifest
            if case .httpError(let code, _) = error, code == 404 {
                return PausedStoreManifest(stores: [])
            }
            throw error
        }
    }

    func loadPausedStores() async throws -> [PausedObjectStore] {
        guard let vault = try await findVault() else {
            return loadLocalManifest().stores
        }
        // Resolve credential via store's credential_id
        guard let credId = vault.credentialId else {
            return loadLocalManifest().stores
        }
        let cred = try await storeService.showCredential(credId)
        guard let endpoint = vault.objectstoreEndpoint,
              let accessKey = cred.accessKeyId,
              let secretKey = cred.secretAccessKeyId else {
            return loadLocalManifest().stores
        }
        let client = S3Client(endpoint: endpoint, accessKey: accessKey, secretKey: secretKey, region: region, session: session)
        var manifest = try await loadManifest(vaultClient: client, vaultBucket: vault.name)

        // Clean up manifest entries for fully restored stores (check .restored flag)
        let activeStoreNames = Set((try? await storeService.listObjectStores().completeItems())?.map(\.name) ?? [])
        var repaired = false
        var idsToRemove: Set<String> = []
        let candidateStores = manifest.stores.filter { activeStoreNames.contains($0.originalName) }
        for stale in candidateStores {
            let restoredFlag = "restored/\(stale.id)"
            let isFullyRestored = (try? await client.headObject(bucket: vault.name, key: restoredFlag)) != nil

            if isFullyRestored {
                // .restored flag present — clean up vault folder and remove manifest entry
                do {
                    let keysToClean = try await client.listAllObjects(bucket: vault.name, prefix: stale.vaultPrefix).map(\.key)
                    try await client.deleteObjects(bucket: vault.name, keys: keysToClean)
                    try await client.deleteObject(bucket: vault.name, key: restoredFlag)
                } catch {
                    Log.warning("Vault cleanup failed for '\(stale.originalName)': \(error.localizedDescription)")
                    continue
                }
                idsToRemove.insert(stale.id)
                repaired = true
                Log.info("Cleaned up fully restored store: \(stale.originalName)")
            } else {
                // No .restored flag — only clean if vault folder is verifiably empty (not a listing error)
                do {
                    let vaultFiles = try await client.listAllObjects(bucket: vault.name, prefix: stale.vaultPrefix)
                    if vaultFiles.isEmpty {
                        idsToRemove.insert(stale.id)
                        repaired = true
                        Log.info("Cleaned up restored store (empty vault folder): \(stale.originalName)")
                    }
                } catch {
                    Log.warning("Could not verify vault contents for '\(stale.originalName)': \(error.localizedDescription)")
                }
            }
        }
        if !idsToRemove.isEmpty {
            manifest.stores.removeAll { idsToRemove.contains($0.id) }
        }

        // Repair: detect orphaned folders in vault not tracked in manifest
        let vaultContents = try await client.listObjects(bucket: vault.name, prefix: Self.pausedPrefix, delimiter: "/")
        let trackedPrefixes = Set(manifest.stores.map(\.vaultPrefix))
        for prefix in vaultContents.commonPrefixes {
            guard prefix != Self.pausedPrefix, !trackedPrefixes.contains(prefix) else { continue }
            // A same-name active store does not prove that these backup objects were restored.
            let storeName = String(prefix.dropFirst(Self.pausedPrefix.count).dropLast())
            let objects = try await client.listAllObjects(bucket: vault.name, prefix: prefix)
            let totalBytes = Int64(objects.reduce(0) { $0 + $1.size })
            let entry = PausedObjectStore(
                id: UUID().uuidString,
                originalName: String(storeName),
                originalMaxSize: Self.recoveredCapacity(bytes: totalBytes),
                credentialId: nil,
                accessKeyId: nil,
                region: region,
                endpoint: endpoint,
                pausedAt: Date(),
                fileCount: objects.count,
                totalSizeBytes: totalBytes,
                vaultPrefix: prefix
            )
            manifest.stores.append(entry)
            repaired = true
            Log.warning("Recovered orphaned paused store: \(storeName) (\(objects.count) files)")
        }

        if repaired {
            let data = try JSONEncoder.pauseEncoder.encode(manifest)
            try await client.uploadObject(bucket: vault.name, key: Self.manifestKey, data: data, contentType: "application/json")
        }

        // Auto-shrink vault if oversized
        try? await shrinkVaultIfPossible(vault: vault, vaultClient: client)

        saveLocalManifest(manifest)
        return manifest.stores
    }

    private func savePausedMetadata(vaultClient: S3Client, vaultBucket: String, entry: PausedObjectStore) async throws {
        var manifest = try await loadManifest(vaultClient: vaultClient, vaultBucket: vaultBucket)
        manifest.stores.removeAll { $0.id == entry.id || $0.vaultPrefix == entry.vaultPrefix }
        manifest.stores.append(entry)
        let data = try JSONEncoder.pauseEncoder.encode(manifest)
        try await vaultClient.uploadObject(bucket: vaultBucket, key: Self.manifestKey, data: data, contentType: "application/json")
        saveLocalManifest(manifest)
    }

    private func removePausedMetadata(vaultClient: S3Client, vaultBucket: String, pausedId: String) async throws {
        var manifest = try await loadManifest(vaultClient: vaultClient, vaultBucket: vaultBucket)
        manifest.stores.removeAll { $0.id == pausedId }
        let data = try JSONEncoder.pauseEncoder.encode(manifest)
        try await vaultClient.uploadObject(bucket: vaultBucket, key: Self.manifestKey, data: data, contentType: "application/json")
        saveLocalManifest(manifest)
    }

    func discardPausedStore(_ paused: PausedObjectStore) async throws {
        guard paused.region == region else { throw CivoAPIError.noRegion }
        try Task.checkCancellation()
        guard let vault = try await findVault(), let vaultCredId = vault.credentialId else {
            throw PauseError.vaultNotFound
        }
        let cred = try await storeService.showCredential(vaultCredId)
        guard let endpoint = vault.objectstoreEndpoint,
              let ak = cred.accessKeyId, let sk = cred.secretAccessKeyId else {
            throw PauseError.missingVaultCredentials
        }
        let client = S3Client(endpoint: endpoint, accessKey: ak, secretKey: sk, region: region, session: session)

        // Delete any remaining vault data for this store
        let vaultFiles = try await client.listAllObjects(bucket: vault.name, prefix: paused.vaultPrefix)
        if !vaultFiles.isEmpty {
            try await client.deleteObjects(bucket: vault.name, keys: vaultFiles.map(\.key))
        }
        // Delete .restored flag if present
        let restoredFlag = "restored/\(paused.id)"
        try? await client.deleteObject(bucket: vault.name, key: restoredFlag)

        // Remove from manifest
        try await removePausedMetadata(vaultClient: client, vaultBucket: vault.name, pausedId: paused.id)

        // Shrink vault if possible
        try? await shrinkVaultIfPossible(vault: vault, vaultClient: client)

        Log.info("Discarded paused store '\(paused.originalName)'")
    }

    func updatePausedStoreCredential(storeName: String, credentialId: String, accessKeyId: String?) async throws {
        guard let vault = try await findVault(), let vaultCredId = vault.credentialId else {
            throw PauseError.vaultNotFound
        }
        let cred = try await storeService.showCredential(vaultCredId)
        guard let endpoint = vault.objectstoreEndpoint,
              let ak = cred.accessKeyId, let sk = cred.secretAccessKeyId else {
            throw PauseError.missingVaultCredentials
        }
        let client = S3Client(endpoint: endpoint, accessKey: ak, secretKey: sk, region: region, session: session)
        var manifest = try await loadManifest(vaultClient: client, vaultBucket: vault.name)
        if let idx = manifest.stores.firstIndex(where: { $0.originalName == storeName && $0.region == region }) {
            let old = manifest.stores[idx]
            manifest.stores[idx] = PausedObjectStore(
                id: old.id, originalName: old.originalName, originalMaxSize: old.originalMaxSize,
                credentialId: credentialId, accessKeyId: accessKeyId,
                region: old.region, endpoint: old.endpoint, pausedAt: old.pausedAt,
                fileCount: old.fileCount, totalSizeBytes: old.totalSizeBytes, vaultPrefix: old.vaultPrefix
            )
            let data = try JSONEncoder.pauseEncoder.encode(manifest)
            try await client.uploadObject(bucket: vault.name, key: Self.manifestKey, data: data, contentType: "application/json")
            saveLocalManifest(manifest)
            Log.info("Updated credential for paused store '\(storeName)': credentialId=\(credentialId), accessKeyId=\(accessKeyId.map { "***\($0.suffix(4))" } ?? "nil")")
        } else {
            throw PauseError.vaultDataMissing(storeName)
        }
    }

    // MARK: - Local Fallback

    private var localManifestURL: URL {
        let regionName = region.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return manifestDirectory.appending(path: "\(storeService.account.cacheKey)-\(regionName).json")
    }

    private func loadLocalManifest() -> PausedStoreManifest {
        guard let data = try? Data(contentsOf: localManifestURL) else { return PausedStoreManifest(stores: []) }
        return (try? JSONDecoder.pauseDecoder.decode(PausedStoreManifest.self, from: data)) ?? PausedStoreManifest(stores: [])
    }

    private func saveLocalManifest(_ manifest: PausedStoreManifest) {
        do {
            try FileManager.default.createDirectory(at: manifestDirectory, withIntermediateDirectories: true)
            try JSONEncoder.pauseEncoder.encode(manifest).write(to: localManifestURL, options: .atomic)
        } catch { Log.error("Could not cache the paused-store manifest") }
    }

    // MARK: - Vault Capacity

    static func recoveredCapacity(bytes: Int64) -> Int {
        // Decimal GB is conservative even when the provider allocates GiB. Work in GB to avoid byte overflow.
        let bytes = max(0, bytes)
        let gigabytes = bytes / 1_000_000_000 + (bytes % 1_000_000_000 == 0 ? 0 : 1)
        let withHeadroom = gigabytes + (gigabytes + 9) / 10
        return max(defaultVaultSize, Int((withHeadroom + 499) / 500) * 500)
    }

    private func ensureVaultCapacity(vault: CivoObjectStore, additionalGB: Int, vaultClient: S3Client) async throws {
        let currentMax = vault.maxSize ?? Self.defaultVaultSize
        // Check actual usage in vault, not just max size
        let existing = try await vaultClient.listAllObjects(bucket: vault.name, prefix: Self.pausedPrefix)
        let usedGB = existing.reduce(0) { $0 + $1.size } / (1024 * 1024 * 1024)
        let neededGB = usedGB + additionalGB
        if neededGB >= currentMax {
            // Round up to nearest 500 GB (Civo requires multiples of 500)
            let newSize = ((neededGB + 500) / 500) * 500
            let _ = try await storeService.updateObjectStore(vault.id, body: ["max_size_gb": newSize])
            Log.info("Resized vault from \(currentMax) GB to \(newSize) GB")
        }
    }

    private func shrinkVaultIfPossible(vault: CivoObjectStore, vaultClient: S3Client) async throws {
        let remaining = try await vaultClient.listAllObjects(bucket: vault.name, prefix: Self.pausedPrefix)
        let usedBytes = remaining.reduce(0) { $0 + $1.size }
        let usedGB = usedBytes / (1024 * 1024 * 1024) + 1
        // Round up to nearest 500 GB (Civo requires multiples of 500)
        let newSize = max(Self.defaultVaultSize, ((usedGB + 499) / 500) * 500)
        let currentMax = vault.maxSize ?? Self.defaultVaultSize
        if newSize < currentMax {
            let _ = try await storeService.updateObjectStore(vault.id, body: ["max_size_gb": newSize])
            Log.info("Shrunk vault from \(currentMax) GB to \(newSize) GB")
        }
    }

    // MARK: - Helpers

    private func verifySourceUnchanged(client: S3Client, bucket: String, snapshot: [S3Object]) async throws {
        let current = try await client.listAllObjects(bucket: bucket, prefix: "")
        let original = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key, $0) })
        guard current.count == snapshot.count, current.allSatisfy({ object in
            guard let before = original[object.key] else { return false }
            return before.size == object.size && before.lastModified == object.lastModified
        }) else { throw PauseError.sourceChanged }
    }

    /// Verifies that copied objects match source objects by key and size.
    private func verifyObjects(source: [S3Object], copied: [S3Object], sourcePrefix: String, copiedPrefix: String) throws {
        guard copied.count == source.count else {
            throw PauseError.verificationFailed(expected: source.count, actual: copied.count)
        }
        let sourceMap = Dictionary(uniqueKeysWithValues: source.map { obj -> (String, Int) in
            let key = String(obj.key.dropFirst(sourcePrefix.count))
            return (key, obj.size)
        })
        for obj in copied {
            let key = String(obj.key.dropFirst(copiedPrefix.count))
            guard let expectedSize = sourceMap[key] else {
                throw PauseError.verificationFailed(expected: source.count, actual: copied.count)
            }
            guard obj.size == expectedSize else {
                throw PauseError.verificationFailed(expected: source.count, actual: copied.count)
            }
        }
    }

    private func waitForCredentialReady(_ credential: CivoObjectStoreCredential) async throws -> CivoObjectStoreCredential {
        func hasKeys(_ value: CivoObjectStoreCredential) -> Bool {
            guard let access = value.accessKeyId, let secret = value.secretAccessKeyId else { return false }
            return !access.isEmpty && !secret.isEmpty
        }
        if hasKeys(credential) { return credential }
        for _ in 0..<30 {
            try Task.checkCancellation()
            let updated = try await storeService.showCredential(credential.id)
            if hasKeys(updated) { return updated }
            try await Task.sleep(for: .seconds(2))
        }
        throw PauseError.credentialNotReady
    }

    private func waitForStoreReady(_ id: String) async throws {
        for _ in 0..<30 {
            try await Task.sleep(for: .seconds(2))
            let store = try await storeService.showObjectStore(id)
            if store.status == "ready" { return }
        }
        throw PauseError.storeNotReady
    }
}

// MARK: - Errors

private actor TransferCounter {
    var fileCount = 0
    var totalBytes: Int64 = 0

    func add(bytes: Int64) -> (files: Int, bytes: Int64) {
        fileCount += 1
        totalBytes += bytes
        return (fileCount, totalBytes)
    }
}

enum PauseError: LocalizedError {
    case missingCredentials
    case missingVaultCredentials
    case vaultNotFound
    case verificationFailed(expected: Int, actual: Int)
    case storeNotReady
    case credentialNotReady
    case vaultDataMissing(String)
    case vaultDataIncomplete(String, expected: Int, actual: Int)
    case storeAlreadyExists(String)
    case backupAlreadyExists(String)
    case sourceChanged
    case protectedVault

    var errorDescription: String? {
        switch self {
        case .protectedVault: return String(localized: "The backup vault cannot be paused.")
        case .sourceChanged: return String(localized: "The source changed during backup. It has not been deleted. Stop all writes before pausing and keep or explicitly discard the incomplete backup.")
        case .missingCredentials: return "Missing object store credentials"
        case .missingVaultCredentials: return "Missing vault credentials"
        case .vaultNotFound: return "Vault store not found. Please set up the vault first."
        case .verificationFailed(let expected, let actual): return "Verification failed: expected \(expected) files, found \(actual)"
        case .credentialNotReady: return String(localized: "Object store credentials did not become ready in time. Try again later.")
        case .storeNotReady: return "Object store did not become ready in time"
        case .vaultDataMissing(let name): return "No data found in vault for '\(name)'. The backup may be lost."
        case .vaultDataIncomplete(let name, let expected, let actual): return "Vault backup for '\(name)' is incomplete: \(actual)/\(expected) files. Resume aborted to protect data."
        case .storeAlreadyExists(let name): return String(localized: "Store '\(name)' already exists. Keep the backup and inspect the existing store. To retry a partial restore, first preserve any needed data and remove that partial store manually.")
        case .backupAlreadyExists(let name): return String(localized: "A backup for '\(name)' already exists. Restore or explicitly discard it before pausing this store.")
        }
    }
}

// MARK: - JSON Coders

private extension JSONDecoder {
    static let pauseDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

private extension JSONEncoder {
    static let pauseEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}

protocol ObjectStorePauseAPI: Sendable {
    func setupVault() async throws -> (store: CivoObjectStore, credential: CivoObjectStoreCredential)
    func pauseStore(_ store: CivoObjectStore, credential: CivoObjectStoreCredential, progress: @escaping @Sendable (PauseProgress) -> Void) async throws
    func resumeStore(_ paused: PausedObjectStore, progress: @escaping @Sendable (PauseProgress) -> Void) async throws
    func loadPausedStores() async throws -> [PausedObjectStore]
    func discardPausedStore(_ paused: PausedObjectStore) async throws
    func updatePausedStoreCredential(storeName: String, credentialId: String, accessKeyId: String?) async throws
}

extension ObjectStorePauseService: ObjectStorePauseAPI {}
