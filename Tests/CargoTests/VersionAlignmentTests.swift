import Foundation
import XCTest

/// One version for all five targets (factory versioning standard): `VERSION` holds it,
/// `scripts/build-number.sh` writes `Config/Version.xcconfig`, and every `Info.plist`
/// reads the generated keys.
final class VersionAlignmentTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func plistDictionary(relativePath: String) throws -> [String: Any] {
        let url = repoRoot.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: url)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(raw as? [String: Any], "Expected plist dictionary at \(relativePath)")
    }

    func testAllTargetsShareReleaseVersionAndBuildNumberSettings() throws {
        let version = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotNil(
            version.range(of: #"^(0|[1-9]\d*)\.\d\.\d$"#, options: .regularExpression),
            "VERSION is MAJOR.MINOR.PATCH with one-digit minor and patch."
        )

        for relativePath in [
            "Resources/Info.plist",
            "Resources/CargoIOS-Info.plist",
            "Resources/CargoIOSShare-Info.plist",
            "Resources/CargoTVOS-Info.plist",
            "Resources/CargoTVOSTopShelf-Info.plist"
        ] {
            let plist = try plistDictionary(relativePath: relativePath)
            XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)", relativePath)
            XCTAssertEqual(plist["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)", relativePath)
        }

        let projectYML = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        for key in ["MARKETING_VERSION:", "CURRENT_PROJECT_VERSION:"] {
            XCTAssertFalse(
                projectYML.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(key) },
                "project.yml must not set \(key) Config/Version.xcconfig holds it."
            )
        }
    }
}
