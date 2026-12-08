import SwiftUI

struct CreateRuleView: View {
    @Bindable var vm: NetworkViewModel
    let firewallId: String

    @State private var draft = FirewallRuleDraft(proto: "tcp", startPort: "", cidr: "0.0.0.0/0", direction: "ingress")
    @State private var action = "allow"

    private let protocols = FirewallRuleDraft.protocols
    private let directions = FirewallRuleDraft.directions
    private let actions = ["allow", "deny"]

    var body: some View {
        Form {
            Section("Rule Details") {
                Picker("Protocol", selection: $draft.proto) {
                    ForEach(protocols, id: \.self) { Text($0) }
                }
                TextField("Start Port", text: $draft.startPort)
                    .help("e.g. 80, 443, 6443")
                TextField("End Port (optional)", text: $draft.endPort)
                    .help("Leave empty for single port")
                TextField("CIDR", text: $draft.cidr)
                    .help("e.g. 0.0.0.0/0 for all, or 10.0.0.1/32 for single IP")
            }

            Section("Direction & Action") {
                Picker("Direction", selection: $draft.direction) {
                    ForEach(directions, id: \.self) { Text(verbatim: FirewallRuleTerms.direction($0)) }
                }
                Picker("Action", selection: $action) {
                    ForEach(actions, id: \.self) { Text(verbatim: FirewallRuleTerms.action($0)) }
                }
            }

            Section("Label") {
                TextField("Label (optional)", text: $draft.label)
            }

            if let problem = draft.problem {
                Section { Text(problem.message).foregroundStyle(.secondary) }
            }

            if let error = vm.saveError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Add Rule")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { vm.isCreatingRule = false }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    Task { await create() }
                }
                .disabled(draft.problem != nil || vm.isSaving)
            }
        }
    }

    private func create() async {
        _ = await vm.createRule(firewallId, draft: draft, action: action)
    }
}
