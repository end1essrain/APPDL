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
    @AppStorage("signing.customBundleID") private var customBundleID = ""
    @AppStorage("signing.customAppName") private var customAppName = ""
    @AppStorage("signing.customVersion") private var customVersion = ""
    @State private var showingSigning = false
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if mode == .unsigned {
                Section {
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            importing = true
                        } label: {
                            Text("导入 IPA")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 11)
                                .background(UX.tint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("signing.library.importIPA")
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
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
                        SigningLibraryRow(url: url, mode: mode) { selectedURL in
                            selectAndSign(selectedURL)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                try? FileManager.default.removeItem(at: url)
                                reload()
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .tint(Color.red)
                            .foregroundStyle(.white)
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
        .navigationTitle("")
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

    private func selectAndSign(_ url: URL) {
        selectedIPAPath = url.path
        customBundleID = ""
        customAppName = ""
        customVersion = ""
        onSelectIPA(url)
        showingSigning = true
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
    @State private var iconURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AppIcon(url: iconURL ?? app?.iconURL, size: 68)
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
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onSelectIPA(url)
                        }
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
            iconURL = SigningLibraryIconCache.iconURL(for: url)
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

// Feather LibraryCellView interaction pattern, adapted to iPadn's IPA model.
// Copyright (C) Feather contributors. Used with authorization; see Feather source:
// https://github.com/claration/Feather
private struct SigningLibraryRow: View {
    let url: URL
    let mode: SigningLibraryMode
    let onSign: (URL) -> Void
    @State private var app: StoreApp?
    @State private var iconURL: URL?
    @State private var showingDetail = false

    var body: some View {
        HStack(spacing: 14) {
            Button {
                showingDetail = true
            } label: {
                HStack(spacing: 14) {
                    AppIcon(url: iconURL ?? app?.iconURL, size: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app?.name ?? url.deletingPathExtension().lastPathComponent)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text([app?.version, app?.bundleID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ").isEmpty
                             ? (mode == .signed ? "已签名 IPA" : "待签名 IPA")
                             : [app?.version, app?.bundleID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if mode == .unsigned {
                Button {
                    onSign(url)
                } label: {
                    Text("签名")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .contentShape(Rectangle())
                }
                .frame(width: 64)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.trailing, 4)
                .accessibilityIdentifier("signing.library.sign.\(url.lastPathComponent)")
            }
        }
        .navigationDestination(isPresented: $showingDetail) {
            SigningLibraryDetailView(url: url, onSelectIPA: onSign)
        }
        .task {
            if app == nil { app = try? PackageService.inspect(url) }
            iconURL = SigningLibraryIconCache.iconURL(for: url)
        }
    }
}


/// Extract and cache the app's real primary icon from the IPA itself.
private enum SigningLibraryIconCache {
    static func iconURL(for ipa: URL) -> URL? {
        let directory = SigningService.rootDirectory.appendingPathComponent("LibraryIcons", isDirectory: true)
        let destination = directory.appendingPathComponent(ipa.lastPathComponent + ".png")
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let data = try? PackageIconService.png(from: ipa), !data.isEmpty else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }
}
