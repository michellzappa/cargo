import CargoRemoteKit
import Foundation

enum CargoDiscoverSource: Equatable {
    case trending
    case recent
    case search(String)
    case company(CargoIMDbLiteCompany)
    case genre(CargoIMDbLiteGenre)

    enum Request {
        case trending(Int)
        case recent(CargoIMDbLiteRecentRequest)
        case search(CargoIMDbLiteSearchRequest)
    }

    var heading: String {
        switch self {
        case .trending: "Trending Movies"
        case .recent: "Recent"
        case .search: "Search Results"
        case .company(let company): company.name
        case .genre(let genre): genre.name
        }
    }

    var mediaTypes: [CargoIMDbLiteMediaType] {
        switch self {
        case .trending: []
        case .recent, .genre: [.movie, .tv]
        case .search, .company: CargoIMDbLiteMediaType.allCases
        }
    }

    func defaultMediaType(keeping current: CargoIMDbLiteMediaType) -> CargoIMDbLiteMediaType {
        let available: [CargoIMDbLiteMediaType]
        if case .genre(let genre) = self {
            available = mediaTypes.filter(genre.mediaTypes.contains)
        } else {
            available = mediaTypes
        }
        return available.contains(current) ? current : available.first ?? .all
    }

    func request(mediaType: CargoIMDbLiteMediaType, page: Int) -> Request {
        switch self {
        case .trending:
            return .trending(page)
        case .recent:
            return .recent(.init(mediaType: mediaType, page: page))
        case .search(let query):
            return .search(.init(query: query, mediaType: mediaType, page: page))
        case .company(let company):
            return .search(.init(query: "", mediaType: mediaType, companyID: company.id, page: page))
        case .genre(let genre):
            return .search(.init(query: "", mediaType: mediaType, genreID: genre.id, page: page))
        }
    }

    static func cacheLabel(fetchedAt: Date) -> String {
        "Cached results from \(fetchedAt.formatted(date: .abbreviated, time: .shortened))"
    }
}
