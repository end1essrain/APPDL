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
