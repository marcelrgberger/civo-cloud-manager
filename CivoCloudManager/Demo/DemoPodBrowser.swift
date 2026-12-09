#if DEBUG
import Foundation

enum DemoPodBrowser {
    private static let namespace = "storefront"

    static var services: [K8sService] {
        get throws {
            let json = #"""
            [
              {"metadata":{"namespace":"storefront","name":"checkout"},"spec":{"type":"ClusterIP","selector":{"app":"checkout","tier":"api"},"ports":[{"port":80,"targetPort":8080,"protocol":"TCP"}]}},
              {"metadata":{"namespace":"storefront","name":"checkout-metrics"},"spec":{"type":"ClusterIP","selector":{"app":"checkout"},"ports":[{"port":9100,"protocol":"TCP"}]}},
              {"metadata":{"namespace":"storefront","name":"catalog"},"spec":{"type":"ClusterIP","selector":{"app":"catalog"},"ports":[{"port":80,"protocol":"TCP"}]}},
              {"metadata":{"namespace":"storefront","name":"external-inventory"},"spec":{"type":"ExternalName","externalName":"inventory.example.org"}},
              {"metadata":{"namespace":"storefront","name":"manual-endpoints"},"spec":{"type":"ClusterIP","ports":[{"port":443,"protocol":"TCP"}]}}
            ]
            """#
            return try JSONDecoder().decode([K8sService].self, from: Data(json.utf8))
        }
    }

    static var pods: [K8sPod] {
        get throws {
            try (1...2).map { replica in
                let json = #"""
                {
                  "metadata":{
                    "namespace":"\#(namespace)","name":"checkout-order-processing-api-6c47b998c5-demo\#(replica)",
                    "uid":"\#(DemoFixtures.id(20, replica))","creationTimestamp":"2026-01-12T09:30:00Z",
                    "labels":{"app":"checkout","tier":"api"},"annotations":{"example.org/team":"storefront"}
                  },
                  "spec":{"nodeName":"demo-cluster-pool-node-\#(replica)",
                    "containers":[{"name":"web","image":"checkout:1.4"},{"name":"proxy","image":"proxy:2.1"}],
                    "initContainers":[{"name":"prepare","image":"checkout:1.4"}]},
                  "status":{"phase":"Running","podIP":"10.42.0.\#(replica)","hostIP":"10.0.0.\#(replica)","startTime":"2026-01-12T09:30:01Z",
                    "conditions":[{"type":"Ready","status":"True"}],
                    "containerStatuses":[
                      {"name":"web","ready":true,"restartCount":1,"state":{"running":{"startedAt":"2026-01-12T09:32:00Z"}},
                       "lastState":{"terminated":{"reason":"Error","exitCode":1,"finishedAt":"2026-01-12T09:31:59Z"}}},
                      {"name":"proxy","ready":true,"restartCount":0,"state":{"running":{"startedAt":"2026-01-12T09:30:04Z"}}}],
                    "initContainerStatuses":[{"name":"prepare","ready":true,"restartCount":0,
                      "state":{"terminated":{"reason":"Completed","exitCode":0,"finishedAt":"2026-01-12T09:30:03Z"}}}]}
                }
                """#
                return try JSONDecoder().decode(K8sPod.self, from: Data(json.utf8))
            }
        }
    }

    static func read(_ path: String, _ accept: String) throws -> Data {
        guard let url = URLComponents(string: path) else { throw URLError(.badURL) }
        let parts = url.path.split(separator: "/")
        guard parts.starts(with: ["api", "v1", "namespaces", Substring(namespace)]) else {
            throw K8sAPIError.httpError(404, "Unknown demo namespace")
        }
        let query = url.queryItems ?? []
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        if parts.count == 5, parts[4] == "events" {
            let selectors = value("fieldSelector")?.split(separator: ",") ?? []
            let events = try pods.filter { pod in
                selectors.contains("involvedObject.kind=Pod") && selectors.contains(Substring("involvedObject.uid=\(pod.id)"))
            }.map { pod in
                ["metadata": ["namespace": namespace, "name": "\(pod.name).started"], "type": "Normal",
                 "reason": "Started", "message": "Started container web", "lastTimestamp": "2026-01-12T09:32:00Z",
                 "involvedObject": ["namespace": namespace, "name": pod.name, "kind": "Pod", "uid": pod.id]] as [String: Any]
            }
            return try JSONSerialization.data(withJSONObject: ["items": events])
        }
        guard parts.count >= 6, parts[4] == "pods", let pod = try pods.first(where: { $0.name == parts[5] }) else {
            throw K8sAPIError.httpError(404, "Unknown demo Pod")
        }
        if parts.count == 6 { return try JSONEncoder().encode(pod) }
        guard parts.count == 7, parts[6] == "log", accept == "text/plain" else {
            throw K8sAPIError.httpError(404, "Unknown demo Pod resource")
        }
        guard let container = pod.logContainers.first(where: { $0.name == value("container") }) else {
            throw K8sAPIError.httpError(400, "Unknown demo container")
        }
        let messages: [String]
        if value("previous") == "true" {
            guard container.status?.lastState?.terminated != nil else { throw K8sAPIError.httpError(400, "No previous instance") }
            messages = ["Startup failed while opening the order index"]
        } else {
            switch container.name {
            case "prepare": messages = ["Checking order index", "Preparation complete"]
            case "proxy": messages = ["Listening on port 80", "Upstream web is healthy"]
            default: messages = (1...125).map { "Processed checkout request \($0)" }
            }
        }
        let previous = value("previous") == "true"
        let minute = previous ? "31" : container.isInit ? "30" : "32"
        let lines = messages.enumerated().map { index, message in
            let timestamp = value("timestamps") == "true" ? String(format: "2026-01-12T09:%@:01.%03dZ ", minute, index) : ""
            return "\(timestamp)[\(pod.name)/\(container.name)] \(message)\n"
        }
        let tail = max(0, Int(value("tailLines") ?? "") ?? lines.count)
        let data = Data(lines.suffix(tail).joined().utf8)
        return data.prefix(max(0, Int(value("limitBytes") ?? "") ?? data.count))
    }
}
#endif
