import CargoRemoteKit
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
            return try await client.searchIMDbLite(request)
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
            return try await client.searchIMDbLiteCompanies(query: query)
        }
        return try await CargoRemoteController(coordinator: self).imdbLiteCompanies(query: query)
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.searchIMDbLitePeople(query: query, page: page)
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

    /// The IMDb trivia of a title, from the resident (own or paired). Never throws on an IMDb failure:
    /// the answer then has no items and a reason.
    func loadTitleTrivia(imdbID: String) async throws -> CargoTitleTrivia {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.titleTrivia(imdbID: imdbID)
        }
        return await CargoIMDbTriviaService.shared.trivia(imdbID: imdbID)
    }

    /// The IMDb movie connections of a title, from the resident (own or paired). Never throws on an IMDb
    /// failure: the answer then has no groups and a reason.
    func loadTitleConnections(imdbID: String) async throws -> CargoTitleConnections {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.titleConnections(imdbID: imdbID)
        }
        return await CargoIMDbConnectionsService.shared.connections(imdbID: imdbID)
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
