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
    var injectPath = "@executable_path"
    var injectFolder = "/Frameworks/"
    var disInjectionFiles: [String] = []
    var appEntitlementsURL: URL? = nil
    var mergeEntitlements = false
    var identifierReplacements: [String: String] = [:]
    var displayNameReplacements: [String: String] = [:]
    var localizedDisplayName: String? = nil
    var changeLocalizedDisplayName = false
    var disableLiquidGlass = false
    var supportLiquidGlass = false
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
    case appDiscoveryFailed(String)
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
        case .invalidIPA: return "IPA 文件或应用包结构无效，请检查文件完整性后重试。"
        case .appDiscoveryFailed(let detail): return "主应用识别失败（诊断信息）：\n\(detail)"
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

    /// Deletes only an IPA stored inside iPadn's own signing workspace.
    /// External Files/iCloud URLs are deliberately never deleted by this option.
    static func deleteManagedIPA(at url: URL) -> Bool {
        let target = url.standardizedFileURL
        let fileManager = FileManager.default
        let managedRoots = [
            rootDirectory,
            fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0],
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        ].map { $0.standardizedFileURL.path + "/" }
        guard managedRoots.contains(where: { target.path.hasPrefix($0) }),
              target.pathExtension.lowercased() == "ipa",
              fileManager.fileExists(atPath: target.path) else { return false }
        do {
            try fileManager.removeItem(at: target)
            return true
        } catch {
            return false
        }
    }

    private static func injectDylibs(
        _ urls: [URL],
        into appURL: URL,
        includeExtensions: Bool,
        injectPath: String,
        injectFolder: String,
        removeLoadCommands: [String]
    ) throws {
        guard !urls.isEmpty || !removeLoadCommands.isEmpty else { return }
        let bundles = [appURL] + (includeExtensions ? extensionBundles(in: appURL) : [])
        let useRPath = injectPath == "@rpath"
        // The selected folder controls where the dylib is stored even when
        // @rpath is used. Feather keeps the file in Frameworks/ and changes
        // only the Mach-O load command to @rpath/<name>.
        let useFrameworksDirectory = injectFolder == "/Frameworks/"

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

            if !removeLoadCommands.isEmpty,
               !Zsign.removeDylibs(appExecutable: executableURL.path, using: removeLoadCommands) {
                throw SigningServiceError.injectionFailed
            }

            for source in urls {
                guard FileManager.default.fileExists(atPath: source.path),
                      isMachOFile(at: source) else {
                    throw SigningServiceError.invalidInjection
                }
                // Extensions resolve ../../Frameworks (or ../../) back to the
                // containing app bundle, so all injected files live beside the
                // main app executable rather than being duplicated inside each appex.
                let destinationDirectory = useFrameworksDirectory
                    ? appURL.appendingPathComponent("Frameworks", isDirectory: true)
                    : appURL
                try FileManager.default.createDirectory(
                    at: destinationDirectory,
                    withIntermediateDirectories: true
                )
                let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.copyItem(at: source, to: destination)
                } else if bundleURL == appURL {
                    throw SigningServiceError.injectionFailed
                }

                let loadCommand: String
                if useRPath {
                    loadCommand = "@rpath/" + source.lastPathComponent
                } else if useFrameworksDirectory {
                    loadCommand = bundleURL == appURL
                        ? "@executable_path/Frameworks/" + source.lastPathComponent
                        : "@executable_path/../../Frameworks/" + source.lastPathComponent
                } else {
                    loadCommand = bundleURL == appURL
                        ? "@executable_path/" + source.lastPathComponent
                        : "@executable_path/../../" + source.lastPathComponent
                }
                guard Zsign.injectDyLib(
                    appExecutable: executableURL.path,
                    with: loadCommand
                ) else {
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
        guard let profile = provisioningProfileDictionary(from: profileData),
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

    /// Reads the UDID from this app's embedded provisioning profile.
    /// A single-device profile is required: if several devices are listed, the
    /// profile does not tell us which one is currently running this app.
    static func embeddedDeviceUDID() -> String? {
        let profileURL = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard FileManager.default.fileExists(atPath: profileURL.path) else {
            NSLog("[iPadn UDID] embedded.mobileprovision is missing from the installed app bundle.")
            return nil
        }
        guard let data = try? Data(contentsOf: profileURL), !data.isEmpty else {
            NSLog("[iPadn UDID] embedded.mobileprovision exists but cannot be read.")
            return nil
        }
        guard let profile = provisioningProfileDictionary(from: data) else {
            NSLog("[iPadn UDID] embedded.mobileprovision was read, but CMS/plist parsing failed.")
            return nil
        }
        guard let devices = profile["ProvisionedDevices"] as? [String] else {
            NSLog("[iPadn UDID] parsed profile has no ProvisionedDevices array (for example, an App Store or enterprise profile).")
            return nil
        }
        guard devices.count == 1, let raw = devices.first else {
            NSLog("[iPadn UDID] profile lists %ld devices; cannot identify this device from a multi-device profile.", devices.count)
            return nil
        }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isValidDeviceUDID(value) else {
            NSLog("[iPadn UDID] profile contains a ProvisionedDevices entry with an unsupported UDID format.")
            return nil
        }
        NSLog("[iPadn UDID] successfully read a single provisioned device identifier.")
        return value
    }

    static func deviceUDID(fromProvisioningProfileData data: Data) -> String? {
        guard let profile = provisioningProfileDictionary(from: data),
              let devices = profile["ProvisionedDevices"] as? [String],
              devices.count == 1 else { return nil }
        let value = devices[0].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return isValidDeviceUDID(value) ? value : nil
    }

    static func isValidDeviceUDID(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return value.range(of: "^[0-9A-F]{8}-[0-9A-F]{16}$", options: .regularExpression) != nil
            || value.range(of: "^[0-9A-F]{40}$", options: .regularExpression) != nil
    }

    /// Opens the device registration page. The user returns to iPadn and
    /// explicitly taps Paste after copying the UDID on the website.
    @MainActor
    static func openUDIDLookup() {
        guard let url = URL(string: "https://udid.my") else { return }
        UIApplication.shared.open(url)
    }

    private static func provisioningProfileDictionary(from data: Data) -> [String: Any]? {
        if let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let profile = object as? [String: Any] {
            return profile
        }

        // Match APP's proven parser: provisioning profiles are CMS SignedData
        // containers and their eContent may be either XML or binary plist.
        if let content = cmsContent(from: data),
           let object = try? PropertyListSerialization.propertyList(from: content, options: [], format: nil),
           let profile = object as? [String: Any] {
            return profile
        }

        if let start = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8)),
           let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) {
            let payload = Data(data[start.lowerBound..<end.upperBound])
            if let object = try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil),
               let profile = object as? [String: Any] {
                return profile
            }
        }

        if let start = data.range(of: Data("bplist00".utf8)) {
            let payload = Data(data[start.lowerBound..<data.endIndex])
            if let object = try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil),
               let profile = object as? [String: Any] {
                return profile
            }
        }
        return nil
    }

    private struct ProvisioningDERNode {
        let tag: UInt8
        let start: Int
        let end: Int
        let next: Int
    }

    /// Extracts eContent from the CMS ContentInfo / SignedData wrapper.
    /// Handles both primitive and constructed OCTET STRING payloads.
    private static func cmsContent(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard let top = derNode(bytes, at: 0), top.tag == 0x30 else { return nil }
        var cursor = top.start
        guard let contentType = derNode(bytes, at: cursor), contentType.tag == 0x06 else { return nil }
        cursor = contentType.next
        guard let explicit = derNode(bytes, at: cursor), explicit.tag == 0xA0,
              let signedData = derNode(bytes, at: explicit.start), signedData.tag == 0x30 else { return nil }

        var inner = signedData.start
        guard let version = derNode(bytes, at: inner), version.tag == 0x02 else { return nil }
        inner = version.next
        guard let digests = derNode(bytes, at: inner), digests.tag == 0x31 else { return nil }
        inner = digests.next
        guard let encap = derNode(bytes, at: inner), encap.tag == 0x30 else { return nil }

        var content = encap.start
        guard let contentOID = derNode(bytes, at: content), contentOID.tag == 0x06 else { return nil }
        content = contentOID.next
        guard let wrapper = derNode(bytes, at: content), wrapper.tag == 0xA0,
              let octets = derNode(bytes, at: wrapper.start) else { return nil }

        if octets.tag == 0x04 {
            return Data(bytes[octets.start..<octets.end])
        }
        if octets.tag == 0x24 {
            var offset = octets.start
            var output: [UInt8] = []
            while offset < octets.end {
                guard let child = derNode(bytes, at: offset), child.tag == 0x04 else { return nil }
                output.append(contentsOf: bytes[child.start..<child.end])
                offset = child.next
            }
            return Data(output)
        }
        return nil
    }

    private static func derNode(_ bytes: [UInt8], at offset: Int) -> ProvisioningDERNode? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var length = Int(bytes[offset + 1])
        var header = 2
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard count > 0, count <= 4, offset + 2 + count <= bytes.count else { return nil }
            length = 0
            for index in 0..<count {
                length = (length << 8) | Int(bytes[offset + 2 + index])
            }
            header += count
        }
        let start = offset + header
        guard start + length <= bytes.count else { return nil }
        return ProvisioningDERNode(tag: tag, start: start, end: start + length, next: start + length)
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

    static func signIPA(at sourceURL: URL, with certificate: SigningCertificate, password: String, customIdentifier: String = "", customName: String = "", customVersion: String = "", options: SigningOptions = SigningOptions(), injectionURLs: [URL] = [], injectIntoExtensions: Bool = false, appIconData: Data? = nil, removeFiles: [String] = [], progress: @Sendable (String) -> Void = { _ in }) throws -> URL {
        progress("正在验证签名证书…")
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

        let entries = Array(input)
        let totalEntryCount = entries.count
        progress("IPA 已打开，准备解压 \(totalEntryCount) 个文件条目…")
        var extractedEntryCount = 0
        for entry in entries {
            // ZIP entry paths are untrusted. Validate components before building
            // a destination; avoid URL.standardizedFileURL prefix checks here,
            // which can disagree about /private/var symlink spelling on iOS.
            let rawPath = entry.path
            guard !rawPath.isEmpty,
                  !rawPath.hasPrefix("/"),
                  !rawPath.contains("\\"),
                  !rawPath.contains("\0") else {
                continue
            }
            let components = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let safeComponents = components.filter { $0 != "." }
            guard !safeComponents.isEmpty,
                  !safeComponents.contains(".."),
                  safeComponents.allSatisfy({ !$0.isEmpty }) else {
                continue
            }

            var destination = work
            for component in safeComponents {
                destination.appendPathComponent(component)
            }

            if entry.type == .directory {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            } else if entry.type == .file {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try input.extract(entry, to: destination)
            }
            extractedEntryCount += 1
            if extractedEntryCount == totalEntryCount || extractedEntryCount.isMultiple(of: 25) {
                progress("正在解压：\(extractedEntryCount)/\(totalEntryCount)")
            }
            // Skip ZIP symlinks. They are not required to discover/sign the main
            // app and must not be allowed to redirect later extraction writes.
        }

        progress("IPA 解压完成，正在识别主应用…")
        // Main-app discovery belongs to the signing module. It does not call
        // iPadn's package parser and never selects nested Watch/extension apps.
        let appURL: URL
        do {
            appURL = try SigningIPAInspector.findMainAppDirectory(in: work)
        } catch {
            // Preserve the exact extraction evidence in the alert so the next
            // device run identifies whether ZIP enumeration, extraction, or
            // app-bundle discovery is the failing stage.
            let archivePaths = input.map { $0.path }
            let payloadEntries = archivePaths.filter { $0.localizedCaseInsensitiveContains("Payload") }
            let rootItems = (try? FileManager.default.contentsOfDirectory(
                at: work, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ))?.map { $0.lastPathComponent } ?? []
            var extractedApps: [String] = []
            if let enumerator = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil) {
                for case let item as URL in enumerator where item.pathExtension.lowercased() == "app" {
                    let info = item.appendingPathComponent("Info.plist")
                    extractedApps.append("\(item.path) [Info.plist: \(FileManager.default.fileExists(atPath: info.path) ? "yes" : "no")]")
                    enumerator.skipDescendants()
                    if extractedApps.count >= 8 { break }
                }
            }
            let detail = [
                "ZIP 条目数：\(archivePaths.count)",
                "ZIP 中 Payload 条目：\(payloadEntries.count)",
                "ZIP 示例：\(payloadEntries.prefix(8).joined(separator: " | "))",
                "解压根目录：\(work.path)",
                "根目录内容：\(rootItems.prefix(12).joined(separator: " | "))",
                "解压后 .app：\(extractedApps.isEmpty ? "未发现" : extractedApps.joined(separator: " | "))",
                "识别器错误：\(error.localizedDescription)"
            ].joined(separator: "\n")
            throw SigningServiceError.appDiscoveryFailed(detail)
        }
        progress("主应用已识别：\(appURL.lastPathComponent)")
        progress("正在应用签名配置…")
        try applyOptions(options, to: appURL)
        try removeComponents(removeFiles, from: appURL)
        if let appIconData {
            try applyAppIcon(appIconData, to: appURL)
        }
        if !injectionURLs.isEmpty { progress("正在注入 \(injectionURLs.count) 个动态库…") }
        try injectDylibs(
            injectionURLs,
            into: appURL,
            includeExtensions: injectIntoExtensions,
            injectPath: options.injectPath,
            injectFolder: options.injectFolder,
            removeLoadCommands: options.disInjectionFiles
        )
        let entitlementsURL = try prepareEntitlementsFile(
            options: options,
            appURL: appURL,
            profileURL: profileURL,
            teamIdentifier: certificate.teamIdentifier,
            customIdentifier: customIdentifier,
            workDirectory: work
        )
        if entitlementsURL != nil {
            progress(options.appEntitlementsURL == nil
                ? "已合并应用原有授权与证书授权…"
                : "已加载自定义授权文件…")
        }

        progress("正在调用 Zsign 执行签名…")
        var completionSucceeded: Bool?
        let accepted = Zsign.sign(
            appPath: appURL.path,
            provisionPath: profileURL.path,
            p12Path: p12URL.path,
            p12Password: password,
            entitlementsPath: entitlementsURL?.path ?? "",
            customIdentifier: customIdentifier,
            customName: customName,
            customVersion: customVersion,
            removeProvision: options.removeProvisioning,
            completion: { success in completionSucceeded = success }
        )
        guard accepted, completionSucceeded == true else {
            throw SigningServiceError.signingFailed
        }
        progress("应用签名成功，正在重新打包 IPA…")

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
            var packagedCount = 0
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
                guard values.isRegularFile == true || values.isSymbolicLink == true || values.isDirectory == true else { continue }
                let relativePath = String(fileURL.path.dropFirst(work.path.count + 1))
                if options.removeProvisioning && relativePath.hasSuffix("/embedded.mobileprovision") {
                    continue
                }
                try output.addEntry(with: relativePath, fileURL: fileURL, compressionMethod: .deflate)
                packagedCount += 1
                if packagedCount.isMultiple(of: 50) { progress("正在打包：已处理 \(packagedCount) 个文件…") }
            }
            progress("签名 IPA 已生成：\(outputURL.lastPathComponent)")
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
        let bundles = [appURL] + extensionBundles(in: appURL)
        for bundleURL in bundles {
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            guard let info = NSMutableDictionary(contentsOf: infoURL) else {
                if bundleURL == appURL { throw SigningServiceError.invalidIPA }
                continue
            }

            if bundleURL == appURL {
                if options.fileSharing {
                    info["UISupportsDocumentBrowser"] = true
                    info["LSSupportsOpeningDocumentsInPlace"] = true
                }
                if options.itunesFileSharing { info["UIFileSharingEnabled"] = true }
                if options.proMotion { info["CADisableMinimumFrameDurationOnPhone"] = true }
                if options.gameMode { info["GCSupportsGameMode"] = true }
                if options.iPadFullscreen { info["UIRequiresFullScreen"] = true }
                if options.removeURLSchemes { info.removeObject(forKey: "CFBundleURLTypes") }
                if options.removeSupportedDevices { info.removeObject(forKey: "UISupportedDevices") }
                if options.appearance != .system {
                    info["UIUserInterfaceStyle"] = options.appearance.rawValue
                }
                if let minimumOSVersion = options.minimumOSVersion {
                    info["MinimumOSVersion"] = minimumOSVersion
                }
                if options.disableLiquidGlass {
                    info["UIDesignRequiresCompatibility"] = true
                } else if options.supportLiquidGlass {
                    info["UIDesignRequiresCompatibility"] = false
                }
            }

            if let oldIdentifier = info["CFBundleIdentifier"] as? String,
               let replacement = options.identifierReplacements[oldIdentifier],
               !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                info["CFBundleIdentifier"] = replacement
            }
            if let oldName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String),
               let replacement = options.displayNameReplacements[oldName],
               !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                info["CFBundleDisplayName"] = replacement
                info["CFBundleName"] = replacement
            }

            guard info.write(to: infoURL, atomically: true) else {
                throw SigningServiceError.outputFailed
            }
        }

        if options.changeLocalizedDisplayName,
           let localizedName = options.localizedDisplayName,
           !localizedName.isEmpty {
            try applyLocalizedDisplayName(localizedName, to: appURL)
        }
    }

    private static func applyLocalizedDisplayName(_ name: String, to appURL: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for case let fileURL as URL in enumerator
        where fileURL.lastPathComponent == "InfoPlist.strings" && fileURL.path.contains(".lproj/") {
            let relativeComponents = String(fileURL.path.dropFirst(appURL.path.count))
                .split(separator: "/")
                .map(String.init)
            let nestedBundle = relativeComponents.contains {
                $0.hasSuffix(".appex") || ($0.hasSuffix(".app") && $0 != appURL.lastPathComponent)
            }
            guard !nestedBundle,
                  let strings = NSMutableDictionary(contentsOf: fileURL) else { continue }
            strings["CFBundleDisplayName"] = name
            strings["CFBundleName"] = name
            guard strings.write(to: fileURL, atomically: true) else {
                throw SigningServiceError.outputFailed
            }
        }
    }

    private static func prepareEntitlementsFile(
        options: SigningOptions,
        appURL: URL,
        profileURL: URL,
        teamIdentifier: String,
        customIdentifier: String,
        workDirectory: URL
    ) throws -> URL? {
        // Feather treats an imported entitlements file as the explicit
        // replacement. Its merge option is for merging the app binary's
        // existing entitlements with the selected provisioning profile.
        if let customURL = options.appEntitlementsURL {
            let customData = try Data(contentsOf: customURL)
            guard let object = try? PropertyListSerialization.propertyList(
                from: customData, options: [], format: nil
            ), object is [String: Any] else {
                throw SigningServiceError.invalidCertificate
            }
            return customURL
        }

        guard options.mergeEntitlements else { return nil }
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOf: infoURL),
              let executableName = info["CFBundleExecutable"] as? String else {
            throw SigningServiceError.invalidIPA
        }
        let executableURL = appURL.appendingPathComponent(executableName)
        guard let appEntitlements = try embeddedEntitlements(from: executableURL) else {
            // Match Feather: an app without an embedded entitlement blob can
            // still be signed normally; there is simply nothing to merge.
            return nil
        }

        let profileData = try Data(contentsOf: profileURL)
        guard let profile = provisioningProfileDictionary(from: profileData) else {
            throw SigningServiceError.invalidCertificate
        }
        var merged = profile["Entitlements"] as? [String: Any] ?? [:]
        let bundleIdentifier = customIdentifier.isEmpty
            ? ((info["CFBundleIdentifier"] as? String) ?? "")
            : customIdentifier

        if !bundleIdentifier.isEmpty {
            merged = merged.reduce(into: [:]) { result, entry in
                if entry.key == "com.apple.developer.associated-domains"
                    || entry.key == "application.identifier" {
                    result[entry.key] = entry.value
                } else {
                    result[entry.key] = replaceEntitlementWildcards(
                        entry.value,
                        bundleIdentifier: bundleIdentifier
                    )
                }
            }
        }

        if let keychainGroups = appEntitlements["keychain-access-groups"] as? [Any] {
            let prefixPattern = try NSRegularExpression(pattern: "^[A-Z0-9]{10}\\.")
            let validGroups = keychainGroups.compactMap { $0 as? String }.filter { value in
                let range = NSRange(value.startIndex..<value.endIndex, in: value)
                return prefixPattern.firstMatch(in: value, options: [], range: range) != nil
            }
            merged["keychain-access-groups"] = validGroups.map { value in
                let suffix = String(value.dropFirst(min(11, value.count)))
                return suffix.isEmpty ? teamIdentifier : "\\(teamIdentifier).\\(suffix)"
            }
        }

        let mergedData = try PropertyListSerialization.data(
            fromPropertyList: merged,
            format: .xml,
            options: 0
        )
        let output = workDirectory.appendingPathComponent("iPadn-Merged-Entitlements.plist")
        try mergedData.write(to: output, options: .atomic)
        return output
    }

    private static func replaceEntitlementWildcards(_ value: Any, bundleIdentifier: String) -> Any {
        if let string = value as? String {
            return string.replacingOccurrences(of: "*", with: bundleIdentifier)
        }
        if let array = value as? [Any] {
            return array.map { replaceEntitlementWildcards($0, bundleIdentifier: bundleIdentifier) }
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues { replaceEntitlementWildcards($0, bundleIdentifier: bundleIdentifier) }
        }
        return value
    }

    private static func embeddedEntitlements(from executableURL: URL) throws -> [String: Any]? {
        let data = try Data(contentsOf: executableURL, options: [.mappedIfSafe])
        guard data.count >= 32 else { return nil }
        let bytes = [UInt8](data)

        func read32(_ offset: Int, littleEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let b0 = UInt32(bytes[offset])
            let b1 = UInt32(bytes[offset + 1])
            let b2 = UInt32(bytes[offset + 2])
            let b3 = UInt32(bytes[offset + 3])
            return littleEndian
                ? b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
                : (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        }

        func read64(_ offset: Int, littleEndian: Bool) -> UInt64? {
            guard offset >= 0, offset + 8 <= bytes.count else { return nil }
            var value: UInt64 = 0
            for index in 0..<8 {
                let sourceIndex = littleEndian ? index : 7 - index
                value |= UInt64(bytes[offset + sourceIndex]) << UInt64(index * 8)
            }
            return value
        }

        var sliceOffset = 0
        var sliceSize = bytes.count
        var machoLittleEndian = true
        let magic = Array(bytes.prefix(4))

        if magic == [0xCA, 0xFE, 0xBA, 0xBE]
            || magic == [0xBE, 0xBA, 0xFE, 0xCA]
            || magic == [0xCA, 0xFE, 0xBA, 0xBF]
            || magic == [0xBF, 0xBA, 0xFE, 0xCA] {
            let fatLittleEndian = magic == [0xBE, 0xBA, 0xFE, 0xCA]
                || magic == [0xBF, 0xBA, 0xFE, 0xCA]
            let fat64 = magic == [0xCA, 0xFE, 0xBA, 0xBF]
                || magic == [0xBF, 0xBA, 0xFE, 0xCA]
            guard let count = read32(4, littleEndian: fatLittleEndian), count > 0 else { return nil }
            let entrySize = fat64 ? 32 : 20
            var selected: (offset: UInt64, size: UInt64)?
            for index in 0..<min(Int(count), 64) {
                let entry = 8 + index * entrySize
                guard let cpuType = read32(entry, littleEndian: fatLittleEndian) else { return nil }
                let offset: UInt64?
                let size: UInt64?
                if fat64 {
                    offset = read64(entry + 8, littleEndian: fatLittleEndian)
                    size = read64(entry + 16, littleEndian: fatLittleEndian)
                } else {
                    offset = read32(entry + 8, littleEndian: fatLittleEndian).map(UInt64.init)
                    size = read32(entry + 12, littleEndian: fatLittleEndian).map(UInt64.init)
                }
                guard let offset, let size,
                      offset <= UInt64(bytes.count),
                      size <= UInt64(bytes.count) - offset else { return nil }
                if selected == nil || cpuType == 0x0100000C {
                    selected = (offset, size)
                }
                if cpuType == 0x0100000C { break }
            }
            guard let selected else { return nil }
            sliceOffset = Int(selected.offset)
            sliceSize = Int(selected.size)
        } else if magic == [0xCF, 0xFA, 0xED, 0xFE] {
            machoLittleEndian = true
        } else if magic == [0xFE, 0xED, 0xFA, 0xCF] {
            machoLittleEndian = false
        } else {
            return nil
        }

        guard sliceSize >= 32,
              let commandCount = read32(sliceOffset + 16, littleEndian: machoLittleEndian),
              let commandBytes = read32(sliceOffset + 20, littleEndian: machoLittleEndian) else { return nil }
        let commandsStart = sliceOffset + 32
        let sliceEnd = sliceOffset + sliceSize
        guard commandsStart <= sliceEnd,
              Int(commandBytes) <= sliceEnd - commandsStart else { return nil }
        let commandsEnd = commandsStart + Int(commandBytes)

        var cursor = commandsStart
        var signature: (offset: UInt32, size: UInt32)?
        for _ in 0..<min(Int(commandCount), 65536) {
            guard cursor + 8 <= commandsEnd,
                  let command = read32(cursor, littleEndian: machoLittleEndian),
                  let commandSize = read32(cursor + 4, littleEndian: machoLittleEndian),
                  commandSize >= 8,
                  Int(commandSize) <= commandsEnd - cursor else { return nil }
            if command == 0x1D, commandSize >= 16,
               let dataOffset = read32(cursor + 8, littleEndian: machoLittleEndian),
               let dataSize = read32(cursor + 12, littleEndian: machoLittleEndian) {
                signature = (dataOffset, dataSize)
                break
            }
            cursor += Int(commandSize)
        }

        guard let signature,
              UInt64(signature.offset) <= UInt64(sliceSize),
              UInt64(signature.size) <= UInt64(sliceSize) - UInt64(signature.offset) else { return nil }
        let signatureStart = sliceOffset + Int(signature.offset)
        let signatureEnd = signatureStart + Int(signature.size)
        guard signatureStart + 12 <= signatureEnd,
              read32(signatureStart, littleEndian: false) == 0xFADE0CC0,
              let blobCount = read32(signatureStart + 8, littleEndian: false),
              blobCount <= UInt32(max(0, (signatureEnd - signatureStart - 12) / 8)) else { return nil }

        for index in 0..<Int(blobCount) {
            let indexOffset = signatureStart + 12 + index * 8
            guard let slot = read32(indexOffset, littleEndian: false),
                  let blobOffset = read32(indexOffset + 4, littleEndian: false) else { return nil }
            guard slot == 5 else { continue }
            let blobStart = signatureStart + Int(blobOffset)
            guard blobStart + 8 <= signatureEnd,
                  let blobLength = read32(blobStart + 4, littleEndian: false),
                  blobLength > 8,
                  Int(blobLength) <= signatureEnd - blobStart else { return nil }
            let plistData = Data(bytes[(blobStart + 8)..<(blobStart + Int(blobLength))])
            guard let object = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil
            ) as? [String: Any] else { return nil }
            return object
        }
        return nil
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
