import XCTest
@testable import iPadn

final class SigningSourceTests: XCTestCase {
    func testParsesLegacyAltStoreRepositoryAndAppVersions() throws {
        let json = """
        {
          "name": "Example Source",
          "identifier": "dev.example.source",
          "iconURL": "https://example.com/icon.png",
          "apps": [{
            "name": "Example App",
            "bundleIdentifier": "dev.example.app",
            "developerName": "Example Dev",
            "localizedDescription": "A test application",
            "iconURL": "https://example.com/app.png",
            "versions": [{
              "version": "2.1.0",
              "date": "2026-12-01",
              "downloadURL": "https://example.com/app.ipa",
              "size": 12345,
              "minOSVersion": "16.0"
            }]
          }]
        }
        """
        let source = try SigningSourceService.parseRepository(
            Data(json.utf8),
            url: try XCTUnwrap(URL(string: "https://example.com/source.json"))
        )

        XCTAssertEqual(source.name, "Example Source")
        XCTAssertEqual(source.id, "dev.example.source")
        XCTAssertEqual(source.apps.count, 1)
        XCTAssertEqual(source.apps[0].name, "Example App")
        XCTAssertEqual(source.apps[0].bundleIdentifier, "dev.example.app")
        XCTAssertEqual(source.apps[0].latestVersion?.version, "2.1.0")
        XCTAssertEqual(source.apps[0].latestVersion?.minimumOS, "16.0")
        XCTAssertEqual(source.apps[0].latestVersion?.downloadURL?.absoluteString, "https://example.com/app.ipa")
    }

    func testParsesTopLevelDownloadURLWhenVersionsAreAbsent() throws {
        let json = """
        {
          "name": "Simple Source",
          "apps": [{
            "name": "Simple App",
            "bundleID": "dev.example.simple",
            "version": "1.0",
            "downloadURL": "https://example.com/simple.ipa"
          }]
        }
        """
        let source = try SigningSourceService.parseRepository(
            Data(json.utf8),
            url: try XCTUnwrap(URL(string: "https://example.com/apps.json"))
        )

        XCTAssertEqual(source.apps.first?.latestVersion?.version, "1.0")
        XCTAssertEqual(source.apps.first?.latestVersion?.downloadURL?.absoluteString, "https://example.com/simple.ipa")
    }

    func testRejectsNonAltStorePayloadAndInvalidSourceSchemes() throws {
        XCTAssertThrowsError(try SigningSourceService.parseRepository(
            Data("{\"name\":\"No apps\"}".utf8),
            url: try XCTUnwrap(URL(string: "https://example.com/source.json"))
        ))
        XCTAssertThrowsError(try SigningSourceService.validatedURL("file:///etc/passwd"))
        XCTAssertThrowsError(try SigningSourceService.validatedURL("javascript:alert(1)"))
    }
}
