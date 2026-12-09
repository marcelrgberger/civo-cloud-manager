import Foundation

@Observable
@MainActor
final class DomainViewModel {
    var domains: [CivoDomain] = []
    var records: [CivoDomainRecord] = []
    var selectedDomainId: String?
    var isLoading = false
    var error: String?

    var isCreatingDomain = false
    var isCreatingRecord = false
    var isSaving = false
    var saveError: String?
    var showSuccess = false

    private let api: CivoAPIClient
    private let service: CivoDomainService
    private(set) var verifyingDomainId: String?

    init(api: CivoAPIClient = .shared) {
        self.api = api
        self.service = CivoDomainService(api: api)
    }

    func verifyDomain(_ domain: CivoDomain) async {
        guard verifyingDomainId == nil else { return }
        let scoped = api.scoped()
        verifyingDomainId = domain.id
        error = nil
        defer { verifyingDomainId = nil }
        do {
            let updated = try await CivoDomainService(api: scoped).verifyDomain(domain.id)
            guard api.account == scoped.account else { return }
            if updated.verified == true || (updated.verificationRecordName != nil && updated.verificationRecordValue != nil),
               let index = domains.firstIndex(where: { $0.id == updated.id }) {
                domains[index] = updated
            }
            guard updated.verified == true else {
                error = String(localized: "Ownership is not verified yet. Publish the TXT record with your current DNS provider, then try again after DNS propagation.")
                return
            }
            showSuccess = true
        } catch {
            guard api.account == scoped.account else { return }
            self.error = CivoAPIError.userMessage(error)
        }
    }


    func refresh() async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            domains = try await service.listDomains()
        } catch {
            self.error = CivoAPIError.userMessage(error)
            Log.error("Domain list failed: \(error.localizedDescription)")
        }
    }

    func loadRecords(for domain: String) async {
        isLoading = true
        error = nil
        selectedDomainId = domain
        defer { isLoading = false }

        do {
            records = try await service.listRecords(domain)
        } catch {
            self.error = CivoAPIError.userMessage(error)
        }
    }

    func createDomain(_ body: sending [String: Any]) async -> Bool {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            _ = try await service.createDomain(body)
            isCreatingDomain = false
            showSuccess = true
            await refresh()
            return true
        } catch {
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func updateDomain(_ id: String, body: sending [String: Any]) async -> Bool {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            _ = try await service.updateDomain(id, body: body)
            showSuccess = true
            await refresh()
            return true
        } catch {
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func createRecord(_ domainId: String, body: sending [String: Any]) async -> Bool {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            _ = try await service.createRecord(domainId, body: body)
            isCreatingRecord = false
            showSuccess = true
            await loadRecords(for: domainId)
            return true
        } catch {
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func updateRecord(_ domainId: String, recordId: String, body: sending [String: Any]) async -> Bool {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            _ = try await service.updateRecord(domainId, recordId: recordId, body: body)
            showSuccess = true
            await loadRecords(for: domainId)
            return true
        } catch {
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func removeRecord(_ domainId: String, recordId: String) async {
        do {
            try await service.removeRecord(domainId, recordId: recordId)
            await loadRecords(for: domainId)
        } catch {
            self.error = CivoAPIError.userMessage(error)
        }
    }

    func removeDomain(_ name: String) async {
        do {
            try await service.removeDomain(name)
            await refresh()
        } catch {
            self.error = CivoAPIError.userMessage(error)
        }
    }
}
