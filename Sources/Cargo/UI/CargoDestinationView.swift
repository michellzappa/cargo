import AppKit
import CargoRemoteKit
import SwiftUI

/// Hosts a native SwiftUI `CargoDestinationPageView` inside an AppKit `NSViewController` so
/// Discover can present destination portals via `presentTitleCard` with Escape-to-back and
/// push native `DiscoverDetailViewController` title sheets on selection (#453).
@MainActor
final class CargoDestinationViewController: NSViewController {
    private let summary: CargoDestinationSummary
    private let coordinator: CargoCoordinator
    private let onBack: () -> Void
    private var detailCard: DiscoverDetailViewController?

    init(
        summary: CargoDestinationSummary,
        coordinator: CargoCoordinator,
        onBack: @escaping () -> Void
    ) {
        self.summary = summary
        self.coordinator = coordinator
        self.onBack = onBack
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView(frame: .zero)
        let hosting = NSHostingController(
            rootView: CargoDestinationPageView(
                summary: summary,
                coordinator: coordinator,
                onBack: onBack,
                onOpenTitle: { [weak self] hit in self?.openDetail(for: hit) }
            )
        )
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: root.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        self.view = root
    }

    private func openDetail(for hit: CargoIMDbLiteSearchHit) {
        closeDetail()
        let detail = DiscoverDetailViewController(
            seed: DiscoverTitle(hit: hit),
            coordinator: coordinator,
            onBack: { [weak self] in self?.closeDetail() },
            onTitleSelected: { [weak self] next in self?.openDetail(for: next) },
            backButtonTitle: "Back to \(summary.name)"
        )
        detailCard = detail
        addChild(detail)
        detail.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detail.view)
        NSLayoutConstraint.activate([
            detail.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            detail.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detail.view.topAnchor.constraint(equalTo: view.topAnchor),
            detail.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func closeDetail() {
        detailCard?.view.removeFromSuperview()
        detailCard?.removeFromParent()
        detailCard = nil
    }
}

private enum CargoMacDestinationLayoutMode: String, CaseIterable, Identifiable {
    case rich, list

    var id: Self { self }
    var label: String { self == .rich ? "Cards" : "List" }
    var symbol: String { self == .rich ? "square.grid.2x2" : "list.bullet" }
}

private struct CargoMacDestinationPageChannel: Identifiable {
    let channel: CargoDestinationChannelItem
    let extensionID: String
    let sourceID: String
    var id: String { "\(extensionID):\(sourceID):\(channel.id)" }
}

/// Tailored macOS destination browser: spotlight hero, horizontal facet strips, sort menu,
/// scoped search (`Cmd-F`), Surprise pick, breadcrumbs drill-down, portal tiles, shelves with
/// See All, sub-channels sheet, and paginated cards/list.
struct CargoDestinationPageView: View {
    let coordinator: CargoCoordinator
    let onBack: () -> Void
    let onOpenTitle: (CargoIMDbLiteSearchHit) -> Void

    @State private var browser: CargoDestinationBrowser
    @State private var searchText = ""
    @State private var layoutMode: CargoMacDestinationLayoutMode = .rich
    @State private var selectedChannel: CargoMacDestinationPageChannel?
    @FocusState private var searchFocused: Bool

    init(
        summary: CargoDestinationSummary,
        coordinator: CargoCoordinator,
        onBack: @escaping () -> Void,
        onOpenTitle: @escaping (CargoIMDbLiteSearchHit) -> Void
    ) {
        self.coordinator = coordinator
        self.onBack = onBack
        self.onOpenTitle = onOpenTitle
        _browser = State(initialValue: CargoDestinationBrowser(
            destinationID: summary.id,
            initialSummary: summary,
            loader: { request in
                try await coordinator.loadDiscoverDestination(request)
            }
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            searchText = browser.query
            if browser.page == nil && !browser.isLoading { browser.load() }
        }
        .sheet(item: $selectedChannel) { entry in
            CargoMacDestinationChannelSheet(coordinator: coordinator, entry: entry)
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button(action: onBack) {
                    Label("Discover", systemImage: "chevron.left")
                }
                .keyboardShortcut(.cancelAction)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Image(systemName: browser.displaySummary?.symbol ?? "tv.and.mediabox")
                            .foregroundStyle(.secondary)
                        Text(browser.page?.title ?? browser.displaySummary?.name ?? "Destination")
                            .font(.title3.weight(.semibold))
                    }
                    if let subtitle = browser.page?.subtitle ?? browser.displaySummary?.tagline {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if browser.supportsSearch {
                    TextField("Search \(browser.displaySummary?.name ?? "")", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        .focused($searchFocused)
                        .onSubmit { browser.submitSearch(searchText) }
                    Button("Search", systemImage: "magnifyingglass") {
                        searchFocused = true
                    }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut("f", modifiers: .command)
                    .help("Search in destination (Cmd-F)")
                }

                if !browser.availableSorts.isEmpty {
                    Picker("Sort", selection: Binding(
                        get: { browser.sort ?? browser.availableSorts.first?.id ?? "" },
                        set: { browser.setSort($0) }
                    )) {
                        ForEach(browser.availableSorts) { option in
                            Text(option.label).tag(option.id)
                        }
                    }
                    .frame(width: 150)
                }

                if browser.supportsSurprise {
                    Button {
                        if let pick = browser.surpriseItem() { activate(pick) }
                    } label: {
                        Label("Surprise", systemImage: "shuffle")
                    }
                    .disabled(browser.page == nil || browser.isLoading)
                }

                Picker("View", selection: $layoutMode) {
                    ForEach(CargoMacDestinationLayoutMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 96)
            }

            if let breadcrumbs = browser.page?.breadcrumbs, breadcrumbs.count > 1 {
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
                        .buttonStyle(.link)
                        .font(.caption.weight(idx == breadcrumbs.count - 1 ? .semibold : .regular))
                    }
                }
            }

            if !browser.availableFacets.isEmpty {
                facetsBar
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var facetsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(browser.availableFacets) { facet in
                    HStack(spacing: 6) {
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
                if browser.hasActiveFilters {
                    Button("Clear", systemImage: "xmark.circle") {
                        searchText = ""
                        browser.clearFilters()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if browser.isLoading && browser.page == nil {
            ProgressView("Loading…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = browser.error, browser.page == nil {
            ContentUnavailableView {
                Label("Could Not Load Destination", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(CargoErrorCopy.retry) { browser.reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let page = browser.page {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if let error = browser.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    ForEach(page.sections) { section in
                        sectionView(section)
                    }
                }
                .padding(20)
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: CargoDestinationSection) -> some View {
        switch section.type {
        case .hero:
            heroSection(section)
        case .tiles:
            tilesSection(section)
        case .shelf:
            shelfSection(section)
        case .channels:
            channelsSection(section)
        case .grid:
            gridSection(section)
        }
    }

    @ViewBuilder
    private func heroSection(_ section: CargoDestinationSection) -> some View {
        let heroTitle = section.title ?? section.heroItem?.title
        let heroSubtitle = section.subtitle ?? section.heroItem?.subtitle
        let artwork = section.backdropURL ?? section.heroItem?.imageURL
        if let heroTitle {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                    .frame(maxWidth: .infinity, minHeight: 190, maxHeight: 220)
                    .overlay {
                        if let url = artwork.flatMap(URL.init(string:)) {
                            AsyncImage(url: url) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().scaledToFill()
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.75)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        if section.heroItem?.isLive == true { CargoLiveBadge() }
                        Text(heroTitle)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let heroSubtitle {
                            Text(heroSubtitle)
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if let heroItem = section.heroItem {
                        Button {
                            activate(heroItem)
                        } label: {
                            Label(heroItem.videoHit != nil ? CargoTitleMenu.play.title : CargoTitleMenu.open.title, systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else if let collectionID = section.target?.collectionID {
                        Button(CargoTitleMenu.open.title) {
                            browser.openCollection(collectionID)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
                .padding(18)
            }
        }
    }

    @ViewBuilder
    private func tilesSection(_ section: CargoDestinationSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = section.title {
                Text(title).font(.headline)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 12)], spacing: 12) {
                ForEach(section.tiles) { tile in
                    Button {
                        browser.openCollection(tile.collectionID)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tile.symbol ?? "square.stack")
                                .font(.title3)
                                .frame(width: 28)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tile.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                if let subtitle = tile.subtitle {
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func shelfSection(_ section: CargoDestinationSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = section.title {
                        Text(title).font(.headline)
                    }
                    if let subtitle = section.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let cid = section.seeAllCollectionID {
                    Button("See All") { browser.openCollection(cid) }
                        .buttonStyle(.link)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(section.items) { item in
                        itemCard(item, layout: section.layout ?? .landscape)
                            .frame(width: (section.layout == .poster) ? 140 : 220)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func channelsSection(_ section: CargoDestinationSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = section.title {
                Text(title).font(.headline)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(section.channels) { channel in
                        Button {
                            openChannel(channel)
                        } label: {
                            HStack(spacing: 10) {
                                AsyncImage(url: channel.thumbnailURL.flatMap(URL.init(string:))) { phase in
                                    if case .success(let image) = phase {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Image(systemName: "play.tv")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 40, height: 40)
                                .background(Color.secondary.opacity(0.12))
                                .clipShape(Circle())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(channel.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if let subtitle = channel.subtitle {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func gridSection(_ section: CargoDestinationSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = section.title {
                Text(title).font(.headline)
            }
            if section.items.isEmpty {
                ContentUnavailableView("Nothing matches", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if layoutMode == .list {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(section.items) { item in
                        Button { activate(item) } label: {
                            HStack(spacing: 12) {
                                thumbnailView(item, aspect: 16.0 / 9.0)
                                    .frame(width: 112, height: 63)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        if item.isLive { CargoLiveBadge() }
                                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    }
                                    if let subtitle = item.subtitle {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                statusMarks(item)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185, maximum: 230), spacing: 14)], spacing: 16) {
                    ForEach(section.items) { item in
                        itemCard(item, layout: section.layout ?? .landscape)
                    }
                }
            }

            if section.hasMore, let cursor = section.nextCursor, !cursor.isEmpty {
                Button(browser.isLoadingMore ? "Loading…" : "Load More") {
                    browser.loadMore(sectionID: section.id)
                }
                .disabled(browser.isLoadingMore)
            }
        }
    }

    private func itemCard(_ item: CargoDestinationItem, layout: CargoDestinationShelfLayout) -> some View {
        let aspect: CGFloat = layout == .poster ? 2.0 / 3.0 : 16.0 / 9.0
        return Button { activate(item) } label: {
            VStack(alignment: .leading, spacing: 6) {
                thumbnailView(item, aspect: aspect)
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
                    .overlay(alignment: .topTrailing) {
                        statusMarks(item).padding(6)
                    }

                if item.isLive { CargoLiveBadge() }
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func thumbnailView(_ item: CargoDestinationItem, aspect: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.secondary.opacity(0.14))
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let url = item.imageURL.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: item.videoHit != nil ? "play.rectangle" : "film")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Image(systemName: item.videoHit != nil ? "play.rectangle" : "film")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func statusMarks(_ item: CargoDestinationItem) -> some View {
        if item.isWatched {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .background(Circle().fill(.regularMaterial))
        }
    }

    private func openChannel(_ channel: CargoDestinationChannelItem) {
        if let sourceID = channel.sourceID,
           let extensionID = channel.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoMacDestinationPageChannel(
                channel: channel, extensionID: extensionID, sourceID: sourceID
            )
            return
        }
        browser.openCollection(channel.id)
    }

    private func activate(_ item: CargoDestinationItem) {
        if let hit = item.hit {
            onOpenTitle(hit)
            return
        }
        if let row = item.row {
            coordinator.playYouTubeOnThisMac(row)
            return
        }
        if let cid = item.target?.collectionID {
            browser.openCollection(cid)
            return
        }
        if let chID = item.target?.channelID,
           let sourceID = item.target?.sourceID,
           let extID = item.target?.extensionID ?? browser.displaySummary?.extensionID {
            selectedChannel = CargoMacDestinationPageChannel(
                channel: CargoDestinationChannelItem(id: chID, name: item.title),
                extensionID: extID,
                sourceID: sourceID
            )
        }
    }
}

private struct CargoMacDestinationChannelSheet: View {
    let coordinator: CargoCoordinator
    let entry: CargoMacDestinationPageChannel
    @Environment(\.dismiss) private var dismiss
    @State private var response: CargoExtensionVideoChannelResponse?
    @State private var error: String?
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(response?.channel?.name ?? entry.channel.name)
                        .font(.title3.weight(.semibold))
                    if let subtitle = response?.channel?.description ?? entry.channel.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
            }
            Divider()
            if isLoading && response == nil {
                ProgressView("Loading channel…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error, response == nil {
                ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let response {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(response.items) { video in
                            let row = CargoYouTubeResultRow(
                                hit: video.searchHit(extensionID: entry.extensionID, sourceID: entry.sourceID)
                            )
                            Button {
                                if let row { coordinator.playYouTubeOnThisMac(row) }
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: video.thumbnailURL.flatMap(URL.init(string:))) { phase in
                                        if case .success(let image) = phase {
                                            image.resizable().scaledToFill()
                                        }
                                    }
                                    .frame(width: 112, height: 63)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                        if let row, !row.detailLine.isEmpty {
                                            Text(row.detailLine).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle").font(.title3)
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 620, height: 480)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            response = try await coordinator.loadExtensionVideoChannel(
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
