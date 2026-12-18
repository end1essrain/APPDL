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
