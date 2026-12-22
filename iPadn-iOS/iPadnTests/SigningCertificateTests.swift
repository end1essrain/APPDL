import XCTest
@testable import iPadn

final class SigningCertificateTests: XCTestCase {
    private func certificate(
        team: String = "ABCDE12345",
        prefix: String = "ABCDE12345",
        appIdentifier: String = "ABCDE12345.com.example.app"
    ) -> SigningCertificate {
        SigningCertificate(
            id: "test",
            name: "Test",
            teamIdentifier: team,
            profileUUID: "profile",
            expirationDate: Date(timeIntervalSinceNow: 86_400),
            profileApplicationIdentifier: appIdentifier,
            applicationIdentifierPrefix: prefix
        )
    }

    func testExactBundleIdentifierIsAllowed() {
        XCTAssertTrue(SigningService.profileAllowsBundleIdentifier(
            "com.example.app",
            for: certificate()
        ))
    }

    func testWildcardBundleIdentifierIsAllowed() {
        XCTAssertTrue(SigningService.profileAllowsBundleIdentifier(
            "com.example.other",
            for: certificate(appIdentifier: "ABCDE12345.com.example.*")
        ))
    }

    func testBundleIdentifierOutsideProfileIsRejected() {
        XCTAssertFalse(SigningService.profileAllowsBundleIdentifier(
            "com.other.app",
            for: certificate()
        ))
    }

    func testLegacyApplicationIdentifierPrefixMayDifferFromTeamID() {
        let item = certificate(
            team: "ABCDE12345",
            prefix: "FGHIJ67890",
            appIdentifier: "FGHIJ67890.com.example.app"
        )
        XCTAssertTrue(SigningService.profileAllowsBundleIdentifier(
            "com.example.app",
            for: item
        ))
    }

    func testRecognizesMachOAndUniversalBinaryHeaders() {
        XCTAssertTrue(SigningService.isMachOHeader(Data([0xCF, 0xFA, 0xED, 0xFE])))
        XCTAssertTrue(SigningService.isMachOHeader(Data([0xCA, 0xFE, 0xBA, 0xBE])))
        XCTAssertTrue(SigningService.isMachOHeader(Data([0xCA, 0xFE, 0xBA, 0xBF])))
        XCTAssertFalse(SigningService.isMachOHeader(Data([0x00, 0x00, 0x00, 0x00])))
        XCTAssertFalse(SigningService.isMachOHeader(Data([0xCF, 0xFA])))
    }

    func testOldCertificateMetadataCanStillDecode() throws {
        let json = """
        {
          "id": "old",
          "name": "Legacy certificate",
          "teamIdentifier": "ABCDE12345",
          "profileUUID": "PROFILE-UUID",
          "expirationDate": 900000000
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let item = try decoder.decode(SigningCertificate.self, from: Data(json.utf8))
        XCTAssertEqual(item.id, "old")
        XCTAssertNil(item.profileApplicationIdentifier)
        XCTAssertNil(item.isDefault)
    }
}
