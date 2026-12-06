import CargoRemoteKit
import Foundation

/// TMDB calls behind per-title availability.
extension TMDBClient {
    private struct WatchOffersEnvelope: Decodable {
        let results: [String: Region]?

        struct Region: Decodable {
            let link: String?
            let flatrate: [Provider]?
            let free: [Provider]?
            let ads: [Provider]?
        }

        struct Provider: Decodable {
            let providerID: Int
            let providerName: String
            let logoPath: String?

            enum CodingKeys: String, CodingKey {
                case providerID = "provider_id"
                case providerName = "provider_name"
                case logoPath = "logo_path"
            }
        }
    }

    /// The release dates of one movie in every region, digital releases among them. One TMDB call.
    func movieReleaseDates(tmdbID: Int) async throws -> CargoTMDBReleaseDates {
        try await get("movie/\(tmdbID)/release_dates", [:])
    }

    /// Flat-rate, free and ad-supported offers for one title in `region`, with TMDB's watch page. One TMDB call.
    func watchOffers(mediaType: String, tmdbID: Int, region: String) async throws -> TMDBWatchOffers {
        let envelope: WatchOffersEnvelope = try await get("\(mediaType)/\(tmdbID)/watch/providers", [:])
        guard let found = envelope.results?[region] else { return TMDBWatchOffers(offers: [], link: nil) }
        let groups: [(CargoOfferKind, [WatchOffersEnvelope.Provider]?)] = [
            (.stream, found.flatrate), (.free, found.free), (.ads, found.ads)
        ]
        var offers: [CargoTitleOffer] = []
        var seen = Set<Int>()
        for (kind, list) in groups {
            for item in list ?? [] where item.providerID > 0 && seen.insert(item.providerID).inserted {
                let name = item.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                offers.append(CargoTitleOffer(
                    providerID: item.providerID, name: name,
                    logoURL: item.logoPath.map { "https://image.tmdb.org/t/p/w92\($0)" }, kind: kind
                ))
            }
        }
        return TMDBWatchOffers(offers: offers, link: found.link)
    }
}

/// The offers of one title in one region, and TMDB's watch page for it.
struct TMDBWatchOffers: Sendable {
    let offers: [CargoTitleOffer]
    let link: String?
}
