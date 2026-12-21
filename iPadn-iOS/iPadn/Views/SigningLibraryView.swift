import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum SigningLibraryMode: Hashable {
    case unsigned
    case signed

    var folderName: String { self == .unsigned ? "Library" : "Signed" }
    var title: String { self == .unsigned ? "未签名" : "已签名" }
}

private struct SigningInstallRequest: Identifiable {
    let id = UUID()
    let url: URL
    let app: StoreApp
    let iconURL: URL?
}

private enum SigningLibrarySheet: Identifiable {
    case detail(URL)
    case install(SigningInstallRequest)
    case share(URL)

    var id: String {
        switch self {
        case .detail(let url): return "detail:\(url.path)"
        case .install(let request): return "install:\(request.id.uuidString)"
        case .share(let url): return "share:\(url.path)"
        }
    }
}

private enum SigningLibraryAlert: Identifiable {
    case location(String)
    case delete(URL)
    case error(String)

    var id: String {
        switch self {
        case .location(let path): return "location:\(path)"
        case .delete(let url): return "delete:\(url.path)"
        case .error(let message): return "error:\(message)"
        }
    }
}

struct SigningLibraryView: View {
    var mode: SigningLibraryMode = .unsigned
    var onSelectIPA: (URL) -> Void
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var manager: DownloadManager
    @AppStorage("signing.selectedIPAPath") private var selectedIPAPath = ""
    @AppStorage("signing.pendingIPAPath") private var pendingIPAPath = ""
    @AppStorage("signing.customBundleID") private var customBundleID = ""
    @AppStorage("signing.customAppName") private var customAppName = ""
    @AppStorage("signing.customVersion") private var customVersion = ""
    @State private var showingSigning = false
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var selectedActionURL: URL?
    @State private var showingSignedActions = false
    @State private var activeSheet: SigningLibrarySheet?
    @State private var alert: SigningLibraryAlert?

    var body: some View {
        List {
            if mode == .unsigned {
                Section {
                    HStack {
                        Spacer(minLength: 0)
                        Button { importing = true } label: {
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
                        } onSignedTap: { selectedURL in
                            selectedActionURL = selectedURL
                            showingSignedActions = true
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                alert = .delete(url)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        .contextMenu {
                            ShareLink(item: url) {
                                Label("导出 / 分享", systemImage: "square.and.arrow.up")
                            }
                            if mode == .signed {
                                Button("查看详情", systemImage: "info.circle") {
                                    activeSheet = .detail(url)
                                }
                            }
                            Button("删除", systemImage: "trash", role: .destructive) {
                                alert = .delete(url)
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
        .onAppear {
            reload()
            consumePendingIPA()
        }
        .onChange(of: pendingIPAPath) { _ in
            consumePendingIPA()
        }
        .fileImporter(
            isPresented: $importing,
            // IPA is a ZIP-based package and some Files/LiveContainer providers
            // report it as public.data or public.zip-archive instead of the
            // imported com.apple.itunes.ipa UTI. Accept data here, then validate
            // the .ipa extension before copying it into the signing library.
            allowedContentTypes: [.item, .data, .archive],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .failure(let error):
                alert = .error(error.localizedDescription)
            case .success(let urls):
                do {
                    for url in urls { _ = try importIPA(url) }
                    reload()
                } catch {
                    alert = .error(error.localizedDescription)
                }
            }
        }
        .confirmationDialog("已签名 IPA", isPresented: $showingSignedActions, titleVisibility: .visible) {
            if let url = selectedActionURL {
                Button("安装", systemImage: "arrow.down.app") { prepareInstallation(url) }
                Button("详情", systemImage: "info.circle") { activeSheet = .detail(url) }
                Button("分享", systemImage: "square.and.arrow.up") { activeSheet = .share(url) }
                Button("查看文件位置", systemImage: "folder") { alert = .location(url.path) }
                Button("删除", systemImage: "trash", role: .destructive) { alert = .delete(url) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(selectedActionURL?.lastPathComponent ?? "")
        }
        .sheet(item: $activeSheet, onDismiss: { reload() }) { item in
            switch item {
            case .detail(let url):
                NavigationStack {
                    SigningLibraryDetailView(url: url, onSelectIPA: selectAndSign)
                }
            case .install(let request):
                PackageInstallationView(
                    job: DownloadJob(app: request.app, status: .completed),
                    startsAutomatically: true,
                    packageFileURL: request.url,
                    packageIconURL: request.iconURL
                )
                .environmentObject(store)
                .environmentObject(manager)
            case .share(let url):
                ShareSheet(items: [url])
            }
        }
        .alert(item: $alert) { item in
            switch item {
            case .location(let path):
                return Alert(
                    title: Text("文件位置"),
                    message: Text(path),
                    primaryButton: .default(Text("复制路径")) { UIPasteboard.general.string = path },
                    secondaryButton: .cancel(Text("关闭"))
                )
            case .delete(let url):
                return Alert(
                    title: Text("删除已签名 IPA？"),
                    message: Text(url.lastPathComponent),
                    primaryButton: .destructive(Text("删除")) {
                        do { try FileManager.default.removeItem(at: url) }
                        catch { alert = .error(error.localizedDescription) }
                        reload()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .error(let message):
                return Alert(title: Text("资源库"), message: Text(message), dismissButton: .default(Text("好")))
            }
        }
    }

    private func prepareInstallation(_ url: URL) {
        do {
            let info = try SigningIPAInspector.inspect(url)
            let request = SigningInstallRequest(
                url: url,
                app: info.installationApp,
                iconURL: SigningLibraryIconCache.iconURL(for: url)
            )
            activeSheet = .install(request)
        } catch {
            alert = .error(error.localizedDescription)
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

    /// Receives an IPA handed off by the Files tab after that tab selects Signing.
    private func consumePendingIPA() {
        guard mode == .unsigned, !pendingIPAPath.isEmpty else { return }
        let path = pendingIPAPath
        pendingIPAPath = ""
        guard FileManager.default.fileExists(atPath: path) else {
            alert = .error("待签名 IPA 已不存在，请重新从文件分类选择。")
            return
        }
        reload()
        selectAndSign(URL(fileURLWithPath: path))
    }

    private func importIPA(_ source: URL) throws -> URL {
        // Some document providers expose an IPA using its ZIP archive UTI
        // and a .zip filename. Accept that representation, then validate that
        // the archive actually contains a Payload app before keeping it.
        guard ["ipa", "zip"].contains(source.pathExtension.lowercased()) else {
            throw SigningServiceError.invalidIPA
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        let directory = SigningService.rootDirectory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = source.deletingPathExtension().lastPathComponent
        var destination = directory.appendingPathComponent(base).appendingPathExtension("ipa")
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent(base + "-" + String(UUID().uuidString.prefix(8))).appendingPathExtension("ipa")
        }

        // A few Files/iCloud/LiveContainer providers expose a security-scoped
        // URL but reject coordinated reads. Try the coordinated URL first and
        // then copy the still-authorized source URL before releasing its scope.
        let manager = FileManager.default
        var coordinated = false
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: source,
            options: .withoutChanges,
            error: &coordinationError
        ) { readableURL in
            coordinated = true
            do { try manager.copyItem(at: readableURL, to: destination) }
            catch { copyError = error }
        }
        if coordinationError != nil || copyError != nil || !coordinated {
            try? manager.removeItem(at: destination)
            do {
                try manager.copyItem(at: source, to: destination)
            } catch {
                // A provider may expose readable bytes while rejecting copyItem.
                do {
                    let data = try Data(contentsOf: source, options: .mappedIfSafe)
                    try data.write(to: destination, options: .atomic)
                } catch {
                    let detail = copyError?.localizedDescription ?? coordinationError?.localizedDescription ?? "文件提供器没有返回可读取地址。"
                    throw NSError(domain: "iPadn.SigningImport", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "无法读取所选 IPA（\(detail)）；复制和读取文件内容均失败（\(error.localizedDescription)）。"
                    ])
                }
            }
        }
        guard manager.fileExists(atPath: destination.path) else {
            throw NSError(domain: "iPadn.SigningImport", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "文件提供器未生成可读取的 IPA 文件。"
            ])
        }
        do {
            _ = try SigningIPAInspector.inspect(destination)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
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
    @State private var app: SigningAppInfo?
    @State private var iconURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AppIcon(url: iconURL, size: 68)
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
            do { app = try SigningIPAInspector.inspect(url) }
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
    let onSignedTap: (URL) -> Void
    @State private var app: SigningAppInfo?
    @State private var iconURL: URL?
    @State private var showingDetail = false

    var body: some View {
        HStack(spacing: 14) {
            Button {
                if mode == .signed {
                    onSignedTap(url)
                } else {
                    showingDetail = true
                }
            } label: {
                HStack(spacing: 14) {
                    AppIcon(url: iconURL, size: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        // Do not flash the signed IPA's on-disk filename while
                        // metadata inspection is still loading. Show a stable
                        // placeholder until the actual app display name is ready.
                        Text(app?.name ?? (mode == .signed ? "已签名应用" : url.deletingPathExtension().lastPathComponent))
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
            if app == nil { app = try? SigningIPAInspector.inspect(url) }
            iconURL = SigningLibraryIconCache.iconURL(for: url)
        }
    }
}


/// Extract and cache the app's real primary icon from the IPA itself.
enum SigningLibraryIconCache {
    static func iconURL(for ipa: URL) -> URL? {
        let directory = SigningService.rootDirectory.appendingPathComponent("LibraryIcons", isDirectory: true)
        let destination = directory.appendingPathComponent(ipa.lastPathComponent + ".png")
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let data = try? SigningIPAInspector.iconPNG(from: ipa), !data.isEmpty else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }
}
