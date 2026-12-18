import SwiftUI
import UniformTypeIdentifiers

enum SigningWorkspace: Equatable {
    case dashboard
    case certificates
    case signing
    case configuration

    var title: String {
        switch self {
        case .dashboard: "签名"
        case .certificates: "证书"
        case .signing: "签名"
        case .configuration: "签名配置"
        }
    }
}

struct SigningView: View {
    @State private var workspace: SigningWorkspace
    @State private var certificates: [SigningCertificate] = []
    @State private var selectedCertificateID: String?
    @AppStorage("signing.selectedCertificateID") private var persistedCertificateID = ""
    @State private var certificatePassword = ""
    @State private var pendingP12URL: URL?
    @State private var pendingProfileURL: URL?
    @State private var pendingScopedURLs: [URL] = []
    @State private var importingCertificate = false
    @State private var importingIPA = false
    @State private var showingPasswordSheet = false
    @AppStorage("signing.selectedIPAPath") private var selectedIPAPath = ""
    @State private var selectedApp: StoreApp?
    @AppStorage("signing.customBundleID") private var customBundleID = ""
    @AppStorage("signing.customAppName") private var customAppName = ""
    @AppStorage("signing.customVersion") private var customVersion = ""
    @State private var signedIPAURL: URL?
    @State private var signedApp: StoreApp?
    @State private var showingSignedInstall = false
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var manager: DownloadManager
    @State private var isSigning = false
    @State private var errorMessage: String?
    @State private var showingRenameCertificate = false
    @State private var renamingCertificateID: String?
    @State private var certificateNewName = ""
    @State private var injectionURLs = SigningService.loadInjections()
    @State private var importingDylibs = false
    @AppStorage("signing.options.injectIntoExtensions") private var injectIntoExtensions = false
    @AppStorage("signing.options.fileSharing") private var fileSharing = false
    @AppStorage("signing.options.itunesFileSharing") private var itunesFileSharing = false
    @AppStorage("signing.options.proMotion") private var proMotion = false
    @AppStorage("signing.options.gameMode") private var gameMode = false
    @AppStorage("signing.options.iPadFullscreen") private var iPadFullscreen = false
    @AppStorage("signing.options.removeURLSchemes") private var removeURLSchemes = false
    @AppStorage("signing.options.removeSupportedDevices") private var removeSupportedDevices = false
    @AppStorage("signing.options.appearance") private var appearanceRaw = SigningAppearance.system.rawValue

    init(workspace: SigningWorkspace = .dashboard) {
        _workspace = State(initialValue: workspace)
    }

    private var selectedIPAURL: URL? {
        get { selectedIPAPath.isEmpty ? nil : URL(fileURLWithPath: selectedIPAPath) }
        set { selectedIPAPath = newValue?.path ?? "" }
    }

    private var selectedCertificate: SigningCertificate? {
        certificates.first { $0.id == selectedCertificateID } ?? certificates.first
    }

    var body: some View {
        List {
            if workspace == .dashboard {
                Section("签名工作区") {
                    NavigationLink {
                        SigningLibraryView { url in selectIPAForSigning(url) }
                    } label: {
                        Label("资源库", systemImage: "square.stack.3d.up")
                    }
                    NavigationLink {
                        SigningSourcesView { url in selectIPAForSigning(url) }
                    } label: {
                        Label("软件源", systemImage: "shippingbox")
                    }
                    NavigationLink {
                        SigningView(workspace: .certificates)
                    } label: {
                        Label("证书", systemImage: "person.text.rectangle")
                    }
                    NavigationLink {
                        SigningView(workspace: .signing)
                    } label: {
                        Label("签名", systemImage: "checkmark.seal")
                    }
                    NavigationLink {
                        SigningView(workspace: .configuration)
                    } label: {
                        Label("签名配置", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        InstalledAppsView()
                    } label: {
                        Label("安装管理", systemImage: "iphone.and.arrow.down")
                    }
                }
            } else {
                if workspace == .certificates {
                Section {
                    if certificates.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "person.text.rectangle")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("尚未导入签名证书").font(.headline)
                            Text("导入 .p12 证书和对应的 .mobileprovision 描述文件后即可开始签名。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(certificates) { certificate in
                            Button {
                                selectedCertificateID = certificate.id
                                certificatePassword = SigningService.password(for: certificate.id) ?? ""
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selectedCertificateID == certificate.id ? "checkmark.circle.fill" : "person.text.rectangle")
                                        .font(.title2)
                                        .foregroundStyle(selectedCertificateID == certificate.id ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(certificate.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("Team ID：\(certificate.teamIdentifier)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("有效期至：\(certificate.expirationDate.formatted(date: .numeric, time: .omitted))")
                                            .font(.caption)
                                            .foregroundStyle(certificate.isExpired ? .red : .secondary)
                                        if let appID = certificate.profileApplicationIdentifier {
                                            Text("App ID：\(appID)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        if let deviceCount = certificate.deviceCount, deviceCount > 0 {
                                            Text("已登记设备：\(deviceCount)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 4) {
                                        if certificate.isDefault == true {
                                            Text("默认").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                                        }
                                        if certificate.isExpired {
                                            Text("已过期").font(.caption).foregroundStyle(.red)
                                        } else if certificate.daysUntilExpiration <= 30 {
                                            Text("即将过期").font(.caption).foregroundStyle(.orange)
                                        }
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("设为默认证书", systemImage: "star") {
                                    do {
                                        try SigningService.setDefaultCertificate(certificate)
                                        selectedCertificateID = certificate.id
                                        reloadCertificates()
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                                Button("重命名", systemImage: "pencil") {
                                    renamingCertificateID = certificate.id
                                    certificateNewName = certificate.name
                                    showingRenameCertificate = true
                                }
                                Button("删除证书", systemImage: "trash", role: .destructive) {
                                    SigningService.deleteCertificate(certificate)
                                    reloadCertificates()
                                }
                            }
                        }
                    }
    
                    Button("导入证书", systemImage: "plus") {
                        importingCertificate = true
                    }
                    .accessibilityIdentifier("signing.importCertificate")
                } header: {
                    Text("签名证书")
                } footer: {
                    Text("证书文件和 P12 密码保存在本机；不会上传到服务器。")
                }
                }
                if workspace == .signing {
                Section("待签名 IPA") {
                    if let app = selectedApp {
                        HStack(spacing: 12) {
                            Image(systemName: "app.dashed")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(app.name).font(.body.weight(.semibold))
                                Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                                Text(app.version).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("请选择一个 IPA 安装包")
                            .foregroundStyle(.secondary)
                    }
    
                    Button("选择 IPA", systemImage: "folder") {
                        importingIPA = true
                    }
                    .accessibilityIdentifier("signing.chooseIPA")
                }
                Section {
                    if isSigning {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在本机解包并签名，请保持应用在前台…")
                                .font(.subheadline)
                        }
                    } else {
                        Button {
                            startSigning()
                        } label: {
                            Label("开始签名", systemImage: "signature")
                                .frame(maxWidth: .infinity)
                        }
                        .font(.headline)
                        .disabled(selectedIPAURL == nil || selectedCertificate == nil || selectedCertificate?.isExpired == true)
                        .accessibilityIdentifier("signing.start")
                    }
                }
    
                if let signedIPAURL {
                    Section("签名完成") {
                        Label(signedIPAURL.lastPathComponent, systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.primary)
                        Button {
                            showingSignedInstall = true
                        } label: {
                            Label("安装签名包", systemImage: "arrow.down.app")
                        }
                        ShareLink(item: signedIPAURL) {
                            Label("导出 / 分享签名 IPA", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
                }
                if workspace == .configuration {
                Section("签名基础设置") {
                    NavigationLink {
                        SigningView(workspace: .certificates)
                    } label: {
                        Label("证书", systemImage: "person.text.rectangle")
                    }
                    NavigationLink {
                        SigningSourcesView { url in
                            selectedIPAPath = url.path
                        }
                    } label: {
                        Label("软件源", systemImage: "shippingbox")
                    }
                    NavigationLink {
                        InstallationSettingsView()
                    } label: {
                        Label("安装类型", systemImage: "arrow.down.app")
                    }
                }

                Section("签名默认配置") {
                    TextField("应用名称（留空则保持原样）", text: $customAppName)
                    TextField("Bundle ID（留空则保持原样）", text: $customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("版本号（留空则保持原样）", text: $customVersion)
                }
    
                Section("Tweak / Dylib 注入") {
                    Toggle("同时注入到 App 扩展", isOn: $injectIntoExtensions)
                    if injectionURLs.isEmpty {
                        Text("尚未添加动态库。导入兼容当前设备架构的 .dylib 后，签名时会自动注入并重新签名。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(injectionURLs, id: \.absoluteString) { url in
                            HStack(spacing: 10) {
                                Image(systemName: "puzzlepiece.extension")
                                    .foregroundStyle(.secondary)
                                Text(url.lastPathComponent)
                                    .lineLimit(1)
                                Spacer()
                                Button(role: .destructive) {
                                    SigningService.removeInjection(url)
                                    injectionURLs = SigningService.loadInjections()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    Button {
                        importingDylibs = true
                    } label: {
                        Label("导入 Dylib", systemImage: "plus.circle")
                    }
                    .disabled(isSigning)
                }
    
                Section("高级签名配置") {
                    Toggle("文件共享 / 文档浏览", isOn: $fileSharing)
                    Toggle("iTunes 文件共享", isOn: $itunesFileSharing)
                    Toggle("iPad 强制全屏", isOn: $iPadFullscreen)
                    Toggle("启用 ProMotion", isOn: $proMotion)
                    Toggle("启用游戏模式支持", isOn: $gameMode)
                    Toggle("移除 URL Scheme", isOn: $removeURLSchemes)
                    Toggle("移除设备型号限制", isOn: $removeSupportedDevices)
                    Picker("应用外观", selection: $appearanceRaw) {
                        ForEach(SigningAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance.rawValue)
                        }
                    }
                }
                }
            }
        .navigationTitle(workspace.title)
        .navigationBarTitleDisplayMode(.large)
        .fileImporter(
            isPresented: $importingCertificate,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            handleCertificateSelection(result)
        }
        .fileImporter(
            isPresented: $importingIPA,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            handleIPASelection(result)
        }
        .fileImporter(
            isPresented: $importingDylibs,
            allowedContentTypes: [UTType(filenameExtension: "dylib") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            handleDylibSelection(result)
        }
        .sheet(isPresented: $showingSignedInstall) {
            if let signedIPAURL, let signedApp {
                PackageInstallationView(
                    job: DownloadJob(app: signedApp, status: .completed),
                    packageFileURL: signedIPAURL
                )
                .environmentObject(store)
                .environmentObject(manager)
            }
        }
        .sheet(isPresented: $showingPasswordSheet, onDismiss: releasePendingAccess) {
            NavigationStack {
                Form {
                    Section("P12 证书密码") {
                        SecureField("输入证书密码", text: $certificatePassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Section {
                        Text("请使用与 .mobileprovision 描述文件匹配的开发者证书。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("导入签名证书")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            showingPasswordSheet = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导入") {
                            importCertificate()
                        }
                        .disabled(pendingP12URL == nil || pendingProfileURL == nil)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .alert("签名", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showingRenameCertificate) {
            NavigationStack {
                Form {
                    Section("证书名称") {
                        TextField("输入便于识别的名称", text: $certificateNewName)
                    }
                }
                .navigationTitle("重命名证书")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showingRenameCertificate = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if let id = renamingCertificateID,
                               let certificate = certificates.first(where: { $0.id == id }) {
                                do {
                                    try SigningService.renameCertificate(certificate, to: certificateNewName)
                                    reloadCertificates()
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                            showingRenameCertificate = false
                        }
                        .disabled(certificateNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .onAppear {
            if selectedCertificateID == nil, !persistedCertificateID.isEmpty {
                selectedCertificateID = persistedCertificateID
            }
            reloadCertificates()
            if selectedApp == nil, let selectedIPAURL {
                selectedApp = try? PackageService.inspect(selectedIPAURL)
            }
        }
        .onChange(of: selectedCertificateID) { newValue in
            if let newValue {
                persistedCertificateID = newValue
                certificatePassword = SigningService.password(for: newValue) ?? ""
            }
        }
    }

    private func selectIPAForSigning(_ url: URL) {
        do {
            let app = try PackageService.inspect(url)
            selectedIPAPath = url.path
            selectedApp = app
            customBundleID = app.bundleID
            customAppName = app.name
            customVersion = app.version
            signedIPAURL = nil
            signedApp = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadCertificates() {
        certificates = SigningService.loadCertificates()
        if selectedCertificateID == nil || !certificates.contains(where: { $0.id == selectedCertificateID }) {
            let saved = certificates.first(where: { $0.id == persistedCertificateID })
            selectedCertificateID = saved?.id ?? certificates.first(where: { $0.isDefault == true })?.id ?? certificates.first?.id
        }
        if let selectedCertificateID {
            certificatePassword = SigningService.password(for: selectedCertificateID) ?? ""
        }
    }

    private func handleCertificateSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            let p12 = urls.first { $0.pathExtension.lowercased() == "p12" }
            let profile = urls.first { $0.pathExtension.lowercased() == "mobileprovision" }
            guard let p12, let profile else {
                errorMessage = "请同时选择一个 .p12 文件和一个 .mobileprovision 文件。"
                return
            }
            pendingScopedURLs = [p12, profile]
            pendingScopedURLs.forEach { _ = $0.startAccessingSecurityScopedResource() }
            pendingP12URL = p12
            pendingProfileURL = profile
            certificatePassword = ""
            showingPasswordSheet = true
        }
    }

    private func importCertificate() {
        guard let p12 = pendingP12URL, let profile = pendingProfileURL else { return }
        do {
            let certificate = try SigningService.importCertificate(
                p12URL: p12,
                profileURL: profile,
                password: certificatePassword
            )
            reloadCertificates()
            selectedCertificateID = certificate.id
            signedIPAURL = nil
            signedApp = nil
            showingPasswordSheet = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func releasePendingAccess() {
        pendingScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        pendingScopedURLs.removeAll()
        pendingP12URL = nil
        pendingProfileURL = nil
    }

    private func handleDylibSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            do {
                for url in urls {
                    _ = try SigningService.importDylib(from: url)
                }
                injectionURLs = SigningService.loadInjections()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func handleIPASelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else {
                errorMessage = "未选择 IPA 文件。"
                return
            }
            do {
                let app = try PackageService.inspect(url)
                selectedIPAPath = url.path
                selectedApp = app
                customBundleID = app.bundleID
                customAppName = app.name
                customVersion = app.version
                signedIPAURL = nil
                signedApp = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startSigning() {
        guard let source = selectedIPAURL, let certificate = selectedCertificate else { return }
        let password = certificatePassword
        let bundleID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = customAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = customVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let dylibsToInject = injectionURLs
        let shouldInjectIntoExtensions = injectIntoExtensions
        let signingOptions = SigningOptions(
            fileSharing: fileSharing,
            itunesFileSharing: itunesFileSharing,
            proMotion: proMotion,
            gameMode: gameMode,
            iPadFullscreen: iPadFullscreen,
            removeURLSchemes: removeURLSchemes,
            removeSupportedDevices: removeSupportedDevices,
            appearance: SigningAppearance(rawValue: appearanceRaw) ?? .system
        )
        isSigning = true
        signedIPAURL = nil
        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try SigningService.signIPA(
                        at: source,
                        with: certificate,
                        password: password,
                        customIdentifier: bundleID,
                        customName: appName,
                        customVersion: version,
                        options: signingOptions,
                        injectionURLs: dylibsToInject,
                        injectIntoExtensions: shouldInjectIntoExtensions
                    )
                }.value
                signedIPAURL = output
                signedApp = try PackageService.inspect(output)
            } catch {
                errorMessage = error.localizedDescription
            }
            isSigning = false
        }
    }
}

// Feather Library UI adaptation.
// Copyright (C) Feather contributors. Used with authorization under the applicable
// GPL-3.0 licensing grant; original project: https://github.com/claration/Feather.
struct SigningHomeView: View {
    @State private var selectedCategory = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("签名分类", selection: $selectedCategory) {
                Text("未签名").tag(0)
                Text("已签名").tag(1)
                Text("配置").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .accessibilityIdentifier("signing.categoryPicker")

            Group {
                switch selectedCategory {
                case 0:
                    SigningLibraryView(mode: .unsigned) { _ in }
                case 1:
                    SigningLibraryView(mode: .signed) { _ in }
                default:
                    SigningView(workspace: .configuration)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("签名")
        .navigationBarTitleDisplayMode(.large)
    }
}
