import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case instances = "Instances"
    case sshKeys = "SSH Keys"
    case clusters = "Kubernetes"
    case networks = "Networks"
    case firewalls = "Firewalls"
    case loadBalancers = "Load Balancers"
    case reservedIPs = "Reserved IPs"
    case domains = "Domains"
    case databases = "Databases"
    case volumes = "Volumes"
    case objectStores = "Object Stores"
    case credentials = "Credentials"
    case costs = "Cost Estimate"
    case apiHealth = "API Health"
    case regions = "Regions"
    case legal = "Legal"
    case support = "Support & Features"
    case about = "About"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.33percent"
        case .instances: return "desktopcomputer"
        case .sshKeys: return "key"
        case .clusters: return "helm"
        case .networks: return "point.3.connected.trianglepath.dotted"
        case .firewalls: return "shield"
        case .loadBalancers: return "arrow.triangle.branch"
        case .reservedIPs: return "network"
        case .domains: return "globe"
        case .databases: return "cylinder.split.1x2"
        case .volumes: return "cylinder"
        case .objectStores: return "tray.2"
        case .credentials: return "key.horizontal"
        case .costs: return "dollarsign.circle"
        case .apiHealth: return "waveform.path.ecg"
        case .regions: return "map"
        case .legal: return "doc.text"
        case .support: return "lifepreserver"
        case .about: return "info.circle"
        }
    }

    var iconColor: Color {
        switch self {
        case .dashboard: return .blue
        case .instances: return .green
        case .sshKeys: return .orange
        case .clusters: return .blue
        case .networks: return .green
        case .firewalls: return .red
        case .loadBalancers: return .indigo
        case .reservedIPs: return .blue
        case .domains: return .teal
        case .databases: return .purple
        case .volumes: return .orange
        case .objectStores: return .cyan
        case .credentials: return .yellow
        case .costs: return .green
        case .apiHealth: return .pink
        case .regions: return .mint
        case .legal: return .brown
        case .support: return .blue
        case .about: return .secondary
        }
    }

    var category: SidebarCategory {
        switch self {
        case .dashboard: return .overview
        case .instances, .sshKeys: return .compute
        case .clusters: return .kubernetes
        case .networks, .firewalls, .loadBalancers, .reservedIPs, .domains: return .networking
        case .databases, .volumes, .objectStores, .credentials: return .storage
        case .costs: return .account
        case .apiHealth: return .account
        case .regions: return .account
        case .legal: return .account
        case .support: return .account
        case .about: return .account
        }
    }
}

enum SidebarCategory: String, CaseIterable {
    case overview = "Overview"
    case compute = "Compute"
    case kubernetes = "Kubernetes"
    case networking = "Networking"
    case storage = "Storage & Data"
    case account = "Account"

    var sections: [SidebarSection] {
        SidebarSection.allCases.filter { $0.category == self }
    }
}

struct MainWindowView: View {
    private let store = StoreManager.shared
    @State private var selection: SidebarSection = .dashboard
    @State private var showSearch = false
    @State private var showExport = false
    @State private var dashboardVM = DashboardViewModel()
    let kubernetesVM: KubernetesViewModel
    @State private var databaseVM = DatabaseViewModel()
    @State private var networkVM = NetworkViewModel()
    @State private var volumeVM = VolumeViewModel()
    @State private var instanceVM = InstanceViewModel()
    @State private var domainVM = DomainViewModel()
    @State private var reservedIPVM = ReservedIPViewModel()
    @State private var regionVM = RegionViewModel()

    var body: some View {
        Group {
            if store.isFullAccessUnlocked {
                NavigationSplitView {
                    sidebar
                } detail: {
                    detailView
                        .contentTransition(.opacity)
                        .animation(.spring(duration: 0.3, bounce: 0.1), value: selection)
                }
                .sheet(isPresented: $showSearch) {
                    QuickSearchView(
                        isPresented: $showSearch,
                        selection: $selection,
                        instanceVM: instanceVM,
                        kubernetesVM: kubernetesVM,
                        databaseVM: databaseVM,
                        networkVM: networkVM,
                        volumeVM: volumeVM,
                        domainVM: domainVM
                    )
                }
                .sheet(isPresented: $showExport) {
                    ExportView(
                        instanceVM: instanceVM,
                        kubernetesVM: kubernetesVM,
                        databaseVM: databaseVM,
                        networkVM: networkVM,
                        volumeVM: volumeVM,
                        domainVM: domainVM
                    )
                }
                .background {
                    Button("") { showSearch = true }
                        .keyboardShortcut("k", modifiers: .command)
                        .hidden()
                    Button("") { showExport = true }
                        .keyboardShortcut("e", modifiers: [.command, .shift])
                        .hidden()
                }
                #if DEBUG
                .overlay(alignment: .bottomTrailing) {
                    if !DemoMode.isActive {
                        Text(verbatim: store.isDebugBuild ? "DEBUG BUILD" : "RELEASE (ids: \(store.purchasedProductIDs.joined(separator: ",")))")
                            .font(.caption2.monospaced())
                            .padding(4)
                            .background(.black.opacity(0.7))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .padding(8)
                    }
                }
                #endif
            } else if !store.hasLoadedPurchaseStatus {
                ProgressView()
            } else {
                PaywallView()
            }
        }
        .navigationTitle("")
        .frame(minWidth: 900, minHeight: 600)
        .demoCaptureSupport()
        .onDisappear {
            if kubernetesVM.selectedCluster != nil {
                Task { await kubernetesVM.disconnectFromCluster() }
            }
        }
        .onChange(of: selection) { oldValue, newValue in
            if oldValue == .clusters && newValue != .clusters && (kubernetesVM.isK8sConnected || kubernetesVM.podBrowsingConnected) {
                Task { await kubernetesVM.disconnectFromCluster() }
            }
        }
        .task {
            await store.refreshPurchaseStatus()
            regionVM.onRegionChanged = { [
                dashboardVM, instanceVM, kubernetesVM, databaseVM,
                networkVM, volumeVM, domainVM
            ] in
                async let d: () = dashboardVM.refresh()
                async let i: () = instanceVM.refresh()
                async let k: () = kubernetesVM.refresh()
                async let db: () = databaseVM.refresh()
                async let n: () = networkVM.refresh()
                async let v: () = volumeVM.refresh()
                async let dom: () = domainVM.refresh()
                _ = await (d, i, k, db, n, v, dom)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(SidebarCategory.allCases, id: \.self) { category in
                Section(LocalizedStringKey(category.rawValue)) {
                    ForEach(category.sections) { section in
                        Label {
                            Text(LocalizedStringKey(section.rawValue))
                        } icon: {
                            Image(systemName: section.icon)
                                .foregroundStyle(section.iconColor)
                        }
                        .accessibilityIdentifier(AccessibilityID.sidebar("\(section)"))
                        .tag(section)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        .safeAreaInset(edge: .bottom) {
            regionIndicator
        }
    }

    private var regionIndicator: some View {
        Button {
            selection = .regions
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin.circle.fill")
                    .foregroundStyle(.mint)
                    .font(.caption)
                Text(regionVM.currentRegion.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .background(.bar)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .dashboard:
            DashboardView(vm: dashboardVM, selection: $selection)
        case .instances:
            InstanceListView(vm: instanceVM)
        case .sshKeys:
            SSHKeyListView(vm: instanceVM)
        case .clusters:
            ClusterListView(vm: kubernetesVM)
        case .networks:
            NetworkListView(vm: networkVM)
        case .firewalls:
            FirewallListView(vm: networkVM)
        case .loadBalancers:
            LoadBalancerListView(vm: networkVM)
        case .reservedIPs:
            ReservedIPListView(vm: reservedIPVM)
        case .domains:
            DomainListView(vm: domainVM)
        case .databases:
            DatabaseListView(vm: databaseVM)
        case .volumes:
            VolumeListView(vm: volumeVM)
        case .objectStores:
            ObjectStoreListView(vm: volumeVM)
        case .credentials:
            CredentialListView(vm: volumeVM)
        case .apiHealth:
            APIHealthView()
        case .costs:
            CostDashboardView(
                instanceVM: instanceVM,
                kubernetesVM: kubernetesVM,
                databaseVM: databaseVM,
                volumeVM: volumeVM
            )
        case .regions:
            RegionListView(vm: regionVM)
        case .legal:
            LegalView()
        case .support:
            SupportView()
        case .about:
            AboutView()
        }
    }
}
