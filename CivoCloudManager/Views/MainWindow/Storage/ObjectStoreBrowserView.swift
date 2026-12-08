import SwiftUI

// MARK: - Browser Item

struct BrowserItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isFolder: Bool
    let size: Int
    let key: String

    var sizeDisplay: String {
        if isFolder { return "—" }
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return "\(size / 1024) KB" }
        if size < 1024 * 1024 * 1024 { return "\(size / (1024 * 1024)) MB" }
        return String(format: "%.1f GB", Double(size) / (1024 * 1024 * 1024))
    }

    var icon: String {
        if isFolder { return "folder.fill" }
        let ext = name.components(separatedBy: ".").last?.lowercased() ?? ""
        switch ext {
        case "jpg", "jpeg", "png", "gif", "webp", "svg": return "photo"
        case "pdf": return "doc.richtext"
        case "zip", "tar", "gz", "bz2", "xz": return "archivebox"
        case "json", "xml", "yaml", "yml", "toml": return "doc.text"
        case "sql", "db", "sqlite": return "cylinder"
        case "log", "txt", "md": return "doc.plaintext"
        case "mp4", "mov", "avi": return "film"
        case "mp3", "wav", "aac": return "music.note"
        default: return "doc"
        }
    }

    var iconColor: Color { isFolder ? .blue : .secondary }
}

// MARK: - Browser View

struct ObjectStoreBrowserView: View {
    let store: CivoObjectStore
    let vm: VolumeViewModel
    let s3Client: S3Client
    let onBack: () -> Void

    @State private var currentPrefix = ""
    @State private var items: [BrowserItem] = []
    @State private var isLoading = false
    @State private var isDownloading = false
    @State private var downloadProgress = ""
    @State private var error: String?
    @State private var pathHistory: [String] = [""]
    @State private var selection: Set<String> = []
    @State private var downloadTask: Task<Void, Never>?
    @State private var listingTasks: [UUID: Task<Void, Never>] = [:]

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbs
            Divider()
            browserTable
            if isDownloading {
                Divider()
                downloadBar
            }
            if let error {
                Divider()
                errorBar(error)
            }
        }
        .navigationTitle(store.name)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Back", systemImage: "chevron.backward") { navigateBack() }
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    startDownload(selection)
                } label: {
                    Label(
                        selection.isEmpty ? "Download" : "Download (\(selection.count))",
                        systemImage: "arrow.down.circle"
                    )
                }
                .disabled(selection.isEmpty || isDownloading)
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    startListing()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .onAppear { startListing() }
        .onDisappear {
            downloadTask?.cancel()
            listingTasks.values.forEach { $0.cancel() }
        }
    }

    // MARK: - Breadcrumbs

    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    currentPrefix = ""
                    pathHistory = [""]
                    selection.removeAll()
                    startListing()
                } label: {
                    Label(store.name, systemImage: "tray.2").font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)

                let parts = currentPrefix.components(separatedBy: "/").filter { !$0.isEmpty }
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                    Button(part) {
                        let newPrefix = parts[0...index].joined(separator: "/") + "/"
                        currentPrefix = newPrefix
                        pathHistory = [""] + (0...index).map { parts[0...$0].joined(separator: "/") + "/" }
                        selection.removeAll()
                        startListing()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.quaternary.opacity(0.3))
    }

    // MARK: - Table

    private var browserTable: some View {
        Table(items, selection: $selection) {
            TableColumn("Name") { item in
                HStack(spacing: 8) {
                    Image(systemName: item.icon)
                        .foregroundStyle(item.iconColor)
                        .frame(width: 20)
                    Text(item.name).lineLimit(1)
                }
            }
            .width(min: 200)

            TableColumn("Size") { item in
                Text(item.sizeDisplay).foregroundStyle(.secondary).font(.callout)
            }
            .width(60)
        }
        .contextMenu(forSelectionType: String.self) { selected in
            if !selected.isEmpty {
                Button("Download \(selected.count == 1 ? "Item" : "\(selected.count) Items")") {
                    startDownload(selected)
                }
            }
        } primaryAction: { selected in
            guard selected.count == 1, let id = selected.first,
                  let item = items.first(where: { $0.id == id }) else { return }
            if item.isFolder {
                navigateToFolder(item.key)
            } else {
                startDownload(selected)
            }
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
    }

    // MARK: - Status Bars

    private var downloadBar: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(downloadProgress).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
                downloadTask?.cancel()
                // The task releases its work token only after cancellation has finished.
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Cancel download")
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private func errorBar(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(message).font(.caption).foregroundStyle(.red)
            Spacer()
            Button("Dismiss") { error = nil }.buttonStyle(.borderless).font(.caption)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    // MARK: - Navigation

    private func navigateToFolder(_ key: String) {
        currentPrefix = key
        pathHistory.append(key)
        selection.removeAll()
        startListing()
    }

    private func navigateBack() {
        if pathHistory.count > 1 {
            pathHistory.removeLast()
            currentPrefix = pathHistory.last ?? ""
            selection.removeAll()
            startListing()
        } else {
            onBack()
        }
    }

    // The token covers folder expansion, every downloaded file and cancellation cleanup.
    private func startDownload(_ selection: Set<String>) {
        guard downloadTask == nil, vm.canUseCredentials(for: store),
              let token = vm.operationGate.begin(.s3Work) else { return }
        downloadTask = Task {
            defer { vm.operationGate.end(token); downloadTask = nil }
            await download(selection: selection)
        }
    }

    private func startListing() {
        guard vm.canUseCredentials(for: store), let token = vm.operationGate.begin(.s3Work) else { return }
        let id = UUID()
        listingTasks[id] = Task {
            defer { vm.operationGate.end(token); listingTasks[id] = nil }
            await loadContents()
        }
    }

    // MARK: - Data Loading

    private func loadContents() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let result = try await s3Client.listObjects(bucket: store.name, prefix: currentPrefix)
            try Task.checkCancellation()
            var browserItems: [BrowserItem] = []
            for prefix in result.commonPrefixes {
                browserItems.append(BrowserItem(id: prefix, name: folderName(prefix), isFolder: true, size: 0, key: prefix))
            }
            for obj in result.objects where !obj.key.hasSuffix("/") {
                browserItems.append(BrowserItem(id: obj.key, name: obj.name, isFolder: false, size: obj.size, key: obj.key))
            }
            items = browserItems
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Download (single file → NSSavePanel, multi/folder → NSOpenPanel)

    private func download(selection ids: Set<String>) async {
        let selectedItems = ids.compactMap { id in items.first { $0.id == id } }
        guard !selectedItems.isEmpty else { return }

        // Single-file fast path: use NSSavePanel so the user picks exact destination
        if selectedItems.count == 1, let only = selectedItems.first, !only.isFolder {
            await downloadSingleFile(only)
            return
        }

        // Multiple items or folder(s): user picks a destination folder
        let panel = NSOpenPanel()
        panel.title = "Choose Download Location"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let baseDir = panel.url else { return }

        isDownloading = true
        error = nil

        do {
            // Collect all file keys (expand folders recursively)
            var fileKeys: [String] = []
            for item in selectedItems {
                try Task.checkCancellation()
                if item.isFolder {
                    downloadProgress = "Listing \(item.name)..."
                    let contents = try await s3Client.listAllObjects(bucket: store.name, prefix: item.key)
                    fileKeys.append(contentsOf: contents.map(\.key))
                } else {
                    fileKeys.append(item.key)
                }
            }

            guard !fileKeys.isEmpty else {
                error = "No files found"
                isDownloading = false
                downloadProgress = ""
                return
            }

            let downloadDir = baseDir
                .appendingPathComponent("CivoDownload-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)

            // Download all files
            var savedURLs: [URL] = []
            for (index, key) in fileKeys.enumerated() {
                try Task.checkCancellation()

                let relativePath = String(key.dropFirst(currentPrefix.count))
                downloadProgress = "Downloading \(index + 1)/\(fileKeys.count): \(relativePath)"

                let data = try await s3Client.downloadObject(bucket: store.name, key: key)

                try Task.checkCancellation()
                let fileURL = downloadDir.appendingPathComponent(relativePath)
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: fileURL)
                savedURLs.append(fileURL)
            }

            downloadProgress = "Done — \(fileKeys.count) files downloaded"

            // Open in Finder
            NSWorkspace.shared.activateFileViewerSelecting(savedURLs)

            try? await Task.sleep(for: .seconds(2))
            isDownloading = false
            downloadProgress = ""
        } catch is CancellationError {
            isDownloading = false
            downloadProgress = ""
        } catch {
            self.error = error.localizedDescription
            isDownloading = false
            downloadProgress = ""
        }
    }

    private func downloadSingleFile(_ item: BrowserItem) async {
        let panel = NSSavePanel()
        panel.title = "Save File"
        panel.nameFieldStringValue = item.name
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let saveURL = panel.url else { return }

        isDownloading = true
        error = nil
        downloadProgress = "Downloading \(item.name)..."

        do {
            try Task.checkCancellation()
            let data = try await s3Client.downloadObject(bucket: store.name, key: item.key)
            try Task.checkCancellation()
            try data.write(to: saveURL)
            downloadProgress = "Done — \(item.name) saved"
            NSWorkspace.shared.activateFileViewerSelecting([saveURL])
            try? await Task.sleep(for: .seconds(2))
        } catch is CancellationError {
            // fall through to cleanup
        } catch {
            self.error = error.localizedDescription
        }

        isDownloading = false
        downloadProgress = ""
    }

    // MARK: - Helpers

    private func folderName(_ prefix: String) -> String {
        let trimmed = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return trimmed.components(separatedBy: "/").last ?? prefix
    }
}
