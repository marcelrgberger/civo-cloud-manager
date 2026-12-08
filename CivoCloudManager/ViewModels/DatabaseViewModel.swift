import Foundation

@Observable
@MainActor
final class DatabaseViewModel {
    var databases: [CivoDatabase] = []
    private(set) var databaseCompleteness = ListCompleteness()
    var isLoading = false
    var error: String?

    var selectedDatabase: CivoDatabase?
    var isCreating = false {
        didSet {
            guard oldValue != isCreating else { return }
            formGeneration &+= 1
            formAPI = nil
            isLoadingForm = false
            saveError = nil
        }
    }
    var isSaving = false
    var saveError: String?
    var showSuccess = false
    var creationNotice: String?

    var availableNetworks: [CivoNetwork] = []
    var availableFirewalls: [CivoFirewall] = []
    var availableSizes: [CivoSize] = []
    var availableVersions: [String: [CivoDatabaseVersion]] = [:]
    var isLoadingForm = false
    private var formAPI: CivoAPIClient?
    private var formGeneration = 0

    var softwareOptions: [String] { availableVersions.keys.sorted() }

    private let api: CivoAPIClient
    private let service: CivoDatabaseService

    init(api: CivoAPIClient = .shared) {
        self.api = api
        service = CivoDatabaseService(api: api)
    }

    func refresh() async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            let databaseList = try await service.listDatabases()
            databases = databaseList.items
            databaseCompleteness.update(with: databaseList)
        } catch {
            databaseCompleteness.update(after: error)
            self.error = CivoAPIError.userMessage(error)
            Log.error("Database list failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func loadFormData() async -> Bool {
        formGeneration &+= 1
        let generation = formGeneration
        let scoped = api.scoped()
        formAPI = nil
        availableNetworks = []
        availableFirewalls = []
        availableSizes = []
        availableVersions = [:]
        saveError = nil
        isLoadingForm = true
        defer { if generation == formGeneration { isLoadingForm = false } }
        do {
            async let nets = CivoNetworkService(api: scoped).listNetworks()
            async let fws = CivoFirewallService(api: scoped).listFirewalls()
            async let sizes = CivoSizeService(api: scoped).listSizes()
            async let versions = CivoDatabaseService(api: scoped).listVersions()
            let loaded = try await (nets, fws, sizes, versions)
            guard generation == formGeneration, isCurrent(scoped) else { return false }
            availableNetworks = loaded.0
            availableFirewalls = loaded.1
            availableSizes = loaded.2.filter { $0.selectable != false && $0.type?.lowercased() == "database" }
            availableVersions = loaded.3.filter { !$0.value.isEmpty }
            formAPI = scoped
            return true
        } catch {
            guard generation == formGeneration, isCurrent(scoped) else { return false }
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func creationProblem(name: String, software: String, version: String, size: String) -> String? {
        guard let formAPI, isCurrent(formAPI), !isLoadingForm else {
            return String(localized: "Load the current database options before creating a database.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Enter a database name.")
        }
        guard let versions = availableVersions.first(where: { $0.key.lowercased() == software.lowercased() })?.value,
              versions.contains(where: { $0.softwareVersion == version }) else {
            return String(localized: "Select a supported database software version.")
        }
        guard availableSizes.contains(where: { $0.name == size && $0.selectable != false }) else {
            return String(localized: "Select an available database size.")
        }
        return nil
    }

    private func isCurrent(_ scoped: CivoAPIClient) -> Bool {
        scoped.account == api.account && scoped.region == api.region
    }

    func createDatabase(_ body: sending [String: Any]) async -> Bool {
        guard !isSaving else { return false }
        if let problem = creationProblem(name: body["name"] as? String ?? "", software: body["software"] as? String ?? "", version: body["software_version"] as? String ?? "", size: body["size"] as? String ?? "") {
            saveError = problem
            return false
        }
        guard let formAPI else { return false }
        let generation = formGeneration
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            _ = try await CivoDatabaseService(api: formAPI).createDatabase(body)
            guard generation == formGeneration, isCurrent(formAPI) else {
                creationNotice = String(localized: "Database created in \(formAPI.region). Refresh the originating account and region to view it.")
                return true
            }
            isCreating = false
            showSuccess = true
            await refresh()
            return true
        } catch {
            guard generation == formGeneration, isCurrent(formAPI) else {
                creationNotice = String(localized: "The database request in \(formAPI.region) ended after the form or settings changed. Check that account and region before retrying.")
                return false
            }
            saveError = CivoAPIError.userMessage(error)
            return false
        }
    }

    func removeDatabase(_ name: String) async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            try await service.removeDatabase(name)
            await refresh()
        } catch {
            self.error = CivoAPIError.userMessage(error)
        }
    }
}
