import Foundation

struct PodTarget: Hashable, Codable {
    let connectionID: UUID
    let clusterID: String
    let cluster: String
    let namespace: String
    let name: String
    let uid: String
}

struct PodLogOptions: Codable, Hashable {
    static let byteLimit = 256 * 1024

    var container: String
    var tailLines = 100
    var timestamps = false
    var previous = false
}

enum PodReadFailure: Error, Equatable {
    case disconnected, gone, forbidden, previousUnavailable, logNotFound, invalidResponse
    case http(Int)
    case network(String)

    var message: String {
        switch self {
        case .disconnected: String(localized: "Cluster disconnected")
        case .gone: String(localized: "This Pod no longer exists.")
        case .forbidden: String(localized: "Permission denied by Kubernetes.")
        case .previousUnavailable: String(localized: "Previous container logs are unavailable.")
        case .logNotFound: String(localized: "Container logs were not found.")
        case .invalidResponse: String(localized: "Could not read the Kubernetes response.")
        case .http(let code): String(localized: "Kubernetes request failed (HTTP \(code)).")
        case .network(let message): message
        }
    }

    static func from(_ error: Error) -> Self? {
        if CivoAPIError.isCancelled(error) { return nil }
        if let failure = error as? Self { return failure }
        if case K8sAPIError.httpError(let code, _) = error {
            return code == 403 ? .forbidden : .http(code)
        }
        if let urlError = error as? URLError { return .network(urlError.localizedDescription) }
        return .invalidResponse
    }
}

enum PodReadKind {
    case metadata, log
}

@MainActor
struct PodReader {
    let target: PodTarget
    let isCurrent: () -> Bool
    let request: (_ path: String, _ kind: PodReadKind) async throws -> Data

    private var collection: String {
        "/api/v1/namespaces/\(Self.segment(target.namespace))"
    }
    private var podPath: String { "\(collection)/pods/\(Self.segment(target.name))" }

    private static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }

    private func checkContext() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw PodReadFailure.disconnected }
    }

    private func read(_ path: String, kind: PodReadKind = .metadata) async throws -> Data {
        try checkContext()
        do {
            let data = try await request(path, kind)
            try checkContext()
            return data
        } catch {
            try checkContext()
            throw error
        }
    }

    func pod() async throws -> K8sPod {
        guard !target.name.isEmpty, !target.namespace.isEmpty, !target.uid.isEmpty else { throw PodReadFailure.invalidResponse }
        do {
            let pod = try JSONDecoder().decode(K8sPod.self, from: await read(podPath))
            guard pod.metadata.namespace == target.namespace, pod.metadata.name == target.name,
                  pod.metadata.uid == target.uid else { throw PodReadFailure.gone }
            return pod
        } catch K8sAPIError.httpError(404, _) { throw PodReadFailure.gone }
    }

    func events() async throws -> [K8sEvent] {
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "fieldSelector", value: "involvedObject.kind=Pod,involvedObject.uid=\(target.uid)")]
        let data = try await read("\(collection)/events?\(query.percentEncodedQuery ?? "")")
        return try JSONDecoder().decode(K8sEventList.self, from: data).items.filter {
            $0.involvedObject?.uid == target.uid && $0.involvedObject?.kind == "Pod"
                && $0.metadata.namespace == target.namespace
        }
    }

    func logs(_ options: PodLogOptions) async throws -> (snapshot: PodLogSnapshot, pod: K8sPod) {
        // pods/log addresses a name. Verify the UID on both sides of the read so recreation cannot leak another Pod's log.
        _ = try await pod()
        var query = URLComponents()
        query.queryItems = [
            URLQueryItem(name: "container", value: options.container),
            URLQueryItem(name: "tailLines", value: String(options.tailLines)),
            URLQueryItem(name: "timestamps", value: String(options.timestamps)),
            URLQueryItem(name: "previous", value: String(options.previous))
        ]
        let data: Data
        do {
            data = try await read("\(podPath)/log?\(query.percentEncodedQuery ?? "")", kind: .log)
        } catch K8sAPIError.httpError(404, _) {
            _ = try await pod()
            throw options.previous ? PodReadFailure.previousUnavailable : .logNotFound
        } catch K8sAPIError.httpError(400, _) where options.previous {
            throw PodReadFailure.previousUnavailable
        }
        let verifiedPod = try await pod()
        return (PodLogSnapshot(data: data), verifiedPod)
    }
}

@Observable @MainActor
final class PodLogBuffer {
    private(set) var options: PodLogOptions?
    private(set) var snapshot: PodLogSnapshot?
    private(set) var latestPod: K8sPod?
    var text: String? { snapshot?.text }
    private(set) var failure: PodReadFailure?
    private var generation = UUID()

    func clear() {
        generation = UUID()
        options = nil
        latestPod = nil
        snapshot = nil
        failure = nil
    }

    func refresh(_ options: PodLogOptions, using reader: PodReader) async {
        guard !Task.isCancelled else { return }
        if self.options != options {
            snapshot = nil
            failure = nil
        }
        self.options = options
        let id = UUID()
        generation = id
        do {
            let result = try await reader.logs(options)
            guard generation == id, !Task.isCancelled else { return }
            guard reader.isCurrent() else { throw PodReadFailure.disconnected }
            snapshot = result.snapshot
            latestPod = result.pod
            failure = nil
        } catch {
            guard generation == id, !Task.isCancelled, let issue = PodReadFailure.from(error) else { return }
            snapshot = nil
            failure = reader.isCurrent() ? issue : .disconnected
        }
    }
}
