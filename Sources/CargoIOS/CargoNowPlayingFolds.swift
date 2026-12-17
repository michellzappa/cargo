import CargoRemoteKit
import SwiftUI

/// The foldout rows under the Now Playing controls: cast, trivia and connections of the title on the
/// screen. They start closed. Trivia and connections load after the sheet opens, and a row with no
/// items does not show. Trivia and connections are facts of the title, not of one episode.
struct CargoNowPlayingFolds: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoIMDbLiteTitle

    @State private var trivia: CargoTitleTrivia?
    @State private var connections: CargoTitleConnections?
    @State private var openingID: String?

    private static let triviaPreview = 3
    private static let connectionPreview = 5

    var body: some View {
        VStack(spacing: 0) {
            if let cast = CargoTitlePresentation(title: title).creditSections.first {
                fold("Cast and Characters") {
                    CargoPersonStrip(
                        title: cast.title,
                        members: cast.members,
                        seeAllTitle: title.title,
                        allSections: CargoTitlePresentation(title: title).creditSections,
                        showsTitle: false
                    )
                }
            }
            if let trivia, trivia.imdbID == title.imdbID, !trivia.items.isEmpty {
                fold(CargoTitleSubpage.trivia.title) { triviaRows(trivia) }
            }
            if let connections, connections.imdbID == title.imdbID, !connections.isEmpty {
                fold(CargoTitleSubpage.connections.title) { connectionRows(connections) }
            }
        }
        .modifier(CargoConnectionOpener(openingID: $openingID, titlePage: titlePage))
        .task(id: title.imdbID) {
            guard let imdbID = title.imdbID, model.isConnected else { return }
            trivia = try? await model.titleTrivia(imdbID: imdbID)
        }
        .task(id: title.imdbID) {
            guard let imdbID = title.imdbID, model.isConnected else { return }
            connections = try? await model.titleConnections(imdbID: imdbID)
        }
    }

    private func titlePage(for hit: CargoIMDbLiteSearchHit) -> some View {
        CargoTitleDetailView(detail: model.titleDetail(for: hit), embedsNavigationStack: false) { action in
            if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
            }
        }
        .toolbar(.visible, for: .navigationBar)
    }

    private func fold(_ name: String, @ViewBuilder content: @escaping () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            DisclosureGroup {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            } label: {
                Text(name)
                    .font(.subheadline.weight(.semibold))
            }
            .tint(.primary)
            .padding(.vertical, 12)
        }
    }

    /// The first items with no spoiler. See All opens the Trivia page, which hides each spoiler until a tap.
    @ViewBuilder
    private func triviaRows(_ trivia: CargoTitleTrivia) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(trivia.items.filter { !$0.isSpoiler }.prefix(Self.triviaPreview))) { item in
                Text(item.text)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            seeAll {
                CargoTitleTriviaPage(trivia: trivia)
            }
        }
    }

    private func connectionRows(_ connections: CargoTitleConnections) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // One title can sit in two categories. It shows once here.
            ForEach(Self.first(Self.connectionPreview, of: connections)) { item in
                CargoConnectionRow(item: item, openingID: $openingID)
            }
            seeAll {
                CargoTitleConnectionsPage(connections: connections, titlePage: titlePage)
            }
        }
    }

    private func seeAll(@ViewBuilder _ page: @escaping () -> some View) -> some View {
        NavigationLink("See All") {
            page().toolbar(.visible, for: .navigationBar)
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private static func first(_ count: Int, of connections: CargoTitleConnections) -> [CargoConnectionItem] {
        var seen = Set<String>()
        let items = connections.groups.flatMap(\.items).filter { seen.insert($0.imdbID).inserted }
        return Array(items.prefix(count))
    }
}
