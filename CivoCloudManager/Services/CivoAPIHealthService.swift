import Foundation

struct CivoAPIHealthService: Sendable {
    enum Outcome: Sendable { case pending, running, passed, failed, unsupported, skipped }

    enum Endpoint: String, CaseIterable, Sendable {
        case regions = "/regions"
        case quota = "/quota"
        case sshKeys = "/sshkeys"
        case networks = "/networks"
        case sizes = "/sizes"
        case diskImages = "/disk_images"
        case charges = "/charges"
        case volumes = "/volumes"
        case databases = "/databases"
        case databaseVersions = "/databases/versions"
        case kubernetesVersions = "/kubernetes/versions"
        case applications = "/kubernetes/applications"
        case instances = "/instances"
        case recovery = "/instances/:id/recovery"
        case clusters = "/kubernetes/clusters"
        case clusterDetail = "/kubernetes/clusters/:id"
        case objectStores = "/objectstores"
        case objectStoreDetail = "/objectstores/:id"
        case credentials = "/objectstore/credentials"
        case credentialDetail = "/objectstore/credentials/:id"
        case ips = "/ips"
        case ipDetail = "/ips/:id"
        case loadBalancers = "/loadbalancers"
        case loadBalancerDetail = "/loadbalancers/:id"
        case dns = "/dns"
        case dnsRecords = "/dns/:id/records"
        case firewalls = "/firewalls"
        case firewallRules = "/firewalls/:id/rules"

        var path: String { rawValue }
        var name: String { presentation.name }
        var icon: String { presentation.icon }

        private var presentation: (name: String, icon: String) {
            switch self {
            case .regions: (String(localized: "Regions"), "map")
            case .quota: (String(localized: "Quota"), "gauge.with.dots.needle.33percent")
            case .sshKeys: (String(localized: "SSH Keys"), "key")
            case .networks: (String(localized: "Networks"), "network")
            case .sizes: (String(localized: "Sizes"), "square.grid.2x2")
            case .diskImages: (String(localized: "Disk Images"), "opticaldisc")
            case .charges: (String(localized: "Charges"), "dollarsign.circle")
            case .volumes: (String(localized: "Volumes"), "externaldrive")
            case .databases: (String(localized: "Databases"), "cylinder.split.1x2")
            case .databaseVersions: (String(localized: "Database Versions"), "list.bullet")
            case .kubernetesVersions: (String(localized: "Kubernetes Versions"), "list.bullet")
            case .applications: (String(localized: "Marketplace Applications"), "shippingbox")
            case .instances: (String(localized: "Instances"), "desktopcomputer")
            case .recovery: (String(localized: "Instance Recovery"), "arrow.counterclockwise")
            case .clusters: (String(localized: "Kubernetes Clusters"), "helm")
            case .clusterDetail: (String(localized: "Cluster Details"), "helm")
            case .objectStores: (String(localized: "Object Stores"), "tray.2")
            case .objectStoreDetail: (String(localized: "Object Store Details"), "tray")
            case .credentials: (String(localized: "Storage Credentials"), "key.horizontal")
            case .credentialDetail: (String(localized: "Credential Details"), "key.horizontal")
            case .ips: (String(localized: "Reserved IPs"), "network")
            case .ipDetail: (String(localized: "Reserved IP Details"), "network")
            case .loadBalancers: (String(localized: "Load Balancers"), "arrow.triangle.branch")
            case .loadBalancerDetail: (String(localized: "Load Balancer Details"), "arrow.triangle.branch")
            case .dns: (String(localized: "Domains"), "globe")
            case .dnsRecords: (String(localized: "DNS Records"), "list.bullet")
            case .firewalls: (String(localized: "Firewalls"), "shield")
            case .firewallRules: (String(localized: "Firewall Rules"), "shield.lefthalf.filled")
            }
        }
    }

    struct Result: Identifiable, Sendable {
        var id: String { endpoint.path }
        var path: String { endpoint.path }
        let endpoint: Endpoint
        let outcome: Outcome
        let message: String
        var durationMilliseconds: Int? = nil
    }

    static var pendingResults: [Result] {
        Endpoint.allCases.map { Result(endpoint: $0, outcome: .pending, message: "") }
    }

    private let api: CivoAPIClient
    var region: String { api.region }

    init(api: CivoAPIClient = .shared) { self.api = api.scoped() }

    func checkAll(onUpdate: @escaping @Sendable (Result) async -> Void = { _ in }) async -> [Result] {
        let runner = Runner(api: api, onUpdate: onUpdate)
        var results: [Result] = []
        var features: [String: Bool] = [:]
        results.append(await runner.check(.regions) {
            let regions: [CivoRegion] = try await api.get(path: "/regions", regionRequired: false, redactDiagnostics: true)
            features = regions.first { $0.code.caseInsensitiveCompare(region) == .orderedSame }?.features ?? [:]
        })
        let formatter = ISO8601DateFormatter()
        let now = Date()
        let chargesQuery = [URLQueryItem(name: "from", value: formatter.string(from: now.addingTimeInterval(-86400))),
                            URLQueryItem(name: "to", value: formatter.string(from: now))]
        results.append(await runner.decode(.quota, CivoQuota.self, global: true))
        results.append(await runner.decode(.sshKeys, [CivoSSHKey].self, global: true))
        results.append(await runner.decode(.networks, [CivoNetwork].self))
        results.append(await runner.decode(.sizes, [CivoSize].self))
        results.append(await runner.decode(.diskImages, [CivoDiskImage].self))
        results.append(await runner.decode(.charges, [CivoCharge].self, global: true, query: chargesQuery))
        results.append(await runner.decode(.volumes, [CivoVolume].self, available: features["volume"]))
        results.append(await runner.decode(.databases, PaginatedResponse<CivoDatabase>.self, available: features["dbaas"]))
        results.append(await runner.decode(.databaseVersions, [String: [CivoDatabaseVersion]].self, available: features["dbaas"]))
        results.append(await runner.check(.kubernetesVersions) { _ = try await CivoKubernetesService(api: api).listVersions() })
        results.append(await runner.decode(.applications, [RawMarketplaceEntry].self, global: true))
        results += await runner.resource(.instances, detailEndpoint: .recovery, CivoInstance.self, paginated: true, available: features["iaas"], suffix: "/recovery", detail: InstanceRecoveryStatus.self)
        results += await runner.resource(.clusters, detailEndpoint: .clusterDetail, CivoKubernetesCluster.self, paginated: true, available: features["kubernetes"], detail: CivoKubernetesCluster.self)
        results += await runner.resource(.objectStores, detailEndpoint: .objectStoreDetail, CivoObjectStore.self, paginated: true, available: features["object_store"], detail: CivoObjectStore.self)
        results += await runner.resource(.credentials, detailEndpoint: .credentialDetail, CivoObjectStoreCredential.self, paginated: true, available: features["object_store"], detail: CivoObjectStoreCredential.self)
        results += await runner.resource(.ips, detailEndpoint: .ipDetail, CivoReservedIP.self, paginated: true, detail: CivoReservedIP.self)
        results += await runner.resource(.loadBalancers, detailEndpoint: .loadBalancerDetail, CivoLoadBalancer.self, available: features["loadbalancer"], detail: CivoLoadBalancer.self)
        results += await runner.resource(.dns, detailEndpoint: .dnsRecords, CivoDomain.self, global: true, suffix: "/records", detail: [CivoDomainRecord].self)
        results += await runner.resource(.firewalls, detailEndpoint: .firewallRules, CivoFirewall.self, suffix: "/rules", detail: [CivoRule]?.self)
        return results
    }

    private struct Runner {
        let api: CivoAPIClient
        let onUpdate: @Sendable (Result) async -> Void

        func resource<T: Decodable & Identifiable & Sendable, D: Decodable>(
            _ endpoint: Endpoint, detailEndpoint: Endpoint, _ type: T.Type, paginated: Bool = false, global: Bool = false,
            available: Bool? = nil, suffix: String = "", detail: D.Type
        ) async -> [Result] where T.ID == String {
            let path = endpoint.path
            var first: T?
            let collection = await check(endpoint, available: available) {
                if paginated {
                    let response: PaginatedResponse<T> = try await api.get(path: path, regionRequired: !global, redactDiagnostics: true)
                    first = response.items.first
                } else {
                    let response: [T] = try await api.get(path: path, regionRequired: !global, redactDiagnostics: true)
                    first = response.first
                }
            }
            guard let first else {
                let result = Result(endpoint: detailEndpoint,
                    outcome: collection.outcome == .unsupported ? .unsupported : .skipped,
                    message: collection.outcome == .passed ? String(localized: "No resource available for this read check.") : collection.message)
                await onUpdate(result)
                return [collection, result]
            }
            let result = await decode(detailEndpoint, detail, global: global, requestPath: path + "/" + first.id + suffix)
            return [collection, result]
        }

        func decode<T: Decodable>(_ endpoint: Endpoint, _ type: T.Type, global: Bool = false,
                                          available: Bool? = nil, query: [URLQueryItem]? = nil, requestPath: String? = nil) async -> Result {
            await check(endpoint, available: available) {
                let _: T = try await api.get(path: requestPath ?? endpoint.path, queryItems: query, regionRequired: !global, redactDiagnostics: true)
            }
        }

        func check(_ endpoint: Endpoint, available: Bool? = nil, operation: () async throws -> Void) async -> Result {
            let result: Result
            if Task.isCancelled {
                result = Result(endpoint: endpoint, outcome: .skipped, message: String(localized: "Check cancelled."))
            } else if available == false {
                result = Result(endpoint: endpoint, outcome: .unsupported, message: String(localized: "Not supported in this region."))
            } else {
                await onUpdate(Result(endpoint: endpoint, outcome: .running, message: ""))
                // Measure the request and decoding, excluding time waiting to publish UI updates.
                let clock = ContinuousClock()
                let start = clock.now
                do {
                    try Task.checkCancellation()
                    try await operation()
                    result = Result(endpoint: endpoint, outcome: .passed,
                        message: String(localized: "Response decoded successfully."), durationMilliseconds: milliseconds(start.duration(to: clock.now)))
                } catch {
                    let message: String
                    let cancelled = CivoAPIError.isCancelled(error)
                    if cancelled {
                        message = String(localized: "Check cancelled.")
                    } else if case CivoAPIError.httpError(let code, _) = error {
                        message = String(localized: "Request failed (HTTP \(code)).")
                    } else if case CivoAPIError.decodingError = error {
                        message = String(localized: "Response does not match the app's expected format.")
                    } else {
                        message = String(localized: "Request failed. Check connectivity and account settings.")
                    }
                    result = Result(endpoint: endpoint, outcome: cancelled ? .skipped : .failed, message: message,
                        durationMilliseconds: cancelled ? nil : milliseconds(start.duration(to: clock.now)))
                }
            }
            await onUpdate(result)
            return result
        }

        private func milliseconds(_ duration: Duration) -> Int {
            let components = duration.components
            return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
        }
    }
}
