import struct CargoRemoteKit.CargoIMDbLiteBookmark
import struct CargoRemoteKit.CargoIMDbLiteBookmarkRequest
import struct CargoRemoteKit.CargoIMDbLiteCompany
import struct CargoRemoteKit.CargoIMDbLiteGenre
import struct CargoRemoteKit.CargoIMDbLiteRecentRequest
import struct CargoRemoteKit.CargoIMDbLitePeoplePage
import struct CargoRemoteKit.CargoIMDbLitePerson
import struct CargoRemoteKit.CargoIMDbLiteSearchHit
import struct CargoRemoteKit.CargoIMDbLiteSearchPage
import struct CargoRemoteKit.CargoIMDbLiteSearchRequest
import struct CargoRemoteKit.CargoIMDbLiteSeason
import struct CargoRemoteKit.CargoIMDbLiteTitle
import Foundation

extension CargoCoordinator {
    var dashboardIMDbLiteBookmarks: [CargoIMDbLiteBookmark] {
        dashboardState.imdbLiteBookmarks
    }

    func isIMDbLiteBookmarked(_ hit: CargoIMDbLiteSearchHit) -> Bool {
        dashboardIMDbLiteBookmarks.contains { $0.id == hit.id }
    }

    func setIMDbLiteBookmark(_ hit: CargoIMDbLiteSearchHit, isSaved: Bool) async throws {
        let request = CargoIMDbLiteBookmarkRequest(
            key: hit.id,
            title: isSaved ? hit : nil,
            isSaved: isSaved
        )
        if isRemoteClientMode {
            _ = try await remoteClientSession.setIMDbLiteBookmark(request)
            return
        }
        _ = try CargoRemoteController(coordinator: self).setIMDbLiteBookmark(request, clientID: nil)
    }

    func imdbLiteTrending(page: Int) async throws -> CargoIMDbLiteSearchPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteTrending(page: page)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteTrending(page: page, showWatched: false, clientID: nil)
    }

    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteSearch(request)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteSearch(request, clientID: nil)
    }

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteGenres()
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteGenres()
    }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest) async throws -> CargoIMDbLiteSearchPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteRecent(request)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteRecent(request, clientID: nil)
    }

    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteCompanies(query: query)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteCompanies(query: query)
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLitePeople(query: query, page: page)
        }
        return try await CargoRemoteController(coordinator: self).imdbLitePeople(query: query, page: page)
    }

    func imdbLitePerson(id: Int) async throws -> CargoIMDbLitePerson {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLitePerson(id: id)
        }
        return try await CargoRemoteController(coordinator: self).imdbLitePerson(id: id, clientID: nil)
    }

    func imdbLiteTitle(key: String) async throws -> CargoIMDbLiteTitle {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteTitle(key: key)
        }
        guard let parsed = CargoIMDbLiteTitleKey(key) else {
            throw CargoRemoteAPIError.badRequest("Use a valid IMDb or typed TMDB key.")
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteTitle(for: parsed)
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.imdbLiteSeason(tmdbID: tmdbID, season: season)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteSeason(tmdbID: tmdbID, season: season)
    }
}
