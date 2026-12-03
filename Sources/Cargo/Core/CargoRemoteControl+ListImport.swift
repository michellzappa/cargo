import CargoRemoteKit
import Foundation

extension CargoRemoteController {
    /// Fetches the page, pulls out the titles, matches them to TMDB and returns a
    /// review. It changes nothing in Cargo's state.
    func listImportExtract(url rawURL: String, clientID: UUID?) async throws -> CargoListImportReview {
        let provider = try imdbLiteProvider()
        let page: (url: URL, html: String)
        let output: CargoListExtraction.Output
        let pageTitle: String?
        do {
            let url = try CargoListFetcher.validated(rawURL)
            page = try await CargoListFetcher.fetch(url)
            pageTitle = CargoListPage.pageTitle(page.html)
            output = try await CargoListExtraction.run(html: page.html, pageTitle: pageTitle)
        } catch let error as CargoListImportError {
            throw CargoRemoteAPIError.commandFailed(error.localizedDescription)
        }

        var matched: [Int: (hit: CargoIMDbLiteSearchHit, confidence: Double)] = [:]
        let titles = output.titles
        for batchStart in stride(from: 0, to: titles.count, by: 6) {
            try Task.checkCancellation()
            let batch = Array(titles.enumerated())[batchStart..<min(batchStart + 6, titles.count)]
            await withTaskGroup(of: (Int, (hit: CargoIMDbLiteSearchHit, confidence: Double)?).self) { group in
                for (index, item) in batch {
                    group.addTask { (index, try? await provider.listMatch(title: item.title, year: item.year, kind: item.kind)) }
                }
                for await (index, result) in group { if let result { matched[index] = result } }
            }
        }

        // Two lines can name one title. Keep the sure match.
        var chosen: [String: Int] = [:]
        for index in matched.keys.sorted() {
            guard let hit = matched[index]?.hit else { continue }
            if let other = chosen[hit.id], (matched[other]?.confidence ?? 0) >= (matched[index]?.confidence ?? 0) {
                matched[index] = nil
            } else {
                if let other = chosen[hit.id] { matched[other] = nil }
                chosen[hit.id] = index
            }
        }

        let indexes = matched.keys.sorted()
        let statuses = imdbLiteLibraryStatus(indexes.compactMap { matched[$0]?.hit }, clientID: clientID)
        let state = coordinator.state
        var matches: [CargoListImportMatch] = []
        for (position, index) in indexes.enumerated() {
            guard let confidence = matched[index]?.confidence else { continue }
            let hit = statuses[position]
            let extracted = titles[index]
            matches.append(CargoListImportMatch(
                extractedTitle: extracted.title, extractedYear: extracted.year, blurb: extracted.blurb, hit: hit,
                confidence: confidence, inLibrary: hit.libraryItemID != nil,
                onWatchlist: hit.isWatchlisted || state.imdbLiteBookmarks.contains { $0.id == hit.id },
                isWatched: state.personalCatalog.isWatched(hit.personalTitle)
            ))
        }
        let unmatched = titles.indices.filter { matched[$0] == nil }.map {
            CargoListImportUnmatched(title: titles[$0].title, year: titles[$0].year, blurb: titles[$0].blurb)
        }
        let review = CargoListImportReview(
            sourceURL: page.url.absoluteString, sourceName: CargoListPage.siteName(page.html, url: page.url),
            pageTitle: pageTitle, method: output.method, matches: matches, unmatched: unmatched, truncated: output.truncated
        )
        coordinator.listImportReviews.store(review, requestedURL: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        return review
    }

    /// Adds the chosen titles from a stored review to Cargo's own watchlist, with provenance.
    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult {
        guard let review = coordinator.listImportReviews.review(for: request.sourceURL) else {
            throw CargoRemoteAPIError.badRequest("This review expired. Import the link again.")
        }
        var seen = Set<String>()
        let keys = request.keys.filter { seen.insert($0).inserted }
        let byKey = Dictionary(review.matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !keys.isEmpty, keys.count <= CargoListPage.maxTitles, keys.allSatisfy({ byKey[$0] != nil }) else {
            throw CargoRemoteAPIError.badRequest("Choose titles from the review.")
        }

        let now = Date()
        var nextState = coordinator.state
        var added = 0, alreadySaved = 0, skippedWatched = 0
        for key in keys {
            guard let match = byKey[key], let title = Self.bookmarkTitle(match.hit) else { continue }
            // Watched wins over the watchlist.
            if nextState.personalCatalog.isWatched(title.personalTitle) {
                skippedWatched += 1
                continue
            }
            let provenance = CargoListProvenance(
                id: CargoListProvenance.stableID(sourceURL: review.sourceURL, titleKey: key),
                sourceURL: review.sourceURL, sourceName: review.sourceName, importedAt: now,
                blurb: match.blurb.map { String($0.prefix(600)) }
            )
            if let index = nextState.imdbLiteBookmarks.firstIndex(where: { $0.id == key }) {
                alreadySaved += 1
                if nextState.imdbLiteBookmarks[index].provenance == nil {
                    nextState.imdbLiteBookmarks[index] = nextState.imdbLiteBookmarks[index].withProvenance(provenance)
                }
            } else {
                nextState.imdbLiteBookmarks.insert(CargoIMDbLiteBookmark(title: title, savedAt: now, provenance: provenance), at: 0)
                nextState.personalCatalog.clearTrashed(title.personalTitle)
                added += 1
            }
        }
        if nextState.imdbLiteBookmarks != coordinator.state.imdbLiteBookmarks {
            nextState.lastUpdated = now
            do {
                try coordinator.store.replace(with: nextState)
            } catch {
                throw CargoRemoteAPIError.commandFailed("Cargo could not save the watchlist. Try again.")
            }
            coordinator.state = nextState
        }
        return CargoListImportResult(added: added, alreadySaved: alreadySaved, skippedWatched: skippedWatched)
    }
}
