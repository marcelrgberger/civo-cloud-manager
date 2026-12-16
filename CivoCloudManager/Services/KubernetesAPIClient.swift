import Foundation
import Security

/// Weak-referencing delegate proxy to avoid URLSession → KubernetesAPIClient retain cycle.
/// URLSession retains its delegate strongly; using a proxy with a weak back-reference
/// allows the client to be deallocated normally when no longer referenced.
private final class K8sSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _client: KubernetesAPIClient?

    var client: KubernetesAPIClient? {
        get { lock.withLock { _client } }
        set { lock.withLock { _client = newValue } }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if let client {
            client.handleChallenge(challenge, completionHandler: completionHandler)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

final class KubernetesAPIClient: NSObject, @unchecked Sendable {
    private let server: String
    fileprivate let identity: SecIdentity
    fileprivate let caCert: SecCertificate
    private let session: URLSession
    private let sessionDelegate: K8sSessionDelegate
    private var _invalidated = false
    private let lock = NSLock()

    /// Whether this client's session has been invalidated. Requests will throw immediately.
    var isInvalidated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _invalidated
    }

    init(credentials: KubeconfigCredentials) throws {
        self.server = credentials.server

        // Import CA cert from PEM via SecItemImport
        var caItems: CFArray?
        var caFormat = SecExternalFormat.formatPEMSequence
        var caType = SecExternalItemType.itemTypeCertificate
        let caStatus = SecItemImport(credentials.caCertPEM as CFData, nil, &caFormat, &caType, [], nil, nil, &caItems)
        guard caStatus == errSecSuccess, let caCerts = caItems as? [SecCertificate], let ca = caCerts.first else {
            throw K8sAPIError.invalidCertificate("CA import failed: \(caStatus)")
        }
        self.caCert = ca

        // Create identity from PEM cert + key using Security.framework only
        self.identity = try Self.createIdentity(certPEM: credentials.clientCertPEM, keyPEM: credentials.clientKeyPEM)

        // Use a delegate proxy with weak back-reference to avoid retain cycle
        let delegate = K8sSessionDelegate()
        self.sessionDelegate = delegate
        self.session = URLSession(configuration: Self.sessionConfiguration(), delegate: delegate, delegateQueue: nil)

        super.init()
        delegate.client = self
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let config = DemoNetwork.configuration(.ephemeral)
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return config
    }

    /// Invalidates the URLSession, cancelling all in-flight requests.
    func invalidate() {
        lock.lock()
        _invalidated = true
        lock.unlock()
        sessionDelegate.client = nil
        session.invalidateAndCancel()
    }

    deinit {
        lock.lock()
        _invalidated = true
        lock.unlock()
        sessionDelegate.client = nil
        session.invalidateAndCancel()
    }

    // MARK: - Auth Challenge (called by delegate proxy)

    fileprivate func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod

        if method == NSURLAuthenticationMethodServerTrust {
            Self.handleServerTrust(challenge.protectionSpace.serverTrust, host: challenge.protectionSpace.host,
                                   caCertificate: caCert, completionHandler: completionHandler)
            return
        }

        if method == NSURLAuthenticationMethodClientCertificate {
            completionHandler(.useCredential, URLCredential(
                identity: identity,
                certificates: nil,
                persistence: .forSession
            ))
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    static func validateServerTrust(_ trust: SecTrust, host: String, caCertificate: SecCertificate) -> Bool {
        guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [caCertificate] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
        var error: CFError?
        let valid = SecTrustEvaluateWithError(trust, &error)
        if !valid { Log.error("Kubernetes TLS validation failed for \(host): \(String(describing: error))") }
        return valid
    }

    static func handleServerTrust(
        _ trust: SecTrust?, host: String, caCertificate: SecCertificate,
        completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let trust, validateServerTrust(trust, host: host, caCertificate: caCertificate) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    // MARK: - K8s API

    /// URL-encodes a path segment (namespace, pod name, etc.) for safe inclusion in K8s API paths.
    private func e(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? segment
    }

    func listNodes() async throws -> K8sNodeList { try await get("/api/v1/nodes") }
    func getNode(_ name: String) async throws -> K8sNode { try await get("/api/v1/nodes/\(e(name))") }
    func listPods(nodeName: String? = nil) async throws -> K8sPodList {
        if let nodeName, !nodeName.isEmpty {
            return try await get("/api/v1/pods?fieldSelector=spec.nodeName=\(e(nodeName))")
        }
        return try await get("/api/v1/pods")
    }
    func readPodResource(_ path: String, kind: PodReadKind) async throws -> Data {
        guard kind == .log else { return try await execute(path, cachePolicy: .reloadIgnoringLocalCacheData) }
        guard !isInvalidated else { throw URLError(.cancelled) }
        guard let url = URL(string: "\(server)\(path)") else { throw URLError(.badURL) }
        return try await Self.readPodLog(at: url, using: session)
    }

    static func readPodLog(at url: URL, using session: URLSession) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        // Kubernetes negotiates a serializer before returning the plain-text log stream.
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        let task = bytes.task
        defer { task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else { throw K8sAPIError.httpError(http.statusCode, "") }
        return try await withTaskCancellationHandler {
            var tail = PodLogTail()
            for try await byte in bytes { tail.append(byte) }
            return tail.data
        } onCancel: { task.cancel() }
    }
    func deletePod(namespace: String, pod: String) async throws {
        _ = try await execute("/api/v1/namespaces/\(e(namespace))/pods/\(e(pod))", method: "DELETE")
    }
    func scaleDeployment(namespace: String, name: String, replicas: Int) async throws {
        let body = "{\"spec\":{\"replicas\":\(replicas)}}"
        _ = try await execute("/apis/apps/v1/namespaces/\(e(namespace))/deployments/\(e(name))/scale", method: "PATCH", body: body, contentType: "application/merge-patch+json")
    }
    func getNodeMetrics() async throws -> K8sNodeMetricsList { try await get("/apis/metrics.k8s.io/v1beta1/nodes") }
    func getPodMetrics(nodeName: String) async throws -> K8sPodMetricsList {
        async let pods = listPods(nodeName: nodeName)
        let metrics: K8sPodMetricsList = try await get("/apis/metrics.k8s.io/v1beta1/pods")
        return try await metrics.filtered(to: pods)
    }
    func listEvents(limit: Int = 50) async throws -> K8sEventList { try await get("/api/v1/events?limit=\(limit)") }
    func listDeployments() async throws -> K8sDeploymentList { try await get("/apis/apps/v1/deployments") }
    func listDaemonSets() async throws -> K8sDaemonSetList { try await get("/apis/apps/v1/daemonsets") }
    func listStatefulSets() async throws -> K8sStatefulSetList { try await get("/apis/apps/v1/statefulsets") }
    func listCronJobs() async throws -> K8sCronJobList { try await get("/apis/batch/v1/cronjobs") }
    func listServices() async throws -> K8sServiceList { try await get("/api/v1/services") }
    func listIngresses() async throws -> K8sIngressList { try await get("/apis/networking.k8s.io/v1/ingresses") }
    func listNamespaces() async throws -> K8sNamespaceList { try await get("/api/v1/namespaces") }
    func listPVCs() async throws -> K8sPVCList { try await get("/api/v1/persistentvolumeclaims") }
    func listPVs() async throws -> K8sPVList { try await get("/api/v1/persistentvolumes") }
    func getNodeMetric(_ name: String) async throws -> K8sNodeMetrics { try await get("/apis/metrics.k8s.io/v1beta1/nodes/\(e(name))") }
    func listConfigMaps(namespace: String? = nil) async throws -> K8sConfigMapList {
        if let ns = namespace {
            return try await get("/api/v1/namespaces/\(e(ns))/configmaps")
        }
        return try await get("/api/v1/configmaps")
    }
    func listSecrets(namespace: String? = nil) async throws -> K8sSecretList {
        if let ns = namespace {
            return try await get("/api/v1/namespaces/\(e(ns))/secrets")
        }
        return try await get("/api/v1/secrets")
    }
    func getSecret(namespace: String, name: String) async throws -> K8sSecret {
        try await get("/api/v1/namespaces/\(e(namespace))/secrets/\(e(name))")
    }

    func listHelmSecrets() async throws -> K8sSecretList {
        try await get("/api/v1/secrets?labelSelector=owner%3Dhelm")
    }

    /// Triggers a rollout restart by patching the deployment with a restart annotation (equivalent to `kubectl rollout restart`).
    func restartDeployment(namespace: String, name: String) async throws {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let body = """
        {"spec":{"template":{"metadata":{"annotations":{"kubectl.kubernetes.io/restartedAt":"\(timestamp)"}}}}}
        """
        _ = try await execute("/apis/apps/v1/namespaces/\(e(namespace))/deployments/\(e(name))", method: "PATCH", body: body, contentType: "application/strategic-merge-patch+json")
    }

    // MARK: - Exec (command execution in pod via SPDY/WebSocket)

    /// Runs a command in an ephemeral job, collects output via pod logs, then cleans up.
    /// This works without WebSocket/SPDY support.
    func runCommandInPod(namespace: String, image: String = "alpine:latest", command: [String]) async throws -> String {
        try await K8sCommandJob(execute: { [self] path, method, body in
            try await execute(path, method: method, body: body)
        }).run(namespace: namespace, image: image, command: command)
    }

    // MARK: - HTTP

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let data = try await execute(path)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func execute(_ path: String, method: String = "GET", body: String? = nil, contentType: String = "application/json",
                         cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) async throws -> Data {
        guard !isInvalidated else {
            throw URLError(.cancelled)
        }
        guard let url = URL(string: "\(server)\(path)") else {
            throw K8sAPIError.httpError(0, "Invalid URL")
        }
        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        if let body { request.httpBody = body.data(using: .utf8) }

        guard !isInvalidated else {
            throw URLError(.cancelled)
        }
        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown"
            throw K8sAPIError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, msg)
        }
        return data
    }

    // MARK: - Identity via Security.framework (no openssl dependency)

    private static func createIdentity(certPEM: Data, keyPEM: Data) throws -> SecIdentity {
        // Import client certificate from PEM
        var certItems: CFArray?
        var certFormat = SecExternalFormat.formatPEMSequence
        var certType = SecExternalItemType.itemTypeCertificate
        let certStatus = SecItemImport(certPEM as CFData, nil, &certFormat, &certType, [], nil, nil, &certItems)
        guard certStatus == errSecSuccess,
              let certs = certItems as? [SecCertificate],
              let cert = certs.first else {
            throw K8sAPIError.invalidCertificate("Client certificate import failed: \(certStatus)")
        }

        // Import private key from PEM (use formatUnknown to handle RSA, EC, and PKCS#8 keys)
        var keyItems: CFArray?
        var keyFormat = SecExternalFormat.formatUnknown
        var keyType = SecExternalItemType.itemTypePrivateKey
        let keyParams = SecItemImportExportKeyParameters()
        var keyParamsMutable = keyParams
        var keyStatus = SecItemImport(keyPEM as CFData, nil, &keyFormat, &keyType, [], &keyParamsMutable, nil, &keyItems)

        // Fallback: try with .pem file extension hint if auto-detect fails
        if keyStatus != errSecSuccess {
            keyFormat = SecExternalFormat.formatUnknown
            keyType = SecExternalItemType.itemTypePrivateKey
            keyItems = nil
            let pemHint = "key.pem" as CFString
            keyStatus = SecItemImport(keyPEM as CFData, pemHint, &keyFormat, &keyType, [], &keyParamsMutable, nil, &keyItems)
        }

        guard keyStatus == errSecSuccess,
              let keys = keyItems as? [SecKey],
              let privateKey = keys.first else {
            throw K8sAPIError.invalidCertificate("Private key import failed: \(keyStatus)")
        }

        // Create identity directly from certificate + private key (macOS only)
        guard let identity = SecIdentityCreate(nil, cert, privateKey) else {
            throw K8sAPIError.invalidCertificate("Failed to create identity from certificate and key")
        }

        return identity
    }
}

// MARK: - Errors

enum K8sAPIError: LocalizedError {
    case commandFailed
    case commandTimedOut
    case commandOutputMissing
    case commandCleanupFailed(String, String)
    case invalidCertificate(String)
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .commandFailed: return String(localized: "The Kubernetes command failed.")
        case .commandTimedOut: return String(localized: "The Kubernetes command timed out.")
        case .commandOutputMissing: return String(localized: "The completed command's pod could not be found.")
        case .commandCleanupFailed(let job, let detail): return String(localized: "Could not remove temporary job '\(job)': \(detail)")
        case .invalidCertificate(let detail): return String(localized: "Certificate error: \(detail)")
        case .httpError(let code, let msg): return String(localized: "K8s API error (\(code)): \(msg)")
        }
    }
}

struct K8sCommandJob: Sendable {
    let execute: @Sendable (String, String, String?) async throws -> Data
    var wait: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }

    func run(namespace: String, image: String, command: [String]) async throws -> String {
        let jobName = "civo-exec-\(UUID().uuidString.lowercased())"
        let ns = namespace.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? namespace
        let collection = "/apis/batch/v1/namespaces/\(ns)/jobs"
        let path = "\(collection)/\(jobName)"
        let body: [String: Any] = [
            "apiVersion": "batch/v1", "kind": "Job",
            "metadata": ["name": jobName, "namespace": namespace],
            "spec": ["backoffLimit": 0, "activeDeadlineSeconds": 60, "ttlSecondsAfterFinished": 120,
                     "template": ["spec": ["restartPolicy": "Never",
                                           "containers": [["name": "exec", "image": image, "command": command]]]]]
        ]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        _ = try await execute(collection, "POST", encoded)
        let result: Result<String, Error>
        do { result = .success(try await output(path: path, namespace: ns, jobName: jobName)) }
        catch { result = .failure(error) }

        // The parent task may be cancelled; cleanup must still get its own request lifetime.
        do {
            try await Task.detached { [execute] in
                do { _ = try await execute("\(path)?propagationPolicy=Background", "DELETE", nil) }
                catch K8sAPIError.httpError(404, _) { /* Already removed by the job controller. */ }
            }.value
        } catch {
            throw K8sAPIError.commandCleanupFailed(jobName, error.localizedDescription)
        }
        return try result.get()
    }

    private func output(path: String, namespace: String, jobName: String) async throws -> String {
        for _ in 0..<30 {
            try await wait()
            try Task.checkCancellation()
            let response = try JSONDecoder().decode(JobStatus.self, from: await execute(path, "GET", nil))
            if response.status?.failed ?? 0 > 0 { throw K8sAPIError.commandFailed }
            if response.status?.succeeded ?? 0 > 0 {
                let pods = try JSONDecoder().decode(K8sPodList.self, from: await execute("/api/v1/namespaces/\(namespace)/pods?labelSelector=job-name%3D\(jobName)", "GET", nil))
                guard let name = pods.items.first?.metadata.name else { throw K8sAPIError.commandOutputMissing }
                let data = try await execute("/api/v1/namespaces/\(namespace)/pods/\(name)/log", "GET", nil)
                return String(decoding: data, as: UTF8.self)
            }
        }
        throw K8sAPIError.commandTimedOut
    }

    private struct JobStatus: Decodable {
        let status: Counts?
        struct Counts: Decodable { let succeeded: Int?; let failed: Int? }
    }
}
