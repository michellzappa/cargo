import CargoRemoteKit
import Foundation
import Observation

/// Shared navigation, drill-down, facet, sort, search, pagination, and Surprise state for a
/// Discover destination page (`CargoDestinationPage`) across Mac, iPhone, and Apple TV (#453).
@MainActor
@Observable
final class CargoDestinationBrowser {
    typealias Loader = @Sendable (CargoDestinationPageRequest) async throws -> CargoDestinationPage

    let destinationID: String
    private let loader: Loader

    private(set) var summary: CargoDestinationSummary?
    private(set) var page: CargoDestinationPage?
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?

    var collectionID: String?
    var facets: [String: String] = [:]
    var sort: String?
    var query: String = ""

    private var activeTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?

    init(
        destinationID: String,
        initialSummary: CargoDestinationSummary? = nil,
        loader: @escaping Loader
    ) {
        self.destinationID = destinationID
        self.summary = initialSummary
        self.sort = initialSummary?.sorts.first?.id
        self.loader = loader
    }

    var displaySummary: CargoDestinationSummary? {
        page?.destination ?? summary
    }

    var availableFacets: [CargoDestinationFacet] {
        displaySummary?.facets ?? []
    }

    var availableSorts: [CargoDestinationSort] {
        displaySummary?.sorts ?? []
    }

    var supportsSearch: Bool {
        displaySummary?.supportsSearch ?? false
    }

    var supportsSurprise: Bool {
        displaySummary?.supportsSurprise ?? true
    }

    var hasActiveFilters: Bool {
        collectionID != nil || !facets.isEmpty || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (sort != nil && sort != availableSorts.first?.id)
    }

    func load(resetFilters: Bool = false) {
        if resetFilters {
            collectionID = nil
            facets = [:]
            sort = summary?.sorts.first?.id
            query = ""
        }
        reload()
    }

    func openCollection(_ id: String?) {
        let clean = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        collectionID = clean?.isEmpty == true ? nil : clean
        reload()
    }

    func setFacet(_ facetID: String, optionID: String?) {
        if let optionID, !optionID.isEmpty, facets[facetID] != optionID {
            facets[facetID] = optionID
        } else {
            facets.removeValue(forKey: facetID)
        }
        reload()
    }

    func setSort(_ sortID: String?) {
        guard sort != sortID else { return }
        sort = sortID
        reload()
    }

    func submitSearch(_ text: String) {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        reload()
    }

    func clearFilters() {
        facets = [:]
        sort = availableSorts.first?.id
        query = ""
        reload()
    }

    func surpriseItem() -> CargoDestinationItem? {
        page?.surpriseItem()
    }

    func reload() {
        activeTask?.cancel()
        loadMoreTask?.cancel()
        isLoadingMore = false
        isLoading = true
        error = nil
        let request = makeRequest(cursor: nil)
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let loaded = try await self.loader(request)
                guard !Task.isCancelled else { return }
                self.page = loaded
                if let resolved = loaded.destination {
                    self.summary = resolved
                }
                self.isLoading = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.error = error.localizedDescription
            }
        }
    }

    func loadMore(sectionID: String) {
        guard !isLoading, !isLoadingMore,
              let currentPage = page,
              let sectionIndex = currentPage.sections.firstIndex(where: { $0.id == sectionID }),
              currentPage.sections[sectionIndex].hasMore,
              let cursor = currentPage.sections[sectionIndex].nextCursor,
              !cursor.isEmpty else {
            return
        }
        isLoadingMore = true
        let request = makeRequest(cursor: cursor)
        loadMoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isLoadingMore = false }
            do {
                let nextPage = try await self.loader(request)
                guard !Task.isCancelled else { return }
                self.mergeAppendedPage(nextPage, intoSectionID: sectionID)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func makeRequest(cursor: String?) -> CargoDestinationPageRequest {
        CargoDestinationPageRequest(
            destinationID: destinationID,
            collectionID: collectionID,
            facets: facets,
            sort: sort,
            query: query,
            cursor: cursor
        )
    }

    private func mergeAppendedPage(_ nextPage: CargoDestinationPage, intoSectionID targetID: String) {
        guard let existing = page else {
            page = nextPage
            return
        }
        let nextSection = nextPage.sections.first(where: { $0.id == targetID })
            ?? nextPage.sections.first(where: { $0.type == .grid })
            ?? nextPage.sections.first(where: { !$0.items.isEmpty })
        guard let nextSection else { return }

        let mergedSections = existing.sections.map { section -> CargoDestinationSection in
            guard section.id == targetID else { return section }
            var seen = Set(section.items.map(\.id))
            var combined = section.items
            for item in nextSection.items where seen.insert(item.id).inserted {
                combined.append(item)
            }
            return CargoDestinationSection(
                type: section.type,
                id: section.id,
                title: section.title,
                subtitle: section.subtitle,
                backdropURL: section.backdropURL,
                target: section.target,
                heroItem: section.heroItem,
                layout: section.layout,
                seeAllCollectionID: section.seeAllCollectionID,
                tiles: section.tiles,
                channels: section.channels,
                items: combined,
                nextCursor: nextSection.nextCursor,
                hasMore: nextSection.hasMore
            )
        }
        page = CargoDestinationPage(
            destination: nextPage.destination ?? existing.destination,
            title: existing.title,
            subtitle: existing.subtitle,
            breadcrumbs: existing.breadcrumbs,
            sections: mergedSections
        )
    }
}
