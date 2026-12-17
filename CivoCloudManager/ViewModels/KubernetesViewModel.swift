import Foundation
import Combine

@Observable
@MainActor
final class KubernetesViewModel {
    var clusters: [CivoKubernetesCluster] = []
    private(set) var clusterCompleteness = ListCompleteness()
    var selectedCluster: CivoKubernetesCluster?
    /// The region and account `selectedCluster` was loaded from; an upgrade, a node replacement or a node pool
    /// change is bound to both.
    private(set) var selectedClusterRegion = ""
    private(set) var selectedClusterAccount: CivoAccount?
    let upgrades = KubernetesUpgradeController()
    let nodeReplacements = KubernetesNodeRecycleController()
    let nodePools = KubernetesNodePoolController()
    var isLoading = false
    var error: String?

    var isCreating = false
    var isSaving = false
    var saveError: String?
    var showSuccess = false

    var availableNetworks: [CivoNetwork] = []
    var availableSizes: [CivoSize] = []
    /// The versions offered when creating a cluster, newest first.
    var availableVersions: [CivoKubernetesVersion] = []
    /// Set when the version list could not be loaded; Civo's default version is used then.
    var versionListError: String?
    /// Civo's marketplace list and the applications chosen in Create Cluster.
    let marketplace: KubernetesMarketplaceController

    // K8s API state
    var k8sNodes: [K8sNode] = []
    var selectedNode: K8sNode?
    var nodePods: [K8sPod] = []
    var selectedPod: PodTarget?
    var servicesExpanded = false
    var expandedServiceIDs: Set<String> = []
    private(set) var servicePods: [K8sPod]?
    private(set) var podListFailure: PodReadFailure?
    private(set) var serviceListFailure: PodReadFailure?
    private(set) var servicesLoaded = false
    private var serviceLoadID = UUID()
    private var podLoadID = UUID()
    private var podRead: ((_ path: String, _ kind: PodReadKind) async throws -> Data)?
    var isLoadingK8s = false
    var k8sError: String?
    var isK8sConnected = false

    // Metrics + Events + Workloads + Networking + Storage
    var clusterMetrics: K8sClusterMetrics?
    var nodeMetrics: [K8sNodeMetrics] = []
    var events: [K8sEvent] = []
    var deployments: [K8sDeployment] = []
    var daemonSets: [K8sDaemonSet] = []
    var statefulSets: [K8sStatefulSet] = []
    var cronJobs: [K8sCronJob] = []
    var services: [K8sService] = []
    var ingresses: [K8sIngress] = []
    var namespaces: [K8sNamespace] = []
    var pvcs: [K8sPVC] = []
    var pvs: [K8sPV] = []
    var configMaps: [K8sConfigMap] = []
    var secrets: [K8sSecret] = []
    var helmReleases: [HelmRelease] = []
    var metricsAvailable = true

    // Pod restart alert tracking
    private var previousRestartCounts: [String: Int] = [:]
    private var initialLoadComplete = false
    private let notificationService = NotificationService.shared

    // Metrics history (circular buffer, max 30 data points)
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    private let maxHistoryCount = 30

    private struct FirewallLease {
        let client: CivoAPIClient
        let firewallID: String
        let ruleID: String?
        let label: String
        var creationFinished: Bool
    }
    private var firewallLeases: [UUID: FirewallLease] = [:]
    private let api: CivoAPIClient
    private let detectIP: @Sendable () async throws -> String
    private var selectedClient: CivoAPIClient?
    private var detailLoadID = UUID()
    private var connectionID = UUID()
    private var k8sClient: KubernetesAPIClient?
    private var formClient: CivoAPIClient?
    private var formLoadID = UUID()
    private var observers: Set<AnyCancellable> = []

    init(api: CivoAPIClient = .shared, marketplace: KubernetesMarketplaceController? = nil,
         detectIP: @escaping @Sendable () async throws -> String = { try await IPDetector().detectIP() }) {
        self.api = api
        self.marketplace = marketplace ?? KubernetesMarketplaceController()
        self.detectIP = detectIP
        for name in [Notification.Name.civoAPIKeyDidChange, .civoRegionDidChange] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.contextDidChange() }
            }.store(in: &observers)
        }
    }

    private func isCurrent(_ client: CivoAPIClient) -> Bool {
        client.account == api.account && client.region == api.region
    }

    private func isCurrent(_ client: KubernetesAPIClient) -> Bool {
        guard let selectedClient else { return false }
        return selectedCluster != nil && k8sClient === client && !client.isInvalidated && isCurrent(selectedClient)
    }

    private func connectionIsCurrent(_ id: UUID, clusterID: String, client: CivoAPIClient) -> Bool {
        connectionID == id && selectedCluster?.id == clusterID && isCurrent(client) && !Task.isCancelled
    }

    func contextDidChange() async {
        detailLoadID = UUID()
        selectedCluster = nil
        selectedClient = nil
        selectedClusterRegion = ""
        selectedClusterAccount = nil
        clusters = []
        error = nil
        saveError = nil
        await disconnectFromCluster()
    }

    func invalidateCreationForm() {
        formLoadID = UUID()
        formClient = nil
        availableNetworks = []
        availableSizes = []
        availableVersions = []
        versionListError = nil
        marketplace.beginForm()
    }

    /// Whether opening an active cluster connects to its Kubernetes API, which looks up the public IP, opens the
    /// cluster firewall and fetches the kubeconfig. Demo mode never does any of that.
    var connectsToClusterAPI = !DemoMode.isActive

    func refresh() async {
        let client = api.scoped()
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            let clusterList = try await CivoKubernetesService(api: client).listClusters()
            guard isCurrent(client) else { return }
            clusters = clusterList.items
            clusterCompleteness.update(with: clusterList)
        } catch {
            guard isCurrent(client) else { return }
            clusterCompleteness.update(after: error)
            self.error = CivoAPIError.userMessage(error)
        }

        if let clusterId = selectedCluster?.id {
            await reloadSelectedCluster(clusterId)
        }

        // Also refresh K8s data if connected
        if isK8sConnected {
            await loadClusterData()
        }
    }

    /// Starts a new Create Cluster form: the marketplace part is reset before anything is awaited, so nothing
    /// from an earlier form can be chosen or sent while the lists load.
    func loadFormData() async {
        invalidateCreationForm()
        let client = api.scoped(), loadID = formLoadID
        async let catalog: Void = marketplace.reload()
        do {
            async let networks = CivoNetworkService(api: client).listNetworks()
            async let sizes = CivoSizeService(api: client).listSizes()
            let values = try await (networks, sizes)
            guard formLoadID == loadID, isCurrent(client) else { return }
            availableNetworks = values.0
            availableSizes = values.1.filter { $0.isOffered(for: "Kubernetes") }
            formClient = client
        } catch {
            guard formLoadID == loadID, isCurrent(client) else { return }
            saveError = CivoAPIError.userMessage(error)
        }
        do {
            let versions = try await CivoKubernetesService(api: client).listVersions()
            guard formLoadID == loadID, isCurrent(client) else { return }
            availableVersions = KubernetesVersionCatalog.createOptions(in: versions)
        } catch {
            guard formLoadID == loadID, isCurrent(client) else { return }
            versionListError = CivoAPIError.userMessage(error)
        }
        await catalog
    }

    func canCreate(name: String, size: String, network: String, version: String) -> Bool {
        guard let formClient, isCurrent(formClient), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              availableSizes.contains(where: { $0.name == size && $0.isOffered(for: "Kubernetes") }),
              availableNetworks.contains(where: { network.isEmpty ? $0.isDefault == true : $0.id == network }),
              version.isEmpty || availableVersions.contains(where: { $0.version == version }) else { return false }
        return marketplace.state.canSubmit
    }

    func loadClusterDetail(_ id: String) async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        let context = api.scoped()
        detailLoadID = UUID()
        let navigationID = detailLoadID
        await disconnectFromCluster()
        guard detailLoadID == navigationID, isCurrent(context) else { return }
        guard await loadCluster(id, keepingSelection: false) else { return }

        // Auto-connect to K8s API — cancel previous connection first
        connectTask?.cancel()
        if connectsToClusterAPI, selectedCluster?.status.lowercased() == "active" {
            let clusterId = id
            connectTask = Task { await connectToCluster(clusterId) }
        }
    }

    /// Loads the selected cluster's detail again, for example its status after an upgrade request, without reconnecting.
    func reloadSelectedCluster(_ id: String) async {
        await loadCluster(id, keepingSelection: true)
    }

    /// Loads the cluster pinned to the current region and account. With `keepingSelection`, the answer is
    /// dropped once another cluster, or none, was selected meanwhile.
    @discardableResult
    private func loadCluster(_ id: String, keepingSelection: Bool) async -> Bool {
        let client: CivoAPIClient
        if keepingSelection {
            guard selectedCluster?.id == id, let existing = selectedClient, isCurrent(existing) else { return false }
            client = existing
        } else {
            client = api.scoped()
            selectedCluster = nil
            selectedClient = nil
        }
        detailLoadID = UUID()
        let loadID = detailLoadID
        do {
            let cluster = try await CivoKubernetesService(api: client).showCluster(id)
            guard detailLoadID == loadID, isCurrent(client), !keepingSelection || selectedCluster?.id == id else { return false }
            selectedCluster = cluster
            selectedClient = client
            selectedClusterRegion = client.region
            selectedClusterAccount = client.account
            #if DEBUG
            if DemoMode.isActive, podRead == nil {
                services = try DemoPodBrowser.services
                servicePods = try DemoPodBrowser.pods
                servicesLoaded = true
                podRead = DemoPodBrowser.read
                servicesExpanded = true
                expandedServiceIDs = Set(services.filter { $0.name == "checkout" }.map(\.id))
            }
            #endif
            upgrades.clusterDidLoad(cluster, region: client.region, account: client.account)
            nodeReplacements.clusterDidLoad(cluster, region: client.region, account: client.account)
            nodePools.clusterDidLoad(cluster, region: client.region, account: client.account)
            return true
        } catch {
            guard detailLoadID == loadID, isCurrent(client) else { return false }
            self.error = CivoAPIError.userMessage(error)
            return false
        }
    }

    private var connectTask: Task<Void, Never>?
    private var dataLoadTask: Task<Void, Never>?

    // MARK: - K8s API (via kubeconfig + auto-firewall)

    func connectToCluster(_ clusterId: String) async {
        guard !DemoMode.isActive, selectedCluster?.id == clusterId, let scoped = selectedClient, isCurrent(scoped) else { return }
        connectionID = UUID()
        let id = connectionID
        resetPodBrowsing()
        k8sClient?.invalidate()
        k8sClient = nil
        isK8sConnected = false
        k8sError = nil
        await autoCloseFirewall()
        guard connectionIsCurrent(id, clusterID: clusterId, client: scoped) else { return }
        isLoadingK8s = true
        defer { if connectionID == id { isLoadingK8s = false } }
        do {
            let service = CivoKubernetesService(api: scoped)
            let cluster = try await service.showCluster(clusterId)
            guard connectionIsCurrent(id, clusterID: clusterId, client: scoped) else { return }
            if let firewallID = cluster.firewallId {
                try await autoOpenFirewall(firewallID: firewallID, client: scoped, connection: id, clusterID: clusterId)
            }
            guard connectionIsCurrent(id, clusterID: clusterId, client: scoped) else {
                await autoCloseFirewall(connection: id)
                return
            }
            let yaml = try await service.getKubeconfig(clusterId)
            guard connectionIsCurrent(id, clusterID: clusterId, client: scoped) else {
                await autoCloseFirewall(connection: id)
                return
            }
            let client = try KubernetesAPIClient(credentials: KubeconfigParser.parse(yaml))
            k8sClient = client
            let nodes = try await client.listNodes()
            guard connectionIsCurrent(id, clusterID: clusterId, client: scoped), isCurrent(client) else {
                client.invalidate()
                await autoCloseFirewall(connection: id)
                return
            }
            k8sNodes = nodes.items
            isK8sConnected = true
            podRead = client.readPodResource
            await loadClusterData()
        } catch {
            if connectionID == id {
                k8sClient?.invalidate()
                k8sClient = nil
                isK8sConnected = false
                if isCurrent(scoped) { k8sError = CivoAPIError.userMessage(error) }
            }
            await autoCloseFirewall(connection: id)
        }
    }

    func disconnectFromCluster() async {
        connectionID = UUID()
        isLoadingK8s = false
        connectTask?.cancel()
        connectTask = nil
        dataLoadTask?.cancel()
        dataLoadTask = nil
        k8sClient?.invalidate()
        k8sClient = nil
        isK8sConnected = false
        k8sNodes = []
        selectedNode = nil
        nodePods = []
        resetPodBrowsing()
        clusterMetrics = nil
        nodeMetrics = []
        events = []
        deployments = []
        daemonSets = []
        statefulSets = []
        cronJobs = []
        ingresses = []
        namespaces = []
        pvcs = []
        pvs = []
        configMaps = []
        secrets = []
        helmReleases = []
        selectedNamespace = nil
        cpuHistory = []
        memoryHistory = []
        previousRestartCounts = [:]
        initialLoadComplete = false

        await autoCloseFirewall()
    }

    private func autoOpenFirewall(firewallID: String, client: CivoAPIClient, connection: UUID, clusterID: String) async throws {
        let ip = try await detectIP()
        guard connectionIsCurrent(connection, clusterID: clusterID, client: client) else { throw CancellationError() }
        let service = CivoFirewallService(api: client)
        let cidr = "\(ip)/32"
        let rules = try await service.getRulesForFirewall(firewallID, region: client.region)
        guard connectionIsCurrent(connection, clusterID: clusterID, client: client) else { throw CancellationError() }
        if rules.contains(where: { rule in
            rule.cidr == cidr && (rule.startPort == "6443" || rule.ports == "6443") &&
            rule.direction == "ingress" && rule.action == "allow" && rule.proto == "tcp" &&
            !firewallLeases.values.contains(where: { $0.label == rule.label })
        }) { return }
        let label = "\(CivoAccessLabel.prefix)\(CivoAccessLabel.hostname)-k8s-api-\(connection.uuidString)"
        firewallLeases[connection] = FirewallLease(client: client, firewallID: firewallID, ruleID: nil, label: label, creationFinished: false)
        do {
            let rule = try await Task {
                try await service.createRule(
                    firewallId: firewallID, startPort: "6443", cidr: cidr, label: label, region: client.region
                )
            }.value
            // The UUID label also recovers ownership if Civo accepts POST but its receipt cannot be read.
            firewallLeases[connection] = FirewallLease(client: client, firewallID: firewallID, ruleID: rule.id, label: label, creationFinished: true)
        } catch CivoAPIError.httpError(let status, let message) where (400...499).contains(status) && status != 408 {
            firewallLeases[connection] = nil
            throw CivoAPIError.httpError(status, message)
        } catch {
            firewallLeases[connection]?.creationFinished = true
            throw error
        }
    }

    private func autoCloseFirewall(connection: UUID? = nil) async {
        let pending = firewallLeases.filter { $0.value.creationFinished && (connection == nil || $0.key == connection) }
        for (id, lease) in pending {
            do {
                try await Task {
                    let service = CivoFirewallService(api: lease.client)
                    let ruleIDs: [String]
                    if let ruleID = lease.ruleID { ruleIDs = [ruleID] }
                    else {
                        ruleIDs = try await service.getRulesForFirewall(lease.firewallID, region: lease.client.region)
                            .filter { $0.label == lease.label }.map(\.id)
                    }
                    for ruleID in ruleIDs {
                        try await service.deleteRule(firewallId: lease.firewallID, ruleId: ruleID, region: lease.client.region)
                    }
                }.value
                firewallLeases[id] = nil
            } catch CivoAPIError.httpError(404, _) {
                firewallLeases[id] = nil
            } catch {
                // Retain ownership for the next disconnect, including after an account switch.
                k8sError = String(localized: "The temporary Kubernetes firewall rule could not be removed. Disconnect again to retry.")
                Log.error("Kubernetes firewall cleanup failed: \(CivoAPIError.userMessage(error) ?? "cancelled")")
            }
        }
    }

    func loadClusterData() async {
        guard let client = k8sClient, isCurrent(client) else { return }

        await loadNodes()

        guard isCurrent(client), !Task.isCancelled else { return }

        // Load everything concurrently
        async let m: () = loadMetrics(client)
        async let e: () = loadEvents(client)
        async let w: () = loadWorkloads(client)
        async let n: () = loadNetworking(client)
        async let s: () = loadStorage(client)
        async let c: () = loadConfig(client)
        async let p: () = checkPodRestarts(client)
        _ = await (m, e, w, n, s, c, p)
    }

    func loadNodes() async {
        guard let client = k8sClient, isCurrent(client) else { return }
        do {
            let result = try await client.listNodes().items
            guard isCurrent(client) else { return }
            k8sNodes = result
        } catch {
            guard isCurrent(client) else { return }
            if isNetworkError(error) {
                await reconnectIfNeeded()
            } else {
                Log.error("Load nodes failed: \(error.localizedDescription)")
            }
        }
    }

    func runCommand(namespace: String, command: [String]) async -> String {
        guard let client = k8sClient, isCurrent(client) else { return "Error: Not connected to K8s API" }
        do {
            let output = try await client.runCommandInPod(namespace: namespace, command: command)
            guard isCurrent(client) else { return "Connection changed while the command was running." }
            return output
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }

    private func isNetworkError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return [.cancelled, .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet]
                .contains(urlError.code)
        }
        return false
    }

    private var isReconnecting = false

    private func reconnectIfNeeded() async {
        guard !isReconnecting, let clusterId = selectedCluster?.id else { return }
        isReconnecting = true
        k8sError = String(localized: "Reconnecting...")
        Log.info("K8s connection lost, attempting reconnect")
        await connectToCluster(clusterId)
        isReconnecting = false
    }

    private func loadMetrics(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let metrics = try await client.getNodeMetrics()
            guard isCurrent(client) else { return }
            nodeMetrics = metrics.items

            var cpuUsage = 0.0, cpuCap = 0.0, memUsage = 0.0, memCap = 0.0
            var podCap = 0

            for node in k8sNodes {
                if let cap = node.status?.capacity {
                    cpuCap += K8sMetricsParser.parseCPU(cap.cpu ?? "0")
                    memCap += K8sMetricsParser.parseMemoryMB(cap.memory ?? "0")
                    podCap += Int(cap.pods ?? "0") ?? 0
                }
            }

            for m in metrics.items {
                cpuUsage += K8sMetricsParser.parseCPU(m.usage?.cpu ?? "0")
                memUsage += K8sMetricsParser.parseMemoryMB(m.usage?.memory ?? "0")
            }

            // Count all running pods
            var podCount = 0
            do {
                let allPods = try await client.listPods()
                guard isCurrent(client) else { return }
                podCount = allPods.items.filter { $0.status?.phase == "Running" }.count
            } catch { /* pod count remains 0 */ }

            guard isCurrent(client) else { return }
            let healthyNodes = k8sNodes.filter {
                $0.status?.conditions?.first(where: { $0.type == "Ready" })?.status == "True"
            }.count

            clusterMetrics = K8sClusterMetrics(
                cpuUsage: cpuUsage, cpuCapacity: cpuCap,
                memoryUsageMB: memUsage, memoryCapacityMB: memCap,
                podCount: podCount, podCapacity: podCap,
                nodeCount: k8sNodes.count, healthyNodes: healthyNodes
            )
            metricsAvailable = true

            // Append to history (circular buffer)
            let cpuPct = cpuCap > 0 ? (cpuUsage / cpuCap) * 100 : 0
            let memPct = memCap > 0 ? (memUsage / memCap) * 100 : 0
            cpuHistory.append(cpuPct)
            memoryHistory.append(memPct)
            if cpuHistory.count > maxHistoryCount { cpuHistory.removeFirst() }
            if memoryHistory.count > maxHistoryCount { memoryHistory.removeFirst() }
        } catch {
            guard isCurrent(client) else { return }
            metricsAvailable = false
            Log.info("Metrics-server not available")
        }
    }

    private func loadEvents(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let list = try await client.listEvents(limit: 30)
            guard isCurrent(client) else { return }
            events = list.items.sorted { ($0.lastTimestamp ?? "") > ($1.lastTimestamp ?? "") }
        } catch {
            Log.error("Load events failed: \(error.localizedDescription)")
        }
    }

    private func loadWorkloads(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let result = try await client.listDeployments().items
            guard isCurrent(client) else { return }
            deployments = result
        }
        catch { Log.error("Deployments: \(error.localizedDescription)") }
        do {
            let result = try await client.listDaemonSets().items
            guard isCurrent(client) else { return }
            daemonSets = result
        }
        catch { Log.error("DaemonSets: \(error.localizedDescription)") }
        do {
            let result = try await client.listStatefulSets().items
            guard isCurrent(client) else { return }
            statefulSets = result
        }
        catch { Log.error("StatefulSets: \(error.localizedDescription)") }
        do {
            let result = try await client.listCronJobs().items
            guard isCurrent(client) else { return }
            cronJobs = result
        }
        catch { Log.error("CronJobs: \(error.localizedDescription)") }
    }

    private func loadNetworking(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        let id = UUID()
        serviceLoadID = id
        do {
            let result = try await client.listServices().items
            guard serviceLoadID == id, isCurrent(client), !Task.isCancelled else { return }
            services = result.sorted { ($0.namespace, $0.name) < ($1.namespace, $1.name) }
            expandedServiceIDs.formIntersection(result.map(\.id))
            serviceListFailure = nil
            servicesLoaded = true
        } catch {
            guard serviceLoadID == id, isCurrent(client), let failure = PodReadFailure.from(error) else { return }
            services = []
            serviceListFailure = failure
        }
        do {
            let result = try await client.listIngresses().items
            guard isCurrent(client) else { return }
            ingresses = result
        }
        catch { Log.error("Ingresses: \(error.localizedDescription)") }
        do {
            let result = try await client.listNamespaces().items
            guard isCurrent(client) else { return }
            namespaces = result
        }
        catch { Log.error("Namespaces: \(error.localizedDescription)") }
    }

    private func loadStorage(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let result = try await client.listPVCs().items
            guard isCurrent(client) else { return }
            pvcs = result
        }
        catch { Log.error("PVCs: \(error.localizedDescription)") }
        do {
            let result = try await client.listPVs().items
            guard isCurrent(client) else { return }
            pvs = result
        }
        catch { Log.error("PVs: \(error.localizedDescription)") }
    }

    func civoVolumeIdForPVC(_ pvc: K8sPVC) -> String? {
        guard let pvName = pvc.volumeName else { return nil }
        return pvs.first(where: { $0.name == pvName })?.civoVolumeId
    }

    func restartPod(namespace: String, name: String, nodeName: String) async {
        guard let client = k8sClient, isCurrent(client) else { return }
        do {
            try await client.deletePod(namespace: namespace, pod: name)
            try? await Task.sleep(for: .seconds(1))
            guard isCurrent(client) else { return }
            await loadPods(nodeName: nodeName)
        } catch {
            guard isCurrent(client) else { return }
            k8sError = CivoAPIError.userMessage(error)
        }
    }

    func restartDeployment(namespace: String, name: String) async {
        guard let client = k8sClient, isCurrent(client) else { return }
        do {
            try await client.restartDeployment(namespace: namespace, name: name)
            guard isCurrent(client) else { return }
            showSuccess = true
            await loadWorkloads(client)
        } catch {
            guard isCurrent(client) else { return }
            k8sError = CivoAPIError.userMessage(error)
        }
    }

    func scaleDeployment(namespace: String, name: String, replicas: Int) async {
        guard let client = k8sClient, isCurrent(client) else { return }
        do {
            try await client.scaleDeployment(namespace: namespace, name: name, replicas: replicas)
            guard isCurrent(client) else { return }
            showSuccess = true
            await loadWorkloads(client)
        } catch {
            guard isCurrent(client) else { return }
            k8sError = CivoAPIError.userMessage(error)
        }
    }

    // MARK: - Namespace filter

    var selectedNamespace: String?

    var filteredDeployments: [K8sDeployment] {
        guard let ns = selectedNamespace, ns != "All" else { return deployments }
        return deployments.filter { $0.namespace == ns }
    }

    var filteredServices: [K8sService] {
        guard let ns = selectedNamespace, ns != "All" else { return services }
        return services.filter { $0.namespace == ns }
    }

    var filteredIngresses: [K8sIngress] {
        guard let ns = selectedNamespace, ns != "All" else { return ingresses }
        return ingresses.filter { $0.namespace == ns }
    }

    var filteredConfigMaps: [K8sConfigMap] {
        guard let ns = selectedNamespace, ns != "All" else { return configMaps }
        return configMaps.filter { $0.namespace == ns }
    }

    var filteredSecrets: [K8sSecret] {
        guard let ns = selectedNamespace, ns != "All" else { return secrets }
        return secrets.filter { $0.namespace == ns }
    }

    // MARK: - ConfigMaps & Secrets

    private func loadConfig(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let result = try await client.listConfigMaps().items
            guard isCurrent(client) else { return }
            configMaps = result
        }
        catch { Log.error("ConfigMaps: \(error.localizedDescription)") }
        do {
            let result = try await client.listSecrets().items
            guard isCurrent(client) else { return }
            secrets = result
        }
        catch { Log.error("Secrets: \(error.localizedDescription)") }
        await loadHelmReleases(client)
    }

    private func loadHelmReleases(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        do {
            let helmSecrets = try await client.listHelmSecrets().items
            guard isCurrent(client) else { return }
            var releases: [String: HelmRelease] = [:]

            for secret in helmSecrets {
                let labels = secret.metadata.labels ?? [:]
                guard let name = labels["name"],
                      let status = labels["status"],
                      let versionStr = labels["version"],
                      let revision = Int(versionStr) else { continue }

                let existing = releases[name]
                if existing == nil || revision > existing!.revision {
                    releases[name] = HelmRelease(
                        name: name,
                        namespace: secret.namespace,
                        chart: labels["chart"] ?? "",
                        version: labels["version"] ?? "",
                        appVersion: labels["appVersion"] ?? "",
                        status: status,
                        revision: revision,
                        updated: secret.metadata.creationTimestamp ?? ""
                    )
                }
            }

            helmReleases = Array(releases.values).sorted { $0.name < $1.name }
        } catch {
            Log.error("Helm releases: \(error.localizedDescription)")
        }
    }

    func getSecretData(namespace: String, name: String) async -> [String: String] {
        guard let client = k8sClient, isCurrent(client) else { return [:] }
        do {
            let secret = try await client.getSecret(namespace: namespace, name: name)
            guard isCurrent(client) else { return [:] }
            var decoded: [String: String] = [:]
            for (key, value) in secret.data ?? [:] {
                if let data = Data(base64Encoded: value),
                   let str = String(data: data, encoding: .utf8) {
                    decoded[key] = str
                } else {
                    decoded[key] = "(binary data)"
                }
            }
            return decoded
        } catch {
            Log.error("Get secret data failed: \(error.localizedDescription)")
            return [:]
        }
    }

    // MARK: - Pod Restart Alerts

    private func checkPodRestarts(_ client: KubernetesAPIClient) async {
        guard isCurrent(client) else { return }
        let id = UUID()
        podLoadID = id
        do {
            let allPods = try await client.listPods()
            guard podLoadID == id, isCurrent(client), !Task.isCancelled else { return }
            servicePods = allPods.items
            podListFailure = nil
            var newCounts: [String: Int] = [:]

            for pod in allPods.items {
                let podId = pod.id
                let totalRestarts = pod.status?.containerStatuses?.reduce(0) { $0 + ($1.restartCount ?? 0) } ?? 0
                newCounts[podId] = totalRestarts

                // Only notify after initial load (not on first connection)
                if initialLoadComplete, let previous = previousRestartCounts[podId], totalRestarts > previous {
                    let increase = totalRestarts - previous
                    notificationService.sendAlert(
                        title: "Pod Restart Detected",
                        body: "\(pod.name) in \(pod.namespace) restarted \(increase) time\(increase == 1 ? "" : "s") (total: \(totalRestarts))"
                    )
                    Log.warning("Pod \(pod.name) in \(pod.namespace) restart count increased by \(increase) to \(totalRestarts)")
                }
            }

            previousRestartCounts = newCounts
            if !initialLoadComplete { initialLoadComplete = true }
        } catch {
            guard podLoadID == id, isCurrent(client), let failure = PodReadFailure.from(error) else { return }
            servicePods = nil
            podListFailure = failure
        }
    }

    func loadPods(nodeName: String) async {
        guard let client = k8sClient, isCurrent(client) else { return }
        isLoadingK8s = true
        k8sError = nil
        defer { isLoadingK8s = false }

        do {
            let result = try await client.listPods(nodeName: nodeName).items
            guard isCurrent(client) else { return }
            nodePods = result
        } catch {
            guard isCurrent(client) else { return }
            k8sError = CivoAPIError.userMessage(error)
        }
    }

    var podBrowsingConnected: Bool { podRead != nil }

    private func resetPodBrowsing() {
        podRead = nil
        selectedPod = nil
        servicePods = nil
        services = []
        servicesExpanded = false
        expandedServiceIDs = []
        servicesLoaded = false
        podListFailure = nil
        serviceListFailure = nil
    }

    func selectPod(_ pod: K8sPod) {
        guard let cluster = selectedCluster, podBrowsingConnected else { return }
        selectedPod = PodTarget(connectionID: connectionID, clusterID: cluster.id, cluster: cluster.name, namespace: pod.metadata.namespace ?? "",
                                name: pod.metadata.name ?? "", uid: pod.metadata.uid ?? "")
    }

    func podReader(for target: PodTarget) -> PodReader? {
        guard let read = podRead, let scope = selectedClient, selectedCluster?.id == target.clusterID,
              target.connectionID == connectionID, isCurrent(scope) else { return nil }
        return PodReader(target: target, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.connectionID == target.connectionID && self.selectedCluster?.id == target.clusterID && self.isCurrent(scope)
        }, request: read)
    }

    func saveKubeconfig(_ clusterId: String) async -> String? {
        guard selectedCluster?.id == clusterId, let client = selectedClient, isCurrent(client) else { return nil }
        do {
            let config = try await CivoKubernetesService(api: client).getKubeconfig(clusterId)
            guard selectedCluster?.id == clusterId, selectedClient === client, isCurrent(client) else { return nil }
            return config
        } catch {
            if isCurrent(client) { self.error = CivoAPIError.userMessage(error) }
            return nil
        }
    }

    // MARK: - CRUD

    func createCluster(_ body: sending [String: Any]) async -> Bool {
        guard !isSaving else { return false }
        guard let client = formClient,
              let name = body["name"] as? String, let size = body["target_nodes_size"] as? String,
              let count = body["num_target_nodes"] as? Int, (1...10).contains(count),
              ["flannel", "cilium"].contains(body["cni_plugin"] as? String ?? "flannel"),
              canCreate(name: name, size: size, network: body["network_id"] as? String ?? "", version: body["kubernetes_version"] as? String ?? "") else {
            saveError = String(localized: "Choose an available node size and network for the current account and region.")
            return false
        }
        var body = body
        if (body["network_id"] as? String ?? "").isEmpty {
            body["network_id"] = availableNetworks.first(where: { $0.isDefault == true })?.id
        }
        let loadID = formLoadID
        isSaving = true; saveError = nil; defer { isSaving = false }
        do {
            try await marketplace.createCluster(body, expectedContext: MarketplaceContext(account: client.account, region: client.region))
            guard formLoadID == loadID, isCurrent(client) else {
                saveError = String(localized: "Civo accepted the creation request for the previous account or form in \(client.region). Check that account's cluster list before retrying.")
                return false
            }
            isCreating = false; showSuccess = true
            await refresh()
            return true
        } catch {
            if formLoadID == loadID, isCurrent(client) { saveError = MarketplaceFailure.message(for: error) }
            return false
        }
    }

    /// Saves the labels of one pool of the cluster in `target`; see `KubernetesNodePoolController.saveLabels`.
    func updateLabels(_ labels: [String: String], shownLabels: [String: String], ofPool poolId: String, in target: KubernetesNodePoolTarget) async -> Bool {
        isSaving = true; saveError = nil; defer { isSaving = false }
        switch await nodePools.saveLabels(labels, shownLabels: shownLabels, ofPool: poolId, in: target) {
        case .saved:
            showSuccess = true; await refresh(); return true
        case .notSaved(let problem):
            saveError = problem
            return false
        case .cancelled:
            return false
        }
    }

    func removeCluster(_ id: String) async -> Bool {
        guard selectedCluster?.id == id, let client = selectedClient, isCurrent(client) else { return false }
        isLoading = true; error = nil; defer { isLoading = false }
        do {
            try await CivoKubernetesService(api: client).removeCluster(id)
            guard selectedClient === client, isCurrent(client), selectedCluster?.id == id else {
                self.error = String(localized: "Civo accepted the cluster deletion in \(client.region) for the previous selection.")
                return false
            }
            await disconnectFromCluster()
            selectedCluster = nil
            selectedClient = nil
            await refresh()
            return true
        } catch {
            if isCurrent(client) { self.error = CivoAPIError.userMessage(error) }
            return false
        }
    }
}
