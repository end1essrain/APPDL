import SwiftUI
import UniformTypeIdentifiers

enum SigningLibraryMode: Equatable {
    case unsigned
    case signed

    var folderName: String { self == .unsigned ? "Library" : "Signed" }
    var title: String { self == .unsigned ? "未签名" : "已签名" }
}

struct SigningLibraryView: View {
    var mode: SigningLibraryMode = .unsigned
    var onSelectIPA: (URL) -> Void
    @AppStorage("signing.selectedIPAPath") private var selectedIPAPath = ""
    @State private var showingSigning = false
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if mode == .unsigned {
                Section {
                    Button {
                        importing = true
                    } label: {
                        Label("导入 IPA", systemImage: "plus.circle")
                    }
                }
            }

            Section(mode.title) {
                if files.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: mode == .unsigned ? "square.stack.3d.up" : "checkmark.seal")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(mode == .unsigned ? "资源库为空" : "暂无已签名应用").font(.headline)
                        Text(mode == .unsigned ? "导入 IPA，或从软件源下载应用，文件会保存在本机。" : "签名完成的应用会显示在这里。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(files, id: \.absoluteString) { url in
                        HStack(spacing: 12) {
                            NavigationLink {
                                SigningLibraryDetailView(url: url, onSelectIPA: onSelectIPA)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: mode == .signed ? "checkmark.seal.fill" : "app.dashed")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 42, height: 42)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(url.deletingPathExtension().lastPathComponent)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text(mode == .signed ? "已签名应用" : "待签名 IPA")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if mode == .unsigned {
                                Button("签名", systemImage: "signature") {
                                    selectedIPAPath = url.path
                                    onSelectIPA(url)
                                    showingSigning = true
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .accessibilityIdentifier("signing.library.sign.\(url.lastPathComponent)")
                            }
                        }
                        .contextMenu {
                            ShareLink(item: url) {
                                Label("导出 / 分享", systemImage: "square.and.arrow.up")
                            }
                            Button("删除", systemImage: "trash", role: .destructive) {
                                try? FileManager.default.removeItem(at: url)
                                reload()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(mode.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingSigning) {
            SigningView(workspace: .signing)
        }
        .onAppear(perform: reload)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .failure(let error):
                errorMessage = error.localizedDescription
            case .success(let urls):
                do {
                    for url in urls { _ = try importIPA(url) }
                    reload()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .alert("资源库", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func importIPA(_ source: URL) throws -> URL {
        guard source.pathExtension.lowercased() == "ipa" else {
            throw SigningServiceError.invalidIPA
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let directory = SigningService.rootDirectory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = source.deletingPathExtension().lastPathComponent
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent(base + "-" + String(UUID().uuidString.prefix(8))).appendingPathExtension("ipa")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func reload() {
        let root = SigningService.rootDirectory
        let directories = [
            root.appendingPathComponent("Library", isDirectory: true),
            root.appendingPathComponent("Signed", isDirectory: true)
        ]
        files = directories.flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        }
        .filter { $0.pathExtension.lowercased() == "ipa" }
        .filter { $0.deletingLastPathComponent().lastPathComponent == mode.folderName }
        .sorted {
            let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }
    }
}

struct SigningLibraryDetailView: View {
    let url: URL
    var onSelectIPA: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var app: StoreApp?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AppIcon(url: app?.iconURL, size: 68)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app?.name ?? url.deletingPathExtension().lastPathComponent)
                            .font(.title3.weight(.semibold))
                        if let bundleID = app?.bundleID {
                            Text(bundleID).font(.caption).foregroundStyle(.secondary)
                        }
                        if let version = app?.version {
                            Text("版本 \(version)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("文件信息") {
                LabeledContent("文件名", value: url.lastPathComponent)
                LabeledContent("位置", value: url.deletingLastPathComponent().lastPathComponent)
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }

            Section {
                if url.deletingLastPathComponent().lastPathComponent != "Signed" {
                    Button {
                        onSelectIPA(url)
                        dismiss()
                    } label: {
                        Label("使用此 IPA 签名", systemImage: "signature")
                    }
                }
                ShareLink(item: url) {
                    Label("导出 / 分享 IPA", systemImage: "square.and.arrow.up")
                }
            }
        }
        .navigationTitle("IPA 详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { app = try PackageService.inspect(url) }
            catch { errorMessage = error.localizedDescription }
        }
        .alert("读取 IPA", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
