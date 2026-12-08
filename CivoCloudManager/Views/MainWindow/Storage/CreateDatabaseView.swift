import SwiftUI

struct CreateDatabaseView: View {
    @Bindable var vm: DatabaseViewModel
    @State private var name = ""
    @State private var software = ""
    @State private var softwareVersion = ""
    @State private var size = ""
    @State private var nodes = 1
    @State private var networkId = ""
    @State private var firewallId = ""

    @State private var contextRevision = 0

    private var creationProblem: String? {
        vm.creationProblem(name: name, software: software, version: softwareVersion, size: size)
    }

    private func selectVersion() {
        let versions = vm.availableVersions[software] ?? []
        softwareVersion = versions.first(where: { $0.isDefault == true })?.softwareVersion ?? versions.first?.softwareVersion ?? ""
    }

    var body: some View {
        Form {
            Section("Database Details") {
                TextField("Name", text: $name)
                Picker("Software", selection: $software) {
                    Text("Select software").tag("")
                    ForEach(vm.softwareOptions, id: \.self) { Text($0) }
                }
                Picker("Version", selection: $softwareVersion) {
                    Text("Select version").tag("")
                    ForEach(vm.availableVersions[software] ?? [], id: \.softwareVersion) { version in
                        Text(version.softwareVersion).tag(version.softwareVersion)
                    }
                }
                Stepper("Nodes: \(nodes)", value: $nodes, in: 1...3)
                    .help("Number of database replicas")
            }

            Section("Select Size") {
                SizePickerGrid(sizes: vm.availableSizes, selectedSize: $size, filterPrefix: "Database")
            }

            Section("Networking") {
                Picker("Network", selection: $networkId) {
                    Text("Default").tag("")
                    ForEach(vm.availableNetworks) { net in
                        Text(net.displayName).tag(net.id)
                    }
                }
                Picker("Firewall", selection: $firewallId) {
                    Text("Default").tag("")
                    ForEach(vm.availableFirewalls) { fw in
                        Text(fw.name).tag(fw.id)
                    }
                }
            }

            if let notice = vm.creationNotice {
                Section {
                    Text(notice)
                    Button("Dismiss") { vm.creationNotice = nil }
                }
            }

            if let error = vm.saveError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Create Database")
        .task(id: contextRevision) {
            software = ""
            softwareVersion = ""
            size = ""
            networkId = ""
            firewallId = ""
            if await vm.loadFormData() {
                software = vm.softwareOptions.first ?? ""
                selectVersion()
            }
        }
        .onChange(of: software) { _, _ in selectVersion() }
        .onReceive(NotificationCenter.default.publisher(for: .civoAPIKeyDidChange)) { _ in contextRevision &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .civoRegionDidChange)) { _ in contextRevision &+= 1 }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { vm.isCreating = false }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    Task {
                        var body: [String: Any] = [
                            "name": name,
                            "software": software.lowercased(),
                            "software_version": softwareVersion,
                            "nodes": nodes,
                            "size": size,
                        ]
                        if !networkId.isEmpty { body["network_id"] = networkId }
                        if !firewallId.isEmpty { body["firewall_id"] = firewallId }
                        _ = await vm.createDatabase(body)
                    }
                }
                .disabled(creationProblem != nil || vm.isSaving)
                .help(creationProblem ?? String(localized: "Create database"))
            }
        }
    }
}
