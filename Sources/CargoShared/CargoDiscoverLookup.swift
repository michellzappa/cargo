import CargoRemoteKit
import Foundation
import Observation

enum CargoDiscoverScope: Int, CaseIterable, Identifiable {
    case titles, people, companies, youtube

    var id: Self { self }

    var label: String {
        switch self {
        case .titles: "Titles"
        case .people: "People"
        case .companies: "Companies"
        case .youtube: "YouTube"
        }
    }

    /// The search scopes of the title search: Titles, People, Companies. YouTube is not one of them:
    /// it is a Discover pill next to Movies and TV (`CargoDiscoverPill`).
    static let searchScopes: [CargoDiscoverScope] = [.titles, .people, .companies]

    var prompt: String {
        switch self {
        case .titles: "Title, IMDb ID, or URL"
        case .people: "Name"
        case .companies: "Production company name"
        case .youtube: "Search YouTube or paste a link"
        }
    }

    var emptyPrompt: String {
        switch self {
        case .titles: "Search for a title"
        case .people: "Search for an actor, director, or creator"
        case .companies: "Search for a production company"
        case .youtube: "Search YouTube, or paste a video link"
        }
    }

    var symbol: String {
        switch self {
        case .titles: "film"
        case .people: "person.crop.circle"
        case .companies: "building.2"
        case .youtube: "play.rectangle"
        }
    }
}

/// The pills at the top of Discover on Mac and iPhone: Movies, TV, then YouTube while the resident
/// has the YouTube key and every tool. Movies and TV set the title kind; YouTube opens the YouTube scope.
enum CargoDiscoverPill: Hashable, Identifiable {
    case kind(CargoDiscoverKind)
    case youtube

    var id: String {
        switch self {
        case .kind(let kind): kind.rawValue
        case .youtube: "youtube"
        }
    }

    var title: String {
        switch self {
        case .kind(let kind): kind.title
        case .youtube: CargoDiscoverScope.youtube.label
        }
    }

    static func available(youtubeReady: Bool, hasVideoSources: Bool = false) -> [CargoDiscoverPill] {
        CargoDiscoverKind.allCases.map(CargoDiscoverPill.kind) + ((youtubeReady || hasVideoSources) ? [.youtube] : [])
    }

    static func label(for pill: CargoDiscoverPill, youtubeReady: Bool, hasVideoSources: Bool) -> String {
        switch pill {
        case .kind(let kind): kind.title
        case .youtube: (!youtubeReady && hasVideoSources) ? "Video" : CargoDiscoverScope.youtube.label
        }
    }

    /// The selected pill: YouTube in the YouTube scope, else the title kind.
    static func selected(scope: CargoDiscoverScope, kind: CargoDiscoverKind) -> CargoDiscoverPill {
        scope == .youtube ? .youtube : .kind(kind)
    }
}

enum CargoDiscoverMatch: Identifiable {
    case person(CargoIMDbLitePersonSummary)
    case company(CargoIMDbLiteCompany)
    case video(CargoYouTubeResultRow)

    var id: String {
        switch self {
        case .person(let person): "person-\(person.id)"
        case .company(let company): "company-\(company.id)"
        case .video(let row): "video-\(row.id)"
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

    init(videos: [CargoYouTubeResultRow]) {
        matches = videos.map(CargoDiscoverMatch.video)
        nextPage = nil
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
        // A YouTube search costs API quota. It runs on submit only, never while the person types.
        // A switch to the YouTube pill with text in the field counts as a submit (#482).
        if scope == .youtube, debounce {
            if query.isEmpty { clear() }
            return
        }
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
