import Foundation

final class CivoDatabaseService: Sendable {
    private let api: CivoAPIClient

    init(api: CivoAPIClient = .shared) { self.api = api }

    func listDatabases(region: String? = nil) async throws -> PaginatedList<CivoDatabase> {
        var queryItems: [URLQueryItem]? = nil
        if let region { queryItems = [URLQueryItem(name: "region", value: region)] }
        return try await api.getPaginatedList(path: "/databases", queryItems: queryItems)
    }

    func listVersions() async throws -> [String: [CivoDatabaseVersion]] {
        try await api.get(path: "/databases/versions")
    }

    func createDatabase(_ body: [String: Any]) async throws -> CivoDatabase {
        try await api.post(path: "/databases", body: body)
    }

    func removeDatabase(_ id: String) async throws {
        try await api.delete(path: "/databases/\(id)")
    }
}
