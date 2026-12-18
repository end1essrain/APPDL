import SwiftUI
import UniformTypeIdentifiers
import UIKit
import ZIPFoundation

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
    @State private var appIconData: Data?
    @State private var importingAppIcon = false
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
                Section("签名证书") {
                    NavigationLink {
                        SigningView(workspace: .certificates)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "person.text.rectangle")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(selectedCertificate?.name ?? "尚未选择证书")
                                    .foregroundStyle(.primary)
                                if let certificate = selectedCertificate {
                                    Text("Team ID：\(certificate.teamIdentifier)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if selectedCertificate?.isExpired == true {
                                Text("已过期").font(.caption).foregroundStyle(.red)
                            } else if selectedCertificate?.isDefault == true {
                                Text("默认").font(.caption).foregroundStyle(.tint)
                            }
                        }
                    }
                }

                Section("图标修改") {
                    HStack(spacing: 14) {
                        if let data = appIconData, let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else {
                            AppIcon(url: selectedApp?.iconURL, size: 56)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("应用图标")
                                .font(.body.weight(.medium))
                            Text(appIconData == nil ? "使用原应用图标" : "已选择自定义图标")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("选择") { importingAppIcon = true }
                    }
                }

                Section("应用信息") {
                    NavigationLink {
                        SigningPropertyEditorView(
                            title: "名称",
                            initialValue: customAppName.isEmpty ? (selectedApp?.name ?? "") : customAppName,
                            value: $customAppName
                        )
                    } label: {
                        LabeledContent("名称", value: customAppName.isEmpty ? (selectedApp?.name ?? "未知") : customAppName)
                    }
                    NavigationLink {
                        SigningPropertyEditorView(
                            title: "标识符",
                            initialValue: customBundleID.isEmpty ? (selectedApp?.bundleID ?? "") : customBundleID,
                            value: $customBundleID
                        )
                    } label: {
                        LabeledContent("标识符", value: customBundleID.isEmpty ? (selectedApp?.bundleID ?? "未知") : customBundleID)
                    }
                    NavigationLink {
                        SigningPropertyEditorView(
                            title: "版本号",
                            initialValue: customVersion.isEmpty ? (selectedApp?.version ?? "") : customVersion,
                            value: $customVersion
                        )
                    } label: {
                        LabeledContent("版本号", value: customVersion.isEmpty ? (selectedApp?.version ?? "未知") : customVersion)
                    }
                }

                Section("自定义") {
                    NavigationLink {
                        SigningCustomOptionsView(
                            ipaURL: selectedIPAURL,
                            injectionURLs: injectionURLs,
                            onImportDylibs: { importingDylibs = true },
                            onRemoveDylib: { url in
                                SigningService.removeInjection(url)
                                injectionURLs = SigningService.loadInjections()
                            }
                        )
                    } label: {
                        Label("自定义", systemImage: "slider.horizontal.3")
                    }
                }

                Section("属性") {
                    NavigationLink {
                        FeatherSigningOptionsView()
                    } label: {
                        Label("属性", systemImage: "gearshape")
                    }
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

                Section("应用信息") {
                    TextField("应用名称（留空则使用默认配置）", text: $customAppName)
                    TextField("Bundle ID（留空则使用默认配置）", text: $customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("版本号（留空则使用默认配置）", text: $customVersion)
                }
    
                    NavigationLink {
                        FeatherSigningOptionsView()
                    } label: {
                        Label("签名默认配置", systemImage: "slider.horizontal.3")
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
        .fileImporter(
            isPresented: $importingAppIcon,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .failure(let error):
                errorMessage = error.localizedDescription
            case .success(let urls):
                guard let url = urls.first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    guard UIImage(data: data) != nil else {
                        errorMessage = "无法读取所选图标图片。"
                        return
                    }
                    appIconData = data
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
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
            customBundleID = ""
            customAppName = ""
            customVersion = ""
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
                customBundleID = ""
                customAppName = ""
                customVersion = ""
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
        let featherDefaults = FeatherSigningOptionsManager.shared.options
        let dylibsToInject = Array(Set(injectionURLs + featherDefaults.injectionFiles))
        let shouldInjectIntoExtensions = injectIntoExtensions
        let iconDataToApply = appIconData
        let effectiveBundleID = bundleID.isEmpty ? (featherDefaults.appIdentifier ?? "") : bundleID
        let effectiveAppName = appName.isEmpty ? (featherDefaults.appName ?? "") : appName
        let effectiveVersion = version.isEmpty ? (featherDefaults.appVersion ?? "") : version
        let effectiveInjectIntoExtensions = shouldInjectIntoExtensions || featherDefaults.injectIntoExtensions
        let featherAppearance: SigningAppearance = switch featherDefaults.appAppearance {
        case .default: .system
        case .light: .light
        case .dark: .dark
        }
        let signingOptions = SigningOptions(
            fileSharing: fileSharing || featherDefaults.fileSharing,
            itunesFileSharing: itunesFileSharing || featherDefaults.itunesFileSharing,
            proMotion: proMotion || featherDefaults.proMotion,
            gameMode: gameMode || featherDefaults.gameMode,
            iPadFullscreen: iPadFullscreen || featherDefaults.ipadFullscreen,
            removeURLSchemes: removeURLSchemes || featherDefaults.removeURLScheme,
            removeSupportedDevices: removeSupportedDevices,
            appearance: SigningAppearance(rawValue: appearanceRaw) == .system ? featherAppearance : (SigningAppearance(rawValue: appearanceRaw) ?? .system),
            minimumOSVersion: featherDefaults.minimumAppRequirement == .default ? nil : featherDefaults.minimumAppRequirement.rawValue,
            removeProvisioning: featherDefaults.removeProvisioning,
            removeFiles: featherDefaults.removeFiles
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
                        customIdentifier: effectiveBundleID,
                        customName: effectiveAppName,
                        customVersion: effectiveVersion,
                        options: signingOptions,
                        injectionURLs: dylibsToInject,
                        injectIntoExtensions: effectiveInjectIntoExtensions,
                        appIconData: iconDataToApply,
                        removeFiles: featherDefaults.removeFiles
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
                    SigningConfigurationHomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(selectedCategory == 0 ? "未签名" : (selectedCategory == 1 ? "已签名" : "配置"))
                    .font(.headline)
            }
        }
    }
}
//
//  FeatherSigningOptionsManager.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import Foundation
import SwiftUI

// MARK: - FeatherSigningOptionsManager
class FeatherSigningOptionsManager: ObservableObject {
	static let shared = FeatherSigningOptionsManager()
	
	private let _key = "ipadn.feather.signing_options"
	
	@Published var options: FeatherSigningOptions {
		didSet {
			saveFeatherSigningOptions()
		}
	}
	
	init() {
		let defaults = FeatherSigningOptions.defaultFeatherSigningOptions
		
		if let data = UserDefaults.standard.data(forKey: _key) {
			do {
				let savedDict = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
				
				let defaultData = try JSONEncoder().encode(defaults)
				var mergedDict = try JSONSerialization.jsonObject(with: defaultData) as? [String: Any] ?? [:]

				for (key, value) in savedDict {
					mergedDict[key] = value
				}
				
				let mergedData = try JSONSerialization.data(withJSONObject: mergedDict)
				self.options = try JSONDecoder().decode(FeatherSigningOptions.self, from: mergedData)
				return
			} catch {
				print("Failed to decode or merge options, falling back to defaults :/ \(error)")
			}
		}
		
		self.options = defaults
		
		if let encoded = try? JSONEncoder().encode(defaults) {
			UserDefaults.standard.set(encoded, forKey: _key)
		}
	}
	
	/// Saves options
	func saveFeatherSigningOptions() {
		if let encoded = try? JSONEncoder().encode(options) {
			UserDefaults.standard.set(encoded, forKey: _key)
		}
	}
}

// MARK: - FeatherSigningOptions
struct FeatherSigningOptions: Codable, Equatable {
	
	// MARK: Pre Modifications
	
	/// App name
	var appName: String?
	/// App version
	var appVersion: String?
	/// App bundle identifer
	var appIdentifier: String?
	/// App entitlements
	var appEntitlementsFile: URL?
	/// App apparence (i.e. Light/Dark/Default)
	var appAppearance: AppAppearance
	/// App minimum iOS requirement (i.e. iOS 11.0)
	var minimumAppRequirement: MinimumAppRequirement
	/// Signing options
	var signingOption: SigningOption
	
	// MARK: FeatherSigningOptions
	
	/// Inject path (i.e. `@rpath`)
	var injectPath: InjectPath
	/// Inject folder (i.e. `Frameworks/`)
	var injectFolder: InjectFolder
	/// Random string appended to the app identifier
	var ppqString: String
	/// Basic protection against PPQ
	var ppqProtection: Bool
	/// (Better) protection against PPQ
	var dynamicProtection: Bool
	/// App identifiers list which matches and replaces
	var identifiers: [String: String]
	/// App name list which matches and replaces
	var displayNames: [String: String]
	/// Array of files (`.dylib`, `.deb` ) to extract and inject
	var injectionFiles: [URL]
	/// Mach-o load paths to remove (i.e. `@executable_path/demo1.dylib`)
	var disInjectionFiles: [String]
	/// App files to remove from (i.e. `Frameworks/CydiaSubstrate.framework`)
	var removeFiles: [String]
	/// If app should have filesharing forcefully enabled
	var fileSharing: Bool
	/// If app should have iTunes filesharing forcefully enabled
	var itunesFileSharing: Bool
	/// If app should have Pro Motion enabled (may not be needed)
	var proMotion: Bool
	/// If app should have Game Mode enabled
	var gameMode: Bool
	/// If app should use fullscreen (iPad mainly)
	var ipadFullscreen: Bool
	/// If app shouldn't have URL Schemes
	var removeURLScheme: Bool
	/// If app should not include a `embedded.mobileprovision` (useful for JB detection)
	var removeProvisioning: Bool
	/// Forcefully rename string files for App name
	var changeLanguageFilesForCustomDisplayName: Bool
	/// If tweaks should be injected into all app extensions (PlugIns and Extensions)
	var injectIntoExtensions: Bool
	/// If app should merge entitlements with the binary.
	var mergeEntitlements: Bool

	// MARK: Experiments
	
	/// Modifies app to support liquid glass
	var experiment_supportLiquidGlass: Bool
	/// Modifies app to disable liquid glass
	var experiment_disableLiquidGlass: Bool
	/// Modifies application to use ElleKit instead of CydiaSubstrate
	var experiment_replaceSubstrateWithEllekit: Bool
	
	// MARK: Post Modifications
	
	var post_installAppAfterSigned: Bool
	/// This will delete your imported application after signing, to save on using unneeded space.
	var post_deleteAppAfterSigned: Bool
	
	// MARK: - Defaults
	static let defaultFeatherSigningOptions = FeatherSigningOptions(
		
		// MARK: Pre Modifications
		
		appAppearance: .default,
		minimumAppRequirement: .default,
		signingOption: .default,
		
		// MARK: FeatherSigningOptions
		
		injectPath: .executable_path,
		injectFolder: .frameworks,
		ppqString: randomString(),
		ppqProtection: false,
		dynamicProtection: false,
		identifiers: [:],
		displayNames: [:],
		injectionFiles: [],
		disInjectionFiles: [],
		removeFiles: [],
		fileSharing: false,
		itunesFileSharing: false,
		proMotion: false,
		gameMode: false,
		ipadFullscreen: false,
		removeURLScheme: false,
		removeProvisioning: false,
		changeLanguageFilesForCustomDisplayName: false,
		injectIntoExtensions: false,
		mergeEntitlements: false,
		
		// MARK: Experiments
		
		experiment_supportLiquidGlass: false,
		experiment_disableLiquidGlass: false,
		experiment_replaceSubstrateWithEllekit: false,
		
		// MARK: Post Modifications
		
		post_installAppAfterSigned: false,
		post_deleteAppAfterSigned: false
	)
	
	// MARK: duplicate values are not recommended!

	enum AppAppearance: String, Codable, CaseIterable, FeatherLocalizedDescribable {
		case `default`
		case light = "Light"
		case dark = "Dark"

		var localizedDescription: String {
			switch self {
			case .default: "默认"
			case .light: "浅色"
			case .dark: "深色"
			}
		}
	}

	enum MinimumAppRequirement: String, Codable, CaseIterable, FeatherLocalizedDescribable {
		case `default`
		case v16 = "16.0"
		case v15 = "15.0"
		case v14 = "14.0"
		case v13 = "13.0"
		case v12 = "12.0"

		var localizedDescription: String {
			switch self {
			case .default: "默认"
			case .v16: "16.0"
			case .v15: "15.0"
			case .v14: "14.0"
			case .v13: "13.0"
			case .v12: "12.0"
			}
		}
	}
	
	enum SigningOption: String, Codable, CaseIterable, FeatherLocalizedDescribable {
		case `default`
		case onlyModify
//		case adhoc

		var localizedDescription: String {
			switch self {
			case .default: "默认"
			case .onlyModify: "仅修改"
//			case .adhoc: .localized("Ad-hoc")
			}
		}
	}
	
	enum InjectPath: String, Codable, CaseIterable, FeatherLocalizedDescribable {
		case executable_path = "@executable_path"
		case rpath = "@rpath"
	}
	
	enum InjectFolder: String, Codable, CaseIterable, FeatherLocalizedDescribable {
		case root = "/"
		case frameworks = "/Frameworks/"
	}
	
	/// Default random value for `ppqString`
	static func randomString() -> String {
		String((0..<6).compactMap { _ in UUID().uuidString.randomElement() })
	}
}

// MARK: - FeatherLocalizedDescribable

protocol FeatherLocalizedDescribable {
	var localizedDescription: String { get }
}

extension FeatherLocalizedDescribable where Self: RawRepresentable, RawValue == String {
	var localizedDescription: String {
		let localized = NSLocalizedString(self.rawValue, comment: "")
		return localized == self.rawValue ? self.rawValue : localized
	}
}



// Feather's persistent signing defaults model, adapted from OptionsManager.swift.
// Copyright (C) Feather contributors. Used with authorization under the applicable
// GPL-3.0 licensing grant. Original: https://github.com/claration/Feather.
struct FeatherSigningOptionsView: View {
    @StateObject private var manager = FeatherSigningOptionsManager.shared
    @State private var importingDylibs = false
    @State private var showingRandomString = false
    @State private var randomStringDraft = ""

    private func optionalText(_ keyPath: WritableKeyPath<FeatherSigningOptions, String?>) -> Binding<String> {
        Binding(
            get: { manager.options[keyPath: keyPath] ?? "" },
            set: { manager.options[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    var body: some View {
        Form {
            Section("应用信息") {
                TextField("应用名称", text: optionalText(\.appName))
                TextField("标识符", text: optionalText(\.appIdentifier))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("版本号", text: optionalText(\.appVersion))
            }

            Section {
                Toggle("PPQ 保护", isOn: $manager.options.ppqProtection)
                Toggle("动态保护", isOn: $manager.options.dynamicProtection)
                HStack {
                    Text("随机标识后缀")
                    Spacer()
                    Text(manager.options.ppqString)
                        .foregroundStyle(.secondary)
                    Button("修改") {
                        randomStringDraft = manager.options.ppqString
                        showingRandomString = true
                    }
                    .font(.subheadline)
                }
                NavigationLink {
                    FeatherReplacementRulesView(title: "标识符替换规则", values: $manager.options.identifiers)
                } label: {
                    Label("标识符替换规则", systemImage: "person.text.rectangle")
                }
                NavigationLink {
                    FeatherReplacementRulesView(title: "应用名称替换规则", values: $manager.options.displayNames)
                } label: {
                    Label("应用名称替换规则", systemImage: "character.cursor.ibeam")
                }
            } header: {
                Text("保护与自动替换")
            } footer: {
                Text("替换规则会在签名时按原应用标识符或名称匹配。保护选项涉及签名标识符修改，请确认描述文件允许对应的 App ID。")
            }

            Section("通用") {
                Picker("应用外观", selection: $manager.options.appAppearance) {
                    ForEach(FeatherSigningOptions.AppAppearance.allCases, id: \.self) {
                        Text($0.localizedDescription).tag($0)
                    }
                }
                Picker("最低系统版本", selection: $manager.options.minimumAppRequirement) {
                    ForEach(FeatherSigningOptions.MinimumAppRequirement.allCases, id: \.self) {
                        Text($0.localizedDescription).tag($0)
                    }
                }
                Picker("签名类型", selection: $manager.options.signingOption) {
                    ForEach(FeatherSigningOptions.SigningOption.allCases, id: \.self) {
                        Text($0.localizedDescription).tag($0)
                    }
                }
            }

            Section("注入设置") {
                Picker("注入路径", selection: $manager.options.injectPath) {
                    ForEach(FeatherSigningOptions.InjectPath.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                Picker("注入目录", selection: $manager.options.injectFolder) {
                    ForEach(FeatherSigningOptions.InjectFolder.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                Toggle("同时注入 App 扩展", isOn: $manager.options.injectIntoExtensions)
                if manager.options.injectionFiles.isEmpty {
                    Text("尚未添加插件文件").font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(manager.options.injectionFiles, id: \.absoluteString) { url in
                        HStack {
                            Image(systemName: "puzzlepiece.extension")
                                .foregroundStyle(.secondary)
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Button(role: .destructive) {
                                SigningService.removeInjection(url)
                                manager.options.injectionFiles.removeAll { $0 == url }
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
                    Label("添加 Dylib", systemImage: "plus")
                }
            }

            Section("应用功能") {
                Toggle("文件共享", isOn: $manager.options.fileSharing)
                Toggle("iTunes 文件共享", isOn: $manager.options.itunesFileSharing)
                Toggle("ProMotion", isOn: $manager.options.proMotion)
                Toggle("游戏模式", isOn: $manager.options.gameMode)
                Toggle("iPad 全屏", isOn: $manager.options.ipadFullscreen)
            }

            Section("移除与修改") {
                Toggle("移除 URL Scheme", isOn: $manager.options.removeURLScheme)
                Toggle("移除内嵌描述文件", isOn: $manager.options.removeProvisioning)
                Toggle("自定义名称同步修改本地化文件", isOn: $manager.options.changeLanguageFilesForCustomDisplayName)
                NavigationLink {
                    FeatherRemovalRulesView(paths: $manager.options.removeFiles)
                } label: {
                    Label("框架与插件移除规则", systemImage: "folder.badge.minus")
                }
            }

            Section("授权") {
                Toggle("合并授权 Entitlements", isOn: $manager.options.mergeEntitlements)
                if let url = manager.options.appEntitlementsFile {
                    Text(url.lastPathComponent).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("尚未选择自定义授权文件").font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("签名后操作") {
                Toggle("签名后安装", isOn: $manager.options.post_installAppAfterSigned)
                Toggle("签名后删除原始应用", isOn: $manager.options.post_deleteAppAfterSigned)
            }

            Section("实验功能") {
                Toggle("替换 Substrate 为 ElleKit", isOn: $manager.options.experiment_replaceSubstrateWithEllekit)
                Toggle("启用 Liquid Glass", isOn: $manager.options.experiment_supportLiquidGlass)
                    .disabled(manager.options.experiment_disableLiquidGlass)
                Toggle("停用 Liquid Glass", isOn: $manager.options.experiment_disableLiquidGlass)
                    .disabled(manager.options.experiment_supportLiquidGlass)
            }
        }
        .navigationTitle("签名默认配置")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $importingDylibs,
            allowedContentTypes: [UTType(filenameExtension: "dylib") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .failure:
                break
            case .success(let urls):
                for url in urls {
                    if let stored = try? SigningService.importDylib(from: url),
                       !manager.options.injectionFiles.contains(stored) {
                        manager.options.injectionFiles.append(stored)
                    }
                }
            }
        }
        .alert("随机标识后缀", isPresented: $showingRandomString) {
            TextField("后缀", text: $randomStringDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let value = randomStringDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { manager.options.ppqString = value }
            }
        }
    }
}

private struct FeatherReplacementRulesView: View {
    let title: String
    @Binding var values: [String: String]
    @State private var newSource = ""
    @State private var newValue = ""
    @State private var showingAdd = false

    var body: some View {
        Form {
            if values.isEmpty {
                Text("暂无替换规则").foregroundStyle(.secondary)
            } else {
                ForEach(values.keys.sorted(), id: \.self) { key in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(key).font(.caption).foregroundStyle(.secondary)
                        TextField("替换为", text: Binding(
                            get: { values[key] ?? "" },
                            set: { values[key] = $0 }
                        ))
                    }
                }
                .onDelete { offsets in
                    let keys = values.keys.sorted()
                    for index in offsets where keys.indices.contains(index) {
                        values.removeValue(forKey: keys[index])
                    }
                }
            }
            Button {
                showingAdd = true
            } label: {
                Label("添加规则", systemImage: "plus")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .alert("添加替换规则", isPresented: $showingAdd) {
            TextField("原名称 / 原标识符", text: $newSource)
            TextField("替换为", text: $newValue)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let source = newSource.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !source.isEmpty && !value.isEmpty { values[source] = value }
                newSource = ""
                newValue = ""
            }
        }
    }
}

private struct FeatherRemovalRulesView: View {
    @Binding var paths: [String]
    @State private var newPath = ""
    @State private var showingAdd = false

    var body: some View {
        Form {
            ForEach(paths, id: \.self) { path in
                Text(path)
            }
            .onDelete { paths.remove(atOffsets: $0) }
            Button {
                showingAdd = true
            } label: {
                Label("添加移除路径", systemImage: "plus")
            }
        }
        .navigationTitle("框架与插件移除规则")
        .navigationBarTitleDisplayMode(.inline)
        .alert("添加路径", isPresented: $showingAdd) {
            TextField("例如 Frameworks/Example.framework", text: $newPath)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let value = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && !paths.contains(value) { paths.append(value) }
                newPath = ""
            }
        }
    }
}

// Feather Settings entry points adapted to iPadn's native services.
// Copyright (C) Feather contributors. See https://github.com/claration/Feather.
struct SigningConfigurationHomeView: View {
    @AppStorage("signing.selectedIPAPath") private var selectedIPAPath = ""

    var body: some View {
        List {
            Section("签名配置") {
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
                NavigationLink {
                    FeatherSigningOptionsView()
                } label: {
                    Label("签名默认配置", systemImage: "slider.horizontal.3")
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}


// Feather-style per-IPA property editor.
private struct SigningPropertyEditorView: View {
    let title: String
    let initialValue: String
    @Binding var value: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        Form {
            TextField(title, text: $draft)
                .textInputAutocapitalization(title == "标识符" ? .never : .words)
                .autocorrectionDisabled(title == "标识符")
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    value = draft
                    dismiss()
                }
            }
        }
        .onAppear { draft = value.isEmpty ? initialValue : value }
    }
}

private struct SigningCustomOptionsView: View {
    let ipaURL: URL?
    let injectionURLs: [URL]
    let onImportDylibs: () -> Void
    let onRemoveDylib: (URL) -> Void

    var body: some View {
        List {
            Section("当前 Dylib") {
                NavigationLink {
                    SigningInjectedDylibsView(
                        title: "当前 Dylib",
                        files: injectionURLs,
                        onImport: onImportDylibs,
                        onRemove: onRemoveDylib
                    )
                } label: {
                    Label("当前 Dylib", systemImage: "curlybraces")
                }
            }
            Section("应用组件") {
                NavigationLink {
                    SigningFrameworksAndPluginsView(ipaURL: ipaURL)
                } label: {
                    Label("框架与插件", systemImage: "puzzlepiece.extension")
                }
                NavigationLink {
                    SigningEntitlementsPlaceholderView()
                } label: {
                    Label("授权", systemImage: "checkmark.seal")
                }
            }
            Section("插件") {
                NavigationLink {
                    SigningInjectedDylibsView(
                        title: "插件",
                        files: injectionURLs,
                        onImport: onImportDylibs,
                        onRemove: onRemoveDylib
                    )
                } label: {
                    Label("插件", systemImage: "shippingbox")
                }
            }
        }
        .navigationTitle("自定义")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SigningInjectedDylibsView: View {
    let title: String
    let files: [URL]
    let onImport: () -> Void
    let onRemove: (URL) -> Void

    var body: some View {
        List {
            if files.isEmpty {
                Text("暂无已导入的动态库").foregroundStyle(.secondary)
            } else {
                ForEach(files, id: \.absoluteString) { url in
                    Text(url.lastPathComponent)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { onRemove(url) } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
            Button(action: onImport) {
                Label("导入 Dylib", systemImage: "plus")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SigningFrameworksAndPluginsView: View {
    let ipaURL: URL?
    @State private var paths: [String] = []
    @StateObject private var manager = FeatherSigningOptionsManager.shared

    var body: some View {
        List {
            if paths.isEmpty {
                Text("未发现框架或插件，或尚未选择 IPA。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(paths, id: \.self) { path in
                    Toggle(path, isOn: Binding(
                        get: { manager.options.removeFiles.contains(path) },
                        set: { enabled in
                            if enabled {
                                if !manager.options.removeFiles.contains(path) {
                                    manager.options.removeFiles.append(path)
                                }
                            } else {
                                manager.options.removeFiles.removeAll { $0 == path }
                            }
                        }
                    ))
                }
            }
        }
        .navigationTitle("框架与插件")
        .navigationBarTitleDisplayMode(.inline)
        .task { loadComponents() }
    }

    private func loadComponents() {
        guard let ipaURL, let archive = try? Archive(url: ipaURL, accessMode: .read) else { return }
        var found = Set<String>()
        for entry in archive {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard let appIndex = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { continue }
            let relative = Array(parts.dropFirst(appIndex + 1))
            guard relative.count >= 2 else { continue }
            if relative[0] == "Frameworks" || relative[0] == "PlugIns" {
                let component = relative[0] + "/" + relative[1]
                found.insert(component)
            }
        }
        paths = found.sorted()
    }
}

private struct SigningEntitlementsPlaceholderView: View {
    @StateObject private var manager = FeatherSigningOptionsManager.shared
    @State private var importing = false

    var body: some View {
        Form {
            if let url = manager.options.appEntitlementsFile {
                LabeledContent("当前授权文件", value: url.lastPathComponent)
            } else {
                Text("尚未选择自定义授权文件").foregroundStyle(.secondary)
            }
            Button {
                importing = true
            } label: {
                Label("选择授权文件", systemImage: "folder")
            }
        }
        .navigationTitle("授权")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [UTType(filenameExtension: "entitlements") ?? .data, UTType(filenameExtension: "plist") ?? .data, .xml],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let source = urls.first else { return }
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            let destinationDirectory = SigningService.rootDirectory.appendingPathComponent("Entitlements", isDirectory: true)
            try? FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            if (try? FileManager.default.copyItem(at: source, to: destination)) != nil {
                manager.options.appEntitlementsFile = destination
            }
        }
    }
}
