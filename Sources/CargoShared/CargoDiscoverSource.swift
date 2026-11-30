import CargoRemoteKit
import Foundation
import Observation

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

    var filterName: String? {
        switch self {
        case .trending, .search: nil
        case .recent, .company, .genre: heading
        }
    }

    var mediaTypes: [CargoIMDbLiteMediaType] {
        switch self {
        case .trending: []
        case .recent: [.movie, .tv]
        case .genre(let genre): genre.mediaTypes.filter { $0 == .movie || $0 == .tv }
        case .search, .company: CargoIMDbLiteMediaType.allCases
        }
    }

    func defaultMediaType(keeping current: CargoIMDbLiteMediaType) -> CargoIMDbLiteMediaType {
        mediaTypes.contains(current) ? current : mediaTypes.first ?? .all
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

enum CargoDiscoverScope: Int, CaseIterable, Identifiable {
    case titles, people, companies

    var id: Self { self }

    var label: String {
        switch self {
        case .titles: "Titles"
        case .people: "People"
        case .companies: "Companies"
        }
    }

    var prompt: String {
        switch self {
        case .titles: "Title, IMDb ID, or URL"
        case .people: "Name"
        case .companies: "Production company name"
        }
    }

    var emptyPrompt: String {
        switch self {
        case .titles: "Search for a title"
        case .people: "Search for an actor, director, or creator"
        case .companies: "Search for a production company"
        }
    }

    var symbol: String {
        switch self {
        case .titles: "film"
        case .people: "person.crop.circle"
        case .companies: "building.2"
        }
    }
}

enum CargoDiscoverMatch: Identifiable {
    case person(CargoIMDbLitePersonSummary)
    case company(CargoIMDbLiteCompany)

    var id: String {
        switch self {
        case .person(let person): "person-\(person.id)"
        case .company(let company): "company-\(company.id)"
        }
    }
}

struct CargoDiscoverLookupPage {
    let matches: [CargoDiscoverMatch]
    let nextPage: Int?

    static let featuredCompany = CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: "US")

    init(people page: CargoIMDbLitePeoplePage) {
        matches = page.results.map(CargoDiscoverMatch.person)
        nextPage = page.nextPage
    }

    init(companies: [CargoIMDbLiteCompany], query: String) {
        var companies = companies
        if query.caseInsensitiveCompare(Self.featuredCompany.name) == .orderedSame,
           let preferred = companies.firstIndex(where: { $0.id == Self.featuredCompany.id }) {
            companies.insert(companies.remove(at: preferred), at: 0)
        }
        matches = companies.map(CargoDiscoverMatch.company)
        nextPage = nil
    }
}

@MainActor
@Observable
final class CargoDiscoverLookup {
    typealias Fetch = @MainActor (CargoDiscoverScope, String, Int) async throws -> CargoDiscoverLookupPage

    private(set) var matches: [CargoDiscoverMatch] = []
    private(set) var query = ""
    private(set) var nextPage: Int?
    private(set) var isLoading = false
    private(set) var error: String?
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var scope: CargoDiscoverScope = .titles
    @ObservationIgnored private var fetch: Fetch?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var isDebouncing = false

    deinit { task?.cancel() }

    func clear() {
        task?.cancel()
        generation = UUID()
        scope = .titles
        fetch = nil
        query = ""
        matches = []
        nextPage = nil
        isLoading = false
        isDebouncing = false
        error = nil
        onChange?()
    }

    func search(scope: CargoDiscoverScope, text: String, debounce: Bool, fetch: @escaping Fetch) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .titles, query.count >= (debounce ? 2 : 1) else {
            clear()
            return
        }
        if self.scope == scope, self.query == query, error == nil, !isDebouncing { return }
        self.scope = scope
        self.query = query
        self.fetch = fetch
        matches = []
        nextPage = nil
        load(page: 1, debounce: debounce)
    }

    func loadMore() {
        guard !isLoading, error == nil, let nextPage else { return }
        load(page: nextPage)
    }

    func retry() {
        guard error != nil, !isLoading else { return }
        load(page: nextPage ?? 1)
    }

    private func load(page: Int, debounce: Bool = false) {
        guard let fetch else { return }
        task?.cancel()
        let generation = UUID()
        self.generation = generation
        isLoading = true
        isDebouncing = debounce
        error = nil
        onChange?()

        let scope = self.scope
        let query = self.query
        task = Task { [weak self] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(280)) }
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.isDebouncing = false
                let result = try await fetch(scope, query, page)
                guard self.generation == generation, !Task.isCancelled else { return }
                var existing = Set(self.matches.map(\.id))
                self.matches.append(contentsOf: result.matches.filter { existing.insert($0.id).inserted })
                self.nextPage = result.nextPage.flatMap { $0 > page ? $0 : nil }
                self.isLoading = false
                self.onChange?()
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.error = error.localizedDescription
                self.isLoading = false
                self.onChange?()
            }
        }
    }
}
