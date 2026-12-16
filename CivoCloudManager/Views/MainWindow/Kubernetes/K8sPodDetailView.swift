import SwiftUI

struct K8sPodDetailView: View {
    let target: PodTarget
    let vm: KubernetesViewModel
    var window: PodLogWindowTarget?
    @State private var pod: K8sPod?
    @State private var podFailure: PodReadFailure?
    @State private var events: [K8sEvent]?
    @State private var eventFailure: PodReadFailure?
    @State private var refreshID = UUID()

    var body: some View {
        Group {
            if let reader = vm.podReader(for: target) {
                VStack(spacing: 0) {
                    if let pod {
                        if window != nil {
                            PodLogView(pod: pod, reader: reader, window: window)
                        } else {
                            VSplitView {
                                ScrollView { details(pod).padding() }
                                    .frame(minHeight: 100)
                                PodLogView(pod: pod, reader: reader, window: nil)
                                    .frame(minHeight: 210, idealHeight: 300)
                            }
                        }
                    } else if let podFailure {
                        Text(podFailure.message)
                    } else {
                        ProgressView("Loading pods...")
                    }
                }
                .task(id: refreshID) {
                    do {
                        let updated = try await reader.pod()
                        try Task.checkCancellation()
                        guard reader.isCurrent() else { throw PodReadFailure.disconnected }
                        pod = updated
                        podFailure = nil
                    } catch {
                        guard !Task.isCancelled, let issue = PodReadFailure.from(error) else { return }
                        pod = nil
                        podFailure = issue
                    }
                }
                .task(id: refreshID) {
                    guard window == nil else { return }
                    do {
                        let result = try await reader.events()
                        try Task.checkCancellation()
                        guard reader.isCurrent() else { throw PodReadFailure.disconnected }
                        events = result
                        eventFailure = nil
                    } catch {
                        guard !Task.isCancelled, let issue = PodReadFailure.from(error) else { return }
                        events = nil
                        eventFailure = issue
                    }
                }
            } else {
                ContentUnavailableView("Cluster disconnected", systemImage: "network.slash",
                                       description: Text(verbatim: "\(target.cluster) / \(target.namespace) / \(target.name)"))
            }
        }
        .frame(minWidth: 470, maxWidth: .infinity, minHeight: 260, maxHeight: .infinity)
        .toolbar {
            if window == nil {
                Button("Back", systemImage: "chevron.backward") { vm.selectedPod = nil }
            }
            if window == nil || pod == nil {
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID = UUID() }
                    .disabled(vm.podReader(for: target) == nil)
            }
        }
    }

    private func details(_ pod: K8sPod) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pod details").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 18) {
                field("Name", pod.name)
                field("Namespace", pod.namespace)
                field("UID", pod.metadata.uid)
                field("Phase", pod.status?.phase.map { K8sPodStatus.phaseLabel(for: $0) })
                field("Readiness", pod.readiness)
                field("Created", pod.metadata.creationTimestamp)
                field("Start time", pod.status?.startTime)
                field("Node", pod.spec?.nodeName)
                field("Pod IP", pod.status?.podIP)
                field("Host IP", pod.status?.hostIP)
            }
            GroupBox("Conditions") {
                VStack(alignment: .leading) {
                    if let conditions = pod.status?.conditions, !conditions.isEmpty {
                        ForEach(conditions) { condition in
                            Text(verbatim: [condition.type, condition.status, condition.reason].compactMap { $0 }.joined(separator: " · "))
                        }
                    } else { Text("No conditions") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            containerGroup("Containers", pod.logContainers.filter { !$0.isInit })
            containerGroup("Init containers", pod.logContainers.filter(\.isInit))
            GroupBox("Labels") {
                if let labels = pod.metadata.labels, !labels.isEmpty {
                    Text(verbatim: labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else { Text("No labels") }
            }
            // Annotation values may include the entire applied manifest, including inline environment values.
            GroupBox("Annotation keys") {
                if let annotations = pod.metadata.annotations, !annotations.isEmpty {
                    Text(verbatim: annotations.keys.sorted().joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                } else { Text("No annotations") }
            }
            GroupBox("Events") {
                VStack(alignment: .leading, spacing: 5) {
                    if let eventFailure { Text(eventFailure.message) }
                    else if let events {
                        if events.isEmpty { Text("No Pod events") }
                        ForEach(events) { event in
                            Text(verbatim: [event.lastTimestamp ?? event.firstTimestamp, event.reason, event.message]
                                .compactMap { $0 }.joined(separator: " · "))
                        }
                    } else { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func field(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(verbatim: value)
            }
        }
    }

    @ViewBuilder private func containerGroup(_ title: LocalizedStringKey, _ containers: [PodContainer]) -> some View {
        if !containers.isEmpty {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(containers) { item in
                        Text(verbatim: item.name).font(.headline)
                        Grid(alignment: .leading) {
                            field("Image", item.image)
                            field("Readiness", item.status?.ready.map { $0 ? String(localized: "Ready") : String(localized: "Not ready") })
                            field("Restarts", item.status?.restartCount.map(String.init))
                            field("Status", item.status?.state?.description)
                            field("Previous termination", item.status?.lastState?.terminated?.description)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
