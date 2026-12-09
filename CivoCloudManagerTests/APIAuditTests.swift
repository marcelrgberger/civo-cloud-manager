import Foundation
import Testing
import os
@testable import CivoCloudManager

private final class ResourceAuditStub: URLProtocol, @unchecked Sendable {
    static let handlers = OSAllocatedUnfairLock<[String: @Sendable (URLRequest) -> (Int, Data)]>(initialState: [:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let handler = Self.handlers.withLock { $0[request.value(forHTTPHeaderField: "X-Audit-Scope") ?? ""] }!
        let response = handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: response.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("Database creation validation", .serialized)
@MainActor
struct DatabaseCreationValidationTests {
    @Test("Only catalogue versions and selectable database sizes reach POST", arguments: ["obsolete-version", "missing-size", "retired-size", "changed-region", "changed-during-post", "valid"])
    func validatesCatalogue(selection: String) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            ResourceAuditStub.handlers.withLock { $0[stubID] = nil }
        }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                if request.httpMethod == "POST" {
                    posts.withLock { $0 += 1 }
                    if selection == "changed-during-post" { region.withLock { $0 = "NYC1" } }
                    return (200, Data(#"{"id":"db","name":"test","status":"creating"}"#.utf8))
                }
                switch request.url!.path {
                case "/v2/databases/versions": return (200, Data(#"{"PostgreSQL":[{"software_version":"17","default":true},{"software_version":"18","default":true}]}"#.utf8))
                case "/v2/sizes": return (200, Data(#"[{"name":"g3.db.small","type":"Database","selectable":true},{"name":"retired","type":"Database","selectable":false}]"#.utf8))
                case "/v2/databases": return (200, Data(#"{"page":1,"pages":1,"items":[]}"#.utf8))
                default: return (200, Data("[]".utf8))
                }
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { region.withLock { $0 } })
        let vm = DatabaseViewModel(api: api)
        vm.isCreating = true
        await vm.loadFormData()
        if selection == "changed-region" { region.withLock { $0 = "NYC1" } }
        let version = selection == "obsolete-version" ? "16" : "17"
        let size = selection == "missing-size" ? "" : selection == "retired-size" ? "retired" : "g3.db.small"
        let result = await vm.createDatabase(["name": "test", "software": "postgresql", "software_version": version, "size": size, "nodes": 1])
        let accepted = selection == "valid" || selection == "changed-during-post"
        #expect(result == accepted)
        #expect(posts.withLock { $0 } == (accepted ? 1 : 0))
        if selection == "changed-during-post" {
            #expect(vm.isCreating)
            #expect(!vm.showSuccess)
            #expect(vm.creationNotice?.contains("LON1") == true)
        }
    }
}

@Suite("DNS record validation")
struct DNSRecordValidationTests {
    @Test("Invalid DNS types, TTL and priority never become requests", arguments: ["type", "ttl-text", "ttl-short", "priority-text", "priority-negative"])
    func rejectsInvalidInput(failure: String) throws {
        var draft = DNSRecordDraft(recordType: "MX", name: "mail", value: "mail.example.com", ttl: "600", priority: "10")
        switch failure {
        case "type": draft.recordType = "AAAA"
        case "ttl-text": draft.ttl = "invalid"
        case "ttl-short": draft.ttl = "599"
        case "priority-text": draft.priority = "invalid"
        default: draft.priority = "-1"
        }
        #expect(throws: (any Error).self) { try draft.requestBody() }
    }

    @Test("SRV remains supported and unrelated record types omit stale priority")
    func preservesRelevantPriority() throws {
        var draft = DNSRecordDraft(recordType: "SRV", name: "_test._tcp", value: "0 443 target.example.com", ttl: "600", priority: "10")
        #expect(try draft.requestBody()["priority"] as? Int == 10)
        draft.recordType = "TXT"
        #expect(try draft.requestBody()["priority"] == nil)
    }
}

@Suite("DNS pasted input")
struct DNSPastedInputTests {
    @Test func normalizesAddressesButPreservesTXT() throws {
        var draft = DNSRecordDraft(recordType: "a", name: "www", value: " 192.0.2.1\n", ttl: " 600 ")
        let body = try draft.requestBody()
        #expect(body["type"] as? String == "A")
        #expect(body["value"] as? String == "192.0.2.1")
        draft.recordType = "TXT"
        draft.value = "  keep spaces  "
        #expect(try draft.requestBody()["value"] as? String == "  keep spaces  ")
    }
}

@Suite("Firewall creation validation", .serialized)
@MainActor
struct FirewallCreationValidationTests {
    @Test("Invalid drafts never send a firewall request", arguments: ["cidr", "port", "label"])
    func rejectsInvalidDraft(failure: String) async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            ResourceAuditStub.handlers.withLock { $0[stubID] = nil }
        }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { _ in
                calls.withLock { $0 += 1 }
                return (400, Data("{}".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let vm = NetworkViewModel(api: api)
        var draft = FirewallRuleDraft(proto: "tcp", startPort: "443", cidr: "192.0.2.1/32", direction: "ingress")
        switch failure {
        case "cidr": draft.cidr = "invalid"
        case "port": draft.startPort = "70000"
        default: draft.label = "civo-cloud-reserved"
        }
        let result = await vm.createRule("test", draft: draft, action: "allow")
        #expect(!result)
        #expect(vm.saveError == draft.problem?.message)
        #expect(calls.withLock { $0 } == 0)
    }
}

@Suite("DNS ownership verification", .serialized)
@MainActor
struct DNSOwnershipVerificationTests {
    @Test("Verification keeps pending and failed domains unverified", arguments: ["verified", "pending", "failure"])
    func verifiesOwnership(result: String) async throws {
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            ResourceAuditStub.handlers.withLock { $0[stubID] = nil }
        }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                #expect(request.httpMethod == "POST")
                #expect(request.url?.path == "/v2/dns/domain/verify")
                calls.withLock { $0 += 1 }
                if result == "failure" { return (422, Data(#"{"reason":"Domain ownership could not be verified"}"#.utf8)) }
                return (200, Data("{\"id\":\"domain\",\"name\":\"example.com\",\"verified\":\(result == "verified"),\"verification_record_name\":\"_civo-challenge.example.com\",\"verification_record_value\":\"refreshed\"}".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        let vm = DomainViewModel(api: api)
        let domain = try JSONDecoder().decode(CivoDomain.self, from: Data(#"{"id":"domain","name":"example.com","verified":false,"verification_record_name":"_civo-challenge.example.com","verification_record_value":"fixture"}"#.utf8))
        vm.domains = [domain]
        await vm.verifyDomain(domain)
        #expect(calls.withLock { $0 } == 1)
        #expect(vm.domains.first?.verified == (result == "verified"))
        #expect((vm.error != nil) == (result != "verified"))
        #expect(vm.verifyingDomainId == nil)
        if result == "pending" { #expect(vm.domains.first?.verificationRecordValue == "refreshed") }
    }
}

@Suite("Node pod metrics")
struct NodePodMetricsTests {
    @Test("Node metrics join pod identity by namespace and name")
    func scopedMetrics() throws {
        let decoder = JSONDecoder()
        let pods = try decoder.decode(K8sPodList.self, from: Data(#"{"items":[{"metadata":{"namespace":"first","name":"worker"}}]}"#.utf8))
        let metrics = try decoder.decode(K8sPodMetricsList.self, from: Data(#"{"items":[{"metadata":{"namespace":"first","name":"worker"}},{"metadata":{"namespace":"other","name":"worker"}},{"metadata":{"namespace":"first","name":"gone"}},{"metadata":{}}]}"#.utf8))
        let selected = metrics.filtered(to: pods)
        #expect(selected.items.count == 1)
        #expect(selected.items.first?.metadata.namespace == "first")
        #expect(metrics.filtered(to: K8sPodList(items: [])).items.isEmpty)
    }
}

@Suite("Ephemeral command lifecycle")
struct EphemeralCommandTests {
    @Test("Every created job is cleaned up and failures stay failures", arguments: ["success", "failed", "timeout", "read-error", "cancel", "cleanup-error"])
    func lifecycle(mode: String) async throws {
        let deleted = OSAllocatedUnfairLock(initialState: [String]())
        let created = OSAllocatedUnfairLock(initialState: "")
        let runner = K8sCommandJob(execute: { path, method, body in
            if method == "POST" {
                let json = try JSONSerialization.jsonObject(with: Data(body!.utf8)) as! [String: Any]
                let metadata = json["metadata"] as! [String: Any]
                let name = metadata["name"] as! String
                created.withLock { $0 = name }
                #expect((json["spec"] as? [String: Any])?["activeDeadlineSeconds"] as? Int == 60)
                return Data("{}".utf8)
            }
            if method == "DELETE" {
                deleted.withLock { $0.append(path) }
                if mode == "cleanup-error" { throw URLError(.cannotConnectToHost) }
                return Data("{}".utf8)
            }
            if mode == "read-error" { throw URLError(.cannotConnectToHost) }
            if mode == "cancel" { throw CancellationError() }
            if path.hasSuffix("/log") { return Data("ok".utf8) }
            if path.contains("/pods?") { return Data(#"{"items":[{"metadata":{"name":"job-pod"}}]}"#.utf8) }
            if mode == "failed" { return Data(#"{"status":{"failed":1}}"#.utf8) }
            if mode == "timeout" { return Data(#"{"status":{}}"#.utf8) }
            return Data(#"{"status":{"succeeded":1}}"#.utf8)
        }, wait: {})
        do {
            let output = try await runner.run(namespace: "audit", image: "alpine:3.22", command: ["echo", "ok"])
            #expect(mode == "success")
            #expect(output == "ok")
        } catch {
            #expect(mode != "success")
            if mode == "cancel" { #expect(error is CancellationError) }
            if mode == "failed", case K8sAPIError.commandFailed = error {} else if mode == "failed" { Issue.record("Expected command failure") }
            if mode == "timeout", case K8sAPIError.commandTimedOut = error {} else if mode == "timeout" { Issue.record("Expected timeout") }
        }
        let name = created.withLock { $0 }
        #expect(!name.isEmpty)
        #expect(deleted.withLock { $0 } == ["/apis/batch/v1/namespaces/audit/jobs/\(name)?propagationPolicy=Background"])
    }
}

@Suite("Object store provider capabilities")
struct ObjectStoreProviderTests {
    @Test("Unsupported credential reassignment sends no mutation")
    func refusesUnsupportedAssignment() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { _ in
                calls.withLock { $0 += 1 }
                return (200, Data(#"{"id":"store","name":"photos"}"#.utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "test" }, settingsRegion: { "LON1" })
        do {
            _ = try await CivoObjectStoreService(api: api).changeCredential(of: "store", to: "other", region: "LON1", apiKey: "test")
            Issue.record("Unsupported operation returned success")
        } catch let error as ObjectStoreCredentialChangeError { #expect(error == .providerUnsupported) }
        #expect(calls.withLock { $0 } == 0)
    }
}

@Suite("Load balancer deletion context")
@MainActor
struct LoadBalancerDeletionTests {
    @Test("Deletion never follows changed account or region", arguments: ["valid", "before", "during-read", "during-delete"])
    func pinnedDeletion(mode: String) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let key = OSAllocatedUnfairLock(initialState: "original")
        let deleted = OSAllocatedUnfairLock(initialState: [String]())
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                let path = request.url!.path
                if request.httpMethod == "DELETE" {
                    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                    let target = "\(query.first { $0.name == "region" }!.value!) \(request.value(forHTTPHeaderField: "Authorization")!)"
                    deleted.withLock { $0.append(target) }
                    if mode == "during-delete" { region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" } }
                    return (200, Data(#"{"result":"success"}"#.utf8))
                }
                if path == "/v2/loadbalancers/balancer" {
                    if mode == "during-read" { region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" } }
                    return (200, Data(#"{"id":"balancer","name":"test"}"#.utf8))
                }
                if path == "/v2/loadbalancers" { return (200, Data(#"[{"id":"balancer","name":"test"}]"#.utf8)) }
                return (200, Data("[]".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { key.withLock { $0 } }, settingsRegion: { region.withLock { $0 } })
        let vm = NetworkViewModel(api: api)
        await vm.refresh()
        let context = try #require(vm.loadBalancersContext)
        if mode == "before" { region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" } }
        await vm.removeLoadBalancer("balancer", context: context)
        #expect(deleted.withLock { $0 } == (["valid", "during-delete"].contains(mode) ? ["LON1 bearer original"] : []))
        if mode == "before" || mode == "during-read" { #expect(vm.error != nil) }
    }
}

@Suite("Reserved IP load balancer targets")
struct ReservedIPLoadBalancerTests {
    @Test("Load balancers are known targets without weakening unknown-target checks")
    func targetIdentity() throws {
        func ip(_ type: String) throws -> CivoReservedIP {
            try JSONDecoder().decode(CivoReservedIP.self, from: Data("{\"id\":\"ip\",\"name\":\"public\",\"assigned_to\":{\"type\":\"\(type)\",\"id\":\"same-id\",\"name\":\"target\"}}".utf8))
        }
        let balancer = try ip("loadbalancer")
        #expect(ReservedIPRules.eligibilityError(for: .unassign, assignment: balancer.assignment) == nil)
        #expect(ReservedIPRules.staleError(captured: balancer, reloaded: balancer) == nil)
        #expect(ReservedIPRules.staleError(captured: balancer, reloaded: try ip("instance")) == .assignmentChanged)
        #expect(ReservedIPRules.eligibilityError(for: .unassign, assignment: try ip("future-type").assignment) == .targetNotIdentifiable)
    }
}

@Suite("API health contracts")
struct APIHealthContractTests {
    @Test("Health checks pin context, decode responses and distinguish unsupported services", arguments: [false, true])
    func scopedHealth(objectStoresSupported: Bool) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let key = OSAllocatedUnfairLock(initialState: "original")
        let paths = OSAllocatedUnfairLock(initialState: [String]())
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                let path = request.url!.path
                paths.withLock { $0.append(path) }
                #expect(request.value(forHTTPHeaderField: "Authorization") == "bearer original")
                let requestedRegion = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "region" }?.value
                #expect(requestedRegion == nil || requestedRegion == "LON1")
                if path == "/v2/regions" {
                    region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" }
                    return (200, Data("[{\"code\":\"lon1\",\"name\":\"London\",\"features\":{\"object_store\":\(objectStoresSupported)},\"out_of_capacity\":false}]".utf8))
                }
                if path == "/v2/objectstores" { return (403, Data("{}".utf8)) }
                if path == "/v2/volumes" { return (200, Data("not json".utf8)) }
                if path == "/v2/firewalls" { return (200, Data(#"[{"id":"fixture","name":"test"}]"#.utf8)) }
                if path == "/v2/firewalls/fixture/rules" { return (200, Data("null".utf8)) }
                return (200, Data("[]".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { key.withLock { $0 } }, settingsRegion: { region.withLock { $0 } }, diagnostic: { _ in })
        let service = CivoAPIHealthService(api: api)
        let pending = CivoAPIHealthService.pendingResults
        #expect(pending.count == 28)
        #expect(Set(pending.map(\.id)).count == 28)
        #expect(pending.allSatisfy { $0.outcome == .pending && $0.durationMilliseconds == nil })
        let updates = OSAllocatedUnfairLock(initialState: [CivoAPIHealthService.Result]())
        let results = await service.checkAll { result in
            updates.withLock { $0.append(result) }
            if result.path == "/regions", result.outcome == .passed {
                #expect(paths.withLock { $0 } == ["/v2/regions"])
            }
        }
        #expect(results.map(\.id) == pending.map(\.id))
        for result in results {
            let events = updates.withLock { $0.filter { $0.id == result.id } }
            if result.outcome == .passed || result.outcome == .failed {
                #expect(events.map(\.outcome) == [.running, result.outcome])
                #expect(result.durationMilliseconds != nil)
            } else {
                #expect(events.count == 1)
                #expect(result.durationMilliseconds == nil)
            }
        }
        let storage = try #require(results.first { $0.path == "/objectstores" })
        #expect(storage.outcome == (objectStoresSupported ? .failed : .unsupported))
        #expect(paths.withLock { $0.contains("/v2/objectstores") } == objectStoresSupported)
        #expect(results.first { $0.path == "/volumes" }?.outcome == .failed)
        #expect(results.first { $0.path == "/firewalls/:id/rules" }?.outcome == .passed)
    }

    @Test("Cancellation between publishing running and requesting settles all rows without network access")
    func cancellation() async {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { _ in
                count.withLock { $0 += 1 }
                return (200, Data("[]".utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "fixture" }, settingsRegion: { "LON1" }, diagnostic: { _ in })
        let task = Task {
            await CivoAPIHealthService(api: api).checkAll { result in
                if result.outcome == .running { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let results = await task.value
        #expect(count.withLock { $0 } == 0)
        #expect(results.count == 28)
        #expect(results.allSatisfy { $0.outcome == .skipped && $0.durationMilliseconds == nil })
    }
}

@Suite("Instance creation context")
@MainActor
struct InstanceCreationContextTests {
    @Test("Creation uses reviewed catalogues and never publishes another context's response", arguments: ["valid", "unreadable", "region", "account", "loading", "during-post", "retired", "pending-image", "stale-network"])
    func validatesCreation(mode: String) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let key = OSAllocatedUnfairLock(initialState: "original")
        let posts = OSAllocatedUnfairLock(initialState: [String]())
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                if request.httpMethod == "POST" {
                    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "region" }?.value ?? ""
                    posts.withLock { $0.append(query + " " + (request.value(forHTTPHeaderField: "Authorization") ?? "")) }
                    if mode == "during-post" { region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" } }
                    return (200, Data((mode == "unreadable" ? #"{"unexpected":true}"# : #"{"id":"created","initial_password":"fixture"}"#).utf8))
                }
                switch request.url!.path {
                case "/v2/networks":
                    if mode == "loading" { region.withLock { $0 = "NYC1" } }
                    return (200, Data(#"[{"id":"network","name":"default","default":true}]"#.utf8))
                case "/v2/sizes": return (200, Data(#"[{"name":"g3.small","type":"Instance","selectable":true},{"name":"retired","type":"Instance","selectable":false}]"#.utf8))
                case "/v2/disk_images": return (200, Data(#"[{"id":"ready","state":"available"},{"id":"pending","state":"upload_pending"}]"#.utf8))
                case "/v2/instances": return (200, Data(#"{"items":[],"pages":1,"page":1}"#.utf8))
                case "/v2/quota": return (400, Data())
                default: return (200, Data("[]".utf8))
                }
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { key.withLock { $0 } }, settingsRegion: { region.withLock { $0 } }, diagnostic: { _ in })
        let vm = InstanceViewModel(api: CivoInstanceService(api: api), creationAPI: api, recoveryReboots: .init(read: { nil }, write: { _ in }), loadSSHKeys: { [] }, settingsRegion: { region.withLock { $0 } }, isAccessAllowed: { true })
        vm.selectedInstance = try JSONDecoder().decode(CivoInstance.self, from: Data(#"{"id":"selected","hostname":"existing"}"#.utf8))
        vm.isCreatingInstance = true
        await vm.loadFormData()
        if mode == "region" { region.withLock { $0 = "NYC1" } }
        if mode == "account" { key.withLock { $0 = "other" } }
        var form = InstanceCreationForm()
        form.hostname = "test"
        form.size = mode == "retired" ? "retired" : "g3.small"
        form.diskImage = mode == "pending-image" ? "pending" : "ready"
        form.networkId = mode == "stale-network" ? "gone" : "network"
        let accepted = await vm.createInstance(form)
        #expect(accepted == ["valid", "unreadable"].contains(mode))
        #expect(posts.withLock { $0 } == (["valid", "unreadable", "during-post"].contains(mode) ? ["LON1 bearer original"] : []))
        if ["valid", "unreadable"].contains(mode) {
            #expect(!vm.isCreatingInstance)
            #expect(vm.selectedInstance == nil)
            #expect(vm.creationNotice == InstanceViewModel.initialPasswordNotice)
        } else { #expect(vm.isCreatingInstance) }
        if mode == "during-post" { #expect(vm.saveError?.contains("LON1") == true) }
        if mode == "loading" { #expect(vm.availableNetworks.isEmpty) }
    }
}

@Suite("Kubernetes lifecycle context")
@MainActor
struct KubernetesLifecycleContextTests {
    @Test("Stale selection cannot fetch credentials or delete; late firewall receipts clean original context",
          arguments: ["stale-selection", "stale-detail", "late-rule", "existing-rule", "cleanup-retry", "lost-rule-receipt", "no-rule-created", "empty-rules"])
    func lifecycle(mode: String) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let key = OSAllocatedUnfairLock(initialState: "original")
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let deletes = OSAllocatedUnfairLock(initialState: 0)
        let ruleLabel = OSAllocatedUnfairLock(initialState: "")
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                let path = request.url!.path, method = request.httpMethod ?? "GET"
                calls.withLock { $0.append(method + " " + path) }
                let usesOriginalAccount = request.value(forHTTPHeaderField: "Authorization") == "bearer original"
                #expect(usesOriginalAccount)
                #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "region" }?.value == "LON1")
                if method == "DELETE" {
                    let attempt = deletes.withLock { $0 += 1; return $0 }
                    return (mode == "cleanup-retry" && attempt == 1 ? 400 : 200, Data(#"{"result":"success"}"#.utf8))
                }
                if path.contains("/rules") {
                    if method == "POST" {
                        if mode == "no-rule-created" { return (500, Data("{}".utf8)) }
                        if mode == "lost-rule-receipt" {
                            var data = request.httpBody
                            if data == nil, let stream = request.httpBodyStream {
                                stream.open(); defer { stream.close() }
                                var bytes = [UInt8](repeating: 0, count: 4096), collected = Data()
                                while stream.hasBytesAvailable {
                                    let count = stream.read(&bytes, maxLength: bytes.count)
                                    if count <= 0 { break }
                                    collected.append(contentsOf: bytes.prefix(count))
                                }
                                data = collected
                            }
                            let body = try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any]
                            let label = body?["label"] as? String ?? ""
                            ruleLabel.withLock { $0 = label }
                            return (200, Data("unreadable".utf8))
                        }
                        if mode == "late-rule" { region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" } }
                        return (200, Data(#"{"id":"owned","protocol":"tcp","start_port":"6443","cidr":"192.0.2.1/32","direction":"ingress","action":"allow"}"#.utf8))
                    }
                    if mode == "lost-rule-receipt", !ruleLabel.withLock({ $0.isEmpty }) {
                        let body = [["id": "owned", "label": ruleLabel.withLock { $0 }]]
                        return (200, try! JSONSerialization.data(withJSONObject: body))
                    }
                    if mode == "empty-rules" { return (200, Data("null".utf8)) }
                    return (200, Data((mode == "existing-rule" ? #"[{"id":"other-rule","protocol":"tcp","start_port":"6443","cidr":"192.0.2.1/32","direction":"ingress","action":"allow"}]"# : "[]").utf8))
                }
                if mode == "stale-detail" { region.withLock { $0 = "NYC1" } }
                return (200, Data(#"{"id":"cluster","name":"test","status":"ACTIVE","firewall_id":"firewall"}"#.utf8))
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { key.withLock { $0 } }, settingsRegion: { region.withLock { $0 } }, diagnostic: { _ in })
        let vm = KubernetesViewModel(api: api, detectIP: { "192.0.2.1" })
        vm.connectsToClusterAPI = false
        await vm.loadClusterDetail("cluster")
        if mode == "stale-detail" { #expect(vm.selectedCluster == nil); return }
        calls.withLock { $0 = [] }
        if mode == "stale-selection" {
            region.withLock { $0 = "NYC1" }; key.withLock { $0 = "other" }
            #expect(await vm.saveKubeconfig("cluster") == nil)
            #expect(await vm.removeCluster("cluster") == false)
        }
        await vm.connectToCluster("cluster")
        await vm.disconnectFromCluster()
        let recorded = calls.withLock { $0 }
        if mode == "stale-selection" { #expect(recorded.isEmpty) }
        if mode == "late-rule" || mode == "cleanup-retry" || mode == "lost-rule-receipt" || mode == "empty-rules" {
            #expect(recorded.contains("DELETE /v2/firewalls/firewall/rules/owned"))
        }
        if mode == "cleanup-retry" { #expect(deletes.withLock { $0 } == 2) }
        if mode == "no-rule-created" { #expect(vm.k8sError?.contains("temporary Kubernetes firewall rule") != true) }
        if mode == "existing-rule" { #expect(!recorded.contains { $0.hasPrefix("DELETE") || $0.hasPrefix("POST") }) }
        #expect(!vm.isK8sConnected)
    }

    @Test("Cluster creation requires a current offered node size and reports late receipts",
          arguments: ["valid", "missing", "retired", "network", "region", "loading", "during-post"])
    func creation(mode: String) async throws {
        let region = OSAllocatedUnfairLock(initialState: "LON1")
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let stubID = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Audit-Scope": stubID]
        config.protocolClasses = [ResourceAuditStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ResourceAuditStub.handlers.withLock { $0[stubID] = nil } }
        ResourceAuditStub.handlers.withLock { handlers in
            handlers[stubID] = { request in
                if request.httpMethod == "POST" {
                    posts.withLock { $0 += 1 }
                    #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "region" }?.value == "LON1")
                    if mode == "during-post" { region.withLock { $0 = "NYC1" } }
                    return (200, Data(#"{"id":"created","name":"test","status":"BUILDING"}"#.utf8))
                }
                switch request.url!.path {
                case "/v2/networks":
                    if mode == "loading" { region.withLock { $0 = "NYC1" } }
                    return (200, Data(#"[{"id":"network","name":"default","default":true}]"#.utf8))
                case "/v2/sizes": return (200, Data(#"[{"name":"g4.small","type":"Kubernetes","selectable":true},{"name":"retired","type":"Kubernetes","selectable":false}]"#.utf8))
                case "/v2/kubernetes/clusters": return (200, Data(#"{"items":[],"pages":1,"page":1}"#.utf8))
                default: return (200, Data("[]".utf8))
                }
            }
        }
        let api = CivoAPIClient(session: session, settingsAPIKey: { "original" }, settingsRegion: { region.withLock { $0 } }, diagnostic: { _ in })
        let marketplace = KubernetesMarketplaceController(api: CivoKubernetesService(api: api), apiKey: { "original" }, region: { region.withLock { $0 } })
        let vm = KubernetesViewModel(api: api, marketplace: marketplace)
        await vm.loadFormData()
        if mode == "region" { region.withLock { $0 = "NYC1" } }
        vm.isCreating = true
        let accepted = await vm.createCluster(["name": "test", "num_target_nodes": 1, "cni_plugin": "flannel", "network_id": mode == "network" ? "gone" : "network", "target_nodes_size": mode == "missing" ? "" : mode == "retired" ? "retired" : "g4.small"])
        #expect(accepted == (mode == "valid"))
        #expect(posts.withLock { $0 } == (["valid", "during-post"].contains(mode) ? 1 : 0))
        if mode == "during-post" { #expect(vm.saveError?.contains("LON1") == true); #expect(vm.isCreating) }
        if mode == "loading" { #expect(vm.availableNetworks.isEmpty) }
    }
}

@Suite("Declared Kubernetes pool metadata")
struct DeclaredPoolMetadataTests {
    @Test("Omitted observed fields preserve declared metadata; explicit differences remain pending", arguments: ["omitted", "empty", "different-count"])
    func preservesDeclaredMetadata(mode: String) throws {
        let fields = mode == "empty" ? #", "labels":{}, "taints":[], "public_ip_node_pool":false"# : ""
        let count = mode == "different-count" ? 2 : 1
        let json = """
        {"id":"cluster","name":"test","status":"ACTIVE",
         "pools":[{"id":"pool","size":"small","count":1\(fields)}],
         "required_pools":[{"id":"pool","size":"small","count":\(count),"labels":{"team":"test"},
           "taints":[{"key":"team","value":"test","effect":"PreferNoSchedule"}],"public_ip_node_pool":true}]}
        """
        let cluster = try JSONDecoder().decode(CivoKubernetesCluster.self, from: Data(json.utf8))
        let specs = try KubernetesNodePoolPlan.currentPools(of: cluster).get()
        let spec = try #require(specs.first)
        #expect(KubernetesNodePoolPlan.hasOutstandingChange(cluster) == (mode != "omitted"))
        #expect(spec.count == 1)
        #expect(spec.labels == (mode == "empty" ? [:] : ["team": "test"]))
        #expect(spec.taints?.count == (mode == "empty" ? 0 : 1))
        #expect(spec.publicIPNodePool == (mode != "empty"))
        #expect(spec.body["labels"] as? [String: String] == spec.labels)
        if mode == "omitted" {
            let relabeled = try KubernetesNodePoolPlan.relabeling(pool: "pool", from: ["team": "test"], to: ["team": "updated"], in: cluster).get()
            #expect(relabeled.first?.labels == ["team": "updated"])
            #expect(relabeled.first?.taints == spec.taints)
        }
    }
}
