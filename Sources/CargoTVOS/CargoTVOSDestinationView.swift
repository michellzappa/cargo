import CargoRemoteKit
import SwiftUI

struct CargoTVOSDestinationRoute: Hashable {
    let id: String
    let summary: CargoDestinationSummary?
}

struct CargoTVOSDestinationChannelTarget: Hashable, Identifiable {
    let id: String
    let name: String
    let subtitle: String?
    let thumbnailURL: String?
    let extensionID: String
    let sourceID: String
}

/// Top-level tab wrapper hosting one destination inside its own NavigationStack on Apple TV (#453).
struct CargoTVOSDestinationTabView: View {
    let summary: CargoDestinationSummary
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            CargoTVOSDestinationPageView(destinationID: summary.id, initialSummary: summary)
                .cargoScreenBackground()
                .cargoBackToHome(atRoot: path.isEmpty)
                .cargoTitleDestination()
        }
    }
}

/// Tailored Apple TV destination experience built for the focus engine: spotlight hero card,
/// focusable top control bar with Surprise pick and scoped search sheet, facet chip rails,
/// breadcrumbs, portal topic tiles, horizontal media shelves with See All, channels row, and
/// paginated grid.
struct CargoTVOSDestinationPageView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let destinationID: String
    let initialSummary: CargoDestinationSummary?

    @State private var browser: CargoDestinationBrowser?
    @State private var selectedSurpriseTitle: CargoTVOSTitleRoute?
    @State private var selectedSurpriseYouTube: CargoTVOSYouTubeVideoRoute?
    @State private var selectedChannel: CargoTVOSDestinationChannelTarget?
    @State private var showSearchSheet = false
    @State private var searchInput = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 56) {
                if let browser {
                    headerAndControls(browser)
                    pageSections(browser)
                } else {
                    CargoTVOSLoadingState(title: "Loading destination…", holdsFocus: true)
                }
            }
            .padding(.bottom, 70)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .navigationDestination(item: $selectedSurpriseTitle) { route in
            CargoTVOSTitleRouteView(route: route)
        }
        .navigationDestination(item: $selectedSurpriseYouTube) { route in
            CargoTVOSYouTubeVideoPage(videoID: route.videoID)
        }
        .navigationDestination(item: $selectedChannel) { target in
            CargoTVOSExtensionChannelPage(target: target)
        }
        .sheet(isPresented: $showSearchSheet) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Search \(browser?.displaySummary?.name ?? initialSummary?.name ?? "")")
                        .font(.cargoSection)
                    TextField("Search", text: $searchInput)
                        .onSubmit { submitSearch() }
                    HStack(spacing: 24) {
                        Button("Search") { submitSearch() }
                            .cargoPrimaryButtonStyle()
                        Button("Clear") {
                            searchInput = ""
                            showSearchSheet = false
                            browser?.submitSearch("")
                        }
                        .cargoSecondaryButtonStyle()
                        Button("Cancel", role: .cancel) { showSearchSheet = false }
                            .cargoSecondaryButtonStyle()
                    }
                    Spacer()
                }
                .padding(60)
                .cargoScreenBackground()
            }
        }
        .task(id: destinationID) {
            let instance = CargoDestinationBrowser(
                destinationID: destinationID,
                initialSummary: initialSummary,
                loader: { [model] request in
                    try await model.discoverDestination(request)
                }
            )
            browser = instance
            if model.isConnected { instance.load() }
        }
        .onChange(of: model.isConnected) { _, connected in
            if connected, let browser, browser.page == nil, !browser.isLoading {
                browser.load()
            }
        }
    }

    private func submitSearch() {
        showSearchSheet = false
        browser?.submitSearch(searchInput)
    }

    @ViewBuilder
    private func headerAndControls(_ browser: CargoDestinationBrowser) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 32) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(browser.page?.title ?? initialSummary?.name ?? "Destination")
                        .font(.cargoHero)
                    if let subtitle = browser.page?.subtitle ?? initialSummary?.tagline {
                        Text(subtitle)
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                HStack(spacing: 20) {
                    if browser.supportsSearch {
                        Button("Search", systemImage: "magnifyingglass") {
                            searchInput = browser.query
                            showSearchSheet = true
                        }
                        .cargoSecondaryButtonStyle()
                    }
                    if browser.supportsSurprise {
                        Button("Surprise", systemImage: "shuffle") {
                            if let pick = browser.surpriseItem() { activate(pick, browser: browser) }
                        }
                        .cargoSecondaryButtonStyle()
                        .disabled(browser.page == nil || browser.isLoading)
                    }
                    if !browser.availableSorts.isEmpty {
                        Menu {
                            ForEach(browser.availableSorts) { sort in
                                Button {
                                    browser.setSort(sort.id)
                                } label: {
                                    if browser.sort == sort.id {
                                        Label(sort.label, systemImage: "checkmark")
                                    } else {
                                        Text(sort.label)
                                    }
                                }
                            }
                        } label: {
                            Label("Sort", systemImage: "arrow.up.arrow.down")
                        }
                        .cargoSecondaryButtonStyle()
                    }
                    if browser.hasActiveFilters {
                        Button("Reset", systemImage: "xmark.circle") {
                            searchInput = ""
                            browser.openCollection(nil)
                            browser.clearFilters()
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
            }
            .focusSection()

            if let breadcrumbs = browser.page?.breadcrumbs, breadcrumbs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            Button(crumb.title) {
                                browser.openCollection(crumb.collectionID)
                            }
                            .cargoSecondaryButtonStyle()
                        }
                    }
                    .padding(.vertical, 8)
                }
                .focusSection()
            }

            if !browser.availableFacets.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(browser.availableFacets) { facet in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                Text(facet.label)
                                    .font(.cargoMetadata)
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 8)
                                ForEach(facet.options) { option in
                                    let selected = browser.facets[facet.id] == option.id
                                    Button {
                                        browser.setFacet(facet.id, optionID: option.id)
                                    } label: {
                                        Label(option.label, systemImage: selected ? "checkmark.circle.fill" : "circle")
                                    }
                                    .cargoSecondaryButtonStyle()
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .focusSection()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pageSections(_ browser: CargoDestinationBrowser) -> some View {
        if browser.isLoading && browser.page == nil {
            CargoTVOSLoadingState(title: "Loading \(initialSummary?.name ?? "Destination")…", holdsFocus: true)
        } else if let error = browser.error, browser.page == nil {
            VStack(alignment: .leading, spacing: 24) {
                ContentUnavailableView(
                    "Could Not Load",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                Button(CargoErrorCopy.retry) { browser.reload() }
                    .cargoPrimaryButtonStyle()
            }
        } else if let page = browser.page {
            if let error = browser.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.cargoMetadata)
                    .foregroundStyle(.red)
            }
            ForEach(page.sections) { section in
                sectionView(section, browser: browser)
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        switch section.type {
        case .hero:
            heroSection(section, browser: browser)
        case .tiles:
            tilesSection(section, browser: browser)
        case .shelf:
            shelfSection(section, browser: browser)
        case .channels:
            channelsSection(section, browser: browser)
        case .grid:
            gridSection(section, browser: browser)
        }
    }

    @ViewBuilder
    private func heroSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        let heroTitle = section.title ?? section.heroItem?.title
        let heroSubtitle = section.subtitle ?? section.heroItem?.subtitle
        let artwork = section.backdropURL ?? section.heroItem?.imageURL
        if let heroTitle {
            ZStack(alignment: .bottomLeading) {
                CargoTVOSArtwork(url: artwork.flatMap(URL.init(string:)), symbol: "play.tv")
                    .frame(maxWidth: .infinity, minHeight: 420, maxHeight: 460)
                    .clipped()
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                            .clipShape(CargoTVOSTheme.artworkShape)
                    }

                HStack(alignment: .bottom, spacing: 40) {
                    VStack(alignment: .leading, spacing: 10) {
                        if section.heroItem?.isLive == true { CargoLiveBadge() }
                        Text(heroTitle).font(.cargoSection).lineLimit(2)
                        if let heroSubtitle {
                            Text(heroSubtitle)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if let heroItem = section.heroItem {
                        Button(heroItem.videoHit != nil ? CargoTitleMenu.play.title : CargoTitleMenu.open.title, systemImage: "play.fill") {
                            activate(heroItem, browser: browser)
                        }
                        .cargoPrimaryButtonStyle()
                    } else if let cid = section.target?.collectionID {
                        Button(CargoTitleMenu.open.title) { browser.openCollection(cid) }
                            .cargoPrimaryButtonStyle()
                    }
                }
                .padding(36)
            }
            .focusSection()
        }
    }

    @ViewBuilder
    private func tilesSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        CargoTVOSShelf(title: section.title ?? "Explore") {
            ForEach(section.tiles) { tile in
                Button {
                    browser.openCollection(tile.collectionID)
                } label: {
                    VStack(spacing: 12) {
                        Image(systemName: tile.symbol ?? "square.stack")
                            .font(.title.weight(.light))
                        Text(tile.title)
                            .font(.cargoCardTitle)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        if let subtitle = tile.subtitle {
                            Text(subtitle)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(18)
                    .cargoColumnWidth(.poster)
                    .frame(minHeight: 160)
                    .cargoFocusGlow(CargoTVOSTheme.artworkShape)
                }
                .buttonStyle(.card)
            }
        }
    }

    @ViewBuilder
    private func shelfSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        CargoTVOSShelf(title: section.title ?? "Featured") {
            ForEach(section.items) { item in
                itemView(item, layout: section.layout ?? .landscape, browser: browser)
            }
            if let cid = section.seeAllCollectionID {
                Button {
                    browser.openCollection(cid)
                } label: {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.right.circle")
                            .font(.title.weight(.light))
                        Text("See All")
                            .font(.cargoCardTitle)
                    }
                    .padding(18)
                    .cargoColumnWidth(section.layout == .poster ? .poster : .still)
                    .aspectRatio(section.layout == .poster ? CargoTVOSTheme.posterAspect : CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .cargoFocusGlow(CargoTVOSTheme.artworkShape)
                }
                .buttonStyle(.card)
            }
        }
    }

    @ViewBuilder
    private func channelsSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        CargoTVOSShelf(title: section.title ?? "Channels") {
            ForEach(section.channels) { channel in
                Button {
                    openChannel(channel, browser: browser)
                } label: {
                    VStack(spacing: 12) {
                        CargoTVOSArtwork(url: channel.thumbnailURL.flatMap(URL.init(string:)), symbol: "play.tv")
                            .frame(width: 120, height: 120)
                            .clipShape(Circle())
                        Text(channel.name)
                            .font(.cargoCardTitle)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        if let subtitle = channel.subtitle {
                            Text(subtitle)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(18)
                    .cargoColumnWidth(.poster)
                    .cargoFocusGlow(CargoTVOSTheme.artworkShape)
                }
                .buttonStyle(.card)
            }
        }
    }

    @ViewBuilder
    private func gridSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        let isPoster = section.layout == .poster || section.items.allSatisfy { $0.hit != nil }
        VStack(alignment: .leading, spacing: 28) {
            if let title = section.title {
                Text(title).font(.cargoSection)
            }
            if section.items.isEmpty {
                ContentUnavailableView("Nothing matches", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                let kind: CargoTVOSTheme.ColumnKind = isPoster ? .poster : .still
                let columns = Array(
                    repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
                    count: CargoTVOSTheme.columns(kind, for: typeSize)
                )
                LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
                    ForEach(section.items) { item in
                        itemView(item, layout: isPoster ? .poster : (section.layout ?? .landscape), browser: browser)
                            .onAppear {
                                if item.id == section.items.last?.id, section.hasMore {
                                    browser.loadMore(sectionID: section.id)
                                }
                            }
                    }
                }
                .focusSection()
            }

            if section.hasMore, let cursor = section.nextCursor, !cursor.isEmpty {
                Button(browser.isLoadingMore ? "Loading…" : "Load More") {
                    browser.loadMore(sectionID: section.id)
                }
                .cargoSecondaryButtonStyle()
                .disabled(browser.isLoadingMore)
            }
        }
    }

    @ViewBuilder
    private func itemView(
        _ item: CargoDestinationItem,
        layout: CargoDestinationShelfLayout,
        browser: CargoDestinationBrowser
    ) -> some View {
        if let hit = item.hit {
            CargoTVOSHitPoster(hit: hit)
        } else {
            let isPoster = layout == .poster
            Button {
                activate(item, browser: browser)
            } label: {
                VStack(alignment: .leading, spacing: 14) {
                    CargoTVOSArtwork(
                        url: item.imageURL.flatMap(URL.init(string:)),
                        symbol: item.videoHit != nil ? "play.rectangle" : "film"
                    )
                    .aspectRatio(isPoster ? CargoTVOSTheme.posterAspect : CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        if item.isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .padding(10)
                        }
                    }
                    .cargoFocusedArtwork()

                    VStack(alignment: .leading, spacing: 4) {
                        if item.isLive { CargoLiveBadge() }
                        Text(item.title)
                            .font(.cargoCardTitle)
                            .lineLimit(2)
                        if let subtitle = item.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
            .cargoColumnWidth(isPoster ? .poster : .still)
            .cargoFocusItem(item.id)
        }
    }

    private func openChannel(_ channel: CargoDestinationChannelItem, browser: CargoDestinationBrowser) {
        if let sourceID = channel.sourceID,
           let extensionID = channel.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoTVOSDestinationChannelTarget(
                id: channel.id,
                name: channel.name,
                subtitle: channel.subtitle,
                thumbnailURL: channel.thumbnailURL,
                extensionID: extensionID,
                sourceID: sourceID
            )
            return
        }
        browser.openCollection(channel.id)
    }

    private func activate(_ item: CargoDestinationItem, browser: CargoDestinationBrowser) {
        if let hit = item.hit {
            selectedSurpriseTitle = CargoTVOSTitleRoute(hit: hit)
            return
        }
        if let row = item.row {
            if row.isExtensionVideo {
                Task { await model.playYouTube(row) }
            } else {
                selectedSurpriseYouTube = CargoTVOSYouTubeVideoRoute(videoID: row.videoID)
            }
            return
        }
        if let cid = item.target?.collectionID {
            browser.openCollection(cid)
            return
        }
        if let chID = item.target?.channelID,
           let sourceID = item.target?.sourceID,
           let extID = item.target?.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoTVOSDestinationChannelTarget(
                id: chID,
                name: item.title,
                subtitle: item.subtitle,
                thumbnailURL: item.imageURL,
                extensionID: extID,
                sourceID: sourceID
            )
        }
    }
}

private struct CargoTVOSExtensionChannelPage: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let target: CargoTVOSDestinationChannelTarget
    @State private var response: CargoExtensionVideoChannelResponse?
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(response?.channel?.name ?? target.name).font(.cargoHero)
                    if let subtitle = response?.channel?.description ?? target.subtitle {
                        Text(subtitle).font(.cargoMetadata).foregroundStyle(.secondary)
                    }
                }
                if let response {
                    let rows = response.items.compactMap {
                        $0.resultRow(extensionID: target.extensionID, sourceID: target.sourceID)
                    }
                    CargoTVOSYouTubeResults(rows: rows)
                } else if let error {
                    ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                } else {
                    CargoTVOSLoadingState(title: "Loading channel…", holdsFocus: true)
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .task {
            do {
                response = try await model.extensionVideoChannel(
                    extensionID: target.extensionID,
                    sourceID: target.sourceID,
                    channelID: target.id
                )
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
