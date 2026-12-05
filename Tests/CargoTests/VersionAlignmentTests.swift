import Foundation
import XCTest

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
        let macPlist = try plistDictionary(relativePath: "Resources/Info.plist")
        let macVersion = try XCTUnwrap(macPlist["CFBundleShortVersionString"] as? String)
        XCTAssertFalse(macVersion.isEmpty)
        XCTAssertFalse(macVersion.hasPrefix("$("), "macOS Info.plist provides the literal release version.")
        XCTAssertEqual(macPlist["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)")

        for relativePath in [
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
        XCTAssertTrue(
            projectYML.contains(#"MARKETING_VERSION: "\#(macVersion)""#),
            "project.yml MARKETING_VERSION should match Resources/Info.plist (\(macVersion))."
        )
        XCTAssertFalse(
            projectYML.contains(#"CURRENT_PROJECT_VERSION: "1""#),
            "No target should hardcode CURRENT_PROJECT_VERSION to 1."
        )
    }
}
