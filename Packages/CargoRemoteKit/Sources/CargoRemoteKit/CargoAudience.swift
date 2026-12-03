import Foundation

// MARK: - People and audiences (see docs/adr/0001-watching-together.md)

/// One person of the household. The ID is stable. Two people ship.
public struct CargoPersonID: RawRepresentable, Hashable, Comparable, Codable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// The first person of the household (the owner of the resident).
    public static let me = CargoPersonID(rawValue: "me")
    public static let partner = CargoPersonID(rawValue: "partner")
    /// The people the resident accepts.
    public static let known: [CargoPersonID] = [.me, .partner]

    public var isKnown: Bool { Self.known.contains(self) }

    /// 1 to 32 characters from `a-z`, `0-9` and `-`.
    public var isValid: Bool {
        (1...32).contains(rawValue.count)
            && rawValue.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        // The order of `known`, then by ID.
        let left = known.firstIndex(of: lhs) ?? known.count
        let right = known.firstIndex(of: rhs) ?? known.count
        return left == right ? lhs.rawValue < rhs.rawValue : left < right
    }

    public init(from decoder: Decoder) throws {
        let id = CargoPersonID(rawValue: try decoder.singleValueContainer().decode(String.self))
        guard id.isValid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid person ID."))
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A person and the name the apps show.
public struct CargoPerson: Codable, Equatable, Identifiable, Sendable {
    public static let maxNameLength = 40

    public let id: CargoPersonID
    public var name: String

    public init(id: CargoPersonID, name: String) {
        self.id = id
        self.name = name
    }

    /// Trimmed, at most `maxNameLength` characters. Empty becomes nil.
    public static func cleaned(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxNameLength))
    }

    public static let defaults: [CargoPerson] = [.init(id: .me, name: "Me"), .init(id: .partner, name: "Partner")]
}

/// Who watches one viewing: a set of people. The ID is the people, sorted and
/// joined with `+` (`me`, `partner`, `me+partner`). It is a stable string, so
/// it is also the key suffix of a saved position. The audience {me} adds no
/// suffix, so every key written before audiences existed stays valid.
public struct CargoAudienceID: RawRepresentable, Hashable, Comparable, Codable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public init(people: some Collection<CargoPersonID>) {
        rawValue = Set(people).sorted().map(\.rawValue).joined(separator: "+")
    }

    public static let me = CargoAudienceID(people: [.me])
    public static let partner = CargoAudienceID(people: [.partner])
    /// Both people together.
    public static let together = CargoAudienceID(people: [.me, .partner])
    /// The audiences the apps offer, in the order a chip cycles through them.
    public static let known: [CargoAudienceID] = [.me, .partner, .together]

    public var people: [CargoPersonID] { rawValue.split(separator: "+").map { CargoPersonID(rawValue: String($0)) } }
    public var isMe: Bool { self == .me }
    public var isShared: Bool { people.count > 1 }
    public var isKnown: Bool { Self.known.contains(self) }

    /// True when every person of `other` is in this audience.
    public func isSuperset(of other: CargoAudienceID) -> Bool { Set(people).isSuperset(of: other.people) }
    public func contains(_ person: CargoPersonID) -> Bool { people.contains(person) }
    public func intersects(_ other: CargoAudienceID) -> Bool { !Set(people).isDisjoint(with: other.people) }

    /// A canonical ID: valid people, sorted, no repeats.
    public var isValid: Bool {
        let parts = people
        return !parts.isEmpty && parts.count <= 8 && parts.allSatisfy(\.isValid)
            && rawValue == Self(people: parts).rawValue
    }

    public var keySuffix: String { isMe ? "" : "@\(rawValue)" }

    /// The next audience in a chip's cycle. A device with an owner cycles the
    /// owner, then both. A shared screen cycles every audience.
    public func next(owner: CargoPersonID? = nil) -> CargoAudienceID {
        let cycle: [CargoAudienceID] = owner.map { [Self(people: [$0]), .together] } ?? Self.known
        guard let index = cycle.firstIndex(of: self) else { return cycle[0] }
        return cycle[(index + 1) % cycle.count]
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let order = Self.known
        let left = order.firstIndex(of: lhs) ?? order.count
        let right = order.firstIndex(of: rhs) ?? order.count
        return left == right ? lhs.rawValue < rhs.rawValue : left < right
    }

    public init(from decoder: Decoder) throws {
        let id = CargoAudienceID(rawValue: try decoder.singleValueContainer().decode(String.self))
        guard id.isValid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid audience ID."))
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Parses a name typed on the command line: `me`, `partner` or `together`.
    public init?(parsing text: String) {
        switch text.lowercased() {
        case "me": self = .me
        case "partner": self = .partner
        case "together", "both": self = .together
        default: return nil
        }
    }
}

/// The words the apps use for each person and audience.
public struct CargoAudienceNames: Equatable, Sendable {
    public let people: [CargoPerson]

    public init(people: [CargoPerson] = CargoPerson.defaults) {
        self.people = people
    }

    public func name(of person: CargoPersonID) -> String {
        people.first { $0.id == person }?.name ?? CargoPerson.defaults.first { $0.id == person }?.name ?? person.rawValue.capitalized
    }

    /// The partner's name, or nil while it has no custom name.
    public var partnerName: String? {
        let name = name(of: .partner)
        return name == "Partner" ? nil : name
    }

    /// "Me", "Anna" or "Me & Anna".
    public func name(for audience: CargoAudienceID) -> String {
        audience.people.map(name(of:)).joined(separator: " & ")
    }

    /// A short form for a tight chip: initials.
    public func initials(for audience: CargoAudienceID) -> String {
        audience.people.map { String(name(of: $0).prefix(1)).uppercased() }.joined(separator: "+")
    }

    /// "Continue Watching" for Me, "Continue Together" for both, "Continue as Anna".
    public func continueRowTitle(for audience: CargoAudienceID) -> String {
        if audience.isMe { return "Continue Watching" }
        if audience == .together { return "Continue Together" }
        return "Continue as \(name(for: audience))"
    }

    /// The label of the title page toggle.
    public var toggleTitle: String { "Watch together" }
}

extension CargoPersonalCatalog {
    /// The household. A catalog with no list has the two default people.
    public var household: [CargoPerson] { people.isEmpty ? CargoPerson.defaults : people }
    public var audienceNames: CargoAudienceNames { .init(people: household) }

    /// The audience the person chose for this title, if any.
    public func rememberedAudience(for title: CargoPersonalTitle?) -> CargoAudienceID? {
        title?.keys.lazy.compactMap { titleAudiences[$0] }.first
    }

    /// Stores the choice under every key of the title. Nil forgets it.
    public mutating func setDefaultAudience(_ audience: CargoAudienceID?, for title: CargoPersonalTitle) {
        for key in title.keys { titleAudiences[key] = audience }
    }

    /// The audience a new playback of this title uses when the device has none of its own.
    public func defaultAudience(for title: CargoPersonalTitle?) -> CargoAudienceID {
        rememberedAudience(for: title) ?? .me
    }

    /// Watched by this exact audience.
    public func hasWatched(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil, by audience: CargoAudienceID) -> Bool {
        entry(for: title, episode: episode)?.audiences.contains(audience) == true
    }

    /// Watched by this person, alone or with others.
    public func hasWatched(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil, person: CargoPersonID) -> Bool {
        entry(for: title, episode: episode)?.audiences.contains { $0.contains(person) } == true
    }

    /// The Watched rule for a viewer. On an iPhone the viewer is its owner. On
    /// a shared screen it is the current audience, so a title is watched when
    /// any person of the audience watched it. With no viewer (the resident,
    /// lists that belong to nobody) it is watched when anyone watched it.
    public func isWatched(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil, for viewer: CargoAudienceID?) -> Bool {
        guard let viewer else { return isWatched(title, episode: episode) }
        return entry(for: title, episode: episode)?.audiences.contains { $0.intersects(viewer) } == true
    }

    /// Seen by an audience: a viewing with at least these people. A solo
    /// viewing never counts for a shared audience.
    public func hasSeen(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil, as audience: CargoAudienceID) -> Bool {
        entry(for: title, episode: episode)?.audiences.contains { $0.isSuperset(of: audience) } == true
    }

    /// True when this exact audience watched any episode or the whole of this title.
    public func hasActivity(of audience: CargoAudienceID, in title: CargoPersonalTitle) -> Bool {
        entries.contains { $0.title.matches(title) && $0.audiences.contains(audience) }
    }
}
