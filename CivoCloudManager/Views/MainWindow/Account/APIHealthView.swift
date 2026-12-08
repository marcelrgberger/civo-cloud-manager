import SwiftUI

struct APIHealthView: View {
    @State private var results: [CivoAPIHealthService.Result] = []
    @State private var isChecking = false
    @State private var checkedRegion = ""
    @State private var lastCheck: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Read API checks — \(checkedRegion)").font(.headline)
            Text("Checks response formats for Civo read endpoints. Detail checks sample one available resource. Write operations, S3 and cluster connections are not checked here.")
                .font(.caption).foregroundStyle(.secondary)
            if isChecking { ProgressView() }
            if let lastCheck {
                Text("Last check: \(lastCheck.formatted())").font(.caption)
            }
            Text("\(results.filter { $0.outcome == .passed }.count) passed · \(results.filter { $0.outcome == .failed }.count) failed · \(results.filter { $0.outcome == .unsupported }.count) unsupported · \(results.filter { $0.outcome == .skipped }.count) skipped")
                .font(.caption)
            List(results) { result in
                HStack {
                    Image(systemName: icon(result.outcome)).foregroundStyle(color(result.outcome))
                    VStack(alignment: .leading) {
                        Text(verbatim: "GET " + result.path).font(.callout.monospaced())
                        Text(result.message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .navigationTitle("API Health")
        .toolbar {
            Button { Task { await checkAll() } } label: {
                Label("Check All", systemImage: "arrow.clockwise")
            }.disabled(isChecking)
        }
        .task { await checkAll() }
    }

    private func icon(_ outcome: CivoAPIHealthService.Outcome) -> String {
        switch outcome {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .unsupported: "minus.circle"
        case .skipped: "questionmark.circle"
        }
    }

    private func color(_ outcome: CivoAPIHealthService.Outcome) -> Color {
        switch outcome {
        case .passed: .green
        case .failed: .red
        case .unsupported, .skipped: .secondary
        }
    }

    private func checkAll() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let service = CivoAPIHealthService()
        checkedRegion = service.region
        results = []
        results = await service.checkAll()
        lastCheck = Date()
    }
}
