import CargoRemoteKit
import SwiftUI

/// The Connections rows of an Apple TV title page: the IMDb movie connections of a title, one row
/// of focusable cards per category (Follows, Followed by, References, and so on). Select a card to
/// open the connected title. Show All adds the rest of the items to each row. The rows load when
/// the page opens and show nothing for a title without an IMDb ID, a failed read or a title without connections.
struct CargoTVOSConnectionsRow: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let imdbID: String?

    @State private var connections: CargoTitleConnections?
    @State private var showAll = false
    @State private var route: CargoTVOSTitleRoute?
    @State private var isOpening = false

    private static let cardWidth: CGFloat = 460
    private static let cardHeight: CGFloat = 200

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    var body: some View {
        Group {
            if let connections, !connections.isEmpty {
                rows(connections)
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if connections?.imdbID == imdbID, connections?.isEmpty == false { return }
            showAll = false
            if let loaded = try? await model.titleConnections(imdbID: imdbID), !Task.isCancelled {
                connections = loaded
            }
        }
        .navigationDestination(item: $route) { route in
            CargoTVOSTitleRouteView(route: route)
        }
    }

    private func rows(_ connections: CargoTitleConnections) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Connections").font(.cargoSection)
            ForEach(connections.shownGroups(showAll: showAll)) { group in
                VStack(alignment: .leading, spacing: 16) {
                    Text(group.name).font(.cargoMetadata).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                            ForEach(group.items) { item in
                                card(item)
                            }
                        }
                    }
                    .scrollClipDisabled()
                    .scrollIndicators(.hidden)
                }
                .focusSection()
            }
            if connections.hasMore, !showAll {
                Button { showAll = true } label: {
                    Label(connections.showAllTitle, systemImage: "ellipsis").font(.cargoCardTitle)
                }
                .buttonStyle(.card)
            }
        }
        .focusSection()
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
            .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .topLeading)
        }
        .buttonStyle(.card)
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
