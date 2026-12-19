import Foundation
import Security
import ZIPFoundation
import Zsign
import UIKit

struct SigningCertificate: Codable, Identifiable, Sendable {
    let id: String
    var name: String
    let teamIdentifier: String
    let profileUUID: String
    let expirationDate: Date
    var profileApplicationIdentifier: String? = nil
    var applicationIdentifierPrefix: String? = nil
    var entitlementKeys: [String]? = nil
    var deviceCount: Int? = nil
    var isAllDevices: Bool? = nil
    var creationDate: Date? = nil
    var developerCertificateCount: Int? = nil
    var isDefault: Bool? = nil

    var isExpired: Bool { expirationDate <= Date() }
    var daysUntilExpiration: Int {
        Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
    }
}

enum SigningAppearance: String, CaseIterable, Identifiable, Sendable {
    case system = "default"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

struct SigningOptions: Sendable {
    var fileSharing = false
    var itunesFileSharing = false
    var proMotion = false
    var gameMode = false
    var iPadFullscreen = false
    var removeURLSchemes = false
    var removeSupportedDevices = false
    var appearance: SigningAppearance = .system
    var minimumOSVersion: String? = nil
    var removeProvisioning = false
    var removeFiles: [String] = []
}

enum SigningServiceError: LocalizedError {
    case invalidCertificate
    case invalidPassword
    case pkcs12ImportFailed(OSStatus)
    case pkcs12ValidationTimedOut
    case revokedCertificate
    case expiredCertificate
    case certificateProfileMismatch
    case bundleIdentifierNotAllowed
    case invalidInjection
    case injectionFailed
    case invalidIPA
    case unsafeArchive
    case signingFailed
    case outputFailed

    var errorDescription: String? {
        switch self {
        case .invalidCertificate: return "描述文件无效或无法读取。"
        case .invalidPassword: return "P12 密码错误。请确认导入的是包含私钥的 .p12 文件。"
        case .pkcs12ImportFailed(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "未知 Security 错误"
            return "P12 读取失败（\(status)）：\(detail)"
        case .pkcs12ValidationTimedOut:
            return "P12 验证超时，请检查文件和网络后重试。"
        case .revokedCertificate:
            return "该开发者证书已被 Apple 吊销，不能用于签名。"
        case .expiredCertificate: return "该签名证书已过期。"
        case .certificateProfileMismatch: return "P12 中的开发者证书与描述文件不匹配，请导入正确的证书组合。"
        case .bundleIdentifierNotAllowed: return "当前描述文件不允许使用这个 Bundle ID，请检查 App ID 或更换描述文件。"
        case .invalidInjection: return "只能导入有效的 Mach-O 动态库文件（.dylib）。"
        case .injectionFailed: return "动态库注入失败，请检查该动态库的架构和兼容性。"
        case .invalidIPA: return "未在 IPA 中找到 Payload 下的应用。"
        case .unsafeArchive: return "安装包包含不安全的文件路径，已停止处理。"
        case .signingFailed: return "Zsign 未能完成签名，请检查证书与描述文件是否匹配。"
        case .outputFailed: return "签名已完成，但无法生成 IPA 文件。"
        }
    }
}

/// Local certificate storage and on-device IPA signing.
/// Private keys and passwords never leave this device.
enum SigningService {
    private static let keychainService = (Bundle.main.bundleIdentifier ?? "iPadn") + ".signing"

    static var rootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Signing", isDirectory: true)
    }

    private static var certificatesFile: URL {
        rootDirectory.appendingPathComponent("certificates.json")
    }

    private static var injectionsDirectory: URL {
        rootDirectory.appendingPathComponent("Injections", isDirectory: true)
    }

    static func isMachOHeader(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magic = Array(data.prefix(4))
        return [
            [0xCF, 0xFA, 0xED, 0xFE], // 64-bit little endian
            [0xCE, 0xFA, 0xED, 0xFE], // 32-bit little endian
            [0xFE, 0xED, 0xFA, 0xCF], // 64-bit big endian
            [0xFE, 0xED, 0xFA, 0xCE], // 32-bit big endian
            [0xCA, 0xFE, 0xBA, 0xBE], // universal
            [0xBE, 0xBA, 0xFE, 0xCA],
            [0xCA, 0xFE, 0xBA, 0xBF], // universal 64-bit
            [0xBF, 0xBA, 0xFE, 0xCA]
        ].contains(magic)
    }

    private static func isMachOFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4) else { return false }
        return isMachOHeader(header)
    }

    static func importDylib(from sourceURL: URL) throws -> URL {
        guard sourceURL.pathExtension.lowercased() == "dylib" else {
            throw SigningServiceError.invalidInjection
        }
        let access = sourceURL.startAccessingSecurityScopedResource()
        defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= 200 * 1024 * 1024 else {
            throw SigningServiceError.invalidInjection
        }
        guard isMachOFile(at: sourceURL) else {
            throw SigningServiceError.invalidInjection
        }
        try FileManager.default.createDirectory(at: injectionsDirectory, withIntermediateDirectories: true)
        let name = sourceURL.lastPathComponent
        var destination = injectionsDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = injectionsDirectory.appendingPathComponent(
                sourceURL.deletingPathExtension().lastPathComponent + "-" + String(UUID().uuidString.prefix(8))
            ).appendingPathExtension("dylib")
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination
    }

    static func loadInjections() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: injectionsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension.lowercased() == "dylib" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending } ?? []
    }

    static func removeInjection(_ url: URL) {
        let base = injectionsDirectory.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(base) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func injectDylibs(_ urls: [URL], into appURL: URL, includeExtensions: Bool) throws {
        guard !urls.isEmpty else { return }
        let bundles = [appURL] + (includeExtensions ? extensionBundles(in: appURL) : [])
        for bundleURL in bundles {
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            guard let info = NSDictionary(contentsOf: infoURL),
                  let executableName = info["CFBundleExecutable"] as? String else {
                if bundleURL == appURL { throw SigningServiceError.invalidIPA }
                continue
            }
            let executableURL = bundleURL.appendingPathComponent(executableName)
            guard FileManager.default.fileExists(atPath: executableURL.path) else {
                if bundleURL == appURL { throw SigningServiceError.invalidIPA }
                continue
            }
            let frameworks = bundleURL.appendingPathComponent("Frameworks", isDirectory: true)
            try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)
            for source in urls {
                guard FileManager.default.fileExists(atPath: source.path),
                      isMachOFile(at: source) else {
                    throw SigningServiceError.invalidInjection
                }
                let destination = frameworks.appendingPathComponent(source.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) {
                    throw SigningServiceError.injectionFailed
                }
                try FileManager.default.copyItem(at: source, to: destination)
                let loadCommand = "@executable_path/Frameworks/" + source.lastPathComponent
                guard Zsign.injectDyLib(appExecutable: executableURL.path, with: loadCommand) else {
                    throw SigningServiceError.injectionFailed
                }
            }
        }
    }

    private static func extensionBundles(in appURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var bundles: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "appex" {
            bundles.append(url)
            enumerator.skipDescendants()
        }
        return bundles
    }


    static func loadCertificates() -> [SigningCertificate] {
        guard let data = try? Data(contentsOf: certificatesFile),
              let items = try? JSONDecoder().decode([SigningCertificate].self, from: data) else { return [] }
        return items.sorted { $0.expirationDate > $1.expirationDate }
    }

    static func password(for certificateID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: certificateID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Validates the P12 password and verifies that its private key matches a
    /// DeveloperCertificates entry in the provisioning profile using Feather's
    /// OpenSSL-backed Zsign implementation (including the legacy provider).
    private static func validatePKCS12PairWithZsign(
        p12URL: URL,
        profileURL: URL,
        password: String
    ) throws {
        let semaphore = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var callbackStatus: Int32 = 2
        var callbackError: String?

        Zsign.checkRevokage(
            provisionPath: profileURL.path,
            p12Path: p12URL.path,
            p12Password: password
        ) { status, _, error in
            resultLock.lock()
            callbackStatus = status
            callbackError = error
            resultLock.unlock()
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + 30) == .success else {
            throw SigningServiceError.pkcs12ValidationTimedOut
        }

        resultLock.lock()
        let status = callbackStatus
        let error = callbackError
        resultLock.unlock()

        // checkCert reports this exact error when Zsign::Init cannot decrypt
        // the P12, parse the profile, or pair its private key with a profile cert.
        if error == "Unable to initialize certificate. Please check your password."
            || error == "Error loading certificate" {
            throw SigningServiceError.invalidPassword
        }

        // A callback after Zsign::Init means P12 decryption and key/certificate
        // pairing succeeded. OCSP network errors are not import/parse failures.
        if status == 1 {
            throw SigningServiceError.revokedCertificate
        }
    }

    static func importCertificate(p12URL: URL, profileURL: URL, password: String) throws -> SigningCertificate {
        let p12Access = p12URL.startAccessingSecurityScopedResource()
        let profileAccess = profileURL.startAccessingSecurityScopedResource()
        defer {
            if p12Access { p12URL.stopAccessingSecurityScopedResource() }
            if profileAccess { profileURL.stopAccessingSecurityScopedResource() }
        }

        let p12Data = try Data(contentsOf: p12URL)
        guard !p12Data.isEmpty else { throw SigningServiceError.invalidCertificate }

        let profileData = try Data(contentsOf: profileURL)
        guard !profileData.isEmpty else { throw SigningServiceError.invalidCertificate }

        // Use the same OpenSSL-backed Zsign parser as Feather. Zsign's PKCS#12
        // loader enables OpenSSL's legacy provider before PKCS12_parse(), which
        // supports older Apple-exported P12 encryption algorithms that
        // SecPKCS12Import may reject with errSecDecode (-26275).
        try validatePKCS12PairWithZsign(
            p12URL: p12URL,
            profileURL: profileURL,
            password: password
        )
        let profileObject: Any
        if let direct = try? PropertyListSerialization.propertyList(from: profileData, options: [], format: nil) {
            profileObject = direct
        } else if let xmlRange = profileData.range(of: Data("<?xml".utf8)) {
            let xmlData = profileData.subdata(in: xmlRange.lowerBound..<profileData.endIndex)
            profileObject = try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil)
        } else {
            throw SigningServiceError.invalidCertificate
        }
        guard let profile = profileObject as? [String: Any],
              let expiration = profile["ExpirationDate"] as? Date,
              let team = (profile["TeamIdentifier"] as? [String])?.first,
              let uuid = profile["UUID"] as? String,
              let profileCertificates = profile["DeveloperCertificates"] as? [Data],
              !profileCertificates.isEmpty else {
            throw SigningServiceError.invalidCertificate
        }
        guard expiration > Date() else { throw SigningServiceError.expiredCertificate }

        // Zsign's OpenSSL PKCS12_parse() already pairs the private key with
        // one of the profile's DeveloperCertificates via X509_check_private_key.
        // If no matching certificate exists, validation above fails.

        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        let applicationIdentifier = entitlements["application-identifier"] as? String
            ?? entitlements["com.apple.application-identifier"] as? String
        let prefixes = profile["ApplicationIdentifierPrefix"] as? [String] ?? []
        if let applicationIdentifier,
           !prefixes.isEmpty,
           !prefixes.contains(where: { applicationIdentifier.hasPrefix($0 + ".") }) {
            throw SigningServiceError.invalidCertificate
        }

        let id = UUID().uuidString
        let directory = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try p12Data.write(to: directory.appendingPathComponent("certificate.p12"), options: .atomic)
            try profileData.write(to: directory.appendingPathComponent("profile.mobileprovision"), options: .atomic)
            try savePassword(password, for: id)
            let item = SigningCertificate(
                id: id,
                name: (profile["Name"] as? String) ?? (profile["AppIDName"] as? String) ?? "Apple Developer",
                teamIdentifier: team,
                profileUUID: uuid,
                expirationDate: expiration,
                profileApplicationIdentifier: applicationIdentifier,
                applicationIdentifierPrefix: prefixes.first,
                entitlementKeys: entitlements.keys.sorted(),
                deviceCount: (profile["ProvisionedDevices"] as? [String])?.count ?? 0,
                isAllDevices: profile["ProvisionsAllDevices"] as? Bool ?? false,
                creationDate: profile["CreationDate"] as? Date,
                developerCertificateCount: profileCertificates.count,
                isDefault: loadCertificates().isEmpty
            )
            var all = loadCertificates()
            all.append(item)
            try saveCertificates(all)
            return item
        } catch {
            try? FileManager.default.removeItem(at: directory)
            deletePassword(for: id)
            throw error
        }
    }

    static func setDefaultCertificate(_ certificate: SigningCertificate) throws {
        let updated = loadCertificates().map { item -> SigningCertificate in
            var copy = item
            copy.isDefault = item.id == certificate.id
            return copy
        }
        try saveCertificates(updated)
    }

    static func renameCertificate(_ certificate: SigningCertificate, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = loadCertificates()
        guard let index = updated.firstIndex(where: { $0.id == certificate.id }) else { return }
        updated[index].name = trimmed
        try saveCertificates(updated)
    }

    static func profileAllowsBundleIdentifier(_ bundleIdentifier: String, for certificate: SigningCertificate) -> Bool {
        guard let pattern = certificate.profileApplicationIdentifier else { return true }
        let prefix = certificate.applicationIdentifierPrefix ?? certificate.teamIdentifier
        let candidate = prefix + "." + bundleIdentifier
        guard pattern.hasPrefix(prefix + ".") else { return false }
        let allowed = String(pattern.dropFirst(prefix.count + 1))
        if allowed == "*" { return true }
        if allowed.hasSuffix("*") {
            return bundleIdentifier.hasPrefix(String(allowed.dropLast()))
        }
        return candidate == pattern
    }

    static func deleteCertificate(_ certificate: SigningCertificate) {
        try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(certificate.id))
        deletePassword(for: certificate.id)
        try? saveCertificates(loadCertificates().filter { $0.id != certificate.id })
    }

    static func signIPA(at sourceURL: URL, with certificate: SigningCertificate, password: String, customIdentifier: String = "", customName: String = "", customVersion: String = "", options: SigningOptions = SigningOptions(), injectionURLs: [URL] = [], injectIntoExtensions: Bool = false, appIconData: Data? = nil, removeFiles: [String] = []) throws -> URL {
        guard !certificate.isExpired else { throw SigningServiceError.expiredCertificate }
        // Feather does not pre-reject a custom Bundle ID against the profile's
        // application-identifier string. Zsign rewrites the app identifier and
        // builds signing entitlements from the provisioning profile. Keep the
        // same behavior here; the previous local wildcard/prefix check rejected
        // valid profiles and identifiers that Feather signs successfully.
        let sourceAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if sourceAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        let certificateDirectory = rootDirectory.appendingPathComponent(certificate.id, isDirectory: true)
        let p12URL = certificateDirectory.appendingPathComponent("certificate.p12")
        let profileURL = certificateDirectory.appendingPathComponent("profile.mobileprovision")
        guard FileManager.default.fileExists(atPath: p12URL.path),
              FileManager.default.fileExists(atPath: profileURL.path) else {
            throw SigningServiceError.invalidCertificate
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("iPadn-Signing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let input: Archive
        do { input = try Archive(url: sourceURL, accessMode: .read) }
        catch { throw SigningServiceError.invalidIPA }

        for entry in input {
            // ZIP entries may legitimately contain parent components (for example,
            // framework-relative links). Resolve the complete destination first and
            // reject only paths that actually escape the temporary extraction root.
            // This matches Feather's approach of signing an already-extracted app
            // while retaining an explicit path-traversal boundary for IPA extraction.
            guard !entry.path.isEmpty, !entry.path.hasPrefix("/"), !entry.path.contains("\\") else {
                // Ignore malformed entries instead of aborting the whole IPA.
                continue
            }
            let extractionRoot = work.standardizedFileURL
            let destination = work.appendingPathComponent(entry.path).standardizedFileURL
            guard destination.path != extractionRoot.path,
                  destination.path.hasPrefix(extractionRoot.path + "/") else {
                // Never write outside the staging directory; skip only this entry.
                continue
            }
            if entry.type == .directory {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if entry.type == .symlink {
                    guard entry.uncompressedSize > 0, entry.uncompressedSize <= 4096 else {
                        continue
                    }
                    var linkData = Data()
                    _ = try input.extract(entry, consumer: { chunk in
                        guard linkData.count + chunk.count <= 4096 else {
                            throw SigningServiceError.invalidIPA
                        }
                        linkData.append(chunk)
                    })
                    guard let target = String(data: linkData, encoding: .utf8),
                          !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\") else {
                        continue
                    }
                    let resolvedTarget = URL(
                        fileURLWithPath: target,
                        relativeTo: destination.deletingLastPathComponent()
                    ).standardizedFileURL
                    guard resolvedTarget.path.hasPrefix(work.standardizedFileURL.path + "/") else {
                        continue
                    }
                }
                try input.extract(entry, to: destination)
            }
        }

        // Discover app bundles from the extracted filesystem, not from ZIP
        // directory records (many IPA producers omit those records).
        // Do not require the executable to exist during discovery: some archives
        // store it as a symlink, and the bundle can still be identified by Info.plist.
        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        let fileManager = FileManager.default
        var applicationCandidates: [URL] = []

        func readBundleInfo(_ bundleURL: URL) -> [String: Any]? {
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: infoURL),
                  let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
                return nil
            }
            return object as? [String: Any]
        }

        // Search Payload first. Enumerate hidden entries too; app bundle contents
        // may legitimately include dot-prefixed directories.
        let searchRoots: [URL] = fileManager.fileExists(atPath: payload.path) ? [payload, work] : [work]
        var visited = Set<String>()
        for root in searchRoots {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { continue }
            for case let candidate as URL in enumerator {
                guard candidate.pathExtension.lowercased() == "app" else { continue }
                let standardized = candidate.standardizedFileURL.path
                guard visited.insert(standardized).inserted else { continue }
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                      isDirectory.boolValue,
                      readBundleInfo(candidate) != nil else { continue }
                applicationCandidates.append(candidate)
                // Do not descend into nested .app bundles when selecting a host app.
                enumerator.skipDescendants()
            }
        }

        applicationCandidates.sort { lhs, rhs in
            let lhsInPayload = lhs.standardizedFileURL.path.hasPrefix(payload.standardizedFileURL.path + "/")
            let rhsInPayload = rhs.standardizedFileURL.path.hasPrefix(payload.standardizedFileURL.path + "/")
            if lhsInPayload != rhsInPayload { return lhsInPayload }
            return lhs.pathComponents.count < rhs.pathComponents.count
        }
        if applicationCandidates.isEmpty {
            let directApps = (try? fileManager.contentsOfDirectory(
                at: payload, includingPropertiesForKeys: [.isDirectoryKey], options: []
            )) ?? []
            applicationCandidates.append(contentsOf: directApps.filter {
                $0.pathExtension.lowercased() == "app" && readBundleInfo($0) != nil
            })
        }
        guard let appURL = applicationCandidates.first else { throw SigningServiceError.invalidIPA }
        try applyOptions(options, to: appURL)
        try removeComponents(removeFiles, from: appURL)
        if let appIconData {
            try applyAppIcon(appIconData, to: appURL)
        }
        try injectDylibs(injectionURLs, into: appURL, includeExtensions: injectIntoExtensions)

        var completionSucceeded: Bool?
        let accepted = Zsign.sign(
            appPath: appURL.path,
            provisionPath: profileURL.path,
            p12Path: p12URL.path,
            p12Password: password,
            customIdentifier: customIdentifier,
            customName: customName,
            customVersion: customVersion,
            completion: { success in completionSucceeded = success }
        )
        guard accepted, completionSucceeded == true else {
            throw SigningServiceError.signingFailed
        }

        let outputDirectory = rootDirectory.appendingPathComponent("Signed", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let baseName = sourceURL.deletingPathExtension().lastPathComponent + "-signed"
        var outputURL = outputDirectory.appendingPathComponent(baseName).appendingPathExtension("ipa")
        if FileManager.default.fileExists(atPath: outputURL.path) {
            outputURL = outputDirectory.appendingPathComponent(baseName + "-" + String(Int(Date().timeIntervalSince1970))).appendingPathExtension("ipa")
        }

        do {
            let output = try Archive(url: outputURL, accessMode: .create)
            guard let enumerator = FileManager.default.enumerator(
                at: work, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: []
            ) else { throw SigningServiceError.outputFailed }
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
                guard values.isRegularFile == true || values.isSymbolicLink == true || values.isDirectory == true else { continue }
                let relativePath = String(fileURL.path.dropFirst(work.path.count + 1))
                if options.removeProvisioning && relativePath.hasSuffix("/embedded.mobileprovision") {
                    continue
                }
                try output.addEntry(with: relativePath, fileURL: fileURL, compressionMethod: .deflate)
            }
            return outputURL
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw SigningServiceError.outputFailed
        }
    }

    private static func removeComponents(_ paths: [String], from appURL: URL) throws {
        let root = appURL.standardizedFileURL
        for path in paths {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
                  !path.split(separator: "/").contains("..") else {
                throw SigningServiceError.unsafeArchive
            }
            let target = root.appendingPathComponent(path).standardizedFileURL
            guard target.path.hasPrefix(root.path + "/") else {
                throw SigningServiceError.unsafeArchive
            }
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
        }
    }

    private static func applyAppIcon(_ data: Data, to appURL: URL) throws {
        guard let image = UIImage(data: data),
              let pngData = image.pngData() else {
            throw SigningServiceError.invalidIPA
        }
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: infoURL) else {
            throw SigningServiceError.invalidIPA
        }
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let iconNames = (primary?["CFBundleIconFiles"] as? [String])
            ?? (info["CFBundleIconFiles"] as? [String])
            ?? []
        var replaced = false
        for name in iconNames {
            let candidates = [
                appURL.appendingPathComponent(name),
                appURL.appendingPathComponent(name + ".png")
            ]
            for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
                try pngData.write(to: candidate, options: .atomic)
                replaced = true
            }
        }
        guard replaced else {
            throw SigningServiceError.outputFailed
        }
    }

    static func applyOptions(_ options: SigningOptions, to appURL: URL) throws {
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: infoURL) else {
            throw SigningServiceError.invalidIPA
        }

        if options.fileSharing {
            info["UISupportsDocumentBrowser"] = true
            info["LSSupportsOpeningDocumentsInPlace"] = true
        }
        if options.itunesFileSharing {
            info["UIFileSharingEnabled"] = true
        }
        if options.proMotion {
            info["CADisableMinimumFrameDurationOnPhone"] = true
        }
        if options.gameMode {
            info["GCSupportsGameMode"] = true
        }
        if options.iPadFullscreen {
            info["UIRequiresFullScreen"] = true
        }
        if options.removeURLSchemes {
            info.removeObject(forKey: "CFBundleURLTypes")
        }
        if options.removeSupportedDevices {
            info.removeObject(forKey: "UISupportedDevices")
        }
        if options.appearance != .system {
            info["UIUserInterfaceStyle"] = options.appearance.rawValue
        }
        if let minimumOSVersion = options.minimumOSVersion {
            info["MinimumOSVersion"] = minimumOSVersion
        }

        guard info.write(to: infoURL, atomically: true) else {
            throw SigningServiceError.outputFailed
        }
    }

    private static func saveCertificates(_ certificates: [SigningCertificate]) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(certificates).write(to: certificatesFile, options: .atomic)
    }

    private static func savePassword(_ password: String, for id: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func deletePassword(for id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id
        ]
        SecItemDelete(query as CFDictionary)
    }
}
