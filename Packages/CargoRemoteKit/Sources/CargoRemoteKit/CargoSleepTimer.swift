import Foundation

/// What a controller asks for. `off` clears a running timer.
public enum CargoSleepTimerSetting: Codable, Hashable, Sendable {
    case off
    case minutes(Int)
    case endOfItem

    /// The choices a remote offers, in menu order.
    public static let menuChoices: [CargoSleepTimerSetting] = [.minutes(15), .minutes(30), .minutes(60), .endOfItem]

    public var title: String {
        switch self {
        case .off: "Off"
        case .minutes(let value): "\(value) minutes"
        case .endOfItem: "End of this episode"
        }
    }

    private enum CodingKeys: String, CodingKey { case mode, minutes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .mode) {
        case "minutes": self = .minutes(try c.decode(Int.self, forKey: .minutes))
        case "endOfItem": self = .endOfItem
        default: self = .off
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .off: try c.encode("off", forKey: .mode)
        case .minutes(let value):
            try c.encode("minutes", forKey: .mode)
            try c.encode(value, forKey: .minutes)
        case .endOfItem: try c.encode("endOfItem", forKey: .mode)
        }
    }

    /// Parses `15`, `30`, `60`, `end` or `off` (cargoctl). Other minute counts
    /// from 1 to 600 are fine too.
    public init?(argument: String) {
        switch argument.lowercased() {
        case "off", "cancel": self = .off
        case "end", "episode", "end-of-episode": self = .endOfItem
        default:
            guard let value = Int(argument), (1...600).contains(value) else { return nil }
            self = .minutes(value)
        }
    }
}

/// One running sleep timer. A screen owns it. It is pure: the caller feeds it
/// the clock and the end of the item.
public struct CargoSleepTimer: Equatable, Sendable {
    public let endsAt: Date?
    public let atEndOfItem: Bool

    public init(endsAt: Date?, atEndOfItem: Bool) {
        self.endsAt = endsAt
        self.atEndOfItem = atEndOfItem
    }

    /// Nil for `off`.
    public init?(_ setting: CargoSleepTimerSetting, now: Date) {
        switch setting {
        case .off: return nil
        case .minutes(let value):
            guard value > 0 else { return nil }
            self.init(endsAt: now.addingTimeInterval(Double(value) * 60), atEndOfItem: false)
        case .endOfItem: self.init(endsAt: nil, atEndOfItem: true)
        }
    }

    /// True when a timed timer has run out.
    public func isDue(at now: Date) -> Bool {
        guard let endsAt else { return false }
        return now >= endsAt
    }

    /// Seconds left on a timed timer, or nil.
    public func remaining(at now: Date) -> TimeInterval? {
        endsAt.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Short text for a remote, for example "27 min left" or "End of episode".
    public func label(at now: Date) -> String {
        if atEndOfItem { return "End of episode" }
        guard let left = remaining(at: now) else { return "Off" }
        let minutes = Int((left / 60).rounded(.up))
        return "\(max(minutes, 1)) min left"
    }
}
