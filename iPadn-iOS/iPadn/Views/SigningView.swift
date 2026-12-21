import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI
import ZIPFoundation

@MainActor
final class SigningLogStore: ObservableObject {
    @Published private(set) var lines: [String] = []
    func reset() { lines = [] }
    func append(_ line: String) { lines.append(line) }
}

struct SigningProgressView: View {
    @ObservedObject var logStore: SigningLogStore
    let isFinished: Bool
    let failure: String?
    let onInstall: () -> Void
    let onExit: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if isFinished {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("签名已完成").font(.headline)
                    } else if failure != nil {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        Text("签名失败").font(.headline)
                    } else {
                        ProgressView()
                        Text("正在签名，请保持 iPadn 在前台…").font(.subheadline)
                    }
                    Spacer()
                }
                .padding()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(logStore.lines.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(String(format: "%02d", index + 1))
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                                Text(line)
                                    .foregroundStyle(line.hasPrefix("失败：") ? .red : .primary)
                                    .textSelection(.enabled)
                            }
                            .font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                }
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                Spacer(minLength: 0)
            }
            .safeAreaInset(edge: .bottom) {
                if isFinished {
                    HStack(spacing: 12) {
                        Button(action: onInstall) {
                            Label("立即安装", systemImage: "arrow.down.app")
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Button(action: onExit) {
                            Label("退出", systemImage: "xmark")
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                } else if failure != nil {
                    Button("退出", action: onExit)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.ultraThinMaterial)
                }
            }
            .navigationTitle("签名详情")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(!isFinished && failure == nil)
    }
}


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
    @State private var temporarySigningOptions = FeatherSigningOptionsManager.shared.options
    @State private var certificates: [SigningCertificate] = []
    @State private var selectedCertificateID: String?
    @AppStorage("signing.selectedCertificateID") private var persistedCertificateID = ""
    @State private var certificatePassword = ""
    @State private var showingAddCertificateSheet = false
    @State private var isFetchingRemoteCertificate = false
    @State private var importingIPA = false
    @AppStorage("signing.selectedIPAPath") private var selectedIPAPath = ""
    @State private var selectedApp: SigningAppInfo?
    @AppStorage("signing.customBundleID") private var customBundleID = ""
    @AppStorage("signing.customAppName") private var customAppName = ""
    @AppStorage("signing.customVersion") private var customVersion = ""
    @AppStorage("signing.deviceUDID") private var deviceUDID = ""
    @State private var signedIPAURL: URL?
    @State private var signedApp: SigningAppInfo?
    @State private var signedIconURL: URL?
    @State private var showingSignedInstall = false
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var manager: DownloadManager
    @State private var isSigning = false
    @StateObject private var signingLogStore = SigningLogStore()
    @State private var showingSigningProgress = false
    @State private var signingFinished = false
    @State private var signingFailure: String?
    @State private var errorMessage: String?
    @State private var showingRenameCertificate = false
    @State private var renamingCertificateID: String?
    @State private var certificateNewName = ""
    @State private var injectionURLs = SigningService.loadInjections()
    @State private var importingDylibs = false
    @State private var appIconData: Data?
    @State private var originalAppIconURL: URL?
    @State private var selectedAppIconPhoto: PhotosPickerItem?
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
    
                    Button {
                        showingAddCertificateSheet = true
                    } label: {
                        Text("导入证书")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.purple, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("signing.importCertificate")

                    Button {
                        Task { await fetchRemoteCertificate() }
                    } label: {
                        HStack {
                            if isFetchingRemoteCertificate { ProgressView().tint(.white) }
                            Text(isFetchingRemoteCertificate ? "正在获取证书…" : "远程获取证书")
                                .font(.headline)
                            Spacer()
                            Image(systemName: "icloud.and.arrow.down")
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isFetchingRemoteCertificate)
                    .accessibilityIdentifier("signing.remoteCertificate")
                } header: {
                    Text("签名证书")
                } footer: {
                    Text("证书文件和 P12 密码保存在本机；不会上传到服务器。")
                }
                }
                if workspace == .signing {
                Section("图标修改") {
                    PhotosPicker(selection: $selectedAppIconPhoto, matching: .images, photoLibrary: .shared()) {
                        HStack(spacing: 14) {
                            if let data = appIconData, let image = UIImage(data: data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            } else {
                                AppIcon(url: originalAppIconURL, size: 56)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedIPAURL == nil || isSigning)
                    .accessibilityLabel("选择应用图标")
                    if selectedApp == nil {
                        Button("选择 IPA", systemImage: "folder") {
                            importingIPA = true
                        }
                        .accessibilityIdentifier("signing.chooseIPA")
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

                Section("设备 UDID") {
                    TextField("自动读取失败时可手动输入 UDID", text: $deviceUDID)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    HStack {
                        Button("自动读取") {
                            if let value = SigningService.embeddedDeviceUDID() {
                                deviceUDID = value
                            } else {
                                errorMessage = "当前内置描述文件无法唯一确定设备 UDID。请手动输入，签名流程不受影响。"
                            }
                        }
                        Spacer()
                        Button("获取 UDID") {
                            SigningService.openUDIDLookup()
                        }
                    }
                    .font(.footnote)
                    Text("在 UDID.my 结果页点击“复制”后切回 iPadn，应用会自动读取新复制的 UDID 并填入；iOS 可能询问是否允许粘贴。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

                Section("自定义") {
                    NavigationLink {
                        SigningCustomOptionsView(
                            ipaURL: selectedIPAURL,
                            options: $temporarySigningOptions,
                            injectionURLs: temporarySigningOptions.injectionFiles,
                            onImportDylibs: { importingDylibs = true },
                            onRemoveDylib: { url in
                                SigningService.removeInjection(url)
                                temporarySigningOptions.injectionFiles.removeAll { $0 == url }
                                injectionURLs = SigningService.loadInjections()
                            }
                        )
                    } label: {
                        Label("自定义", systemImage: "slider.horizontal.3")
                    }
                }

                Section("属性") {
                    NavigationLink {
                        FeatherSigningOptionsView(
                            options: $temporarySigningOptions,
                            temporaryOptions: FeatherSigningOptionsManager.shared.options
                        )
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
                            HStack(spacing: 10) {
                                Spacer(minLength: 0)
                                Text("开始签名")
                                Spacer(minLength: 0)
                            }
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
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
                            Label("立即安装", systemImage: "arrow.down.app")
                        }
                        ShareLink(item: signedIPAURL) {
                            Label("导出 / 分享签名 IPA", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
                }
                if workspace == .configuration {
                Section("设备 UDID") {
                    TextField("自动读取失败时可手动输入 UDID", text: $deviceUDID)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    HStack {
                        Button("自动读取") {
                            if let value = SigningService.embeddedDeviceUDID() {
                                deviceUDID = value
                            } else {
                                errorMessage = "当前描述文件无法唯一确定设备 UDID，请手动输入。"
                            }
                        }
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = deviceUDID
                        }
                        .disabled(deviceUDID.isEmpty)
                        Spacer()
                        Button("获取 UDID") {
                            SigningService.openUDIDLookup()
                        }
                    }
                    .font(.footnote)
                    Text("启动 iPadn 时会尝试从内置描述文件自动读取；如果没有唯一设备记录，可在此手动输入。在 UDID.my 结果页点击“复制”后切回 iPadn，也会自动读取新复制的 UDID。iOS 可能询问是否允许粘贴。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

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
.sheet(isPresented: $showingAddCertificateSheet) {
            SigningCertificateAddView { certificate in
                reloadCertificates()
                selectedCertificateID = certificate.id
                persistedCertificateID = certificate.id
                certificatePassword = SigningService.password(for: certificate.id) ?? ""
                signedIPAURL = nil
                signedApp = nil
            }
        }
        .sheet(isPresented: $showingSignedInstall) {
            if let signedIPAURL, let signedApp {
                PackageInstallationView(
                    job: DownloadJob(app: signedApp.installationApp, status: .completed),
                    startsAutomatically: true,
                    packageFileURL: signedIPAURL,
                    packageIconURL: signedIconURL
                )
                .environmentObject(store)
                .environmentObject(manager)
            }
        }
        .fullScreenCover(isPresented: $showingSigningProgress) {
            SigningProgressView(
                logStore: signingLogStore,
                isFinished: signingFinished,
                failure: signingFailure,
                onInstall: {
                    showingSigningProgress = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showingSignedInstall = true
                    }
                },
                onExit: { showingSigningProgress = false }
            )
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
            if deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let detectedUDID = SigningService.embeddedDeviceUDID() {
                deviceUDID = detectedUDID
            }
            if selectedApp == nil, let selectedIPAURL {
                selectedApp = try? SigningIPAInspector.inspect(selectedIPAURL)
                loadOriginalAppIcon(from: selectedIPAURL)
            }
        }
        .onChange(of: selectedAppIconPhoto) { item in
            guard let item else { return }
            Task {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          UIImage(data: data) != nil else {
                        errorMessage = "无法读取所选照片。"
                        return
                    }
                    appIconData = data
                } catch {
                    errorMessage = error.localizedDescription
                }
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
            let app = try SigningIPAInspector.inspect(url)
            selectedIPAPath = url.path
            selectedApp = app
            loadOriginalAppIcon(from: url)
            temporarySigningOptions = FeatherSigningOptionsManager.shared.options
            appIconData = nil
            customBundleID = ""
            customAppName = ""
            customVersion = ""
            signedIPAURL = nil
            signedApp = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadOriginalAppIcon(from ipaURL: URL) {
        let destinationDirectory = SigningService.rootDirectory.appendingPathComponent("SigningIcons", isDirectory: true)
        let destination = destinationDirectory.appendingPathComponent(ipaURL.lastPathComponent + ".png")
        if FileManager.default.fileExists(atPath: destination.path) {
            originalAppIconURL = destination
            return
        }
        do {
            guard let data = try SigningIPAInspector.iconPNG(from: ipaURL), !data.isEmpty else {
                originalAppIconURL = nil
                return
            }
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            originalAppIconURL = destination
        } catch {
            originalAppIconURL = nil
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
                let app = try SigningIPAInspector.inspect(url)
                selectedIPAPath = url.path
                selectedApp = app
                loadOriginalAppIcon(from: url)
                temporarySigningOptions = FeatherSigningOptionsManager.shared.options
                appIconData = nil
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
        var featherDefaults = temporarySigningOptions
        let hadUnsupportedDynamicProtection = featherDefaults.dynamicProtection
        let hadUnsupportedElleKit = featherDefaults.experiment_replaceSubstrateWithEllekit
        let hadUnsupportedOnlyModify = featherDefaults.signingOption == .onlyModify
        featherDefaults.dynamicProtection = false
        featherDefaults.experiment_replaceSubstrateWithEllekit = false
        if hadUnsupportedOnlyModify { featherDefaults.signingOption = .default }
        temporarySigningOptions = featherDefaults
        let dylibsToInject = Array(Set(injectionURLs + featherDefaults.injectionFiles))
        let shouldInjectIntoExtensions = injectIntoExtensions
        let iconDataToApply = appIconData
        let filesToRemove = featherDefaults.removeFiles
        var effectiveBundleID = bundleID.isEmpty ? (featherDefaults.appIdentifier ?? "") : bundleID
        if bundleID.isEmpty,
           let originalIdentifier = selectedApp?.bundleID,
           let replacement = featherDefaults.identifiers[originalIdentifier] {
            effectiveBundleID = replacement
        }
        if featherDefaults.ppqProtection,
           !effectiveBundleID.isEmpty,
           !featherDefaults.ppqString.isEmpty {
            let suffix = featherDefaults.ppqString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty && !effectiveBundleID.hasSuffix("." + suffix) {
                effectiveBundleID += "." + suffix
            }
        }
        var effectiveAppName = appName.isEmpty ? (featherDefaults.appName ?? "") : appName
        if effectiveAppName.isEmpty,
           let originalName = selectedApp?.name,
           let replacement = featherDefaults.displayNames[originalName] {
            effectiveAppName = replacement
        }
        let effectiveVersion = version.isEmpty ? (featherDefaults.appVersion ?? "") : version
        let effectiveInjectIntoExtensions = shouldInjectIntoExtensions || featherDefaults.injectIntoExtensions
        let shouldInstallAfterSigning = featherDefaults.post_installAppAfterSigned
        let shouldDeleteSourceAfterSigning = featherDefaults.post_deleteAppAfterSigned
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
            removeFiles: featherDefaults.removeFiles,
            injectPath: featherDefaults.injectPath.rawValue,
            injectFolder: featherDefaults.injectFolder.rawValue,
            disInjectionFiles: featherDefaults.disInjectionFiles,
            appEntitlementsURL: featherDefaults.appEntitlementsFile,
            mergeEntitlements: featherDefaults.mergeEntitlements && featherDefaults.appEntitlementsFile != nil,
            identifierReplacements: featherDefaults.identifiers,
            displayNameReplacements: featherDefaults.displayNames,
            localizedDisplayName: effectiveAppName,
            changeLocalizedDisplayName: featherDefaults.changeLanguageFilesForCustomDisplayName,
            disableLiquidGlass: featherDefaults.experiment_disableLiquidGlass,
            supportLiquidGlass: featherDefaults.experiment_supportLiquidGlass
        )
        isSigning = true
        signedIPAURL = nil
        signedApp = nil
        signedIconURL = nil
        signingLogStore.reset()
        signingLogStore.append("开始签名：\(source.lastPathComponent)")
        if hadUnsupportedDynamicProtection {
            signingLogStore.append("提示：动态保护尚未实现，本次已安全忽略。")
        }
        if hadUnsupportedElleKit {
            signingLogStore.append("提示：ElleKit 组件未集成，本次未执行替换。")
        }
        if hadUnsupportedOnlyModify {
            signingLogStore.append("提示：仅修改模式尚未实现，已自动回退到完整签名。")
        }
        signingFinished = false
        signingFailure = nil
        showingSigningProgress = true
        Task {
            do {
                let logStore = signingLogStore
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
                        removeFiles: filesToRemove,
                        progress: { message in
                            Task { @MainActor in logStore.append(message) }
                        }
                    )
                }.value
                signedIPAURL = output
                signedApp = try SigningIPAInspector.inspect(output)
                signedIconURL = SigningLibraryIconCache.iconURL(for: output)
                signingLogStore.append("签名完成，文件已保存到已签名资源库。")
                if shouldDeleteSourceAfterSigning {
                    if SigningService.deleteManagedIPA(at: source) {
                        signingLogStore.append("已按设置删除 iPadn 管理目录中的原始 IPA。")
                    } else {
                        signingLogStore.append("未删除原始 IPA：源文件不在 iPadn 签名管理目录内，已保留以避免误删外部文件。")
                    }
                }
                signingFinished = true
                if shouldInstallAfterSigning {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        showingSigningProgress = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showingSignedInstall = true
                        }
                    }
                }
            } catch {
                signingFailure = error.localizedDescription
                signingLogStore.append("失败：\(error.localizedDescription)")
            }
            isSigning = false
        }
    }

    @MainActor
    private func fetchRemoteCertificate() async {
        guard !isFetchingRemoteCertificate else { return }
        let enteredUDID = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let udid = enteredUDID.isEmpty ? (SigningService.embeddedDeviceUDID() ?? "") : enteredUDID
        guard SigningService.isValidDeviceUDID(udid) else {
            errorMessage = "没有可用的有效设备 UDID。请在签名页面或配置页面手动输入，或使用“获取 UDID”后再试。"
            return
        }
        deviceUDID = udid.uppercased()

        isFetchingRemoteCertificate = true
        defer { isFetchingRemoteCertificate = false }

        do {
            guard let url = URL(string: "https://cert-api-proxy.hongchadaren.workers.dev/") else {
                throw NSError(domain: "RemoteCertificate", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "代理服务器地址无效。"
                ])
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["udid": udid])

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "RemoteCertificate", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "无法读取代理服务器响应。"
                ])
            }
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "RemoteCertificate", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: "代理服务器返回的数据格式无效（HTTP \(http.statusCode)）。"
                ])
            }
            let code = (result["code"] as? NSNumber)?.intValue
                ?? Int(result["code"] as? String ?? "") ?? Int.min
            let message = (result["msg"] as? String)
                ?? (result["message"] as? String)
                ?? ((result["data"] as? [String: Any])?["error"] as? String)
                ?? "远程获取失败，服务器未提供错误信息。"
            guard (200..<300).contains(http.statusCode), code == 1 else {
                throw NSError(domain: "RemoteCertificate", code: code, userInfo: [
                    NSLocalizedDescriptionKey: message
                ])
            }
            guard let payload = result["data"] as? [String: Any],
                  let p12Text = payload["p12"] as? String,
                  let profileText = payload["mobileprovision"] as? String,
                  let p12Data = Data(base64Encoded: p12Text, options: [.ignoreUnknownCharacters]),
                  let profileData = Data(base64Encoded: profileText, options: [.ignoreUnknownCharacters]),
                  !p12Data.isEmpty, !profileData.isEmpty else {
                throw NSError(domain: "RemoteCertificate", code: 13, userInfo: [
                    NSLocalizedDescriptionKey: "接口未返回完整证书：缺少 P12 或描述文件。"
                ])
            }
            if let state = payload["state"] as? Bool, !state {
                throw NSError(domain: "RemoteCertificate", code: 14, userInfo: [
                    NSLocalizedDescriptionKey: "该证书当前不可用，未导入本地证书库。"
                ])
            }
            if let status = payload["status"] as? String, status != "normal" {
                throw NSError(domain: "RemoteCertificate", code: 15, userInfo: [
                    NSLocalizedDescriptionKey: "证书状态为 \(status)，暂不能导入。"
                ])
            }

            let password = payload["p12_password"] as? String ?? "1"
            let name = ((payload["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "远程证书"
            let temporaryDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("iPadn-RemoteCert-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
            let p12URL = temporaryDirectory.appendingPathComponent(name + ".p12")
            let profileURL = temporaryDirectory.appendingPathComponent(name + ".mobileprovision")
            try p12Data.write(to: p12URL, options: .atomic)
            try profileData.write(to: profileURL, options: .atomic)
            let imported = try SigningService.importCertificate(
                p12URL: p12URL,
                profileURL: profileURL,
                password: password
            )
            if imported.name != name {
                try SigningService.renameCertificate(imported, to: name)
            }
            reloadCertificates()
            selectedCertificateID = imported.id
            certificatePassword = password
            errorMessage = "远程证书和描述文件已成功导入。\nUDID：\(udid)"
        } catch {
            errorMessage = "远程获取失败：\(error.localizedDescription)"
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
    @Binding private var options: FeatherSigningOptions
    private let temporaryOptions: FeatherSigningOptions?
    @State private var importingDylibs = false
    @State private var showingRandomString = false
    @State private var randomStringDraft = ""

    init() {
        let manager = FeatherSigningOptionsManager.shared
        _options = Binding(get: { manager.options }, set: { manager.options = $0 })
        temporaryOptions = nil
    }

    init(options: Binding<FeatherSigningOptions>, temporaryOptions: FeatherSigningOptions? = nil) {
        _options = options
        self.temporaryOptions = temporaryOptions
    }

    private func optionalText(_ keyPath: WritableKeyPath<FeatherSigningOptions, String?>) -> Binding<String> {
        Binding(
            get: { options[keyPath: keyPath] ?? "" },
            set: { options[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func toggle(_ title: String, systemImage: String, value: WritableKeyPath<FeatherSigningOptions, Bool>) -> some View {
        Toggle(isOn: Binding(
            get: { options[keyPath: value] },
            set: { options[keyPath: value] = $0 }
        )) {
            Label(title, systemImage: systemImage)
        }
    }

    private var protectionSection: some View {
        Section {
            toggle("PPQ 保护", systemImage: "shield", value: \.ppqProtection)
            Label("动态保护（暂未实现）", systemImage: "shield.lefthalf.filled")
                .foregroundStyle(.secondary)
            Text("动态保护目前没有可用的稳定实现，因此不提供可误开启的开关。基础 PPQ 保护会将随机后缀加入应用标识符。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Text("随机标识后缀")
                Spacer()
                Text(options.ppqString).foregroundStyle(.secondary)
                Button("Edit") {
                    randomStringDraft = options.ppqString
                    showingRandomString = true
                }
            }
            NavigationLink {
                FeatherReplacementRulesView(title: "标识符替换规则", values: $options.identifiers)
            } label: {
                Label("标识符替换规则", systemImage: "person.text.rectangle")
            }
            NavigationLink {
                FeatherReplacementRulesView(title: "应用名称替换规则", values: $options.displayNames)
            } label: {
                Label("应用名称替换规则", systemImage: "character.cursor.ibeam")
            }
        } header: {
            Text("保护")
        } footer: {
            Text("启用保护后会为应用标识符添加随机字符串，以降低 Apple ID 被标记的风险。替换规则按原应用标识符或名称匹配。")
        }
    }

    private var generalSection: some View {
        Section("一般") {
            Picker(selection: $options.appAppearance) {
                ForEach(FeatherSigningOptions.AppAppearance.allCases, id: \.self) {
                    Text($0.localizedDescription).tag($0)
                }
            } label: { Label("外观", systemImage: "paintpalette") }
            Picker(selection: $options.minimumAppRequirement) {
                ForEach(FeatherSigningOptions.MinimumAppRequirement.allCases, id: \.self) {
                    Text($0.localizedDescription).tag($0)
                }
            } label: { Label("最低版本要求", systemImage: "ruler") }
        }
    }

    private var signingTypeSection: some View {
        Section {
            Picker(selection: $options.signingOption) {
                ForEach(FeatherSigningOptions.SigningOption.allCases.filter { $0 != .onlyModify }, id: \.self) {
                    Text($0.localizedDescription).tag($0)
                }
            } label: { Label("签名类型", systemImage: "signature") }
            Text("“仅修改”模式尚未实现，暂时不提供选择；当前仅保留完整签名流程。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var injectionSection: some View {
        Section("插件") {
            Picker("注入路径", selection: $options.injectPath) {
                ForEach(FeatherSigningOptions.InjectPath.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("注入目录", selection: $options.injectFolder) {
                ForEach(FeatherSigningOptions.InjectFolder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            toggle("注入到扩展", systemImage: "syringe", value: \.injectIntoExtensions)
            NavigationLink {
                FeatherRemovalRulesView(paths: $options.disInjectionFiles)
            } label: {
                Label("移除已有 Dylib 加载路径", systemImage: "minus.circle")
            }
            if options.injectionFiles.isEmpty {
                Text("未选择文件。").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(options.injectionFiles, id: \.absoluteString) { url in
                    Text(url.lastPathComponent)
                        .swipeActions {
                            Button(role: .destructive) {
                                SigningService.removeInjection(url)
                                options.injectionFiles.removeAll { $0 == url }
                            } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            Button { importingDylibs = true } label: {
                Label("添加 Dylib", systemImage: "plus")
            }
        }
    }

    private var appFeaturesSection: some View {
        Section("应用特性") {
            toggle("文件共享", systemImage: "folder.badge.person.crop", value: \.fileSharing)
            toggle("iTunes 文件共享", systemImage: "music.note.list", value: \.itunesFileSharing)
            toggle("Pro Motion", systemImage: "speedometer", value: \.proMotion)
            toggle("游戏模式", systemImage: "gamecontroller", value: \.gameMode)
            toggle("iPad 全屏", systemImage: "ipad.landscape", value: \.ipadFullscreen)
        }
    }

    private var deletionSection: some View {
        Section {
            toggle("移除 URL Scheme", systemImage: "ellipsis.curlybraces", value: \.removeURLScheme)
            toggle("移除描述文件", systemImage: "doc.badge.gearshape", value: \.removeProvisioning)
        } header: { Text("删除") } footer: {
            Text("移除描述文件后，签名时不会将其嵌入 App 中，从而降低被检测到的风险。")
        }
    }

    private var localizationSection: some View {
        Section {
            toggle("强制本地化标题", systemImage: "character.bubble", value: \.changeLanguageFilesForCustomDisplayName)
        } footer: {
            Text("需要先在“应用信息”中填写自定义名称。启用后会将该名称同步写入主应用各语言目录的 InfoPlist.strings。")
        }
    }

    private var postSigningSection: some View {
        Section {
            toggle("签名后安装", systemImage: "arrow.down.circle", value: \.post_installAppAfterSigned)
            toggle("签名后删除源 IPA", systemImage: "trash", value: \.post_deleteAppAfterSigned)
        } header: {
            Text("签名后配置")
        } footer: {
            Text("签名后安装会自动打开 iPadn 安装流程。删除选项仅删除 iPadn 自己管理目录中的源 IPA；外部文件和 iCloud 文件会保留，避免误删。")
        }
    }

    private var entitlementsSection: some View {
        Section {
            if options.appEntitlementsFile != nil {
                toggle("合并授权 Entitlements", systemImage: "doc.plaintext", value: \.mergeEntitlements)
            } else {
                Label("合并授权（请先导入文件）", systemImage: "doc.plaintext")
                    .foregroundStyle(.secondary)
            }
            if options.appEntitlementsFile == nil {
                Text("请先在“自定义 → 应用组件 → 授权”中导入 entitlements 文件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("启用后会将自定义授权合并到证书描述文件的授权集合中；关闭时则直接使用自定义授权文件。")
        }
    }

    private var experimentalSection: some View {
        Section {
            Label("ElleKit 替换 Substrate（未集成组件）", systemImage: "pencil")
                .foregroundStyle(.secondary)
            toggle("停用 Liquid Glass", systemImage: "18.circle", value: \.experiment_disableLiquidGlass)
                .disabled(options.experiment_supportLiquidGlass)
            toggle("启用 Liquid Glass", systemImage: "26.circle", value: \.experiment_supportLiquidGlass)
                .disabled(options.experiment_disableLiquidGlass)
            Text("ElleKit 二进制尚未集成到 iPadn，暂时禁用此项。Liquid Glass 选项会修改 Info.plist 中的 UIDesignRequiresCompatibility。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("实验性")
        } footer: {
            Text("Liquid Glass 设置属于实验性兼容标记，不保证应用自身实现或系统版本一定支持。")
        }
    }

    var body: some View {
        Form {
            if temporaryOptions == nil { protectionSection }
            generalSection
            signingTypeSection
            if temporaryOptions == nil { injectionSection }
            appFeaturesSection
            deletionSection
            localizationSection
            postSigningSection
            entitlementsSection
            experimentalSection
        }
        .navigationTitle(temporaryOptions == nil ? "签名选项" : "Properties")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if options.signingOption == .onlyModify { options.signingOption = .default }
            if options.dynamicProtection { options.dynamicProtection = false }
            if options.experiment_replaceSubstrateWithEllekit {
                options.experiment_replaceSubstrateWithEllekit = false
            }
        }
        .fileImporter(
            isPresented: $importingDylibs,
            allowedContentTypes: [UTType(filenameExtension: "dylib") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                if let stored = try? SigningService.importDylib(from: url), !options.injectionFiles.contains(stored) {
                    options.injectionFiles.append(stored)
                }
            }
        }
        .alert("随机标识后缀", isPresented: $showingRandomString) {
            TextField("后缀", text: $randomStringDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let value = randomStringDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { options.ppqString = value }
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
    @AppStorage("signing.deviceUDID") private var deviceUDID = ""

    var body: some View {
        List {
            Section("设备 UDID") {
                TextField("自动读取失败时可手动输入 UDID", text: $deviceUDID)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                HStack {
                    Button("自动读取") {
                        if let value = SigningService.embeddedDeviceUDID() {
                            deviceUDID = value
                        }
                    }
                    Spacer()
                    Button("复制") {
                        UIPasteboard.general.string = deviceUDID
                    }
                    .disabled(deviceUDID.isEmpty)
                    Spacer()
                    Button("获取 UDID") {
                        if let url = URL(string: "https://udid.my") { UIApplication.shared.open(url) }
                    }
                }
                .font(.footnote)
                Text("自动读取仅适用于内置描述文件包含唯一设备 UDID 的情况；读取失败时可直接手动输入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
    @Binding var options: FeatherSigningOptions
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
                    SigningFrameworksAndPluginsView(ipaURL: ipaURL, options: $options)
                } label: {
                    Label("框架与插件", systemImage: "puzzlepiece.extension")
                }
                NavigationLink {
                    SigningEntitlementsPlaceholderView(options: $options)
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
    @Binding var options: FeatherSigningOptions
    @State private var paths: [String] = []

    var body: some View {
        List {
            if paths.isEmpty {
                Text("未发现框架或插件，或尚未选择 IPA。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(paths, id: \.self) { path in
                    Toggle(path, isOn: Binding(
                        get: { options.removeFiles.contains(path) },
                        set: { enabled in
                            if enabled {
                                if !options.removeFiles.contains(path) {
                                    options.removeFiles.append(path)
                                }
                            } else {
                                options.removeFiles.removeAll { $0 == path }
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
    @Binding var options: FeatherSigningOptions
    @State private var importing = false

    var body: some View {
        Form {
            if let url = options.appEntitlementsFile {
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
                options.appEntitlementsFile = destination
            }
        }
    }
}


// Feather certificate import flow adapted to iPadn's local SigningService.
// Copyright (C) Feather contributors. See https://github.com/claration/Feather.
private extension UTType {
    static let pkcs12Certificate = UTType(importedAs: "com.rsa.pkcs-12", conformingTo: .data)
    static let mobileProvisionProfile = UTType(importedAs: "com.apple.mobileprovision", conformingTo: .data)
}

private struct SigningCertificateAddView: View {
    @Environment(\.dismiss) private var dismiss
    let onImported: (SigningCertificate) -> Void

    @State private var p12URL: URL?
    @State private var profileURL: URL?
    @State private var p12Password = ""
    @State private var nickname = ""
    @State private var isFileImporterPresented = false
    @State private var isImportingProfile = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var canSave: Bool { p12URL != nil && profileURL != nil && !isSaving }

    var body: some View {
        NavigationStack {
            Form {
                Section("文件") {
                    importRow(title: "导入证书文件", file: p12URL) {
                        isImportingProfile = false
                        isFileImporterPresented = true
                    }
                    importRow(title: "导入描述文件", file: profileURL) {
                        isImportingProfile = true
                        isFileImporterPresented = true
                    }
                }
                Section {
                    SecureField("输入密码", text: $p12Password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("密码")
                } footer: {
                    Text("输入你的私钥的密码。没有密码则留空。")
                }
                Section {
                    TextField("昵称（可选）", text: $nickname)
                        .textInputAutocapitalization(.words)
                }
            }
            .navigationTitle("新证书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        saveCertificate()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [isImportingProfile ? .mobileProvisionProfile : .pkcs12Certificate],
            allowsMultipleSelection: false
        ) { result in
            handleFileResult(result, isProfile: isImportingProfile)
        }
        .alert("证书导入失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func importRow(title: String, file: URL?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(file?.lastPathComponent ?? title)
                    .foregroundStyle(file == nil ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if file != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(file != nil)
    }

    private func handleFileResult(_ result: Result<[URL], Error>, isProfile: Bool) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let expected = isProfile ? "mobileprovision" : "p12"
            guard url.pathExtension.lowercased() == expected else {
                errorMessage = isProfile ? "请选择 .mobileprovision 描述文件。" : "请选择 .p12 证书文件。"
                return
            }
            if isProfile { profileURL = url } else { p12URL = url }
        }
    }

    private func saveCertificate() {
        guard let p12URL, let profileURL else { return }
        isSaving = true
        let password = p12Password
        let customName = nickname.trimmingCharacters(in: .whitespacesAndNewlines)

        Task {
            do {
                let certificate = try await Task.detached(priority: .userInitiated) {
                    let imported = try SigningService.importCertificate(
                        p12URL: p12URL,
                        profileURL: profileURL,
                        password: password
                    )
                    if !customName.isEmpty {
                        try SigningService.renameCertificate(imported, to: customName)
                    }
                    return SigningService.loadCertificates().first(where: { $0.id == imported.id }) ?? imported
                }.value
                onImported(certificate)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}
