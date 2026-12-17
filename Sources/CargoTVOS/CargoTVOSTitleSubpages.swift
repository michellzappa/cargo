import CargoRemoteKit
import SwiftUI

/// The Trivia, Connections and Production Companies rows of an Apple TV title page (cargo#485). Each
/// row shows its name and count (`CargoTitleSubpage.rowTitle`) and opens its own page. The rows load
/// trivia and connections for their counts, after the page opens. A row with no items does not show:
/// no IMDb ID, a failed read, or a title without items.
struct CargoTVOSTitleSubpageRows: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let imdbID: String?
    let companies: [CargoIMDbLiteCompany]
    /// The kind of the company lists: the kind of the title.
    let kind: CargoDiscoverKind

    @State private var trivia: CargoTitleTrivia?
    @State private var connections: CargoTitleConnections?
    @State private var opened: CargoTitleSubpage?

    private static let rowWidth: CGFloat = 860

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    private func count(_ page: CargoTitleSubpage) -> Int {
        switch page {
        case .trivia: trivia?.imdbID == imdbID ? trivia?.items.count ?? 0 : 0
        case .connections: connections?.imdbID == imdbID ? connections?.itemCount ?? 0 : 0
        case .companies: companies.count
        }
    }

    private var shownPages: [CargoTitleSubpage] {
        CargoTitleSubpage.allCases.filter { count($0) > 0 }
    }

    var body: some View {
        Group {
            if !shownPages.isEmpty {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(shownPages) { page in
                        row(page)
                    }
                }
                .focusSection()
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if trivia?.imdbID == imdbID, trivia?.items.isEmpty == false { return }
            if let loaded = try? await model.titleTrivia(imdbID: imdbID), !Task.isCancelled {
                trivia = loaded
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if connections?.imdbID == imdbID, connections?.isEmpty == false { return }
            if let loaded = try? await model.titleConnections(imdbID: imdbID), !Task.isCancelled {
                connections = loaded
            }
        }
        .navigationDestination(item: $opened) { page in
            switch page {
            case .trivia:
                if let trivia { CargoTVOSTriviaPage(trivia: trivia) }
            case .connections:
                if let connections { CargoTVOSConnectionsPage(connections: connections) }
            case .companies:
                CargoTVOSCompaniesPage(companies: companies, kind: kind)
            }
        }
    }

    private func row(_ page: CargoTitleSubpage) -> some View {
        let count = count(page)
        return Button { opened = page } label: {
            HStack(spacing: 24) {
                Label(page.rowTitle(count: count) ?? page.title, systemImage: page.symbol)
                    .font(.cargoCardTitle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(width: Self.rowWidth, alignment: .leading)
        }
        .buttonStyle(.card)
        .accessibilityLabel(page.accessibilityLabel(count: count))
    }
}

/// A full Apple TV page of focusable cards with a heading, for the title subpages.
private struct CargoTVOSSubpageScaffold<Content: View>: View {
    let page: CargoTitleSubpage
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                Text(page.title).font(.cargoHero)
                content
                if let source = page.sourceLine {
                    Text(source).font(.cargoMetadata).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .cargoScreenBackground()
    }
}

/// The Trivia page: one grid of cards per IMDb category, then the spoilers. A card shows a few lines
/// and opens the full text. A spoiler card hides its text until the person selects it.
struct CargoTVOSTriviaPage: View {
    let trivia: CargoTitleTrivia
    @State private var opened: CargoTriviaItem?
    @State private var spoilers = CargoSpoilerReveal()

    private static let columns = [GridItem(.adaptive(minimum: 620, maximum: 820), spacing: CargoTVOSTheme.itemSpacing)]
    private static let cardHeight: CGFloat = 300

    var body: some View {
        CargoTVOSSubpageScaffold(page: .trivia) {
            if trivia.items.contains(where: \.isSpoiler) {
                Button(spoilers.toggleTitle, systemImage: spoilers.toggleSymbol) { spoilers.toggleAll() }
                    .cargoSecondaryButtonStyle()
                    .focusSection()
            }
            ForEach(trivia.sections) { section in
                VStack(alignment: .leading, spacing: 24) {
                    Text(section.name).font(.cargoSection)
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: CargoTVOSTheme.itemSpacing) {
                        ForEach(section.items) { item in
                            card(item)
                        }
                    }
                }
                .focusSection()
            }
        }
        .sheet(item: $opened) { item in
            VStack(alignment: .leading, spacing: 28) {
                Text(item.isSpoiler ? "Spoiler" : item.category ?? CargoTitleSubpage.trivia.title).font(.cargoSection)
                Text(item.text).font(.cargoBody)
                if let line = item.interestLine {
                    Text(line).font(.cargoMetadata).foregroundStyle(.secondary)
                }
                if let source = CargoTitleSubpage.trivia.sourceLine {
                    Text(source).font(.cargoMetadata).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(60)
        }
    }

    private func card(_ item: CargoTriviaItem) -> some View {
        Button { opened = item } label: {
            VStack(alignment: .leading, spacing: 14) {
                if spoilers.isHidden(item) {
                    Label(CargoTitleSubpage.showSpoiler, systemImage: "eye.slash")
                        .font(.cargoBody)
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.text)
                        .font(.cargoBody)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: .infinity, minHeight: Self.cardHeight, maxHeight: Self.cardHeight, alignment: .topLeading)
        }
        .cargoFocusTileButtonStyle()
        .accessibilityLabel(spoilers.isHidden(item) ? "Spoiler. Select to show it." : item.text)
    }
}

/// The Connections page: one grid of cards per IMDb category (Follows, Followed by, References, and so
/// on). Select a card to open the connected title.
struct CargoTVOSConnectionsPage: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let connections: CargoTitleConnections

    @State private var route: CargoTVOSTitleRoute?
    @State private var isOpening = false

    private static let columns = [GridItem(.adaptive(minimum: 460, maximum: 560), spacing: CargoTVOSTheme.itemSpacing)]
    private static let cardHeight: CGFloat = 200

    var body: some View {
        CargoTVOSSubpageScaffold(page: .connections) {
            ForEach(connections.groups) { group in
                VStack(alignment: .leading, spacing: 24) {
                    Text(group.name).font(.cargoSection)
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: CargoTVOSTheme.itemSpacing) {
                        ForEach(group.items) { item in
                            card(item)
                        }
                    }
                }
                .focusSection()
            }
        }
        .navigationDestination(item: $route) { route in
            CargoTVOSTitleRouteView(route: route)
        }
    }

    private func card(_ item: CargoConnectionItem) -> some View {
        Button { open(item) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(item.title).font(.cargoCardTitle).lineLimit(2).multilineTextAlignment(.leading)
                if let year = item.year {
                    Text(String(year)).font(.cargoMetadata).foregroundStyle(.secondary)
                }
                if let note = item.note {
                    Text(note).font(.cargoMetadata).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: Self.cardHeight, maxHeight: Self.cardHeight, alignment: .topLeading)
        }
        .cargoFocusTileButtonStyle()
        .disabled(isOpening)
        .accessibilityLabel(item.line)
        .accessibilityHint("Opens the title page.")
    }

    /// Resolves the connected title to a Discover hit and opens its page. A title that is not a movie or a show stays closed.
    private func open(_ item: CargoConnectionItem) {
        isOpening = true
        Task {
            defer { isOpening = false }
            if let hit = try? await model.titleDetail(key: item.imdbID).searchHit {
                route = CargoTVOSTitleRoute(hit: hit)
            }
        }
    }
}

/// The Production Companies page. Select a company to open its Discover list.
struct CargoTVOSCompaniesPage: View {
    let companies: [CargoIMDbLiteCompany]
    let kind: CargoDiscoverKind

    @State private var route: CargoTVOSBrowseRoute?

    private static let columns = [GridItem(.adaptive(minimum: 460, maximum: 560), spacing: CargoTVOSTheme.itemSpacing)]

    var body: some View {
        CargoTVOSSubpageScaffold(page: .companies) {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: CargoTVOSTheme.itemSpacing) {
                ForEach(companies) { company in
                    Button {
                        route = CargoTVOSBrowseRoute(title: company.name, kind: kind, source: .company(company))
                    } label: {
                        Label(company.name, systemImage: CargoTitleSubpage.companies.symbol)
                            .font(.cargoCardTitle)
                            .lineLimit(2)
                            .padding(28)
                            .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
                    }
                    .cargoFocusTileButtonStyle()
                }
            }
            .focusSection()
        }
        .navigationDestination(item: $route) { route in
            CargoTVOSBrowseView(route: route)
        }
    }
}
