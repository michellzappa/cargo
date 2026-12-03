import CargoRemoteKit
import SwiftUI

// MARK: Home

/// Home: rows that scroll to the screen edge. Continue Watching, Recently
/// Added, Movies and TV Shows.
struct CargoTVOSShelvesView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var path = NavigationPath()

    private var movies: [CargoRemoteLibraryItem] { model.libraryItems.filter { $0.kind == .movie && $0.shelfID == nil } }
    private var shows: [CargoRemoteLibraryItem] { model.libraryItems.filter { $0.kind == .show && $0.shelfID == nil } }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 64) {
                    if model.libraryItems.isEmpty {
                        CargoTVOSEmptyLibrary()
                    }
                    HStack {
                        CargoAudienceChip(audience: model.currentAudience, names: model.audienceNames) { next in
                            model.setCurrentAudience(next)
                        }
                        .cargoSecondaryButtonStyle()
                        Spacer()
                    }
                    .focusSection()
                    ForEach(model.continueRows, id: \.audience) { row in
                        CargoTVOSShelf(title: model.audienceNames.continueRowTitle(for: row.audience)) {
                            ForEach(row.entries) { entry in
                                CargoTVOSContinueCard(entry: entry)
                            }
                        }
                    }
                    shelf("Leaving Soon", items: model.leavingSoon)
                    shelf("Recently Added", items: Array(model.recentlyAdded.prefix(20)))
                    shelf("Movies", items: movies)
                    shelf("TV Shows", items: shows)
                    // Documentaries and other shelves sit apart from fiction.
                    ForEach(model.shelves) { custom in
                        shelf(custom.name, items: model.libraryItems.filter { $0.shelfID == custom.id })
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoTitleDestination()
        }
        // A Top Shelf item opens its title page here.
        .onChange(of: model.pendingTitleID, initial: true) { _, id in
            guard let id else { return }
            model.pendingTitleID = nil
            path = NavigationPath()
            path.append(CargoTVOSTitleRoute(itemID: id))
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, items: [CargoRemoteLibraryItem]) -> some View {
        if !items.isEmpty {
            CargoTVOSShelf(title: title) {
                ForEach(items) { item in
                    CargoTVOSPosterButton(item: item)
                }
            }
        }
    }
}

/// A titled row. Its first item lines up with the safe-area edge, and the
/// row scrolls to the screen edge.
struct CargoTVOSShelf<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(title)
                .font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    content
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }
}

// MARK: Library

private enum CargoTVOSLibrarySort: String, CaseIterable, Identifiable {
    case title, added
    var id: String { rawValue }
    var label: String { self == .title ? "Title" : "Date Added" }
}

/// Library: every title in the HIG 6-column grid, by kind, sorted by title
/// or date added.
struct CargoTVOSLibraryGridView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    /// "all", "movies", "shows" or a shelf ID.
    @AppStorage("libraryKindID") private var kindID = "all"
    @AppStorage("librarySort") private var sort: CargoTVOSLibrarySort = .title

    private var items: [CargoRemoteLibraryItem] {
        let source = sort == .title ? model.libraryItems : model.recentlyAdded
        switch kindID {
        case "all": return source
        case "movies": return source.filter { $0.kind == .movie && $0.shelfID == nil }
        case "shows": return source.filter { $0.kind == .show && $0.shelfID == nil }
        default: return source.filter { $0.shelfID == kindID }
        }
    }

    private var kindChoices: [(id: String, label: String)] {
        [("all", "All"), ("movies", "Movies"), ("shows", "TV Shows")] + model.shelves.map { ($0.id, $0.name) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 56) {
                    HStack(spacing: 40) {
                        Picker("Show", selection: $kindID) {
                            ForEach(kindChoices, id: \.id) { Text($0.label).tag($0.id) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 760)
                        Spacer()
                        Picker("Sort By", selection: $sort) {
                            ForEach(CargoTVOSLibrarySort.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 560)
                    }
                    .focusSection()

                    if model.libraryItems.isEmpty {
                        CargoTVOSEmptyLibrary()
                    } else {
                        CargoTVOSPosterGrid(items: items)
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoTitleDestination()
        }
    }
}

struct CargoTVOSPosterGrid: View {
    let items: [CargoRemoteLibraryItem]

    private let columns = Array(
        repeating: GridItem(.fixed(CargoTVOSTheme.posterWidth), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
        count: 6
    )

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
            ForEach(items) { item in
                CargoTVOSPosterButton(item: item)
            }
        }
        .focusSection()
    }
}

// MARK: Search

/// Search: titles in the Library first, then every other title from IMDb Lite.
struct CargoTVOSSearchView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var query = ""
    @State private var remote: [CargoIMDbLiteSearchHit] = []
    @State private var isSearching = false
    @State private var remoteError: String?

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var results: [CargoRemoteLibraryItem] {
        guard !text.isEmpty else { return [] }
        return model.libraryItems.filter { item in
            item.title.localizedCaseInsensitiveContains(text)
                || item.year.map { String($0).contains(text) } == true
        }
    }

    /// Remote titles that are not already shown as Library posters.
    private var otherTitles: [CargoIMDbLiteSearchHit] {
        let shown = Set(results.map(\.id))
        return remote.filter { hit in
            if case .ready(let id) = model.stage(for: hit) { return !shown.contains(id) }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if text.isEmpty {
                    EmptyView()
                } else if results.isEmpty, otherTitles.isEmpty, !isSearching {
                    if let remoteError {
                        ContentUnavailableView("Search Is Not Available", systemImage: "wifi.exclamationmark", description: Text(remoteError))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 56) {
                        if !results.isEmpty {
                            VStack(alignment: .leading, spacing: 28) {
                                Text("In Your Library").font(.cargoSection)
                                CargoTVOSPosterGrid(items: results)
                            }
                        }
                        if !otherTitles.isEmpty {
                            VStack(alignment: .leading, spacing: 28) {
                                Text("More Titles").font(.cargoSection)
                                CargoTVOSHitGrid(hits: otherTitles)
                            }
                        }
                        if isSearching {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.bottom, 60)
                }
            }
            .scrollIndicators(.hidden)
            .searchable(text: $query, prompt: "Movies and shows")
            .cargoScreenBackground()
            .cargoTitleDestination()
            .task(id: text) { await searchRemote() }
        }
    }

    private func searchRemote() async {
        remoteError = nil
        guard !text.isEmpty else {
            remote = []
            isSearching = false
            return
        }
        isSearching = true
        defer { isSearching = false }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        do {
            let hits = try await model.searchTitles(text)
            guard !Task.isCancelled else { return }
            remote = hits
        } catch {
            guard !Task.isCancelled else { return }
            remote = []
            remoteError = error.localizedDescription
        }
    }
}

private struct CargoTVOSEmptyLibrary: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        ContentUnavailableView(
            "Library Is Empty",
            systemImage: "rectangle.stack",
            description: Text("Add movies and TV shows to the Cargo Library on \(model.residentName ?? "your Mac").")
        )
        .frame(maxWidth: .infinity, minHeight: 400)
    }
}

extension View {
    /// Posters push the title page by Library ID.
    func cargoTitleDestination() -> some View {
        navigationDestination(for: CargoTVOSTitleRoute.self) { route in
            CargoTVOSTitleRouteView(route: route)
        }
        .navigationDestination(for: CargoTVOSHitRoute.self) { route in
            CargoTVOSGetTitleView(hit: route.hit)
        }
        .navigationDestination(for: CargoTVOSBrowseRoute.self) { route in
            CargoTVOSBrowseView(route: route)
        }
    }
}

struct CargoTVOSTitleRoute: Hashable {
    let itemID: String
}

private struct CargoTVOSTitleRouteView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let route: CargoTVOSTitleRoute

    var body: some View {
        if let item = model.libraryItem(id: route.itemID) {
            CargoTVOSTitleDetailView(item: item)
        } else {
            ContentUnavailableView("Title Not in Library", systemImage: "film")
                .cargoScreenBackground()
        }
    }
}

// MARK: Posters and cards

/// A poster that opens the title page. Only the artwork takes the focus
/// effect; the title below stays still. Play/Pause plays, a long press opens
/// the title actions.
struct CargoTVOSPosterButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    var body: some View {
        NavigationLink(value: CargoTVOSTitleRoute(itemID: item.id)) {
            VStack(alignment: .leading, spacing: 16) {
                CargoTVOSArtwork(url: item.posterImageURL, symbol: item.fallbackSymbol)
                    .frame(width: CargoTVOSTheme.posterWidth, height: CargoTVOSTheme.posterHeight)
                    .overlay(alignment: .topTrailing) { CargoTVOSTitleMarks(item: item) }
                    .hoverEffect(.highlight)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.cargoCardTitle)
                        .lineLimit(1)
                    if let leaving = model.leavingBadge(item) {
                        Text(leaving)
                            .font(.cargoMetadata)
                            .foregroundStyle(.orange)
                    } else if let year = item.year {
                        Text(String(year))
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: CargoTVOSTheme.posterWidth, alignment: .leading)
            }
        }
        .buttonStyle(.borderless)
        .onPlayPauseCommand { Task { await model.playNextUp(item) } }
        .contextMenu { CargoTVOSTitleActions(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [item.title]
        if let year = item.year { parts.append(String(year)) }
        parts.append(item.kind == .movie ? "Movie" : "Series")
        parts += (model.snapshot?.titleMarks(for: item.personalTitle) ?? []).map(\.label)
        return parts.joined(separator: ", ")
    }
}

/// The long-press menu of a title. Names and order come from `CargoTitleMenu`, the one menu on Mac,
/// iPhone and Apple TV. The remote runs Play, Watchlist, Watched, Not Interested and Keep Forever.
struct CargoTVOSTitleActions: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    private static let supported: Set<CargoTitleAction> = [.play, .watchlist, .watched, .notInterested, .keep]

    /// The title is in the Library, so the menu offers Play even before the state lists the file.
    private var state: CargoTitleState? {
        guard var state = model.titleState(for: item) else { return nil }
        if state.libraryItemIDs.isEmpty { state.libraryItemIDs = [item.id] }
        return state
    }

    var body: some View {
        if let personal = item.personalTitle, let state {
            ForEach(CargoTitleMenu.items(for: state, supported: Self.supported)) { entry in
                switch entry.action {
                case .play: playButtons
                case .watchlist:
                    if let action = model.watchlistAction(for: item) {
                        Button(entry.title, systemImage: entry.symbolName) {
                            Task { await model.setOnWatchlist(item, saved: !action.saved) }
                        }
                    }
                case .watched:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setWatched(item, watched: !state.isWatched) }
                    }
                case .notInterested:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setNotInterested(personal, !state.isNotInterested) }
                    }
                case .keep:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setKeepForever(personal, !state.isKept) }
                    }
                default: EmptyView()
                }
            }
        } else {
            playButtons
        }
    }

    @ViewBuilder
    private var playButtons: some View {
        let next = model.nextUp(for: item)
        Button(CargoTVOSTitleActions.playLabel(next, kind: item.kind), systemImage: "play.fill") {
            Task { await model.playNextUp(item) }
        }
        if next.progress != nil {
            Button("Start Over", systemImage: "arrow.counterclockwise") {
                Task { await model.play(item, episode: next.episode, startAt: 0) }
            }
        }
    }

    /// "Resume", "Resume S2 E4", "Play", "Play S1 E1".
    static func playLabel(_ next: CargoNextUp, kind: CargoRemoteLibraryKind) -> String {
        let verb = next.progress == nil ? "Play" : "Resume"
        guard kind == .show, let episode = next.episode else { return verb }
        return "\(verb) \(episode.label)"
    }
}

extension CargoTVOSClientModel {
    /// Plays what the primary button of the title plays.
    func playNextUp(_ item: CargoRemoteLibraryItem) async {
        let next = nextUp(for: item)
        if item.kind == .show, next.episode == nil { return }
        await play(item, episode: next.episode)
    }
}

/// A landscape card in Continue Watching: backdrop, gold progress, and the
/// time left or the next episode below.
private struct CargoTVOSContinueCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let entry: CargoContinueWatchingEntry

    private var item: CargoRemoteLibraryItem { entry.libraryItem }

    private var detail: String {
        var parts: [String] = []
        if entry.isUpNext { parts.append("Up Next") }
        if let episode = entry.nextUp.episode { parts.append(episode.label) }
        if let progress = entry.progress, let left = CargoTVOSFormat.remaining(progress) { parts.append(left) }
        return parts.joined(separator: " · ")
    }

    private var imageURL: URL? {
        CargoTVOSTheme.imageURL(model.details(for: item)?.backdropURL, width: "w780") ?? item.posterImageURL
    }

    var body: some View {
        Button {
            Task { await model.play(item, episode: entry.nextUp.episode, audience: entry.audience) }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                CargoTVOSArtwork(url: imageURL, symbol: item.fallbackSymbol)
                    .frame(width: CargoTVOSTheme.landscapeSize.width, height: CargoTVOSTheme.landscapeSize.height)
                    .overlay(alignment: .bottom) {
                        CargoTVOSProgressBar(fraction: CargoTVOSFormat.fraction(entry.progress))
                    }
                    .overlay {
                        if model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(
                            itemID: item.id, episode: entry.nextUp.episode
                        ) {
                            ProgressView()
                        }
                    }
                    .hoverEffect(.highlight)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.cargoCardTitle)
                        .lineLimit(1)
                    Text(detail)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: CargoTVOSTheme.landscapeSize.width, alignment: .leading)
            }
        }
        .buttonStyle(.borderless)
        .onPlayPauseCommand { Task { await model.play(item, episode: entry.nextUp.episode, audience: entry.audience) } }
        .contextMenu { CargoTVOSTitleActions(item: item) }
        .task(id: item.id) { await model.loadDetails(for: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Continue watching \(item.title), \(detail)")
    }
}
