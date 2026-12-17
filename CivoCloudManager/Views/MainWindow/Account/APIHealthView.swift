import SwiftUI

struct APIHealthView: View {
    @State private var results = CivoAPIHealthService.pendingResults
    @State private var isChecking = false
    @State private var checkedRegion = ""
    @State private var lastCheck: Date?
    @State private var wasStopped = false
    @State private var checkTask: Task<Void, Never>?
    @State private var runID = UUID()

    private var completed: Int {
        results.filter { $0.outcome != .pending && $0.outcome != .running }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(results) { result in
                endpointRow(result)
            }
            .listStyle(.inset)
            .accessibilityIdentifier(AccessibilityID.apiHealthResults)
        }
        .navigationTitle("API Health")
        .toolbar {
            if isChecking {
                Button("Stop", systemImage: "stop.circle", action: stopCheck)
            } else {
                Button("Check All", systemImage: "arrow.clockwise", action: startCheck)
            }
        }
        .onAppear(perform: startCheck)
        .onDisappear(perform: stopCheck)
        .onReceive(NotificationCenter.default.publisher(for: .civoAPIKeyDidChange)) { _ in startCheck() }
        .onReceive(NotificationCenter.default.publisher(for: .civoRegionDidChange)) { _ in startCheck() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("Read API checks", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Text(verbatim: checkedRegion.uppercased())
                    .font(.callout.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Text("\(completed) of \(results.count) finished")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if isChecking {
                ProgressView(value: Double(completed), total: Double(results.count))
                    .accessibilityLabel("API check progress")
                    .accessibilityIdentifier(AccessibilityID.apiHealthProgress)
            }
            HStack(spacing: 16) {
                summary(.passed)
                summary(.failed)
                summary(.skipped)
                summary(.unsupported)
                Spacer(minLength: 0)
            }
            .font(.caption)
            HStack(alignment: .firstTextBaseline) {
                Text("Read-only · No resources changed")
                    .help("Checks Civo response formats. Detail checks sample one available resource. Write operations, S3 and direct Kubernetes connections are not checked here.")
                Spacer()
                if wasStopped {
                    Text("Check stopped")
                } else if let lastCheck {
                    Text("Last check: \(lastCheck.formatted(date: .omitted, time: .standard))")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private func summary(_ outcome: CivoAPIHealthService.Outcome) -> some View {
        let count = results.filter { $0.outcome == outcome }.count
        return Label {
            Group {
                switch outcome {
                case .passed: Text("\(count) passed")
                case .failed: Text("\(count) failed")
                case .skipped: Text("\(count) skipped")
                case .unsupported: Text("\(count) unsupported")
                case .pending, .running: EmptyView()
                }
            }.monospacedDigit()
        } icon: {
            Image(systemName: icon(outcome)).foregroundStyle(color(outcome))
        }
    }

    private func endpointRow(_ result: CivoAPIHealthService.Result) -> some View {
        HStack(spacing: 12) {
            Image(systemName: result.endpoint.icon)
                .foregroundStyle(.secondary).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.endpoint.name).font(.callout)
                Text(verbatim: "GET " + result.path)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                if result.outcome == .failed || result.outcome == .skipped || result.outcome == .unsupported {
                    Text(result.message).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                if result.outcome == .running {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon(result.outcome))
                        .foregroundStyle(color(result.outcome))
                }
                Text(status(result.outcome)).font(.caption)
            }
            .fixedSize()
            .frame(minWidth: 115, alignment: .leading)
            Text(result.durationMilliseconds.map { String(localized: "\($0) ms") } ?? "—")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 76, alignment: .trailing)
                .help("Elapsed time for the request and response validation.")
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private func status(_ outcome: CivoAPIHealthService.Outcome) -> String {
        switch outcome {
        case .pending: String(localized: "Waiting")
        case .running: String(localized: "Checking…")
        case .passed: String(localized: "Passed")
        case .failed: String(localized: "Failed")
        case .unsupported: String(localized: "Unsupported")
        case .skipped: String(localized: "Skipped")
        }
    }

    private func icon(_ outcome: CivoAPIHealthService.Outcome) -> String {
        switch outcome {
        case .pending: "circle.dotted"
        case .running: "arrow.triangle.2.circlepath"
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .unsupported: "minus.circle"
        case .skipped: "arrow.right.circle"
        }
    }

    private func color(_ outcome: CivoAPIHealthService.Outcome) -> Color {
        switch outcome {
        case .passed: .green
        case .failed: .red
        case .pending, .running, .unsupported, .skipped: .secondary
        }
    }

    private func startCheck() {
        let id = UUID()
        runID = id
        checkTask?.cancel()
        let service = CivoAPIHealthService()
        checkedRegion = service.region
        results = CivoAPIHealthService.pendingResults
        lastCheck = nil
        wasStopped = false
        isChecking = true
        checkTask = Task {
            _ = await service.checkAll { result in
                await MainActor.run {
                    guard runID == id, let index = results.firstIndex(where: { $0.id == result.id }) else { return }
                    results[index] = result
                }
            }
            guard runID == id else { return }
            isChecking = false
            lastCheck = Date()
            checkTask = nil
        }
    }

    private func stopCheck() {
        if isChecking { wasStopped = true }
        runID = UUID()
        checkTask?.cancel()
        checkTask = nil
        isChecking = false
        results = results.map { result in
            guard result.outcome == .pending || result.outcome == .running else { return result }
            return CivoAPIHealthService.Result(endpoint: result.endpoint, outcome: .skipped,
                message: String(localized: "Check cancelled."))
        }
    }
}
