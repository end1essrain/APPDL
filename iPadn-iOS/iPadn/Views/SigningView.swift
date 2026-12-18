import SwiftUI
import UniformTypeIdentifiers

struct SigningView: View {
    @State private var certificates: [SigningCertificate] = []
    @State private var selectedCertificateID: String?
    @State private var certificatePassword = ""
    @State private var pendingP12URL: URL?
    @State private var pendingProfileURL: URL?
    @State private var pendingScopedURLs: [URL] = []
    @State private var importingCertificate = false
    @State private var importingIPA = false
    @State private var showingPasswordSheet = false
    @State private var selectedIPAURL: URL?
    @State private var selectedApp: StoreApp?
    @State private var customBundleID = ""
    @State private var customAppName = ""
    @State private var customVersion = ""
    @State private var signedIPAURL: URL?
    @State private var signedApp: StoreApp?
    @State private var showingSignedInstall = false
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var manager: DownloadManager
    @State private var isSigning = false
    @State private var errorMessage: String?

    private var selectedCertificate: SigningCertificate? {
        certificates.first { $0.id == selectedCertificateID } ?? certificates.first
    }

    var body: some View {
        List {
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
                                }
                                Spacer()
                                if certificate.isExpired {
                                    Text("已过期").font(.caption).foregroundStyle(.red)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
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

            Section("资源库与软件源") {
                NavigationLink {
                    SigningLibraryView { url in
                        selectIPAForSigning(url)
                    }
                } label: {
                    Label("资源库", systemImage: "square.stack.3d.up")
                }

                NavigationLink {
                    SigningSourcesView { url in
                        selectIPAForSigning(url)
                    }
                } label: {
                    Label("软件源", systemImage: "shippingbox")
                }
            }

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

            Section("签名选项") {
                TextField("应用名称（留空则保持原样）", text: $customAppName)
                TextField("Bundle ID（留空则保持原样）", text: $customBundleID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("版本号（留空则保持原样）", text: $customVersion)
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
        .navigationTitle("签名")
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
        .onAppear(perform: reloadCertificates)
        .onChange(of: selectedCertificateID) { newValue in
            if let newValue { certificatePassword = SigningService.password(for: newValue) ?? "" }
        }
    }

    private func selectIPAForSigning(_ url: URL) {
        do {
            let app = try PackageService.inspect(url)
            selectedIPAURL = url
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
            selectedCertificateID = certificates.first?.id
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
                selectedIPAURL = url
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
                        customVersion: version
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
