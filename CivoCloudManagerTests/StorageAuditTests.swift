import Foundation
import Testing
import os
@testable import CivoCloudManager


private final class StorageAuditStub: URLProtocol, @unchecked Sendable {
    static let responseHeaders = OSAllocatedUnfairLock(initialState: [String: String]())
    static let handler = OSAllocatedUnfairLock<(@Sendable (URLRequest) -> (Int, Data))?>(initialState: nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = Self.handler.withLock { $0 }!(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: response.0, httpVersion: nil, headerFields: Self.responseHeaders.withLock { $0 })!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("Storage safety regression", .serialized)
struct StorageSafetyRegressionTests {
    @Test("Oversized object copies stop at HEAD without downloading or uploading")
    func refusesOversizedCopy() async throws {
        let methods = OSAllocatedUnfairLock(initialState: [String]())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StorageAuditStub.responseHeaders.withLock { $0 = [:] } }
        StorageAuditStub.responseHeaders.withLock { $0 = ["Content-Length": "67108865"] }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                methods.withLock { $0.append(request.httpMethod!) }
                return (200, Data())
            }
        }
        let source = S3Client(endpoint: "source.invalid", accessKey: "source", secretKey: "test", session: session)
        do {
            _ = try await source.copyObject(bucket: "source", key: "large", to: source, destinationBucket: "vault", destinationKey: "large")
            Issue.record("Expected object size refusal")
        } catch S3Error.copySizeLimit { }
        #expect(methods.withLock { $0 } == ["HEAD"])
    }

    @Test("A response that grows beyond HEAD is capped without uploading")
    func refusesGrowingCopy() async throws {
        let uploads = OSAllocatedUnfairLock(initialState: 0)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StorageAuditStub.responseHeaders.withLock { $0 = [:] } }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                if request.httpMethod == "HEAD" {
                    StorageAuditStub.responseHeaders.withLock { $0 = ["Content-Length": "1"] }
                    return (200, Data())
                }
                StorageAuditStub.responseHeaders.withLock { $0 = [:] }
                if request.httpMethod == "PUT" { uploads.withLock { $0 += 1 }; return (200, Data()) }
                return (200, Data(repeating: 65, count: S3Client.maximumCopyBytes + 1))
            }
        }
        let source = S3Client(endpoint: "source.invalid", accessKey: "source", secretKey: "test", session: session)
        do {
            _ = try await source.copyObject(bucket: "source", key: "growing", to: source, destinationBucket: "vault", destinationKey: "growing")
            Issue.record("Expected streaming limit refusal")
        } catch S3Error.copySizeLimit { }
        #expect(uploads.withLock { $0 } == 0)
    }

    @Test("Permission restore verifies owner and readback", arguments: ["ok", "owner", "ignored"])
    func verifiesSecurityRestore(mode: String) async throws {
        let written = OSAllocatedUnfairLock(initialState: Set<String>())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StorageAuditStub.responseHeaders.withLock { $0 = [:] } }
        StorageAuditStub.responseHeaders.withLock { $0 = [:] }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let query = request.url!.query ?? ""
                if request.httpMethod == "PUT" { written.withLock { _ = $0.insert(query) }; return (200, Data()) }
                if query == "acl=" {
                    if mode == "owner" { return (200, Data(String(data: ObjectBackupSecurityTests.privateACL, encoding: .utf8)!.replacingOccurrences(of: "owner", with: "different").utf8)) }
                    return (200, written.withLock { $0.contains("acl=") } ? ObjectBackupSecurityTests.publicACL : ObjectBackupSecurityTests.privateACL)
                }
                return (200, mode != "ignored" && written.withLock { $0.contains("tagging=") } ? ObjectBackupSecurityTests.tags : Data("<Tagging><TagSet/></Tagging>".utf8))
            }
        }
        let client = S3Client(endpoint: "storage.invalid", accessKey: "test", secretKey: "test", session: session)
        do {
            try await client.restoreObjectSecurity(S3ObjectSecurity(acl: ObjectBackupSecurityTests.publicACL, tags: ObjectBackupSecurityTests.tags), bucket: "photos", key: "file")
            #expect(mode == "ok")
        } catch S3Error.securityMismatch { #expect(mode != "ok") }
        if mode == "owner" { #expect(written.withLock { $0.isEmpty }) }
    }

    @Test("Vault names isolate accounts and regions while protecting legacy vaults")
    func scopedVaultNames() {
        let first = ObjectStorePauseService.newVaultName(credentialID: "first", region: "LON1")
        let otherAccount = ObjectStorePauseService.newVaultName(credentialID: "second", region: "LON1")
        let otherRegion = ObjectStorePauseService.newVaultName(credentialID: "first", region: "NYC1")
        #expect(first != otherAccount)
        #expect(first != otherRegion)
        #expect(first != ObjectStorePauseService.vaultName)
        #expect(ObjectStorePauseService.isVaultName(first))
        #expect(ObjectStorePauseService.isVaultName(ObjectStorePauseService.vaultName))
        #expect(!ObjectStorePauseService.isVaultName("photos"))
    }

    @Test("Vault discovery does not adopt a similarly named user bucket")
    func refusesUnrelatedVaultName() async throws {
        let name = ObjectStorePauseService.newVaultName(credentialID: "first", region: "LON1")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { _ in
                (200, Data("{\"items\":[{\"id\":\"unrelated\",\"name\":\"\(name)\",\"owner_info\":{\"credential_id\":\"different\"}}],\"page\":1,\"pages\":1}".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session)
        #expect(try await service.findVault() == nil)
    }

    @Test("Vault creation waits for both credential keys")
    func waitsForVaultCredential() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let postedKey = OSAllocatedUnfairLock<String?>(initialState: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let path = request.url!.path
                if request.httpMethod == "POST", path == "/v2/objectstore/credentials" {
                    return (200, Data(#"{"id":"new-key","access_key_id":null,"secret_access_key_id":null}"#.utf8))
                }
                if path == "/v2/objectstore/credentials/new-key" {
                    let count = reads.withLock { $0 += 1; return $0 }
                    return (200, count < 2 ? Data(#"{"id":"new-key","access_key_id":"ready","secret_access_key_id":null}"#.utf8) : Data(#"{"id":"new-key","access_key_id":"ready","secret_access_key_id":"secret"}"#.utf8))
                }
                if request.httpMethod == "POST", path == "/v2/objectstores" {
                    var data = request.httpBody ?? Data()
                    if let stream = request.httpBodyStream {
                        stream.open(); defer { stream.close() }
                        var buffer = [UInt8](repeating: 0, count: 4096)
                        while stream.hasBytesAvailable {
                            let count = stream.read(&buffer, maxLength: buffer.count)
                            if count <= 0 { break }
                            data.append(contentsOf: buffer.prefix(count))
                        }
                    }
                    let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    let key = body?["access_key_id"] as? String
                    postedKey.withLock { $0 = key }
                    return (400, Data("{}".utf8))
                }
                return (200, Data(#"{"page":1,"pages":1,"items":[]}"#.utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session)
        do { _ = try await service.setupVault(); Issue.record("Expected fixture to stop at store creation") }
        catch CivoAPIError.httpError(400, _) {}
        #expect(reads.withLock { $0 } == 2)
        #expect(postedKey.withLock { $0 } == "ready")
    }
    @Test("Resume never replaces an existing store with different ownership", arguments: ["original", "different", ""])
    func refusesReplacement(pausedCredentialId: String) async throws {
        let mutations = OSAllocatedUnfairLock(initialState: [String]())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let path = request.url!.path
                if request.httpMethod != "GET" {
                    mutations.withLock { $0.append(path) }
                    return (400, Data("{}".utf8))
                }
                if path == "/v2/objectstores" {
                    return (200, Data(#"{"page":1,"pages":1,"items":[{"id":"vault","name":"civo-cloud-manager","objectstore_endpoint":"storage.invalid","owner_info":{"credential_id":"vault-key"}},{"id":"existing","name":"photos","objectstore_endpoint":"storage.invalid","owner_info":{"credential_id":"different"}}]}"#.utf8))
                }
                if path == "/v2/objectstore/credentials/vault-key" {
                    return (200, Data(#"{"id":"vault-key","access_key_id":"test","secret_access_key_id":"test"}"#.utf8))
                }
                if path == "/v2/objectstore/credentials/different" { return (200, Data(#"{"id":"different","access_key_id":"test","secret_access_key_id":"test"}"#.utf8)) }
                return (200, Data("<ListBucketResult><Contents><Key>paused/photos/file</Key><Size>1</Size></Contents></ListBucketResult>".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session)
        let paused = PausedObjectStore(id: "paused", originalName: "photos", originalMaxSize: 500, credentialId: pausedCredentialId.isEmpty ? nil : pausedCredentialId, accessKeyId: nil, region: "LON1", endpoint: "storage.invalid", pausedAt: Date(), fileCount: 1, totalSizeBytes: 1, vaultPrefix: "paused/photos/")
        do {
            try await service.resumeStore(paused) { _ in }
            Issue.record("Expected ownership conflict")
        } catch PauseError.storeAlreadyExists {
        } catch { Issue.record("Expected an existing-store conflict, got \(error)") }
        #expect(mutations.withLock { $0 }.isEmpty, "An unverified existing store must never be deleted or replaced")
    }
    @Test("Object copies preserve content headers and user metadata", arguments: [false, true])
    func copiesMetadata(encoded: Bool) async throws {
        let metadata = ["Content-Length": "5", "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "max-age=3600", "Content-Disposition": "inline", "x-amz-meta-owner": "example"].merging(encoded ? ["Content-Encoding": "gzip"] : [:]) { _, new in new }
        let getQuery = OSAllocatedUnfairLock<String?>(initialState: nil)
        let upload = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StorageAuditStub.responseHeaders.withLock { $0 = [:] } }
        StorageAuditStub.responseHeaders.withLock { $0 = metadata }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                if request.httpMethod == "PUT" { upload.withLock { $0 = request }; return (200, Data()) }
                if request.httpMethod == "GET" { getQuery.withLock { $0 = request.url?.query } }
                return (200, Data("hello".utf8))
            }
        }
        let source = S3Client(endpoint: "source.invalid", accessKey: "source", secretKey: "test", session: session)
        let target = S3Client(endpoint: "target.invalid", accessKey: "target", secretKey: "test", session: session)
        #expect(try await source.copyObject(bucket: "photos", key: "note", to: target, destinationBucket: "vault", destinationKey: "backup/note") == 5)
        if encoded { #expect(getQuery.withLock { $0 } == "response-content-encoding=identity") }
        let request = try #require(upload.withLock { $0 })
        for (key, value) in metadata { #expect(request.value(forHTTPHeaderField: key) == value) }
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("x-amz-meta-owner") == true)
    }

    @Test("Cached paused stores cannot cross account or region boundaries")
    func scopedCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let offline = OSAllocatedUnfairLock(initialState: false)
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let path = request.url!.path
                if path == "/v2/objectstores" {
                    let json = offline.withLock { $0 }
                        ? #"{"page":1,"pages":1,"items":[]}"#
                        : #"{"page":1,"pages":1,"items":[{"id":"vault","name":"civo-cloud-manager","max_size":500,"objectstore_endpoint":"storage.invalid","owner_info":{"credential_id":"vault-key"}}]}"#
                    return (200, Data(json.utf8))
                }
                if path == "/v2/objectstore/credentials/vault-key" {
                    return (200, Data(#"{"id":"vault-key","access_key_id":"test","secret_access_key_id":"test"}"#.utf8))
                }
                if path.hasSuffix("manifest.json") {
                    return (200, Data(#"{"stores":[{"id":"backup","originalName":"photos","originalMaxSize":500,"region":"LON1","endpoint":"storage.invalid","pausedAt":"2026-12-08T00:00:00Z","fileCount":0,"totalSizeBytes":0,"vaultPrefix":"paused/photos/"}]}"#.utf8))
                }
                return (200, Data("<ListBucketResult/>".utf8))
            }
        }
        func service(key: String, region: String) -> ObjectStorePauseService {
            let api = CivoAPIClient(session: session, settingsAPIKey: { key }, settingsRegion: { region })
            return ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session, manifestDirectory: directory)
        }
        let original = service(key: "account-a", region: "LON1")
        #expect(try await original.loadPausedStores().map(\.id) == ["backup"])
        offline.withLock { $0 = true }
        #expect(try await original.loadPausedStores().map(\.id) == ["backup"])
        #expect(try await service(key: "account-b", region: "LON1").loadPausedStores().isEmpty)
        #expect(try await service(key: "account-a", region: "NYC1").loadPausedStores().isEmpty)
    }

    @Test("S3 XML decodes names once and rejects malformed or truncated pages")
    func xmlNames() throws {
        let xml = "<ListBucketResult><Contents><Key>März&amp;lt;.txt</Key><Size>7</Size></Contents><CommonPrefixes><Prefix>reports&amp;invoices/</Prefix></CommonPrefixes><NextContinuationToken>a&amp;b</NextContinuationToken></ListBucketResult>"
        let result = try S3XMLParser.parseListResult(Data(xml.utf8))
        #expect(result.objects.first?.key == "März&lt;.txt")
        let folder = try S3XMLParser.parseListResult(Data("<ListBucketResult><Contents><Key>folder/</Key><Size>0</Size></Contents></ListBucketResult>".utf8))
        #expect(folder.objects.map(\.key) == ["folder/"])
        #expect(result.commonPrefixes == ["reports&invoices/"])
        #expect(result.nextContinuationToken == "a&b")
        #expect(throws: (any Error).self) { try S3XMLParser.parseListResult(Data("<broken>".utf8)) }
        #expect(throws: (any Error).self) { try S3XMLParser.parseListResult(Data("<ListBucketResult><IsTruncated>true</IsTruncated></ListBucketResult>".utf8)) }
    }

    @Test("Orphan repair preserves backups when only the active store name matches", arguments: [false, true], [false, true])
    func preservesOrphanBackup(tracked: Bool, empty: Bool) async throws {
        let deleted = OSAllocatedUnfairLock(initialState: [String]())
        let manifestWritten = OSAllocatedUnfairLock(initialState: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let path = request.url!.path
                if request.httpMethod == "DELETE" { deleted.withLock { $0.append(path) }; return (200, Data()) }
                // Stop before any local manifest persistence, after recording cloud behaviour.
                if request.httpMethod == "PUT" { manifestWritten.withLock { $0 = path.hasSuffix("manifest.json") }; return (400, Data()) }
                if path == "/v2/objectstores" {
                    return (200, Data(#"{"page":1,"pages":1,"items":[{"id":"vault","name":"civo-cloud-manager","max_size":500,"objectstore_endpoint":"storage.invalid","owner_info":{"credential_id":"vault-key"}},{"id":"replacement","name":"photos"}]}"#.utf8))
                }
                if path == "/v2/objectstore/credentials/vault-key" {
                    return (200, Data(#"{"id":"vault-key","access_key_id":"test","secret_access_key_id":"test"}"#.utf8))
                }
                if path.hasSuffix("manifest.json") {
                    let entry = PausedObjectStore(id: "backup", originalName: "photos", originalMaxSize: 500, credentialId: nil, accessKeyId: nil, region: "LON1", endpoint: "storage.invalid", pausedAt: Date(), fileCount: 1, totalSizeBytes: 1, vaultPrefix: "paused/photos/")
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    return (200, try! encoder.encode(PausedStoreManifest(stores: tracked ? [entry] : [])))
                }
                if request.httpMethod == "HEAD" { return (path == "/civo-cloud-manager/paused/photos/.restored" ? 200 : 404, Data()) }
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                if query.contains(where: { $0.name == "delimiter" && $0.value == "/" }) {
                    return (200, Data("<ListBucketResult><CommonPrefixes><Prefix>paused/photos/</Prefix></CommonPrefixes></ListBucketResult>".utf8))
                }
                if empty { return (200, Data("<ListBucketResult/>".utf8)) }
                return (200, Data("<ListBucketResult><Contents><Key>paused/photos/only-backup</Key><Size>1</Size></Contents></ListBucketResult>".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session, manifestDirectory: directory)
        do { _ = try await service.loadPausedStores() } catch { }
        if tracked { #expect(!manifestWritten.withLock { $0 }, "Unproven empty backups must retain their manifest") }
        if !tracked { #expect(manifestWritten.withLock { $0 }, "The test must reach orphan recovery and its manifest update") }
        #expect(deleted.withLock { $0 }.isEmpty, "A same-name active store is not proof of restoration")
    }

    @Test("Browsing follows all pages and rejects a repeated continuation token", arguments: [false, true])
    func browsePages(repeatsToken: Bool) async throws {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let page = count.withLock { $0 += 1; return $0 }
                if page > 2 { return (400, Data()) }
                let next = page == 1 || repeatsToken ? "<IsTruncated>true</IsTruncated><NextContinuationToken>next</NextContinuationToken>" : ""
                return (200, Data("<ListBucketResult><Contents><Key>file\(page)</Key><Size>1</Size></Contents><CommonPrefixes><Prefix>folder\(page)/</Prefix></CommonPrefixes>\(next)</ListBucketResult>".utf8))
            }
        }
        let client = S3Client(endpoint: "storage.invalid", accessKey: "test", secretKey: "test", region: "LON1", session: session)
        do {
            let result = try await client.listObjects(bucket: "photos")
            #expect(!repeatsToken, "Repeated pagination must fail rather than report a partial listing")
            #expect(result.objects.map(\.key) == ["file1", "file2"])
            #expect(result.commonPrefixes == ["folder1/", "folder2/"])
        } catch { #expect(repeatsToken) }
        #expect(count.withLock { $0 } == 2)
    }

    @Test("Pause service keeps the account and region captured before settings change")
    func pinsOperation() async throws {
        let settings = OSAllocatedUnfairLock(initialState: ("original-key", "LON1"))
        let sent = OSAllocatedUnfairLock(initialState: [(String, String)]())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                let region = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "region" })?.value ?? ""
                sent.withLock { $0.append((request.value(forHTTPHeaderField: "Authorization") ?? "", region)) }
                return (200, Data(#"{"page":1,"pages":1,"items":[]}"#.utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { settings.withLock { $0.0 } }, settingsRegion: { settings.withLock { $0.1 } })
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session)
        _ = try await service.findVault()
        settings.withLock { $0 = ("other-key", "NYC1") }
        _ = try await service.findVault()
        #expect(sent.withLock { $0 }.allSatisfy { $0.0 == "bearer original-key" && $0.1 == "LON1" })
    }

    @Test("Opening a new storage form clears only the previous operation error")
    @MainActor
    func formErrors() {
        let vm = VolumeViewModel(notificationCenter: NotificationCenter())
        vm.isCreatingObjectStore = true
        vm.saveError = "object store failure"
        vm.isCreatingObjectStore = false
        vm.isCreatingVolume = true
        #expect(vm.saveError == nil)
        vm.saveError = "current network failure"
        vm.isCreatingVolume = true
        #expect(vm.saveError == "current network failure")
        vm.isCreatingVolume = false
        vm.isCreatingCredential = true
        #expect(vm.saveError == nil)
    }

    @Test("Pause preserves the original when metadata fails or a backup already exists", arguments: ["manifest", "backup", "changed", "prefixed", "vault", "large", "denied"])
    func recordsBackupBeforeDelete(failure: String) async throws {
        let backupExists = failure == "backup"
        let vaultReads = OSAllocatedUnfairLock(initialState: 0)
        let sourceReads = OSAllocatedUnfairLock(initialState: 0)
        let mutations = OSAllocatedUnfairLock(initialState: [String]())
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StorageAuditStub.handler.withLock { handler in
            handler = { request in
                StorageAuditStub.responseHeaders.withLock { $0 = request.httpMethod == "HEAD" ? ["Content-Length": "1"] : [:] }
                if request.httpMethod == "HEAD" { return (200, Data()) }
                let path = request.url!.path
                if request.httpMethod != "GET" {
                    mutations.withLock { $0.append("\(request.httpMethod!) \(path)") }
                    let manifestWrite = path.hasSuffix("manifest.json")
                    return request.httpMethod == "PUT" && failure != "changed" && (failure != "prefixed" || manifestWrite) ? (400, Data()) : (200, Data(#"{"result":"success"}"#.utf8))
                }
                if path == "/v2/objectstores" {
                    return (200, Data(#"{"page":1,"pages":1,"items":[{"id":"vault","name":"civo-cloud-manager","objectstore_endpoint":"storage.invalid","owner_info":{"credential_id":"vault-key"}}]}"#.utf8))
                }
                if path == "/v2/objectstore/credentials/vault-key" {
                    return (200, Data(#"{"id":"vault-key","access_key_id":"test","secret_access_key_id":"test"}"#.utf8))
                }
                if failure == "large", path == "/photos" {
                    return (200, Data("<ListBucketResult><Contents><Key>large</Key><Size>67108865</Size></Contents></ListBucketResult>".utf8))
                }
                if failure == "prefixed" || failure == "denied" {
                    if path == "/photos/paused/photos/file", request.url?.query == "acl=" {
                        return failure == "denied" ? (403, Data()) : (200, ObjectBackupSecurityTests.privateACL)
                    }
                    if path == "/photos/paused/photos/file", request.url?.query == "tagging=" {
                        return (200, ObjectBackupSecurityTests.tags)
                    }
                    if path == "/photos" { return (200, Data("<ListBucketResult><Contents><Key>paused/photos/file</Key><Size>1</Size></Contents></ListBucketResult>".utf8)) }
                    if path == "/photos/paused/photos/file" { return (200, Data("x".utf8)) }
                    if path == "/civo-cloud-manager" {
                        let count = vaultReads.withLock { $0 += 1; return $0 }
                        if count > 2 { return (200, Data("<ListBucketResult><Contents><Key>paused/photos/paused/photos/file</Key><Size>1</Size></Contents></ListBucketResult>".utf8)) }
                    }
                }
                if path == "/photos", failure == "changed" {
                    let count = sourceReads.withLock { $0 += 1; return $0 }
                    if count > 1 { return (200, Data("<ListBucketResult><Contents><Key>new</Key><Size>1</Size></Contents></ListBucketResult>".utf8)) }
                }
                if path.hasSuffix("manifest.json") { return (404, Data()) }
                if backupExists && path == "/civo-cloud-manager" {
                    return (200, Data("<ListBucketResult><Contents><Key>paused/photos/earlier</Key><Size>1</Size></Contents></ListBucketResult>".utf8))
                }
                return (200, Data("<ListBucketResult/>".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let service = ObjectStorePauseService(storeService: CivoObjectStoreService(api: api), session: session, manifestDirectory: directory)
        let store = CivoObjectStore(id: "original", name: failure == "vault" ? "civo-cloud-manager" : "photos", maxSize: 500, objectstoreEndpoint: "storage.invalid", status: "ready", ownerInfo: nil)
        let credential = CivoObjectStoreCredential(id: "original-key", name: nil, accessKeyId: "test", secretAccessKeyId: "test", status: nil, suspended: nil)
        do { try await service.pauseStore(store, credential: credential) { _ in }; Issue.record("Expected manifest failure") }
        catch S3Error.httpError(400, _) { }
        catch S3Error.httpError(403, _) { #expect(failure == "denied") }
        catch S3Error.copySizeLimit { #expect(failure == "large") }
        catch is PauseError { #expect(failure == "backup" || failure == "changed" || failure == "vault") }
        catch { Issue.record("Unexpected failure: \(error)") }
        if backupExists || failure == "vault" || failure == "large" || failure == "denied" {
            #expect(mutations.withLock { $0 }.isEmpty)
        } else if failure == "manifest" || failure == "prefixed" {
            #expect(mutations.withLock { $0 }.contains("PUT /civo-cloud-manager/paused/manifest.json"))
        }
        if failure == "prefixed" {
            #expect(!mutations.withLock { $0 }.contains("PUT /civo-cloud-manager/paused/photos/paused/photos/file"), "No object copy before durable backup intent")
        }
        #expect(!mutations.withLock { $0 }.contains("DELETE /v2/objectstores/original"))
    }

}

@Suite("Recovered backup capacity")
struct RecoveredBackupCapacityTests {
    @Test("Recovery rounds up in decimal GB with ten percent headroom", arguments: [
        (Int64(0), 500), (1, 500), (450_000_000_000, 500),
        (455_000_000_000, 1000), (501_000_000_000, 1000), (1_000_000_000_000, 1500)
    ])
    func capacity(input: (Int64, Int)) {
        #expect(ObjectStorePauseService.recoveredCapacity(bytes: input.0) == input.1)
    }
}

@Suite("Backup completion validation")
struct BackupCompletionValidationTests {
    @Test("Incomplete state and a changed key cannot pass a matching count and byte total")
    func rejectsIncompleteInventory() throws {
        var entry = PausedObjectStore(id: "backup", originalName: "photos", originalMaxSize: 1000, credentialId: nil, accessKeyId: nil, region: "LON1", endpoint: "storage.invalid", pausedAt: Date(), fileCount: 1, totalSizeBytes: 1, vaultPrefix: "paused/photos/", backupVerified: false, inventory: [.init(key: "original", size: 1)])
        let original = [S3Object(key: "paused/photos/original", size: 1, lastModified: "")]
        #expect(throws: PauseError.self) { try entry.validateBackup(original) }
        entry.backupVerified = true
        try entry.validateBackup(original)
        #expect(throws: PauseError.self) { try entry.validateBackup([S3Object(key: "paused/photos/different", size: 1, lastModified: "")]) }
        #expect(throws: PauseError.self) { try entry.validateBackup([]) }
        #expect(entry.originalMaxSize == 1000)
    }
}

@Suite("Object backup security")
struct ObjectBackupSecurityTests {
    static let privateACL = Data("<AccessControlPolicy><Owner><ID>owner</ID></Owner><AccessControlList><Grant><Grantee xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:type=\"CanonicalUser\"><ID>owner</ID></Grantee><Permission>FULL_CONTROL</Permission></Grant></AccessControlList></AccessControlPolicy>".utf8)
    static let publicACL = Data("<AccessControlPolicy><Owner><ID>owner</ID></Owner><AccessControlList><Grant><Grantee xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:type=\"CanonicalUser\"><ID>owner</ID></Grantee><Permission>FULL_CONTROL</Permission></Grant><Grant><Grantee xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:type=\"Group\"><URI>http://acs.amazonaws.com/groups/global/AllUsers</URI></Grantee><Permission>READ</Permission></Grant></AccessControlList></AccessControlPolicy>".utf8)
    static let tags = Data("<Tagging><TagSet><Tag><Key>owner</Key><Value>A&amp;B</Value></Tag></TagSet></Tagging>".utf8)

    @Test("Backup security distinguishes public grants and compares tags without losing XML escapes")
    func permissions() throws {
        let publicObject = S3ObjectSecurity(acl: Self.publicACL, tags: Self.tags)
        let privateObject = S3ObjectSecurity(acl: Self.privateACL, tags: Self.tags)
        #expect(try !publicObject.isPrivate())
        #expect(try privateObject.isPrivate())
        #expect(try !publicObject.matches(privateObject))
        #expect(try publicObject.matches(publicObject))
        #expect(try !publicObject.matches(S3ObjectSecurity(acl: Self.publicACL, tags: Data("<Tagging><TagSet/></Tagging>".utf8))))
        #expect(throws: (any Error).self) { try S3ObjectSecurity(acl: Data("<unexpected/>".utf8), tags: Self.tags).isPrivate() }
    }
}
