import Foundation

/// The answer to `POST /v1/inbox/scan`. An ingest job (ADR 0004: a companion that writes
/// finished files into `_Inbox`) calls the scan after its atomic rename. The resident
/// looks at the Inbox now, organizes what the settings allow, and reports what it found.
///
/// `found` counts the video files in the Inbox. A file with a `.part` suffix is not a video
/// file, so it is never in the count. `organized` lists the files that moved into the Library
/// during this scan. `waiting` lists the files that stay in the Inbox for review. `failed` lists
/// the files that Cargo could not organize, each with the reason.
public struct CargoInboxScanResult: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var name: String
        public var reason: String

        public init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    public var found: Int
    public var organized: [String]
    public var waiting: [String]
    public var failed: [Failure]
    /// True when the setting "Organize and rename Inbox media" is on.
    public var automaticOrganization: Bool

    public init(
        found: Int,
        organized: [String] = [],
        waiting: [String] = [],
        failed: [Failure] = [],
        automaticOrganization: Bool
    ) {
        self.found = found
        self.organized = organized
        self.waiting = waiting
        self.failed = failed
        self.automaticOrganization = automaticOrganization
    }

    /// One line for `cargoctl` and the agent tool.
    public var summary: String {
        if found == 0 { return "The Inbox has no video files." }
        var parts: [String] = []
        if !organized.isEmpty { parts.append("\(organized.count) organized") }
        if !waiting.isEmpty { parts.append("\(waiting.count) waiting for review") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        return "\(found) video file\(found == 1 ? "" : "s") in the Inbox: " + parts.joined(separator: ", ") + "."
    }
}
