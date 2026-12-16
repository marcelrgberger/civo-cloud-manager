import SwiftUI
import AppKit

struct ClusterListView: View {
    @Bindable var vm: KubernetesViewModel

    var body: some View {
        ZStack {
            if let pod = vm.selectedPod {
                K8sPodDetailView(target: pod, vm: vm)
                    .id(pod)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if isPodListShown {
                K8sPodListView(nodeName: vm.selectedNode!.name, vm: vm) {
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        vm.nodePods = []
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let node = vm.selectedNode {
                K8sNodeDetailView(node: node, vm: vm) {
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        vm.selectedNode = nil
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let cluster = vm.selectedCluster {
                ClusterDetailView(cluster: cluster, vm: vm) {
                    Task { await vm.disconnectFromCluster() }
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        vm.selectedCluster = nil
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                clusterList
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.1), value: navigationKey)
        .task { await vm.refresh() }
        .toolbar {
            if vm.selectedCluster != nil && vm.selectedNode == nil && vm.selectedPod == nil {
                ToolbarItem(placement: .automatic) {
                    Button {
                        Task { await saveKubeconfig() }
                    } label: {
                        Label("Save Kubeconfig", systemImage: "arrow.down.doc")
                    }
                    .help("Export kubeconfig as YAML file")
                }
            }
            // List only: the detail views bring their own actions.
            if vm.selectedCluster == nil && vm.selectedNode == nil && vm.selectedPod == nil {
                ToolbarItem(placement: .automatic) {
                    Button { vm.isCreating = true } label: { Label("Add", systemImage: "plus") }
                        .help("Create new cluster")
                }
            }
            // The pod list and the pod detail have their own Refresh.
            if vm.selectedPod == nil && !isPodListShown {
                ToolbarItem(placement: .automatic) {
                    Button { Task { await vm.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .help("Reload data from API")
                        .disabled(vm.isLoading)
                }
            }
        }
        .overlay { SuccessOverlay(isPresented: $vm.showSuccess) }
        .sheet(isPresented: $vm.isCreating) {
            CreateClusterView(vm: vm).frame(minWidth: 500, minHeight: 400)
        }
    }

    private var isPodListShown: Bool {
        vm.selectedNode != nil && !vm.nodePods.isEmpty
    }

    private var navigationKey: String {
        if vm.selectedPod != nil { return "podDetail" }
        if !vm.nodePods.isEmpty { return "podList" }
        if vm.selectedNode != nil { return "nodeDetail" }
        if vm.selectedCluster != nil { return "clusterDetail" }
        return "list"
    }

    private var clusterList: some View {
        List {
            if vm.clusters.isEmpty && !vm.isLoading {
                EmptyStateView(icon: "helm", title: "No Clusters", message: "No Kubernetes clusters found in your account.")
            } else {
                ForEach(Array(vm.clusters.enumerated()), id: \.element.id) { index, cluster in
                    Button {
                        Task { await vm.loadClusterDetail(cluster.id) }
                    } label: {
                        ResourceListRow(
                            icon: "helm",
                            name: cluster.name,
                            subtitle: "\(cluster.clusterType ?? "k3s") — " + String(localized: "\(cluster.numTargetNodes ?? 0) nodes"),
                            status: cluster.status,
                            statusLabel: CivoInstance.statusLabel(for: cluster.status),
                            index: index
                        )
                    }
                    .accessibilityIdentifier(AccessibilityID.clusterRow(cluster.name))
                    .buttonStyle(.plain)
                }
            }
        }
        .animation(.easeOut, value: vm.clusters.map(\.id))
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                if let error = vm.error { ErrorBanner(message: error) }
                if vm.clusterCompleteness.mayBeMissingItems { IncompleteListBanner() }
            }
        }
        .navigationTitle("Kubernetes Clusters")
        .overlay {
            if vm.isLoading && vm.clusters.isEmpty { ProgressView("Loading clusters...") }
        }
    }

    private func saveKubeconfig() async {
        guard let cluster = vm.selectedCluster else { return }
        guard let yaml = await vm.saveKubeconfig(cluster.id) else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(cluster.name)-kubeconfig.yaml"
        panel.allowedContentTypes = [.text, .data]
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try yaml.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                vm.error = error.localizedDescription
            }
        }
    }
}
