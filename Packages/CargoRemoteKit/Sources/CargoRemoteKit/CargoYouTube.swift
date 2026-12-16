import Foundation

/// One tool that the YouTube source needs on the resident Mac.
/// It holds no path: a wire type never copies a local path.
public struct CargoYouTubeTool: Codable, Equatable, Sendable {
    public let name: String
    public let found: Bool
    /// The version the tool reports. Nil when the tool is missing or the check failed.
    public let version: String?

    public init(name: String, found: Bool, version: String? = nil) {
        self.name = name
        self.found = found
        self.version = version
    }
}

/// What the resident knows about its YouTube setup: the API key (set or not,
/// never the value) and the three tools. `cargoctl youtube status` prints it.
public struct CargoYouTubeStatus: Codable, Equatable, Sendable {
    /// The tools the YouTube downloader runs, in the order Settings shows them.
    public static let toolNames = ["yt-dlp", "deno", "ffmpeg"]

    public let keySet: Bool
    public let tools: [CargoYouTubeTool]

    public init(keySet: Bool, tools: [CargoYouTubeTool]) {
        self.keySet = keySet
        self.tools = tools
    }

    public var missingTools: [String] { tools.filter { !$0.found }.map(\.name) }

    /// The key is set and every tool is found.
    public var isReady: Bool { keySet && missingTools.isEmpty }

    /// The shell command that installs the missing tools. Nil when none is missing.
    public var installCommand: String? {
        missingTools.isEmpty ? nil : "brew install " + missingTools.joined(separator: " ")
    }

    /// One line for the snapshot connection and the Settings label.
    public var summary: String {
        if isReady { return "Ready" }
        var parts: [String] = []
        if !keySet { parts.append("No API key") }
        if !missingTools.isEmpty { parts.append("Missing " + missingTools.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// What is missing and how to fix it. Empty when the setup is ready.
    public var fixes: [String] {
        var lines: [String] = []
        if !keySet { lines.append("Set the YouTube Data API key: cargoctl youtube key set, or Settings > Accounts and sources.") }
        if let command = installCommand { lines.append("Install the missing tools: \(command)") }
        return lines
    }

    /// The snapshot carries this. It has no key and no path.
    public var connection: CargoRemoteConnection {
        CargoRemoteConnection(connected: isReady, status: summary)
    }
}

/// The body of the local-only YouTube route. Only `cargoctl` on the resident
/// Mac may call it. The key travels in this body and nowhere else.
public struct CargoLocalYouTubeRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case status, setKey, clearKey
    }

    public let action: Action
    public let key: String?

    public init(action: Action, key: String? = nil) {
        self.action = action
        self.key = key
    }
}
