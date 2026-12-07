import Foundation

/// One request that the resident refused with 401. It holds the time, the
/// peer address and the route. It never holds a token, a header or a query.
public struct CargoAuthFailure: Codable, Equatable, Sendable {
    public let at: Date
    public let address: String?
    public let route: String

    public init(at: Date, address: String?, route: String) {
        self.at = at
        self.address = address
        self.route = route
    }
}

/// The failed sign-ins since the resident started: a count and the latest
/// few. Pure value logic, so the rules are unit tested.
public struct CargoAuthFailureLog: Codable, Equatable, Sendable {
    /// The log keeps this many entries. The oldest goes first.
    public static let recentLimit = 20
    /// A route longer than this is cut. A client controls the path it sends.
    public static let routeLimit = 80

    public private(set) var count: Int
    /// Newest first.
    public private(set) var recent: [CargoAuthFailure]

    public init(count: Int = 0, recent: [CargoAuthFailure] = []) {
        self.count = count
        self.recent = recent
    }

    public var last: CargoAuthFailure? { recent.first }

    public mutating func record(at date: Date, address: String?, path: String) {
        count += 1
        recent.insert(CargoAuthFailure(at: date, address: Self.cleanAddress(address), route: Self.cleanRoute(path)), at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }

    /// The path without a query, with control characters removed, cut to the
    /// limit. A playback stream path holds a session capability, so it shows
    /// only the prefix.
    public static func cleanRoute(_ path: String) -> String {
        var route = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let streamPrefix = "/v1/playback/stream/"
        if route.hasPrefix(streamPrefix) { route = streamPrefix + "..." }
        let printable = route.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        var text = String(String.UnicodeScalarView(printable))
        if text.count > routeLimit { text = String(text.prefix(routeLimit)) + "..." }
        return text.isEmpty ? "/" : text
    }

    static func cleanAddress(_ address: String?) -> String? {
        guard let address else { return nil }
        let printable = address.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        let text = String(String.UnicodeScalarView(printable).prefix(64))
        return text.isEmpty ? nil : text
    }
}

/// Which callers a resident answers. With remote access off, only `cargoctl`
/// and the Mac app (the local CLI token, on loopback) get an answer.
public enum CargoRemoteAccessPolicy {
    public enum Verdict: Equatable, Sendable {
        case allow
        /// The resident refuses with 403 `remote_access_off`. It does not count as a failed sign-in.
        case refuseRemoteAccessOff
    }

    /// `isLocalCLI` is true when the request carries the local CLI token from a
    /// loopback peer. `isLocalPlaybackStream` is true for a media request: the
    /// session capability in its URL is the only check, and it never leaves this Mac.
    public static func verdict(remoteAccessOn: Bool, isLocalCLI: Bool, isLocalPlaybackStream: Bool) -> Verdict {
        if remoteAccessOn || isLocalCLI || isLocalPlaybackStream { return .allow }
        return .refuseRemoteAccessOff
    }
}
