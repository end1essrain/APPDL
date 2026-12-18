import Foundation
import Security
import ZIPFoundation
import Zsign

struct SigningCertificate: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let teamIdentifier: String
    let profileUUID: String
    let expirationDate: Date

    var isExpired: Bool { expirationDate <= Date() }
}

enum SigningServiceError: LocalizedError {
    case invalidCertificate
    case invalidPassword
    case expiredCertificate
    case invalidIPA
    case unsafeArchive
    case signingFailed
    case outputFailed

    var errorDescription: String? {
        switch self {
        case .invalidCertificate: return "描述文件无效或无法读取。"
        case .invalidPassword: return "P12 密码错误，或证书文件无效。"
        case .expiredCertificate: return "该签名证书已过期。"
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

    static func importCertificate(p12URL: URL, profileURL: URL, password: String) throws -> SigningCertificate {
        let p12Access = p12URL.startAccessingSecurityScopedResource()
        let profileAccess = profileURL.startAccessingSecurityScopedResource()
        defer {
            if p12Access { p12URL.stopAccessingSecurityScopedResource() }
            if profileAccess { profileURL.stopAccessingSecurityScopedResource() }
        }

        let p12Data = try Data(contentsOf: p12URL)
        var importedItems: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        let status = SecPKCS12Import(p12Data as CFData, options, &importedItems)
        guard status == errSecSuccess, let identities = importedItems as? [[String: Any]], !identities.isEmpty else {
            throw SigningServiceError.invalidPassword
        }

        let profileData = try Data(contentsOf: profileURL)
        guard let xmlRange = profileData.range(of: Data("<?xml".utf8)) else {
            throw SigningServiceError.invalidCertificate
        }
        let xmlData = profileData.subdata(in: xmlRange.lowerBound..<profileData.endIndex)
        guard let profile = try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any],
              let expiration = profile["ExpirationDate"] as? Date,
              let team = (profile["TeamIdentifier"] as? [String])?.first,
              let uuid = profile["UUID"] as? String else {
            throw SigningServiceError.invalidCertificate
        }
        guard expiration > Date() else { throw SigningServiceError.expiredCertificate }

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
                expirationDate: expiration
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

    static func deleteCertificate(_ certificate: SigningCertificate) {
        try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(certificate.id))
        deletePassword(for: certificate.id)
        try? saveCertificates(loadCertificates().filter { $0.id != certificate.id })
    }

    static func signIPA(at sourceURL: URL, with certificate: SigningCertificate, password: String, customIdentifier: String = "", customName: String = "", customVersion: String = "") throws -> URL {
        guard !certificate.isExpired else { throw SigningServiceError.expiredCertificate }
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
            let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !entry.path.hasPrefix("/"), !components.contains(".."), !entry.path.contains("\\") else {
                throw SigningServiceError.unsafeArchive
            }
            let destination = work.appendingPathComponent(entry.path).standardizedFileURL
            guard destination.path.hasPrefix(work.standardizedFileURL.path + "/") else {
                throw SigningServiceError.unsafeArchive
            }
            if entry.type == .directory {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if entry.type == .symlink {
                    guard entry.uncompressedSize > 0, entry.uncompressedSize <= 4096 else {
                        throw SigningServiceError.unsafeArchive
                    }
                    var linkData = Data()
                    _ = try input.extract(entry, consumer: { chunk in
                        guard linkData.count + chunk.count <= 4096 else {
                            throw SigningServiceError.unsafeArchive
                        }
                        linkData.append(chunk)
                    })
                    guard let target = String(data: linkData, encoding: .utf8),
                          !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\") else {
                        throw SigningServiceError.unsafeArchive
                    }
                    let resolvedTarget = URL(
                        fileURLWithPath: target,
                        relativeTo: destination.deletingLastPathComponent()
                    ).standardizedFileURL
                    guard resolvedTarget.path.hasPrefix(work.standardizedFileURL.path + "/") else {
                        throw SigningServiceError.unsafeArchive
                    }
                }
                try input.extract(entry, to: destination)
            }
        }

        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        let applications = (try? FileManager.default.contentsOfDirectory(
            at: payload, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension == "app" } ?? []
        guard let appURL = applications.first else { throw SigningServiceError.invalidIPA }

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
                try output.addEntry(with: relativePath, fileURL: fileURL, compressionMethod: .deflate)
            }
            return outputURL
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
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
