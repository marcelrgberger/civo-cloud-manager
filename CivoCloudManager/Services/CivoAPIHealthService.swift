import Foundation

struct CivoAPIHealthService: Sendable {
    enum Outcome: Sendable { case passed, failed, unsupported, skipped }
    struct Result: Identifiable, Sendable {
        var id: String { path }
        let path: String
        let outcome: Outcome
        let message: String
    }

    private let api: CivoAPIClient
    var region: String { api.region }

    init(api: CivoAPIClient = .shared) { self.api = api.scoped() }

    func checkAll() async -> [Result] {
        var results: [Result] = []
        var features: [String: Bool] = [:]
        results.append(await check("/regions") {
            let regions: [CivoRegion] = try await api.get(path: "/regions", regionRequired: false, redactDiagnostics: true)
            features = regions.first { $0.code.caseInsensitiveCompare(region) == .orderedSame }?.features ?? [:]
        })
        let formatter = ISO8601DateFormatter()
        let now = Date()
        let chargesQuery = [URLQueryItem(name: "from", value: formatter.string(from: now.addingTimeInterval(-86400))),
                            URLQueryItem(name: "to", value: formatter.string(from: now))]
        results.append(await decode("/quota", CivoQuota.self, global: true))
        results.append(await decode("/sshkeys", [CivoSSHKey].self, global: true))
        results.append(await decode("/networks", [CivoNetwork].self))
        results.append(await decode("/sizes", [CivoSize].self))
        results.append(await decode("/disk_images", [CivoDiskImage].self))
        results.append(await decode("/charges", [CivoCharge].self, global: true, query: chargesQuery))
        results.append(await decode("/volumes", [CivoVolume].self, available: features["volume"]))
        results.append(await decode("/databases", PaginatedResponse<CivoDatabase>.self, available: features["dbaas"]))
        results.append(await decode("/databases/versions", [String: [CivoDatabaseVersion]].self, available: features["dbaas"]))
        results.append(await check("/kubernetes/versions") { _ = try await CivoKubernetesService(api: api).listVersions() })
        results.append(await decode("/kubernetes/applications", [RawMarketplaceEntry].self, global: true))
        results += await resource("/instances", CivoInstance.self, paginated: true, available: features["iaas"], suffix: "/recovery", detail: InstanceRecoveryStatus.self)
        results += await resource("/kubernetes/clusters", CivoKubernetesCluster.self, paginated: true, available: features["kubernetes"], detail: CivoKubernetesCluster.self)
        results += await resource("/objectstores", CivoObjectStore.self, paginated: true, available: features["object_store"], detail: CivoObjectStore.self)
        results += await resource("/objectstore/credentials", CivoObjectStoreCredential.self, paginated: true, available: features["object_store"], detail: CivoObjectStoreCredential.self)
        results += await resource("/ips", CivoReservedIP.self, paginated: true, detail: CivoReservedIP.self)
        results += await resource("/loadbalancers", CivoLoadBalancer.self, available: features["loadbalancer"], detail: CivoLoadBalancer.self)
        results += await resource("/dns", CivoDomain.self, global: true, suffix: "/records", detail: [CivoDomainRecord].self)
        results += await resource("/firewalls", CivoFirewall.self, suffix: "/rules", detail: [CivoRule]?.self)
        return results
    }

    private func resource<T: Decodable & Identifiable & Sendable, D: Decodable>(
        _ path: String, _ type: T.Type, paginated: Bool = false, global: Bool = false,
        available: Bool? = nil, suffix: String = "", detail: D.Type
    ) async -> [Result] where T.ID == String {
        var first: T?
        let collection = await check(path, available: available) {
            if paginated {
                let response: PaginatedResponse<T> = try await api.get(path: path, regionRequired: !global, redactDiagnostics: true)
                first = response.items.first
            } else {
                let response: [T] = try await api.get(path: path, regionRequired: !global, redactDiagnostics: true)
                first = response.first
            }
        }
        let detailPath = path + "/:id" + suffix
        guard let first else {
            return [collection, Result(path: detailPath, outcome: collection.outcome == .unsupported ? .unsupported : .skipped,
                message: collection.outcome == .passed ? String(localized: "No resource available for this read check.") : collection.message)]
        }
        let result = await decode(path + "/" + first.id + suffix, detail, global: global)
        return [collection, Result(path: detailPath, outcome: result.outcome, message: result.message)]
    }

    private func decode<T: Decodable>(_ path: String, _ type: T.Type, global: Bool = false,
                                      available: Bool? = nil, query: [URLQueryItem]? = nil) async -> Result {
        await check(path, available: available) {
            let _: T = try await api.get(path: path, queryItems: query, regionRequired: !global, redactDiagnostics: true)
        }
    }

    private func check(_ path: String, available: Bool? = nil, operation: () async throws -> Void) async -> Result {
        if available == false {
            return Result(path: path, outcome: .unsupported, message: String(localized: "Not supported in this region."))
        }
        do {
            try Task.checkCancellation()
            try await operation()
            return Result(path: path, outcome: .passed, message: String(localized: "Response decoded successfully."))
        } catch {
            let message: String
            if CivoAPIError.isCancelled(error) {
                return Result(path: path, outcome: .skipped, message: String(localized: "Check cancelled."))
            } else if case CivoAPIError.httpError(let code, _) = error {
                message = String(localized: "Request failed (HTTP \(code)).")
            } else if case CivoAPIError.decodingError = error {
                message = String(localized: "Response does not match the app's expected format.")
            } else {
                message = String(localized: "Request failed. Check connectivity and account settings.")
            }
            return Result(path: path, outcome: .failed, message: message)
        }
    }
}
