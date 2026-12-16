import Foundation
import Testing
@testable import CivoCloudManager

@Suite("Service Pod browsing")
@MainActor
struct ServicePodTests {
    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func matchesAllLabelsInNamespaceAcrossRefreshes() throws {
        let pods: K8sPodList = try decode(#"""
        {"items":[
          {"metadata":{"namespace":"dev","name":"api","labels":{"app":"web","tier":"edge"}}},
          {"metadata":{"namespace":"prod","name":"api","labels":{"app":"web","tier":"edge"}}},
          {"metadata":{"namespace":"dev","name":"worker","labels":{"app":"web"}}}
        ]}
        """#)
        func service(_ spec: String, ns: String = "dev", name: String = "svc") throws -> K8sService {
            try decode(#"{"metadata":{"namespace":"\#(ns)","name":"\#(name)"},"spec":\#(spec)}"#)
        }
        let edge = try service(#"{"selector":{"app":"web","tier":"edge"}}"#)
        let web = try service(#"{"selector":{"app":"web"}}"#, name: "all-web")
        #expect(edge.matchingPods(in: pods.items).map(\.name) == ["api"])
        #expect(web.matchingPods(in: pods.items.reversed()).map(\.name) == ["api", "worker"])
        #expect(pods.items[0].id != pods.items[1].id)
        #expect(try edge.id == service(#"{"selector":{"tier":"edge"}}"#).id)
        #expect(edge.id != web.id)
        #expect(try edge.id != service("{}", ns: "prod").id)
        for spec in ["{}", #"{"selector":{}}"#, #"{"type":"ExternalName","selector":{"app":"web"}}"#] {
            #expect(try service(spec).matchingPods(in: pods.items).isEmpty)
        }
    }

    private let fixture = Data(#"""
    {"metadata":{"namespace":"dev","name":"api","uid":"original"},
     "spec":{"containers":[{"name":"web"},{"name":"proxy"}],"initContainers":[{"name":"init"}]},
     "status":{"containerStatuses":[{"name":"web","ready":true,"restartCount":2,"lastState":{"terminated":{"exitCode":1}}}],"initContainerStatuses":[{"name":"init","restartCount":0,"state":{"terminated":{"exitCode":0}}}]}}
    """#.utf8)
    private var target: PodTarget {
        PodTarget(connectionID: UUID(), clusterID: "test-id", cluster: "cluster", namespace: "dev", name: "api", uid: "original")
    }

    @Test func negotiatedLogStreamKeepsOnlyTheNewestBytes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PodLogEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "https://cluster.invalid/api/v1/namespaces/dev/pods/api/log"))
        let data = try await KubernetesAPIClient.readPodLog(at: url, using: session)
        #expect(data.count == PodLogOptions.byteLimit + 1)
        let snapshot = PodLogSnapshot(data: data)
        #expect(snapshot.truncated && snapshot.text == "newest\n")
    }

    @Test(arguments: [false, true])
    func containerAndPreviousReachOnlyTheirBoundedLogRequest(previous: Bool) async throws {
        let target = target
        var paths: [String] = []
        let reader = PodReader(target: target, isCurrent: { true }) { path, kind in
            paths.append(path)
            if path.contains("/log?") {
                #expect(kind == .log)
                return Data("log output".utf8)
            }
            #expect(kind == .metadata)
            if path.contains("/events?") {
                return Data(#"""
                {"items":[
                  {"metadata":{"namespace":"dev"},"reason":"Started","involvedObject":{"kind":"Pod","uid":"original"}},
                  {"metadata":{"namespace":"dev"},"reason":"Wrong UID","involvedObject":{"kind":"Pod","uid":"other"}},
                  {"metadata":{"namespace":"prod"},"reason":"Wrong namespace","involvedObject":{"kind":"Pod","uid":"original"}}]}
                """#.utf8)
            }
            return self.fixture
        }
        let pod = try await reader.pod()
        #expect(pod.logContainers.map(\.name) == ["web", "proxy", "init"])
        #expect(pod.logContainers.map(\.offersPrevious) == [true, false, false])
        let options = PodLogOptions(container: previous ? "web" : "proxy", tailLines: 500, timestamps: !previous, previous: previous)
        #expect(try await reader.logs(options).snapshot.text == "log output")
        let path = try #require(paths.first { $0.contains("/log?") })
        let url = try #require(URLComponents(string: path))
        #expect(url.path == "/api/v1/namespaces/dev/pods/api/log")
        let items = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["container"] == options.container && items["previous"] == String(previous))
        #expect(items["tailLines"] == "500" && items["timestamps"] == String(options.timestamps))
        #expect(items["limitBytes"] == nil && items["follow"] != "true")
        #expect(try await reader.events().compactMap(\.reason) == ["Started"])
        let eventURL = try #require(URLComponents(string: paths.last ?? ""))
        #expect(eventURL.path == "/api/v1/namespaces/dev/events")
        #expect(eventURL.queryItems?.first(where: { $0.name == "fieldSelector" })?.value?.contains("involvedObject.uid=original") == true)
    }

    @Test func aRestartDuringPollingMakesPreviousLogsAvailable() async {
        var restarted = false
        let reader = PodReader(target: target, isCurrent: { true }) { path, _ in
            if path.contains("/log?") { return Data("log".utf8) }
            if restarted { return self.fixture }
            return Data(#"{"metadata":{"namespace":"dev","name":"api","uid":"original"},"spec":{"containers":[{"name":"web"}]}}"#.utf8)
        }
        let buffer = PodLogBuffer()
        await buffer.refresh(PodLogOptions(container: "web"), using: reader)
        #expect(buffer.latestPod?.logContainers.first?.offersPrevious == false)
        restarted = true
        await buffer.refresh(PodLogOptions(container: "web"), using: reader)
        #expect(buffer.latestPod?.logContainers.first?.offersPrevious == true)
    }

    @Test func truncationRetainsNewestCompleteLinesAndValidUTF8() {
        func snapshot(_ text: String, limit: Int) -> PodLogSnapshot {
            var tail = PodLogTail(byteLimit: limit)
            for byte in text.utf8 { tail.append(byte) }
            #expect(tail.data.count <= limit + 1)
            return PodLogSnapshot(data: tail.data, byteLimit: limit)
        }
        let bounded = snapshot("oversized-previous-line\nfresh\nnewest\n", limit: 15)
        #expect(bounded.truncated && bounded.text == "fresh\nnewest\n")
        #expect(snapshot("abc\nfresh\n", limit: 6).text == "fresh\n")
        #expect(snapshot("éééé", limit: 3).text == "é")
        #expect(!snapshot("short", limit: 5).truncated)
    }

    @Test func replacementDuringLogReadIsDiscarded() async throws {
        var replaced = false
        let reader = PodReader(target: target, isCurrent: { true }) { path, _ in
            if path.contains("/log?") {
                replaced = true
                return Data("wrong pod".utf8)
            }
            return replaced ? Data(#"{"metadata":{"namespace":"dev","name":"api","uid":"replacement"}}"#.utf8) : self.fixture
        }
        let buffer = PodLogBuffer()
        await buffer.refresh(PodLogOptions(container: "web"), using: reader)
        #expect(buffer.text == nil && buffer.failure == .gone)
    }

    @Test(arguments: ["empty", "previous", "forbidden", "missing-log", "deleted", "network", "cancelled"])
    func distinguishesReadOutcomes(_ outcome: String) async {
        let reader = PodReader(target: target, isCurrent: { true }) { path, _ in
            if outcome == "deleted" { throw K8sAPIError.httpError(404, "") }
            guard path.contains("/log?") else { return self.fixture }
            switch outcome {
            case "empty": return Data()
            case "previous": throw K8sAPIError.httpError(400, "")
            case "forbidden": throw K8sAPIError.httpError(403, "")
            case "missing-log": throw K8sAPIError.httpError(404, "")
            case "cancelled": throw URLError(.cancelled)
            default: throw URLError(.networkConnectionLost)
            }
        }
        let buffer = PodLogBuffer()
        await buffer.refresh(PodLogOptions(container: "web", previous: outcome == "previous"), using: reader)
        let expected: PodReadFailure?
        switch outcome {
        case "previous": expected = .previousUnavailable
        case "forbidden": expected = .forbidden
        case "missing-log": expected = .logNotFound
        case "deleted": expected = .gone
        case "network": expected = .network(URLError(.networkConnectionLost).localizedDescription)
        default: expected = nil
        }
        #expect(buffer.failure == expected)
        #expect(buffer.text == (outcome == "empty" ? "" : nil))
    }

    @Test func cancelledPollCannotClearANewerSnapshot() async {
        let gate = LogResponseGate()
        let reader = PodReader(target: target, isCurrent: { true }) { path, _ in
            path.contains("/log?") ? Data("new container".utf8) : self.fixture
        }
        let buffer = PodLogBuffer()
        let cancelled = Task {
            _ = await gate.wait()
            await buffer.refresh(PodLogOptions(container: "proxy"), using: reader)
        }
        await gate.started()
        cancelled.cancel()
        await buffer.refresh(PodLogOptions(container: "web"), using: reader)
        gate.finish()
        await cancelled.value
        #expect(buffer.text == "new container" && buffer.options?.container == "web")
    }

    @Test(arguments: ["change", "close", "disconnect"])
    func lateCompletionCannotOverwriteAnotherSelectionOrWindow(_ action: String) async throws {
        let gate = LogResponseGate()
        var connected = true
        let reader = PodReader(target: target, isCurrent: { connected }) { path, _ in
            guard path.contains("/log?") else { return self.fixture }
            if path.contains("container=proxy") { return await gate.wait() }
            return Data("web output".utf8)
        }
        let pane = PodLogBuffer()
        let window = PodLogBuffer()
        let oldRequest = Task { await pane.refresh(PodLogOptions(container: "proxy"), using: reader) }
        await gate.started()
        await window.refresh(PodLogOptions(container: "web"), using: reader)
        switch action {
        case "change": await pane.refresh(PodLogOptions(container: "web"), using: reader)
        case "close": oldRequest.cancel(); pane.clear()
        default: connected = false
        }
        gate.finish()
        await oldRequest.value
        #expect(pane.text == (action == "change" ? "web output" : nil))
        #expect((pane.failure == .disconnected) == (action == "disconnect"))
        #expect(window.text == "web output")
    }
}

private final class PodLogEndpoint: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // The API server negotiates a serializer before opening the plain-text log stream.
        let accept = request.value(forHTTPHeaderField: "Accept") ?? "*/*"
        let supported = ["*/*", "application/json"]
        let negotiated = accept.split(separator: ",").contains { supported.contains($0.trimmingCharacters(in: .whitespaces)) }
        let response = HTTPURLResponse(url: request.url!, statusCode: negotiated ? 200 : 406, httpVersion: nil,
                                       headerFields: ["Content-Type": negotiated ? "text/plain" : "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if negotiated {
            client?.urlProtocol(self, didLoad: Data(repeating: 0x78, count: PodLogOptions.byteLimit + 20))
            client?.urlProtocol(self, didLoad: Data("\nnewest\n".utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class LogResponseGate {
    private var response: CheckedContinuation<Data, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func wait() async -> Data {
        await withCheckedContinuation {
            response = $0
            observer?.resume()
        }
    }

    func started() async {
        if response == nil { await withCheckedContinuation { observer = $0 } }
    }

    func finish() { response?.resume(returning: Data("late proxy".utf8)) }
}
