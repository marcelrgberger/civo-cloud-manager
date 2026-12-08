import SwiftUI

struct CreateDNSRecordView: View {
    @Bindable var vm: DomainViewModel
    @Environment(\.dismiss) private var dismiss
    let domainId: String
    var editingRecord: CivoDomainRecord?

    @State private var draft = DNSRecordDraft()

    var body: some View {
        Form {
            Section("Record Details") {
                Picker("Type", selection: $draft.recordType) {
                    ForEach(DNSRecordDraft.supportedTypes, id: \.self) { Text($0) }
                }
                TextField("Name", text: $draft.name)
                    .help("e.g. www, mail, @")
                TextField("Value", text: $draft.value)
                TextField("TTL", text: $draft.ttl)
                if draft.usesPriority {
                    TextField("Priority", text: $draft.priority)
                }
            }

            if let message = draft.validationError {
                Section { Text(message).foregroundStyle(.secondary) }
            }

            if let error = vm.saveError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(editingRecord != nil ? "Edit Record" : "Create Record")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(editingRecord != nil ? "Save" : "Create") {
                    Task { await save() }
                }
                .disabled(draft.validationError != nil || vm.isSaving)
            }
        }
        .onAppear {
            vm.saveError = nil
            if let r = editingRecord {
                draft.recordType = r.type?.uppercased() ?? "A"
                draft.name = r.name ?? ""
                draft.value = r.value ?? ""
                draft.ttl = r.ttl.map(String.init) ?? "600"
                draft.priority = r.priority.map(String.init) ?? ""
            }
        }
    }

    private func save() async {
        do {
            let body = try draft.requestBody()
            let saved: Bool
            if let record = editingRecord {
                saved = await vm.updateRecord(domainId, recordId: record.id, body: body)
            } else {
                saved = await vm.createRecord(domainId, body: body)
            }
            if saved { dismiss() }
        } catch {
            vm.saveError = CivoAPIError.userMessage(error)
        }
    }
}
