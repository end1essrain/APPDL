import XCTest
@testable import iPadn

final class SigningOptionsTests: XCTestCase {
    func testAdvancedOptionsModifyOnlyRequestedInfoPlistKeys() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningOptionsTests-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let infoURL = app.appendingPathComponent("Info.plist")
        let original: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["example"]]],
            "UISupportedDevices": ["iPhone14,2"]
        ]
        try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
            .write(to: infoURL)

        let options = SigningOptions(
            fileSharing: true,
            itunesFileSharing: true,
            proMotion: true,
            gameMode: true,
            iPadFullscreen: true,
            removeURLSchemes: true,
            removeSupportedDevices: true,
            appearance: .dark
        )
        try SigningService.applyOptions(options, to: app)

        let resultData = try Data(contentsOf: infoURL)
        let result = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: resultData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(result["CFBundleIdentifier"] as? String, "com.example.app")
        XCTAssertEqual(result["UISupportsDocumentBrowser"] as? Bool, true)
        XCTAssertEqual(result["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertEqual(result["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(result["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
        XCTAssertEqual(result["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(result["UIRequiresFullScreen"] as? Bool, true)
        XCTAssertEqual(result["UIUserInterfaceStyle"] as? String, "Dark")
        XCTAssertNil(result["CFBundleURLTypes"])
        XCTAssertNil(result["UISupportedDevices"])
    }


    func testReplacementRulesLocalizedNamesAndLiquidGlassAreApplied() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningReplacementTests-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        let extensionURL = app.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        let localization = app.appendingPathComponent("en.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localization, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mainInfo: [String: Any] = [
            "CFBundleIdentifier": "com.example.main",
            "CFBundleDisplayName": "Example"
        ]
        let extensionInfo: [String: Any] = [
            "CFBundleIdentifier": "com.example.widget",
            "CFBundleDisplayName": "Widget"
        ]
        try PropertyListSerialization.data(fromPropertyList: mainInfo, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: extensionInfo, format: .xml, options: 0)
            .write(to: extensionURL.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Example", "CFBundleName": "Example"],
            format: .xml,
            options: 0
        ).write(to: localization.appendingPathComponent("InfoPlist.strings"))

        var options = SigningOptions()
        options.identifierReplacements = ["com.example.widget": "com.example.widget.new"]
        options.displayNameReplacements = ["Widget": "Widget New"]
        options.localizedDisplayName = "Localized Example"
        options.changeLocalizedDisplayName = true
        options.disableLiquidGlass = true
        try SigningService.applyOptions(options, to: app)

        let mainResult = try XCTUnwrap(
            NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) as? [String: Any]
        )
        let extensionResult = try XCTUnwrap(
            NSDictionary(contentsOf: extensionURL.appendingPathComponent("Info.plist")) as? [String: Any]
        )
        let localizedResult = try XCTUnwrap(
            NSDictionary(contentsOf: localization.appendingPathComponent("InfoPlist.strings")) as? [String: Any]
        )
        XCTAssertEqual(mainResult["UIDesignRequiresCompatibility"] as? Bool, true)
        XCTAssertEqual(extensionResult["CFBundleIdentifier"] as? String, "com.example.widget.new")
        XCTAssertEqual(extensionResult["CFBundleDisplayName"] as? String, "Widget New")
        XCTAssertEqual(localizedResult["CFBundleDisplayName"] as? String, "Localized Example")
        XCTAssertEqual(localizedResult["CFBundleName"] as? String, "Localized Example")
    }


    func testEmbeddedProfileUDIDParserHandlesCMSTrailingBytes() throws {
        let udid = "00008110-0012345678901234"
        let profile: [String: Any] = ["ProvisionedDevices": [udid]]
        let plist = try PropertyListSerialization.data(
            fromPropertyList: profile,
            format: .xml,
            options: 0
        )
        var cmsWrapped = plist
        cmsWrapped.append(contentsOf: [0x30, 0x82, 0x01, 0x00])
        XCTAssertEqual(SigningService.deviceUDID(fromProvisioningProfileData: cmsWrapped), udid)

        let multiDeviceProfile: [String: Any] = [
            "ProvisionedDevices": [udid, "00008110-0012345678909999"]
        ]
        let multiDeviceData = try PropertyListSerialization.data(
            fromPropertyList: multiDeviceProfile,
            format: .xml,
            options: 0
        )
        XCTAssertNil(SigningService.deviceUDID(fromProvisioningProfileData: multiDeviceData))
    }

    func testEmbeddedProfileUDIDParserHandlesCMSBinaryPlistPayload() throws {
        let udid = "00008110-0012345678901234"
        let profile: [String: Any] = ["ProvisionedDevices": [udid]]
        let binaryPlist = try PropertyListSerialization.data(
            fromPropertyList: profile,
            format: .binary,
            options: 0
        )

        // Minimal CMS ContentInfo/SignedData envelope containing an OCTET STRING.
        let dataOID = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01])
        let signedDataOID = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02])
        let octets = der(0x04, content: binaryPlist)
        let explicitContent = der(0xA0, content: octets)
        var encapContent = dataOID
        encapContent.append(explicitContent)
        let encap = der(0x30, content: encapContent)
        let version = Data([0x02, 0x01, 0x01])
        let digestAlgorithms = der(0x31, content: Data())
        var signedPayload = version
        signedPayload.append(digestAlgorithms)
        signedPayload.append(encap)
        let signedData = der(0x30, content: signedPayload)
        let explicitSignedData = der(0xA0, content: signedData)
        var contentInfo = signedDataOID
        contentInfo.append(explicitSignedData)
        let cmsProfile = der(0x30, content: contentInfo)

        XCTAssertEqual(SigningService.deviceUDID(fromProvisioningProfileData: cmsProfile), udid)
    }

    private func der(_ tag: UInt8, content: Data) -> Data {
        var result = Data([tag])
        let count = content.count
        if count < 0x80 {
            result.append(UInt8(count))
        } else {
            var value = count
            var lengthBytes: [UInt8] = []
            while value > 0 {
                lengthBytes.insert(UInt8(value & 0xFF), at: 0)
                value >>= 8
            }
            result.append(0x80 | UInt8(lengthBytes.count))
            result.append(contentsOf: lengthBytes)
        }
        result.append(content)
        return result
    }

    func testDefaultOptionsLeaveInfoPlistUnchanged() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningOptionsDefaults-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let infoURL = app.appendingPathComponent("Info.plist")
        let original: [String: Any] = ["CFBundleIdentifier": "com.example.app"]
        try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
            .write(to: infoURL)

        try SigningService.applyOptions(SigningOptions(), to: app)
        let resultData = try Data(contentsOf: infoURL)
        let result = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: resultData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(result["CFBundleIdentifier"] as? String, "com.example.app")
        XCTAssertNil(result["UIFileSharingEnabled"])
        XCTAssertNil(result["UIUserInterfaceStyle"])
    }
}
