import Foundation

/// A TV network that Discover can browse. `id` is the stable TMDB network ID.
public struct CargoTVNetwork: Codable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    /// The Discover source of this network. Networks list TV shows only.
    public var source: CargoDiscoverQuerySource { .network(id: id, name: name) }

    public static let maxCustomCount = 40

    /// Drops invalid and duplicate networks, trims names, and caps the custom list.
    public static func sanitized(_ list: [CargoTVNetwork]) -> [CargoTVNetwork] {
        var seen = Set<Int>()
        var result: [CargoTVNetwork] = []
        for network in list where network.id > 0 && seen.insert(network.id).inserted {
            let trimmed = network.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let cleanName = trimmed.count <= 80 ? trimmed : String(trimmed.prefix(80))
            result.append(CargoTVNetwork(id: network.id, name: cleanName))
            if result.count == maxCustomCount { break }
        }
        return result
    }
}

/// The TV networks that Cargo offers, grouped by country. This is the one list:
/// Apple TV, `cargoctl` and every other surface that shows networks read it here.
public enum CargoTVNetworks {
    public struct Country: Hashable, Identifiable, Sendable {
        /// ISO 3166-1 code, the same code as the TMDB watch region (`GB`, `BR`, `US`).
        public let code: String
        public let name: String
        public let networks: [CargoTVNetwork]

        public var id: String { code }
    }

    /// The United Kingdom and Brazil come first, then the United States.
    public static let countries: [Country] = [
        Country(code: "GB", name: "United Kingdom", networks: [
            .init(id: 4, name: "BBC One"),
            .init(id: 332, name: "BBC Two"),
            .init(id: 3, name: "BBC Three"),
            .init(id: 100, name: "BBC Four"),
            .init(id: 9, name: "ITV1"),
            .init(id: 26, name: "Channel 4"),
            .init(id: 136, name: "E4"),
            .init(id: 99, name: "Channel 5"),
            .init(id: 1063, name: "Sky Atlantic"),
            .init(id: 214, name: "Sky One")
        ]),
        Country(code: "BR", name: "Brazil", networks: [
            .init(id: 60, name: "TV Globo"),
            .init(id: 3290, name: "Globoplay"),
            .init(id: 1092, name: "Multishow"),
            .init(id: 1139, name: "GNT"),
            .init(id: 1262, name: "Canal Brasil"),
            .init(id: 2028, name: "Viva"),
            .init(id: 1748, name: "GloboNews")
        ]),
        Country(code: "US", name: "United States", networks: [
            .init(id: 2, name: "ABC"),
            .init(id: 16, name: "CBS"),
            .init(id: 6, name: "NBC"),
            .init(id: 19, name: "FOX"),
            .init(id: 71, name: "The CW"),
            .init(id: 14, name: "PBS"),
            .init(id: 49, name: "HBO"),
            .init(id: 67, name: "Showtime"),
            .init(id: 318, name: "Starz"),
            .init(id: 174, name: "AMC"),
            .init(id: 88, name: "FX"),
            .init(id: 30, name: "USA Network"),
            .init(id: 77, name: "Syfy"),
            .init(id: 41, name: "TNT"),
            .init(id: 47, name: "Comedy Central"),
            .init(id: 80, name: "Adult Swim"),
            .init(id: 74, name: "Bravo"),
            .init(id: 129, name: "A&E"),
            .init(id: 65, name: "History"),
            .init(id: 64, name: "Discovery"),
            .init(id: 43, name: "National Geographic"),
            .init(id: 13, name: "Nickelodeon"),
            .init(id: 56, name: "Cartoon Network"),
            .init(id: 54, name: "Disney Channel")
        ])
    ]

    /// The countries with the resident's region first. The other countries keep their order.
    public static func countries(region: String?) -> [Country] {
        guard let region = region?.uppercased(), let index = countries.firstIndex(where: { $0.code == region }) else {
            return countries
        }
        var ordered = countries
        ordered.insert(ordered.remove(at: index), at: 0)
        return ordered
    }

    /// Every network of every country.
    public static var all: [CargoTVNetwork] { countries.flatMap(\.networks) }

    /// Prepends valid user-added networks not already in the built-in list, then the regional countries.
    public static func withCustom(_ custom: [CargoTVNetwork], region: String?) -> [Country] {
        let builtInIDs = Set(all.map(\.id))
        let uniqueCustom = CargoTVNetwork.sanitized(custom).filter { !builtInIDs.contains($0.id) }
        guard !uniqueCustom.isEmpty else { return countries(region: region) }
        return [Country(code: "CUSTOM", name: "Custom", networks: uniqueCustom)] + countries(region: region)
    }
}
