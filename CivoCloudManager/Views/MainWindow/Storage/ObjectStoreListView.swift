import SwiftUI

struct ObjectStoreListView: View {
    @Bindable var vm: VolumeViewModel
    @State private var deleteTarget: CivoObjectStore?
    @State private var pauseTarget: CivoObjectStore?
    @State private var resumeTarget: PausedObjectStore?
    @State private var discardTarget: PausedObjectStore?

    private var navigationKey: String {
        if vm.browsingObjectStore != nil { return "browse" }
        if vm.selectedObjectStore != nil { return "detail" }
        return "list"
    }

    /// Same condition as the browser branch in `body`.
    private var isBrowserShown: Bool {
        guard let store = vm.browsingObjectStore else { return false }
        return vm.canUseCredentials(for: store) && vm.credentialForStore(store) != nil
    }

    var body: some View {
        Group {
            if let store = vm.browsingObjectStore, vm.canUseCredentials(for: store), let cred = vm.credentialForStore(store) {
                ObjectStoreBrowserView(
                    store: store,
                    vm: vm,
                    s3Client: S3Client(
                        endpoint: store.objectstoreEndpoint ?? "objectstore.\(vm.loadContext?.region ?? "").civo.com",
                        accessKey: cred.accessKeyId ?? "",
                        secretKey: cred.secretAccessKeyId ?? "",
                        region: vm.loadContext?.region ?? ""
                    )
                ) {
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        vm.browsingObjectStore = nil
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let store = vm.selectedObjectStore {
                ObjectStoreDetailView(store: store, vm: vm) {
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        vm.selectedObjectStore = nil
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                storeList
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.1), value: navigationKey)
        .task { await vm.refresh() }
        .toolbar {
            // List only: the detail view brings its own actions.
            if !isBrowserShown && vm.selectedObjectStore == nil {
                ToolbarItem(placement: .automatic) {
                    Button { vm.isCreatingObjectStore = true } label: { Label("Add", systemImage: "plus") }
                        .help("Create new object store")
                }
            }
            // The browser has its own Refresh.
            if !isBrowserShown {
                ToolbarItem(placement: .automatic) {
                    Button { Task { await vm.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .help("Reload data from API")
                        .disabled(vm.isLoading || vm.operationGate.isBusy)
                }
            }
        }
        .overlay { SuccessOverlay(isPresented: $vm.showSuccess) }
        .sheet(isPresented: $vm.isCreatingObjectStore) {
            CreateObjectStoreView(vm: vm).frame(minWidth: 400, minHeight: 200)
        }
        .sheet(isPresented: Binding(get: { vm.isPausing || vm.isResuming }, set: { _ in })) {
            ObjectStorePauseView(
                storeName: pauseTarget?.name ?? resumeTarget?.originalName ?? "",
                mode: vm.isPausing ? .pause : .resume,
                progress: vm.pauseProgress,
                credentialName: pauseCredentialName,
                onCancel: {
                    vm.cancelPauseResume()
                    pauseTarget = nil
                    resumeTarget = nil
                }
            )
            .interactiveDismissDisabled()
        }
    }

    private var pauseCredentialName: String? {
        if let store = pauseTarget {
            return vm.credentialForStore(store)?.displayName
        }
        if let paused = resumeTarget, let credId = paused.credentialId {
            return vm.credentials.first(where: { $0.id == credId })?.displayName
        }
        return nil
    }

    private var storeList: some View {
        List {
            if vm.visibleObjectStores.isEmpty && vm.pausedStores.isEmpty && !vm.isLoading {
                EmptyStateView(icon: "tray.2", title: "No Object Stores", message: "No object stores found in your account.")
            } else {
                // Active stores
                ForEach(Array(vm.visibleObjectStores.enumerated()), id: \.element.id) { index, store in
                    Button {
                        Task { await vm.loadObjectStoreDetail(store.id) }
                    } label: {
                        ResourceListRow(
                            icon: "tray.2",
                            name: store.name,
                            subtitle: String(localized: "\(store.maxSizeDisplay) max") + " — \(store.objectstoreEndpoint ?? "")",
                            status: store.status,
                            index: index
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if vm.vaultEnabled {
                            Button {
                                pauseTarget = store
                                vm.pauseObjectStore(store)
                            } label: {
                                Label("Pause", systemImage: "pause.circle")
                            }
                            .disabled(vm.isPausing || vm.isResuming)
                            Divider()
                        }
                        Button("Delete", role: .destructive) { deleteTarget = store }
                            .disabled(vm.isPausing || vm.isResuming)
                    }
                }

                // Paused stores
                if !vm.pausedStores.isEmpty {
                    Section("Paused") {
                        ForEach(vm.pausedStores) { paused in
                            HStack(spacing: 12) {
                                Image(systemName: "pause.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.orange)

                                VStack(alignment: .leading, spacing: 2) {
                                    if paused.backupVerified == false {
                                        Text("Incomplete or unverified backup").foregroundStyle(.orange).font(.caption)
                                    }
                                    Text(paused.originalName)
                                        .fontWeight(.medium)
                                    Text("\(paused.fileCount) files, \(paused.totalSizeDisplay) — paused \(paused.pausedAtDisplay)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if paused.credentialId != nil {
                                    Button {
                                        resumeTarget = paused
                                        vm.resumeObjectStore(paused)
                                    } label: {
                                        Label("Resume", systemImage: "play.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Resume object store")
                                } else {
                                    Menu {
                                        Section("Use Existing") {
                                            ForEach(vm.credentials) { cred in
                                                Button {
                                                    resumeTarget = PausedObjectStore(
                                                        id: paused.id, originalName: paused.originalName, originalMaxSize: paused.originalMaxSize,
                                                        credentialId: cred.id, accessKeyId: cred.accessKeyId,
                                                        region: paused.region, endpoint: paused.endpoint, pausedAt: paused.pausedAt,
                                                        fileCount: paused.fileCount, totalSizeBytes: paused.totalSizeBytes, vaultPrefix: paused.vaultPrefix,
                                                        backupVerified: paused.backupVerified, inventory: paused.inventory
                                                    )
                                                    Task {
                                                        await vm.assignCredentialAndResume(paused, credentialId: cred.id, accessKeyId: cred.accessKeyId)
                                                    }
                                                } label: {
                                                    Text(cred.displayName)
                                                }
                                            }
                                        }
                                        Section {
                                            Button {
                                                resumeTarget = paused
                                                Task {
                                                    await vm.createCredentialAndResume(paused)
                                                }
                                            } label: {
                                                Label("Create New", systemImage: "plus")
                                            }
                                        }
                                    } label: {
                                        Label("Resume", systemImage: "play.circle.fill")
                                            .foregroundStyle(.orange)
                                    }
                                    .menuStyle(.borderlessButton)
                                    .help("Select credential to resume")
                                }
                            }
                            .padding(.vertical, 4)
                            .contextMenu {
                                if paused.credentialId != nil {
                                    Button {
                                        resumeTarget = paused
                                        vm.resumeObjectStore(paused)
                                    } label: {
                                        Label("Resume", systemImage: "play.circle")
                                    }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    discardTarget = paused
                                } label: {
                                    Label("Discard Backup", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                // Vault info
                if vm.vaultEnabled, let vault = vm.objectStores.first(where: { ObjectStorePauseService.isVaultName($0.name) }) {
                    Section("Vault") {
                        HStack(spacing: 12) {
                            Image(systemName: "archivebox.fill")
                                .font(.title2)
                                .foregroundStyle(.cyan)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(vault.name)
                                    .fontWeight(.medium)
                                Text(String(localized: "\(vault.maxSizeDisplay) max") + " — " + String(localized: "\(vm.pausedStores.count) paused stores"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            StatusBadge(status: vault.status ?? "ready")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .animation(.easeOut, value: vm.visibleObjectStores.map(\.id))
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                if let error = vm.error { ErrorBanner(message: error) }
                if let pauseError = vm.pauseError { ErrorBanner(message: pauseError) }
                if vm.objectStoreCompleteness.mayBeMissingItems || vm.credentialCompleteness.mayBeMissingItems { IncompleteListBanner() }

                if vm.vaultEnabled {
                    Text("Before pausing, stop all applications writing to the store. Backup verification and deletion cannot lock out external writes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                }

                // Enable vault banner
                if !vm.vaultEnabled && !vm.isLoading && !vm.visibleObjectStores.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "pause.circle")
                            .foregroundStyle(.orange)
                        Text("Enable Pause to save costs by archiving inactive stores")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Enable") {
                            Task { await vm.setupVault() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(vm.isSaving)
                    }
                    .padding(10)
                    .background(.orange.opacity(0.05))
                }
            }
        }
        .navigationTitle("Object Stores")
        .overlay { if vm.isLoading && vm.objectStores.isEmpty { ProgressView("Loading object stores...") } }
        .sheet(isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            if let target = deleteTarget {
                DeleteConfirmationSheet(resourceType: "Object Store", resourceName: target.name, onConfirm: {
                    Task { await vm.removeObjectStore(target.id) }
                    deleteTarget = nil
                }, onCancel: { deleteTarget = nil })
            }
        }
        .sheet(isPresented: Binding(get: { discardTarget != nil }, set: { if !$0 { discardTarget = nil } })) {
            if let target = discardTarget {
                DeleteConfirmationSheet(resourceType: "Paused Backup", resourceName: target.originalName, onConfirm: {
                    Task { await vm.discardPausedStore(target) }
                    discardTarget = nil
                }, onCancel: { discardTarget = nil })
            }
        }
    }
}
