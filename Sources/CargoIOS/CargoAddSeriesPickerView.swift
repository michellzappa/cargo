import CargoRemoteKit
import SwiftUI

extension CargoClientModel {
    /// The title page seed for a Discover hit. Discover and the Add Series picker open the same page.
    func titleDetail(for hit: CargoIMDbLiteSearchHit) -> CargoTitleDetail {
        let titleQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year)
        let subtitle = CargoTitleLine.metadata(noun: hit.mediaType.noun, year: hit.year)
        return CargoTitleDetail(
            id: hit.id,
            title: hit.title,
            subtitle: subtitle,
            posterURL: hit.posterURL,
            rating: hit.tmdbRating,
            ratingSource: hit.tmdbRating == nil ? nil : "TMDB",
            overview: hit.overview,
            metadataLine: nil,
            action: .searchReleases(query: titleQuery),
            subscribeSeries: hit.mediaType == .tv
                ? seriesSubscribeAction(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
                : nil,
            episodes: [],
            imdbLiteKey: hit.id,
            bookmarkHit: hit
        )
    }
}

/// Add Series (#27): a poster grid of TV series to browse and search before you follow one. It opens from
/// the Following screen. `CargoAddSeriesPicker` (CargoShared) owns the query, the debounce and the paging.
/// Follow uses the same command as the title page, with the default backfill, new episodes only.
struct CargoAddSeriesPickerView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picker: CargoAddSeriesPicker?
    @State private var selectedDetail: CargoTitleDetail?
    @State private var releaseSearchQuery: String?

    var body: some View {
        NavigationStack {
            Group {
                if let picker {
                    content(picker)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Add Series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .searchable(
                text: Binding(get: { picker?.text ?? "" }, set: { picker?.setText($0) }),
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Series name or IMDb ID")
            )
            .onSubmit(of: .search) { picker?.submit() }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
        .onAppear {
            guard picker == nil else { return }
            let created = CargoAddSeriesPicker { [model] query in try await model.discover(query) }
            picker = created
            created.start()
        }
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(detail: detail, dismissesAfterSearch: false) { action in
                switch action {
                case .searchReleases(let query):
                    releaseSearchQuery = query
                case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                    Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                }
            }
            .sheet(isPresented: Binding(
                get: { releaseSearchQuery != nil },
                set: { if !$0 { releaseSearchQuery = nil } }
            )) {
                if let releaseSearchQuery {
                    NavigationStack {
                        ScrollView {
                            CargoIMDbLiteChillSearchResultsView(query: releaseSearchQuery, returnTitle: "Done") {
                                self.releaseSearchQuery = nil
                            }
                        }
                        .cargoReleaseSendFailureHost()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ picker: CargoAddSeriesPicker) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header(picker)
                results(picker)
            }
            .padding()
        }
    }

    private func header(_ picker: CargoAddSeriesPicker) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(picker.heading)
                    .font(.title3.weight(.semibold))
                Spacer(minLength: 8)
                if !picker.isSearching {
                    Menu {
                        ForEach(CargoAddSeriesPicker.sources, id: \.self) { source in
                            Button { picker.select(source) } label: {
                                if source == picker.source {
                                    Label(CargoDiscoverBrowser.sourceTitle(source), systemImage: "checkmark")
                                } else {
                                    Text(CargoDiscoverBrowser.sourceTitle(source))
                                }
                            }
                        }
                    } label: {
                        Label("Source", systemImage: "square.stack")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Source")
                    .accessibilityValue(CargoDiscoverBrowser.sourceTitle(picker.source))
                }
            }
            if !model.isConnected {
                Label("Connect to your Cargo resident to browse series.", systemImage: "network.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let label = picker.cacheLabel {
                Label(label, systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func results(_ picker: CargoAddSeriesPicker) -> some View {
        if let error = picker.error, picker.hits.isEmpty {
            ContentUnavailableView {
                Label(CargoErrorCopy.couldntLoad("series"), systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(error)
            } actions: {
                Button(CargoErrorCopy.retry) { picker.retry() }
            }
        } else if picker.hits.isEmpty, picker.isLoading || !picker.hasLoaded {
            CargoPosterPlaceholderGrid()
        } else if picker.hits.isEmpty {
            ContentUnavailableView(
                picker.isSearching ? "No series found" : "No series to show",
                systemImage: "tv",
                description: Text(picker.emptyDetail)
            )
        } else {
            CargoPosterGrid {
                ForEach(picker.hits) { hit in
                    tile(hit)
                }
            }
            if let error = picker.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                Button(CargoErrorCopy.retry) { picker.retry() }
                    .buttonStyle(.bordered)
            }
            if picker.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if let page = picker.nextPage, picker.error == nil {
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
                    .id(page)
                    .onAppear { picker.loadMore() }
            }
        }
    }

    private func tile(_ hit: CargoIMDbLiteSearchHit) -> some View {
        let subscription = model.seriesSubscription(imdbID: hit.imdbID, tmdbID: hit.tmdbID)
        let subtitle = [
            hit.year.map { String($0) },
            hit.tmdbRating.map { "TMDB \($0.formatted(.number.precision(.fractionLength(1))))" },
            hit.newSeasonLabel,
            hit.libraryItemID == nil ? nil : "In Library",
            subscription == nil ? nil : "Following"
        ].compactMap { $0 }.joined(separator: " · ")
        return CargoPosterCard(
            title: hit.title, subtitle: subtitle, posterURL: hit.posterURL,
            marks: model.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil, following: subscription != nil),
            onOpen: { selectedDetail = model.titleDetail(for: hit) }
        )
        .contextMenu {
            Button(CargoTitleMenu.open.title, systemImage: CargoTitleMenu.open.symbolName) { selectedDetail = model.titleDetail(for: hit) }
            if let subscription {
                Button("Unfollow", systemImage: "bell.slash") {
                    Task { await model.execute(.removeSubscription(id: subscription.id)) }
                }
            } else {
                Button("Follow", systemImage: "bell") {
                    Task { await model.subscribeSeries(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year) }
                }
            }
        }
    }
}
