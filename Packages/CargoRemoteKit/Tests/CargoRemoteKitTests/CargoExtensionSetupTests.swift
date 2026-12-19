import XCTest
@testable import CargoRemoteKit

final class CargoExtensionSetupTests: XCTestCase {
    func testManifestDecodesAndValidatesSetupSteps() throws {
        let json = """
        {
          "protocolVersion": 1,
          "id": "demo-ext",
          "name": "Demo Extension",
          "version": "1.0.0",
          "description": "Fallback blurb",
          "setup": {
            "blurb": "Connect your account.",
            "steps": [
              {
                "id": "get-key",
                "kind": "get",
                "title": "Get an API key",
                "detail": "Open your account page.",
                "url": "https://example.com/account"
              },
              {
                "id": "enter-key",
                "kind": "enter",
                "title": "Paste the key",
                "detail": "Paste it here.",
                "fields": [
                  { "id": "username", "label": "Username", "kind": "text" },
                  { "id": "api-key", "label": "API key" }
                ]
              },
              {
                "id": "test",
                "kind": "test",
                "title": "Test",
                "detail": "Checks your account."
              }
            ]
          }
        }
        """

        let decoded = try JSONDecoder().decode(CargoExtensionManifest.self, from: Data(json.utf8))
        let manifest = try XCTUnwrap(decoded.validated())
        let setup = try XCTUnwrap(manifest.setup)

        XCTAssertEqual(setup.blurb, "Connect your account.")
        XCTAssertEqual(setup.steps.count, 3)
        XCTAssertEqual(setup.steps[0].actionTitle, "Open\u{2026}")
        XCTAssertEqual(setup.steps[0].url, "https://example.com/account")
        XCTAssertEqual(setup.steps[1].actionTitle, "Save")
        XCTAssertEqual(setup.steps[1].fields.map(\.kind), [.text, .secret])
        XCTAssertEqual(setup.steps[1].fields.map(\.required), [true, true])
        XCTAssertEqual(setup.steps[2].actionTitle, "Test")

        let serviceSetup = setup.toServiceSetup(id: manifest.id, name: manifest.name, fallbackBlurb: manifest.description ?? "")
        XCTAssertEqual(serviceSetup.id, "demo-ext")
        XCTAssertEqual(serviceSetup.name, "Demo Extension")
        XCTAssertEqual(serviceSetup.blurb, "Connect your account.")
        XCTAssertEqual(serviceSetup.steps.count, 3)
        XCTAssertEqual(serviceSetup.steps[1].fields.map(\.isSecret), [false, true])
    }

    func testValidationDropsNonHTTPSOrCredentialedURLsAndEmptyEnterSteps() {
        let setup = CargoExtensionSetup(steps: [
            CargoExtensionSetupStep(id: "http-get", kind: .get, title: "Bad", detail: "", url: "http://example.com"),
            CargoExtensionSetupStep(id: "cred-get", kind: .signIn, title: "Cred", detail: "", url: "https://user:pass@example.com"),
            CargoExtensionSetupStep(id: "empty-enter", kind: .enter, title: "Empty", detail: "", fields: []),
            CargoExtensionSetupStep(id: "valid-test", kind: .test, title: "Test", detail: "Checks connection.")
        ])

        let validated = setup.validated()
        XCTAssertEqual(validated?.steps.map(\.id), ["valid-test"])
    }

    func testSetupStatusLabelMatchesServiceRules() {
        XCTAssertEqual(CargoExtensionSetupStatus(completedSteps: 0, totalSteps: 3).label, .notSetUp)
        XCTAssertEqual(CargoExtensionSetupStatus(completedSteps: 2, totalSteps: 3).label, .needsAttention)
        XCTAssertEqual(CargoExtensionSetupStatus(completedSteps: 2, totalSteps: 3, testFailed: true).label, .cantReach)
        XCTAssertEqual(CargoExtensionSetupStatus(completedSteps: 3, totalSteps: 3).label, .connected)
    }
}
