import Foundation
import ZIPFoundation
import ImageIO
import UIKit

/// Metadata owned by the signing feature. It deliberately does not use
/// PackageService or the App Store package model while inspecting an IPA.
struct SigningAppInfo {
    let id: String
    let name: String
    let bundleID: String
    let version: String
    let size: Int64
    let minimumOS: String
    let bundleVersion: String

    /// Convert only at the explicit hand-off to iPadn's installer.
    var installationApp: StoreApp {
        StoreApp(
            id: id,
            name: name,
            bundleID: bundleID,
            version: version,
            size: size,
            minimumOS: minimumOS,
            bundleVersion: bundleVersion.isEmpty ? nil : bundleVersion
        )
    }
}

enum SigningIPAInspectionError: LocalizedError {
    case invalidArchive
    case appNotFound
    case invalidInfoPlist

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "无法读取 IPA 压缩包，请确认文件完整且格式正确。"
        case .appNotFound:
            return "IPA 中没有找到 Payload 下有效的主应用（.app/Info.plist）。"
        case .invalidInfoPlist:
            return "已找到应用目录，但无法读取应用的 Info.plist。"
        }
    }
}

/// IPA parsing and app discovery used only by the signing feature.
enum SigningIPAInspector {
    private static let plistLimit = 2 * 1024 * 1024
    private static let imageLimit = 8 * 1024 * 1024

    static func inspect(_ url: URL) throws -> SigningAppInfo {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw SigningIPAInspectionError.invalidArchive
        }

        guard let (_, plist, _) = try mainAppEntry(in: archive) else {
            throw SigningIPAInspectionError.appNotFound
        }

        let metadata = archive.first(where: {
            normalizedComponents($0.path)?.map({ $0.lowercased() }) == ["itunesmetadata.plist"]
        }).flatMap { try? readPlist($0, archive: archive) } ?? [:]

        let itemName = string(metadata["itemName"])
        let bundleName = string(plist["CFBundleDisplayName"] ?? plist["CFBundleName"])
        let name = !itemName.isEmpty ? itemName
            : (!bundleName.isEmpty ? bundleName : url.deletingPathExtension().lastPathComponent)

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        return SigningAppInfo(
            id: UUID().uuidString,
            name: name,
            bundleID: string(plist["CFBundleIdentifier"]),
            version: string(plist["CFBundleShortVersionString"]),
            size: size,
            minimumOS: string(plist["MinimumOSVersion"]),
            bundleVersion: string(plist["CFBundleVersion"])
        )
    }

    /// Extracted app discovery is restricted to direct children of a Payload
    /// directory, so Watch apps and nested extension bundles are not selected.
    static func findMainAppDirectory(in extractionRoot: URL) throws -> URL {
        let fileManager = FileManager.default
        var payloadDirectories: [URL] = []
        let directPayload = extractionRoot.appendingPathComponent("Payload", isDirectory: true)
        if fileManager.fileExists(atPath: directPayload.path) {
            payloadDirectories.append(directPayload)
        }

        if let enumerator = fileManager.enumerator(
            at: extractionRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let candidate as URL in enumerator {
                guard candidate.lastPathComponent.lowercased() == "payload",
                      candidate.standardizedFileURL != directPayload.standardizedFileURL else { continue }
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    payloadDirectories.append(candidate)
                }
            }
        }

        payloadDirectories.sort { $0.pathComponents.count < $1.pathComponents.count }
        for payload in payloadDirectories {
            let children = (try? fileManager.contentsOfDirectory(
                at: payload,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )) ?? []

            let apps = children.filter { candidate in
                guard candidate.pathExtension.lowercased() == "app" else { return false }
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return false }
                return readBundleInfo(at: candidate) != nil
            }.sorted { lhs, rhs in
                let left = readBundleInfo(at: lhs) ?? [:]
                let right = readBundleInfo(at: rhs) ?? [:]
                let leftIsApp = string(left["CFBundlePackageType"]).uppercased() == "APPL"
                let rightIsApp = string(right["CFBundlePackageType"]).uppercased() == "APPL"
                if leftIsApp != rightIsApp { return leftIsApp }
                let leftHasExecutable = executableExists(in: lhs, info: left)
                let rightHasExecutable = executableExists(in: rhs, info: right)
                if leftHasExecutable != rightHasExecutable { return leftHasExecutable }
                return lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
            }

            if let app = apps.first { return app }
        }

        throw SigningIPAInspectionError.appNotFound
    }

    static func iconPNG(from url: URL) throws -> Data? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw SigningIPAInspectionError.invalidArchive
        }

        guard let (_, plist, appPrefix) = try mainAppEntry(in: archive) else {
            throw SigningIPAInspectionError.appNotFound
        }
        let appPrefixComponents = appPrefix.split(separator: "/").map(String.init)

        let phoneIcons = (plist["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any] ?? [:]
        let padIcons = (plist["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any] ?? [:]
        let declared = (phoneIcons["CFBundleIconFiles"] as? [String] ?? [])
            + (padIcons["CFBundleIconFiles"] as? [String] ?? [])
            + (plist["CFBundleIconFiles"] as? [String] ?? [])
            + [string(plist["CFBundleIconFile"])]
        let declaredNames = Set(declared.filter { !$0.isEmpty }.map {
            (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        })

        var best: (pixels: Int, data: Data)?
        for entry in archive {
            guard entry.type == .file,
                  let components = normalizedComponents(entry.path),
                  components.count > appPrefixComponents.count,
                  Array(components.prefix(appPrefixComponents.count)) == appPrefixComponents,
                  components.last?.lowercased().hasSuffix(".png") == true else { continue }

            let relative = components.dropFirst(appPrefixComponents.count).joined(separator: "/")
            let filename = (components.last! as NSString).lastPathComponent.lowercased()
            let declaredMatch = declaredNames.contains { filename == $0 + ".png" || filename.hasPrefix($0 + "@") || filename.hasPrefix($0 + "~") }
            let assetCatalogMatch = relative.hasPrefix("Assets.xcassets/AppIcon.appiconset/")
                || relative.hasPrefix("Assets.xcassets/AppIcon~ipad.appiconset/")
            let rootPNG = !relative.contains("/")
            guard declaredMatch || assetCatalogMatch || rootPNG else { continue }

            guard let data = try readData(entry, archive: archive, limit: imageLimit),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 4096, height <= 4096,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512
                  ] as CFDictionary) else { continue }

            let pixels = width * height
            if pixels > (best?.pixels ?? 0) {
                best = (pixels, UIImage(cgImage: image).pngData() ?? data)
            }
        }
        return best?.data
    }

    private static func mainAppEntry(in archive: Archive) throws -> (Entry, [String: Any], String)? {
        var candidates: [(Entry, [String: Any], String)] = []
        for entry in archive {
            guard entry.type == .file,
                  let components = normalizedComponents(entry.path),
                  components.count >= 3,
                  let payloadIndex = components.firstIndex(where: { $0.lowercased() == "payload" }),
                  payloadIndex + 2 == components.count - 1,
                  components[payloadIndex + 1].lowercased().hasSuffix(".app"),
                  components.last?.lowercased() == "info.plist" else { continue }
            guard let plist = try? readPlist(entry, archive: archive) else { continue }
            let packageType = string(plist["CFBundlePackageType"]).uppercased()
            if !packageType.isEmpty && packageType != "APPL" { continue }
            let prefix = components[0..<(payloadIndex + 2)].joined(separator: "/") + "/"
            candidates.append((entry, plist, prefix))
        }

        candidates.sort { lhs, rhs in
            let leftHasExecutable = !string(lhs.1["CFBundleExecutable"]).isEmpty
            let rightHasExecutable = !string(rhs.1["CFBundleExecutable"]).isEmpty
            if leftHasExecutable != rightHasExecutable { return leftHasExecutable }
            return lhs.2.localizedCaseInsensitiveCompare(rhs.2) == .orderedAscending
        }
        return candidates.first
    }

    private static func readBundleInfo(at appURL: URL) -> [String: Any]? {
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              data.count <= plistLimit,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return object as? [String: Any]
    }

    private static func executableExists(in appURL: URL, info: [String: Any]) -> Bool {
        let executable = string(info["CFBundleExecutable"])
        guard !executable.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: appURL.appendingPathComponent(executable).path)
    }

    private static func normalizedComponents(_ path: String) -> [String]? {
        var components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        while components.first == "." { components.removeFirst() }
        guard !components.contains("..") else { return nil }
        return components
    }

    private static func readPlist(_ entry: Entry, archive: Archive) throws -> [String: Any] {
        guard let data = try readData(entry, archive: archive, limit: plistLimit),
              let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw SigningIPAInspectionError.invalidInfoPlist
        }
        return object
    }

    private static func readData(_ entry: Entry, archive: Archive, limit: Int) throws -> Data? {
        guard entry.type == .file, entry.uncompressedSize <= UInt64(limit) else { return nil }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= limit else {
                throw SigningIPAInspectionError.invalidInfoPlist
            }
            data.append(chunk)
        }
        guard checksum == entry.checksum else { throw SigningIPAInspectionError.invalidArchive }
        return data
    }

    private static func string(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
