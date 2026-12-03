import CargoRemoteKit
import Foundation

/// The resident side of My services, availability and the advisor.
extension CargoRemoteController {
    /// TMDB calls in flight at once while the advisor checks the Watchlist.
    private static let advisorConcurrency = 4

    func servicesConfig() async throws -> CargoServicesConfig {
        var options: [Int: CargoDiscoverStreamer] = [:]
        for kind in [CargoDiscoverKind.movie, .tv] {
            for streamer in (try? await discoverStreamers(kind: kind)) ?? [] where options[streamer.providerID] == nil {
                options[streamer.providerID] = streamer
            }
        }
        return CargoServicesConfig(
            region: TMDBClient.watchRegion,
            services: coordinator.state.myServices,
            options: options.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        )
    }

    func setServices(_ request: CargoServicesSetRequest) async throws -> CargoServicesConfig {
        var nextState = coordinator.state
        nextState.myServices = CargoMyService.sanitized(request.services)
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save your services. Try again.")
        }
        coordinator.state = nextState
        return try await servicesConfig()
    }

    func availability(key: String) async throws -> CargoTitleAvailability {
        guard let parsed = CargoIMDbLiteTitleKey(key), case .tmdb(let type, let id) = parsed else {
            throw CargoRemoteAPIError.badRequest("Use a typed TMDB movie or series key.")
        }
        let offers = try await titleOffers(mediaType: type.rawValue, tmdbID: id)
        return Self.availability(key: "tmdb:\(type.rawValue):\(id)", offers: offers, mine: coordinator.state.myServices)
    }

    /// One report for the Watchlist: rows per service, a status per title and plain suggestions.
    func advisorReport() async throws -> CargoAdvisorReport {
        let state = coordinator.state
        let bookmarks = state.imdbLiteBookmarks.filter {
            !state.personalCatalog.isWatched($0.title.personalTitle) && coordinator.isVisibleOnWatchlist($0.title.personalTitle)
        }
        _ = try discoverProviderForServices()
        var results: [(key: String, offers: [CargoTitleOffer]?)] = []
        for start in stride(from: 0, to: bookmarks.count, by: Self.advisorConcurrency) {
            let batch = bookmarks[start..<min(start + Self.advisorConcurrency, bookmarks.count)].map(\.title)
            let tasks = batch.map { hit in
                Task { (hit.id, try? await self.titleOffers(mediaType: hit.mediaType.rawValue, tmdbID: hit.tmdbID)) }
            }
            var found: [(String, [CargoTitleOffer]?)] = []
            for task in tasks { found.append(await task.value) }
            results += found.map { (key: $0.0, offers: $0.1) }
        }
        let checked = results.compactMap { result in result.offers.map { CargoServiceAdvisor.Title(key: result.key, offers: $0) } }
        return CargoServiceAdvisor.report(
            region: TMDBClient.watchRegion, titles: checked, unchecked: results.count - checked.count,
            mine: state.myServices
        )
    }

    private func discoverProviderForServices() throws -> TMDBClient {
        do { return try imdbLiteProvider() } catch { throw CargoRemoteAPIError.metadataUnavailable }
    }

    private func titleOffers(mediaType: String, tmdbID: Int) async throws -> [CargoTitleOffer] {
        let provider = try discoverProviderForServices()
        let region = TMDBClient.watchRegion
        do {
            let (offers, _) = try await coordinator.titleOffersCache.value(
                for: "\(provider.apiKey)|\(region)|\(mediaType)|\(tmdbID)"
            ) {
                try await provider.watchOffers(mediaType: mediaType, tmdbID: tmdbID, region: region)
            }
            return offers
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    static func availability(key: String, offers: [CargoTitleOffer], mine: [CargoMyService]) -> CargoTitleAvailability {
        let mineIDs = Set(mine.map(\.providerID))
        return CargoTitleAvailability(
            key: key, region: TMDBClient.watchRegion, offers: offers,
            mineProviderIDs: Array(Set(offers.map(\.providerID)).intersection(mineIDs)).sorted()
        )
    }
}

/// Resident-only operations the HTTP API adds beyond `CargoRemoteControlling`.
@MainActor
protocol CargoRemoteServicesProviding: AnyObject {
    func servicesConfig() async throws -> CargoServicesConfig
    func setServices(_ request: CargoServicesSetRequest) async throws -> CargoServicesConfig
    func availability(key: String) async throws -> CargoTitleAvailability
    func advisorReport() async throws -> CargoAdvisorReport
}

extension CargoRemoteController: CargoRemoteServicesProviding {}
