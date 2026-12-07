import CargoRemoteKit
import Foundation
import Observation

/// The presentation model behind the Add Series picker (#27) on Mac and iPhone. It browses and searches TV
/// through the Discover query (`CargoDiscoverBrowser`), so the picker and Discover read one resident route.
/// It owns the source, the search text with its debounce, paging, and a per-source cache of the first page.
/// A reply that arrives after a newer query began is dropped. The views draw it and never fetch.
@MainActor
@Observable
final class CargoAddSeriesPicker {
    /// The sources the picker offers, in order. Each one is a Discover TV source.
    static let sources: [CargoDiscoverQuerySource] = [.trending, .onTheAir, .premieres, .new, .topRated]
    static let debounce: Duration = .milliseconds(350)

    private struct Snapshot {
        let hits: [CargoIMDbLiteSearchHit]
        let nextPage: Int?
        let cachedAt: Date?
    }

    private(set) var hits: [CargoIMDbLiteSearchHit] = []
    private(set) var nextPage: Int?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: String?
    private(set) var cachedAt: Date?
    /// The text in the search field. A search starts after a pause, or at once on `submit()`.
    private(set) var text = ""

    @ObservationIgnored private let browser: CargoDiscoverBrowser
    @ObservationIgnored private let fetch: (CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var firstPages: [CargoDiscoverQuerySource: Snapshot] = [:]

    /// The picker keeps its own remembered source, so it never changes the Discover choice.
    init(
        defaults: UserDefaults = UserDefaults(suiteName: "app.cargo.addSeriesPicker") ?? .standard,
        fetch: @escaping (CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage
    ) {
        browser = CargoDiscoverBrowser(kind: .tv, defaults: defaults)
        self.fetch = fetch
        if !Self.sources.contains(browser.source) { browser.select(.trending) }
    }

    var source: CargoDiscoverQuerySource { browser.source }
    var isSearching: Bool { !trimmedText.isEmpty }
    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var heading: String {
        isSearching ? "Results for \"\(trimmedText)\"" : CargoDiscoverBrowser.sourceTitle(source)
    }

    var emptyDetail: String {
        isSearching ? "No series found for \"\(trimmedText)\"." : "No series to show."
    }

    var cacheLabel: String? { cachedAt.map { CargoDiscoverBrowser.cacheLabel(fetchedAt: $0) } }

    /// Opens the browse list. Call it once when the picker appears.
    func start() {
        guard !hasLoaded, !isLoading else { return }
        restart()
    }

    func select(_ newSource: CargoDiscoverQuerySource) {
        guard Self.sources.contains(newSource) else { return }
        browser.select(newSource)
        restart()
    }

    /// The search field changed. An empty field returns to browsing at once. Text waits for a pause.
    func setText(_ value: String) {
        guard value != text else { return }
        text = value
        debounceTask?.cancel()
        if trimmedText.isEmpty {
            restart()
            return
        }
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard let self, !Task.isCancelled else { return }
            restart()
        }
    }

    /// Return in the search field: search now.
    func submit() {
        debounceTask?.cancel()
        restart()
    }

    func loadMore() {
        guard let page = nextPage, !isLoading, error == nil else { return }
        run(page: page, append: true, generation: generation)
    }

    func retry() {
        if hits.isEmpty { restart() } else { loadMore() }
    }

    // MARK: Loading

    private func restart() {
        task?.cancel()
        generation += 1
        error = nil
        browser.searchText = trimmedText
        if !isSearching, let snapshot = firstPages[browser.source] {
            apply(snapshot)
            isLoading = false
            hasLoaded = true
            return
        }
        hits = []
        nextPage = nil
        cachedAt = nil
        hasLoaded = false
        run(page: 1, append: false, generation: generation)
    }

    private func run(page: Int, append: Bool, generation started: Int) {
        let query = browser.query(page: page)
        let source = browser.source
        let browsing = !isSearching
        isLoading = true
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await fetch(query)
                guard started == generation, !Task.isCancelled else { return }
                if append {
                    var seen = Set(hits.map(\.id))
                    hits.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
                } else {
                    hits = response.results
                }
                nextPage = response.nextPage.flatMap { $0 > page ? $0 : nil }
                cachedAt = [append ? cachedAt : nil, response.cachedAt].compactMap { $0 }.min()
                if browsing, !append {
                    firstPages[source] = Snapshot(hits: hits, nextPage: nextPage, cachedAt: cachedAt)
                }
                isLoading = false
                hasLoaded = true
            } catch {
                guard started == generation, !Task.isCancelled else { return }
                isLoading = false
                hasLoaded = true
                self.error = error.localizedDescription
            }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        hits = snapshot.hits
        nextPage = snapshot.nextPage
        cachedAt = snapshot.cachedAt
    }
}
