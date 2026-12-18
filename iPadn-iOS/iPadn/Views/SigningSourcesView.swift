import Foundation
import SwiftUI

/// A locally stored AltStore-compatible repository. Repository contents are
/// refreshed on demand; certificates and signing credentials are never sent.
struct SigningSourceRecord: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: URL
    var iconURL: URL?
    var apps: [SigningSourceApp]
    var refreshedAt: Date
}

struct SigningSourceApp: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var bundleIdentifier: String
    var developer: String?
    var subtitle: String?
    var description: String?
    var iconURL: URL?
    var screenshots: [URL]
    var versions: [SigningSourceVersion]

    var latestVersion: SigningSourceVersion? { versions.first }
}

struct SigningSourceVersion: Codable, Identifiable, Hashable {
    var id: String
    var version: String
    var date: String?
    var downloadURL: URL?
    var size: Int64?
    var minimumOS: String?
    var description: String?
}

enum SigningSourceError: LocalizedError {
    case invalidURL
    case invalidResponse
    case invalidRepository
    case repositoryHasNoApps
    case downloadUnavailable
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "请输入有效的 HTTP 或 HTTPS 软件源地址。"
        case .invalidResponse: return "软件源服务器返回了无效响应。"
        case .invalidRepository: return "无法识别该软件源，请确认它是 AltStore 格式的软件源。"
        case .repositoryHasNoApps: return "该软件源没有可用的应用列表。"
        case .downloadUnavailable: return "这个应用没有提供可下载的 IPA。"
        case .downloadFailed: return "下载失败，请检查网络或软件源地址。"
        }
    }
}

enum SigningSourceService {
    private static var directory: URL {
        SigningService.rootDirectory.appendingPathComponent("Sources", isDirectory: true)
    }

    private static var indexURL: URL {
        directory.appendingPathComponent("repositories.json")
    }

    static func load() -> [SigningSourceRecord] {
        guard let data = try? Data(contentsOf: indexURL),
              let sources = try? JSONDecoder().decode([SigningSourceRecord].self, from: data) else {
            return []
        }
        return sources.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func save(_ sources: [SigningSourceRecord]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(sources).write(to: indexURL, options: .atomic)
    }

    static func validatedURL(_ value: String) throws -> URL {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              url.host != nil else {
            throw SigningSourceError.invalidURL
        }
        return url
    }

    static func fetchRepository(at url: URL) async throws -> SigningSourceRecord {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              data.count <= 20 * 1024 * 1024 else {
            throw SigningSourceError.invalidResponse
        }
        return try parseRepository(data, url: url)
    }

    static func parseRepository(_ data: Data, url: URL) throws -> SigningSourceRecord {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SigningSourceError.invalidRepository
        }
        guard let rawApps = root["apps"] as? [[String: Any]] else {
            throw SigningSourceError.invalidRepository
        }

        let apps = rawApps.compactMap(parseApp)
        guard !apps.isEmpty else { throw SigningSourceError.repositoryHasNoApps }

        let identifier = (root["identifier"] as? String)
            ?? (root["id"] as? String)
            ?? url.absoluteString
        let name = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SigningSourceRecord(
            id: identifier.isEmpty ? url.absoluteString : identifier,
            name: (name?.isEmpty == false ? name! : (url.host ?? "未命名软件源")),
            url: url,
            iconURL: parseURL(root["iconURL"] ?? root["icon"]),
            apps: apps,
            refreshedAt: Date()
        )
    }

    private static func parseApp(_ raw: [String: Any]) -> SigningSourceApp? {
        let name = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return nil }
        let bundle = (raw["bundleIdentifier"] as? String)
            ?? (raw["bundleID"] as? String)
            ?? (raw["identifier"] as? String)
            ?? (raw["id"] as? String)
            ?? name
        let rawVersions = raw["versions"] as? [[String: Any]] ?? []
        var versions = rawVersions.compactMap(parseVersion)
        if versions.isEmpty, let download = parseURL(raw["downloadURL"] ?? raw["url"]) {
            versions = [SigningSourceVersion(
                id: (raw["version"] as? String) ?? download.absoluteString,
                version: (raw["version"] as? String) ?? "未知版本",
                date: raw["versionDate"] as? String ?? raw["date"] as? String,
                downloadURL: download,
                size: (raw["size"] as? NSNumber)?.int64Value,
                minimumOS: raw["minOSVersion"] as? String,
                description: raw["localizedDescription"] as? String
            )]
        }
        let screenshots = (raw["screenshotURLs"] as? [Any] ?? [])
            .compactMap(parseURL)
        return SigningSourceApp(
            id: bundle,
            name: name,
            bundleIdentifier: bundle,
            developer: raw["developerName"] as? String ?? raw["developer"] as? String,
            subtitle: raw["subtitle"] as? String,
            description: raw["localizedDescription"] as? String ?? raw["description"] as? String,
            iconURL: parseURL(raw["iconURL"] ?? raw["icon"]),
            screenshots: screenshots,
            versions: versions
        )
    }

    private static func parseVersion(_ raw: [String: Any]) -> SigningSourceVersion? {
        guard let download = parseURL(raw["downloadURL"] ?? raw["url"]) else { return nil }
        let version = (raw["version"] as? String) ?? (raw["versionString"] as? String) ?? "未知版本"
        return SigningSourceVersion(
            id: (raw["buildVersion"] as? String) ?? version + "|" + download.absoluteString,
            version: version,
            date: raw["date"] as? String ?? raw["versionDate"] as? String,
            downloadURL: download,
            size: (raw["size"] as? NSNumber)?.int64Value,
            minimumOS: raw["minOSVersion"] as? String ?? raw["minimumOSVersion"] as? String,
            description: raw["localizedDescription"] as? String ?? raw["description"] as? String
        )
    }

    private static func parseURL(_ value: Any?) -> URL? {
        guard let string = value as? String,
              let url = URL(string: string),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }

    static func download(_ app: SigningSourceApp) async throws -> URL {
        guard let remoteURL = app.latestVersion?.downloadURL else {
            throw SigningSourceError.downloadUnavailable
        }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 120
        let (temporaryURL, response) = try await URLSession.shared.download(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            throw SigningSourceError.downloadFailed
        }
        let library = SigningService.rootDirectory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let safeName = app.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        var destination = library.appendingPathComponent(safeName).appendingPathExtension("ipa")
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = library.appendingPathComponent(safeName + "-" + String(UUID().uuidString.prefix(8))).appendingPathExtension("ipa")
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }
}

@MainActor
final class SigningSourcesModel: ObservableObject {
    @Published private(set) var sources = SigningSourceService.load()
    @Published var isWorking = false

    func add(_ value: String) async throws {
        let url = try SigningSourceService.validatedURL(value)
        isWorking = true
        defer { isWorking = false }
        let fetched = try await SigningSourceService.fetchRepository(at: url)
        var updated = sources.filter { $0.url != url && $0.id != fetched.id }
        updated.append(fetched)
        try SigningSourceService.save(updated)
        sources = updated.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func refresh(_ source: SigningSourceRecord) async throws -> SigningSourceRecord {
        let fetched = try await SigningSourceService.fetchRepository(at: source.url)
        var updated = sources.filter { $0.id != source.id && $0.url != source.url }
        updated.append(fetched)
        try SigningSourceService.save(updated)
        sources = updated.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return fetched
    }

    func refreshAll() async {
        for source in sources {
            _ = try? await refresh(source)
        }
    }

    func remove(_ source: SigningSourceRecord) {
        let updated = sources.filter { $0.id != source.id }
        try? SigningSourceService.save(updated)
        sources = updated
    }
}

struct SigningSourcesView: View {
    @StateObject private var model = SigningSourcesModel()
    @State private var sourceURL = ""
    @State private var errorMessage: String?
    var onImportIPA: (URL) -> Void = { _ in }

    var body: some View {
        List {
            Section("添加软件源") {
                TextField("输入 AltStore 软件源 URL", text: $sourceURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task {
                        do {
                            try await model.add(sourceURL)
                            sourceURL = ""
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label(model.isWorking ? "正在获取软件源…" : "添加并验证", systemImage: "plus.circle")
                }
                .disabled(model.isWorking || sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("已添加的软件源") {
                if model.sources.isEmpty {
                    VStack(spacing: 8) { Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary); Text("暂无软件源").font(.headline); Text("添加 AltStore 格式的软件源后，可浏览应用并下载 IPA。").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }.frame(maxWidth: .infinity).padding(.vertical, 18)
                } else {
                    ForEach(model.sources) { source in
                        NavigationLink {
                            SigningSourceDetailView(source: source, model: model, onImportIPA: onImportIPA)
                        } label: {
                            HStack(spacing: 12) {
                                if let iconURL = source.iconURL {
                                    AsyncImage(url: iconURL) { image in
                                        image.resizable().scaledToFit()
                                    } placeholder: {
                                        Image(systemName: "shippingbox")
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 42, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                } else {
                                    Image(systemName: "shippingbox")
                                        .font(.title2)
                                        .frame(width: 42, height: 42)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(source.name).font(.headline)
                                    Text("\(source.apps.count) 个应用 · 更新于 \(source.refreshedAt.formatted(date: .numeric, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { model.remove(source) }
                        }
                    }
                }
            }
        }
        .navigationTitle("软件源")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshAll() }
        .alert("软件源", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}

struct SigningSourceDetailView: View {
    @State private var source: SigningSourceRecord
    @ObservedObject var model: SigningSourcesModel
    @State private var errorMessage: String?
    var onImportIPA: (URL) -> Void

    init(source: SigningSourceRecord, model: SigningSourcesModel, onImportIPA: @escaping (URL) -> Void) {
        _source = State(initialValue: source)
        self.model = model
        self.onImportIPA = onImportIPA
    }

    var body: some View {
        List {
            Section {
                Text(source.name).font(.title3.weight(.semibold))
                Text(source.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Label("\(source.apps.count) 个应用", systemImage: "square.grid.2x2")
                    .font(.subheadline)
            }

            Section("应用") {
                ForEach(source.apps) { app in
                    NavigationLink {
                        SigningSourceAppDetailView(app: app, onImportIPA: onImportIPA)
                    } label: {
                        HStack(spacing: 12) {
                            if let iconURL = app.iconURL {
                                AsyncImage(url: iconURL) { image in
                                    image.resizable().scaledToFit()
                                } placeholder: {
                                    Image(systemName: "app")
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            } else {
                                Image(systemName: "app")
                                    .font(.title2)
                                    .frame(width: 48, height: 48)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(app.name).font(.headline)
                                Text(app.developer ?? app.bundleIdentifier)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let version = app.latestVersion?.version {
                                    Text("版本 \(version)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("源应用")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task {
                        do { source = try await model.refresh(source) }
                        catch { errorMessage = error.localizedDescription }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isWorking)
            }
        }
        .alert("刷新软件源", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}

struct SigningSourceAppDetailView: View {
    let app: SigningSourceApp
    var onImportIPA: (URL) -> Void
    @State private var isDownloading = false
    @State private var downloadedURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    if let iconURL = app.iconURL {
                        AsyncImage(url: iconURL) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Image(systemName: "app").foregroundStyle(.secondary)
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app.name).font(.title3.weight(.semibold))
                        Text(app.developer ?? "未知开发者").font(.subheadline).foregroundStyle(.secondary)
                        Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let description = app.description, !description.isEmpty {
                    Text(description).font(.body)
                }
            }

            Section("版本") {
                ForEach(app.versions) { version in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(version.version).font(.headline)
                        if let date = version.date { Text(date).font(.caption).foregroundStyle(.secondary) }
                        if let minimumOS = version.minimumOS { Text("最低系统：\(minimumOS)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if app.versions.isEmpty {
                    Text("软件源未提供版本下载信息。").foregroundStyle(.secondary)
                }
            }

            Section {
                if isDownloading {
                    HStack {
                        ProgressView()
                        Text("正在下载 IPA…")
                    }
                } else {
                    Button {
                        Task {
                            isDownloading = true
                            defer { isDownloading = false }
                            do {
                                downloadedURL = try await SigningSourceService.download(app)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("下载最新 IPA", systemImage: "arrow.down.circle")
                    }
                    .disabled(app.latestVersion?.downloadURL == nil)
                }
                if let downloadedURL {
                    Button {
                        onImportIPA(downloadedURL)
                    } label: {
                        Label("下载完成，带入签名", systemImage: "signature")
                    }
                    ShareLink(item: downloadedURL) {
                        Label("导出 IPA", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("应用详情")
        .navigationBarTitleDisplayMode(.inline)
        .alert("下载应用", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
