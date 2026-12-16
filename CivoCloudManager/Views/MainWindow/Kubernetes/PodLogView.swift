import SwiftUI

struct PodLogWindowTarget: Codable, Hashable {
    let id: UUID
    let pod: PodTarget
    let options: PodLogOptions

    init(pod: PodTarget, options: PodLogOptions) {
        id = UUID()
        self.pod = pod
        self.options = options
    }
}

struct PodLogView: View {
    let pod: K8sPod
    let reader: PodReader
    let inWindow: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var options: PodLogOptions
    @State private var buffer = PodLogBuffer()
    @State private var polling = true
    @State private var autoScroll = true
    @State private var search = ""
    @State private var refreshID = UUID()
    @State private var lastRefreshID: UUID?

    init(pod: K8sPod, reader: PodReader, window: PodLogWindowTarget?) {
        self.pod = pod
        self.reader = reader
        inWindow = window != nil
        _options = State(initialValue: window?.options ?? PodLogOptions(container: pod.logContainers.first?.name ?? ""))
    }

    private struct LogRun: Equatable {
        let options: PodLogOptions
        let refreshID: UUID
        let polling: Bool
    }

    private var containers: [PodContainer] { (buffer.latestPod ?? pod).logContainers }

    private var isPolling: Bool {
        guard polling else { return false }
        guard buffer.options == options else { return true }
        switch buffer.failure {
        case .gone, .forbidden, .disconnected, .previousUnavailable: return false
        default: return true
        }
    }

    private var context: String {
        [reader.target.cluster, reader.target.namespace, reader.target.name, options.container].joined(separator: " / ")
    }

    var body: some View {
        let selected = containers.first { $0.name == options.container }
        let run = LogRun(options: options, refreshID: refreshID, polling: polling)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Container Logs", systemImage: "doc.text").font(.headline)
                Spacer()
                if !inWindow {
                    Button("Open Logs in Window", systemImage: "macwindow.on.rectangle") {
                        openWindow(id: "pod-logs", value: PodLogWindowTarget(pod: reader.target, options: options))
                    }
                    .disabled(selected == nil)
                }
            }
            Text(verbatim: context).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let selected {
                controls(selected)
                if buffer.options == options, buffer.snapshot?.truncated == true {
                    Text("Showing the latest 256 KiB.").font(.caption).foregroundStyle(.secondary)
                }
                logContent
            } else {
                Text("No containers reported").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(12)
        .task(id: run) {
            guard selected != nil else { return }
            await readLogs(run)
        }
        .onDisappear { buffer.clear() }
        .onChange(of: selected?.offersPrevious) { _, offers in
            if offers != true { options.previous = false }
        }
        .navigationTitle(inWindow ? Text(verbatim: context) : Text(verbatim: reader.target.name))
    }

    private func readLogs(_ run: LogRun) async {
        // Pausing preserves the current snapshot. Changing the query or pressing Refresh still reads once.
        if run.polling || buffer.options != run.options || lastRefreshID != run.refreshID || (buffer.text == nil && buffer.failure == nil) {
            lastRefreshID = run.refreshID
            await buffer.refresh(run.options, using: reader)
        }
        guard run.polling else { return }
        while !Task.isCancelled {
            guard isPolling else { return }
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            await buffer.refresh(run.options, using: reader)
        }
    }

    private func controls(_ selected: PodContainer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Container", selection: Binding(get: { options.container }, set: {
                    options = PodLogOptions(container: $0, tailLines: options.tailLines, timestamps: options.timestamps)
                })) {
                    ForEach(containers) { item in
                        Text(item.isInit ? String(localized: "\(item.name) (init)") : item.name).tag(item.name)
                    }
                }
                Picker("Tail lines", selection: $options.tailLines) {
                    ForEach([100, 500, 1000], id: \.self) { Text(verbatim: "\($0)").tag($0) }
                }.fixedSize()
                Button { refreshID = UUID() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly)
            }
            HStack {
                Toggle("Previous logs", isOn: $options.previous).disabled(!selected.offersPrevious)
                Toggle("Timestamps", isOn: $options.timestamps)
                Toggle("Auto-scroll", isOn: $autoScroll)
                Spacer()
                Button {
                    if isPolling { polling = false }
                    else if polling { refreshID = UUID() }
                    else { polling = true }
                } label: {
                    if isPolling { Label("Pause", systemImage: "pause") }
                    else { Label("Resume", systemImage: "play") }
                }
            }
            HStack {
                TextField("Search log lines", text: $search)
                Text(isPolling ? String(localized: "Poll every 3 seconds") : String(localized: "Paused"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var logContent: some View {
        Group {
            if buffer.options == options, let failure = buffer.failure {
                Text(failure.message).foregroundStyle(.secondary)
            } else if buffer.options == options, let text = buffer.text {
                if text.isEmpty {
                    Text("No logs available").foregroundStyle(.secondary)
                } else {
                    let visible = search.isEmpty ? text : text.components(separatedBy: .newlines)
                        .filter { $0.localizedCaseInsensitiveContains(search) }.joined(separator: "\n")
                    if visible.isEmpty {
                        Text("No matching log lines").foregroundStyle(.secondary)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: visible).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        .accessibilityIdentifier(AccessibilityID.podLogText)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Color.clear.frame(height: 1).id("end")
                                }
                            }
                            .onChange(of: visible, initial: true) { _, _ in
                                if autoScroll { proxy.scrollTo("end", anchor: .bottom) }
                            }
                            .onChange(of: autoScroll) { _, enabled in
                                if enabled { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        }
                    }
                }
            } else {
                ProgressView("Loading logs...").controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
