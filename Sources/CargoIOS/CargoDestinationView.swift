import CargoRemoteKit
import SwiftUI

/// Horizontal hub strip of Discover destinations shown at the top of iPhone/iPad Discover (#453).
struct CargoIOSDestinationHubStrip: View {
    let destinations: [CargoDestinationSummary]

    var body: some View {
        if !destinations.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Destinations")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(destinations) { destination in
                            NavigationLink(value: destination) {
                                HStack(spacing: 8) {
                                    Image(systemName: destination.symbol)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 24, height: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(destination.name)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        if let source = destination.sourceLabel {
                                            Text(source)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct CargoIOSDestinationChannelTarget: Identifiable {
    let channel: CargoDestinationChannelItem
    let extensionID: String
    let sourceID: String
    var id: String { "\(extensionID):\(sourceID):\(channel.id)" }
}

/// Tailored iPhone/iPad page for a Discover destination: spotlight hero, horizontal facet chips,
/// sort menu, scoped search, Surprise pick, breadcrumbs, portal tiles, horizontal shelves with
/// See All, sub-channels sheet, and paginated grid/list.
struct CargoIOSDestinationPageView: View {
    @Environment(CargoClientModel.self) private var model
    let summary: CargoDestinationSummary

    @State private var browser: CargoDestinationBrowser?
    @State private var searchText = ""
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedDetail: CargoTitleDetail?
    @State private var releaseSearchQuery: String?
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var selectedChannel: CargoIOSDestinationChannelTarget?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let browser {
                    controlsBar(browser)
                    pageBody(browser)
                } else {
                    ProgressView("Loading…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding()
        }
        .navigationTitle(browser?.page?.title ?? summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CargoIOSScopedSearchModifier(
            enabled: browser?.supportsSearch ?? summary.supportsSearch,
            text: $searchText,
            prompt: "Search \(summary.name)",
            onSubmit: { browser?.submitSearch(searchText) }
        ))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let browser, browser.supportsSurprise {
                    Button("Surprise", systemImage: "shuffle") {
                        if let pick = browser.surpriseItem() { activate(pick, browser: browser) }
                    }
                    .disabled(browser.page == nil || browser.isLoading)
                }
                if let browser, !browser.availableSorts.isEmpty {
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
                }
                let nextMode: CargoMediaViewMode = viewMode == .posters ? .list : .posters
                Button("Show \(nextMode.title)", systemImage: nextMode.symbolName) {
                    viewMode = nextMode
                }
                .labelStyle(.iconOnly)
            }
        }
        .cargoPlayback($openingPlayback)
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(detail: detail, onCompanySelected: nil) { action in
                switch action {
                case .searchReleases(let query):
                    releaseSearchQuery = query
                case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                    Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                }
            }
        }
        .sheet(item: $selectedChannel) { entry in
            CargoIOSDestinationChannelSheet(entry: entry, playback: $openingPlayback)
        }
        .navigationDestination(item: $releaseSearchQuery) { query in
            ScrollView {
                CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
            }
            .cargoReleaseSendFailureHost()
        }
        .task(id: summary.id) {
            let instance = CargoDestinationBrowser(
                destinationID: summary.id,
                initialSummary: summary,
                loader: { [model] request in
                    try await model.discoverDestination(request)
                }
            )
            browser = instance
            if model.isConnected { instance.load() }
        }
        .onChange(of: searchText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let browser, !browser.query.isEmpty {
                browser.submitSearch("")
            }
        }
        .refreshable {
            browser?.reload()
        }
    }

    @ViewBuilder
    private func controlsBar(_ browser: CargoDestinationBrowser) -> some View {
        if let breadcrumbs = browser.page?.breadcrumbs, breadcrumbs.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button(crumb.title) {
                            browser.openCollection(crumb.collectionID)
                        }
                        .font(.caption.weight(idx == breadcrumbs.count - 1 ? .semibold : .regular))
                    }
                }
            }
        }

        if !browser.availableFacets.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(browser.availableFacets) { facet in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Text(facet.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            ForEach(facet.options) { option in
                                let selected = browser.facets[facet.id] == option.id
                                Button(option.label) {
                                    browser.setFacet(facet.id, optionID: option.id)
                                }
                                .buttonStyle(.bordered)
                                .tint(selected ? .accentColor : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                if browser.hasActiveFilters {
                    Button("Clear Filters", systemImage: "xmark.circle") {
                        searchText = ""
                        browser.clearFilters()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder
    private func pageBody(_ browser: CargoDestinationBrowser) -> some View {
        if browser.isLoading && browser.page == nil {
            ProgressView("Loading \(summary.name)…")
                .frame(maxWidth: .infinity, minHeight: 200)
        } else if let error = browser.error, browser.page == nil {
            ContentUnavailableView {
                Label("Could Not Load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(CargoErrorCopy.retry) { browser.reload() }
            }
        } else if let page = browser.page {
            if let error = browser.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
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
            VStack(alignment: .leading, spacing: 10) {
                CargoPosterImage(urlString: artwork, cornerRadius: 14, aspect: 16.0 / 9.0, placeholderSymbol: "play.tv")
                    .overlay(alignment: .bottomLeading) {
                        LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 6) {
                            if section.heroItem?.isLive == true { CargoLiveBadge() }
                            Text(heroTitle)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            if let heroSubtitle {
                                Text(heroSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(2)
                            }
                            if let heroItem = section.heroItem {
                                Button {
                                    activate(heroItem, browser: browser)
                                } label: {
                                    Label(heroItem.videoHit != nil ? CargoTitleMenu.play.title : CargoTitleMenu.open.title, systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else if let cid = section.target?.collectionID {
                                Button(CargoTitleMenu.open.title) { browser.openCollection(cid) }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                        }
                        .padding(14)
                    }
            }
        }
    }

    @ViewBuilder
    private func tilesSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = section.title {
                Text(title).font(.title3.weight(.semibold))
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(section.tiles) { tile in
                    Button {
                        browser.openCollection(tile.collectionID)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tile.symbol ?? "square.stack")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tile.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if let subtitle = tile.subtitle {
                                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func shelfSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(section.title ?? "Featured").font(.title3.weight(.semibold))
                Spacer()
                if let cid = section.seeAllCollectionID {
                    Button("See All") { browser.openCollection(cid) }
                        .font(.subheadline)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(section.items) { item in
                        itemView(item, layout: section.layout ?? .landscape, browser: browser)
                            .frame(width: section.layout == .poster ? 124 : 210)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func channelsSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = section.title {
                Text(title).font(.title3.weight(.semibold))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(section.channels) { channel in
                        Button {
                            openChannel(channel, browser: browser)
                        } label: {
                            HStack(spacing: 8) {
                                CargoPosterImage(
                                    urlString: channel.thumbnailURL, cornerRadius: 20, aspect: 1.0,
                                    placeholderSymbol: "play.tv"
                                )
                                .frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(channel.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                    if let subtitle = channel.subtitle {
                                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                            .padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func gridSection(_ section: CargoDestinationSection, browser: CargoDestinationBrowser) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = section.title {
                Text(title).font(.title3.weight(.semibold))
            }
            if section.items.isEmpty {
                ContentUnavailableView("Nothing matches", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if viewMode == .list {
                ForEach(section.items) { item in
                    if let row = item.row {
                        CargoYouTubeResultView(row: row, busy: openingPlayback != nil) { openingPlayback = $0 }
                        Divider()
                    } else {
                        Button { activate(item, browser: browser) } label: {
                            CargoMediaLine(
                                title: item.title,
                                subtitle: item.subtitle,
                                posterURL: item.imageURL
                            )
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 14) {
                    ForEach(section.items) { item in
                        itemView(item, layout: section.layout ?? .landscape, browser: browser)
                    }
                }
            }

            if section.hasMore, let cursor = section.nextCursor, !cursor.isEmpty {
                Button(browser.isLoadingMore ? "Loading…" : "Load More") {
                    browser.loadMore(sectionID: section.id)
                }
                .buttonStyle(.bordered)
                .disabled(browser.isLoadingMore)
                .frame(maxWidth: .infinity)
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
            let marks = model.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil)
            CargoPosterCard(
                title: hit.title,
                subtitle: item.subtitle,
                posterURL: hit.stillURL ?? hit.posterURL,
                badge: item.badge,
                marks: marks,
                onOpen: { selectedDetail = model.titleDetail(for: hit) },
                onOpenLibrary: nil
            )
        } else {
            let aspect: CGFloat = layout == .poster ? 2.0 / 3.0 : 16.0 / 9.0
            Button { activate(item, browser: browser) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    CargoPosterImage(
                        urlString: item.imageURL, cornerRadius: 10, aspect: aspect,
                        placeholderSymbol: item.videoHit != nil ? "play.rectangle" : "film"
                    )
                    .overlay(alignment: .topLeading) {
                        if let badge = item.badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(6)
                        }
                    }
                    if item.isLive { CargoLiveBadge() }
                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func openChannel(_ channel: CargoDestinationChannelItem, browser: CargoDestinationBrowser) {
        if let sourceID = channel.sourceID,
           let extensionID = channel.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoIOSDestinationChannelTarget(
                channel: channel, extensionID: extensionID, sourceID: sourceID
            )
            return
        }
        browser.openCollection(channel.id)
    }

    private func activate(_ item: CargoDestinationItem, browser: CargoDestinationBrowser) {
        if let hit = item.hit {
            selectedDetail = model.titleDetail(for: hit)
            return
        }
        if let row = item.row {
            openingPlayback = CargoPlaybackRequest(itemID: row.playID)
            return
        }
        if let cid = item.target?.collectionID {
            browser.openCollection(cid)
            return
        }
        if let chID = item.target?.channelID,
           let sourceID = item.target?.sourceID,
           let extID = item.target?.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoIOSDestinationChannelTarget(
                channel: CargoDestinationChannelItem(id: chID, name: item.title),
                extensionID: extID,
                sourceID: sourceID
            )
        }
    }
}

private struct CargoIOSScopedSearchModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .searchable(text: $text, prompt: Text(prompt))
                .onSubmit(of: .search, onSubmit)
        } else {
            content
        }
    }
}

private struct CargoIOSDestinationChannelSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: CargoIOSDestinationChannelTarget
    @Binding var playback: CargoPlaybackRequest?
    @State private var response: CargoExtensionVideoChannelResponse?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let response {
                        ForEach(response.items) { video in
                            if let row = video.resultRow(extensionID: entry.extensionID, sourceID: entry.sourceID) {
                                CargoYouTubeResultView(row: row, busy: playback != nil) {
                                    dismiss()
                                    playback = $0
                                }
                                Divider()
                            }
                        }
                    } else if let error {
                        ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                    } else {
                        ProgressView("Loading channel…").frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
                .padding()
            }
            .navigationTitle(response?.channel?.name ?? entry.channel.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                do {
                    response = try await model.extensionVideoChannel(
                        extensionID: entry.extensionID,
                        sourceID: entry.sourceID,
                        channelID: entry.channel.id
                    )
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
