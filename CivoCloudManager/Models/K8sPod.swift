import Foundation

struct K8sPodList: Codable, Sendable {
    let items: [K8sPod]
}

struct K8sPod: Codable, Identifiable, Sendable {
    let metadata: K8sMetadata
    let status: K8sPodStatus?
    let spec: K8sPodSpec?

    var id: String { metadata.uid ?? "\(namespace)/\(name)" }
    var name: String { metadata.name ?? "unknown" }
    var namespace: String { metadata.namespace ?? "default" }

    var logContainers: [PodContainer] {
        func containers(_ specs: [K8sContainer]?, _ statuses: [K8sContainerStatus]?, isInit: Bool) -> [PodContainer] {
            (specs ?? []).compactMap { spec in
                guard let name = spec.name else { return nil }
                let status = statuses?.first { $0.name == name }
                return PodContainer(name: name, image: spec.image ?? status?.image, isInit: isInit, status: status)
            }
        }
        return containers(spec?.containers, status?.containerStatuses, isInit: false)
            + containers(spec?.initContainers, status?.initContainerStatuses, isInit: true)
    }

    var readiness: String? {
        guard let total = spec?.containers?.count, total > 0, let statuses = status?.containerStatuses else { return nil }
        return "\(statuses.filter { $0.ready == true }.count)/\(total)"
    }

    var restartCount: Int? {
        let counts = ((status?.containerStatuses ?? []) + (status?.initContainerStatuses ?? [])).compactMap(\.restartCount)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    var displayPhase: String {
        let statuses = (status?.initContainerStatuses ?? []) + (status?.containerStatuses ?? [])
        return statuses.compactMap { $0.state?.waiting?.reason }.first
            ?? statuses.compactMap { $0.state?.terminated }.first { ($0.exitCode ?? 0) != 0 }?.description
            ?? K8sPodStatus.phaseLabel(for: status?.phase)
    }
}

struct K8sPodStatus: Codable, Sendable {
    let phase: String?
    let podIP: String?
    let hostIP: String?
    let startTime: String?
    let conditions: [K8sNodeCondition]?
    let containerStatuses: [K8sContainerStatus]?
    let initContainerStatuses: [K8sContainerStatus]?
}

extension K8sPodStatus {
    /// The phase as shown to the user; comparisons keep using `phase`. An unlisted phase is shown as Kubernetes sent it.
    static func phaseLabel(for phase: String?) -> String {
        switch phase {
        case "Pending": String(localized: "Pending")
        case "Running": String(localized: "Running")
        case "Succeeded": String(localized: "Succeeded")
        case "Failed": String(localized: "Failed")
        case let phase? where phase != "Unknown": phase
        default: String(localized: "Unknown")
        }
    }
}

struct K8sContainerStatus: Codable, Identifiable, Sendable {
    let name: String?
    let ready: Bool?
    let restartCount: Int?
    let image: String?
    let containerID: String?
    let state: K8sContainerState?
    let lastState: K8sContainerState?

    var id: String { name ?? "unknown" }
}

struct K8sContainerState: Codable, Sendable {
    let waiting: Waiting?
    let running: Running?
    let terminated: Termination?

    struct Waiting: Codable, Sendable { let reason: String? }
    struct Running: Codable, Sendable { let startedAt: String? }
    struct Termination: Codable, Sendable {
        let reason: String?
        let exitCode: Int?
        let finishedAt: String?

        var description: String {
            [reason ?? String(localized: "Terminated"), exitCode.map { "(\($0))" }, finishedAt]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    var description: String? {
        if let waiting { return [String(localized: "Waiting"), waiting.reason].compactMap { $0 }.joined(separator: " · ") }
        if let running { return [String(localized: "Running"), running.startedAt].compactMap { $0 }.joined(separator: " · ") }
        return terminated?.description
    }
}

struct PodContainer: Identifiable, Sendable {
    let name: String
    let image: String?
    let isInit: Bool
    let status: K8sContainerStatus?

    var id: String { name }
    var offersPrevious: Bool {
        (status?.restartCount ?? 0) > 0 || status?.lastState?.terminated != nil
    }
}

struct K8sPodSpec: Codable, Sendable {
    let nodeName: String?
    let namespace: String?
    let containers: [K8sContainer]?
    let initContainers: [K8sContainer]?
}

struct K8sContainer: Codable, Identifiable, Sendable {
    let name: String?
    let image: String?

    var id: String { name ?? "unknown" }
}
