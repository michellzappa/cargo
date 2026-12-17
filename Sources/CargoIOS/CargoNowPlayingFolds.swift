import CargoRemoteKit
import SwiftUI

/// One foldout of Now Playing.
enum CargoNowPlayingFold {
    case cast, trivia, connections
}

/// The foldout rows under the Now Playing controls: cast, trivia and connections of the title on the
/// screen. They start closed and one is open at a time. The open one scrolls in the room that is left,
/// so the controls stay where they are. Trivia and connections load after the sheet opens, and a row
/// with no items does not show. They are facts of the title, not of one episode.
struct CargoNowPlayingFolds: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoIMDbLiteTitle
    @Binding var openFold: CargoNowPlayingFold?

    @State private var trivia: CargoTitleTrivia?
    @State private var connections: CargoTitleConnections?
    @State private var openingID: String?
    @State private var spoilers = CargoSpoilerReveal()

    private static let connectionPreview = 5

    var body: some View {
        VStack(spacing: 0) {
            if let cast = CargoTitlePresentation(title: title).creditSections.first {
                fold(.cast, "Cast and Characters") {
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
                fold(.trivia, CargoTitleSubpage.trivia.title) { triviaRows(trivia) }
            }
            if let connections, connections.imdbID == title.imdbID, !connections.isEmpty {
                fold(.connections, CargoTitleSubpage.connections.title) { connectionRows(connections) }
            }
        }
        .tint(.primary)
        .modifier(CargoConnectionOpener(openingID: $openingID, titlePage: titlePage))
        .task(id: title.imdbID) {
            spoilers = CargoSpoilerReveal()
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

    private func fold(_ fold: CargoNowPlayingFold, _ name: String, @ViewBuilder content: () -> some View) -> some View {
        let isOpen = openFold == fold
        return VStack(spacing: 0) {
            Divider()
            Button {
                withAnimation(.snappy) { openFold = isOpen ? nil : fold }
            } label: {
                HStack {
                    Text(name).font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                ScrollView {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    /// Every item, one section per IMDb category, then the spoilers, hidden until the person asks.
    private func triviaRows(_ trivia: CargoTitleTrivia) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if trivia.items.contains(where: \.isSpoiler) {
                Button(spoilers.toggleTitle, systemImage: spoilers.toggleSymbol) {
                    withAnimation { spoilers.toggleAll() }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.vertical, 4)
            }
            ForEach(trivia.sections) { section in
                Text(section.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
                ForEach(section.items) { item in
                    CargoTriviaRow(item: item, spoilers: $spoilers)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                    Divider()
                }
            }
            if let source = CargoTitleSubpage.trivia.sourceLine {
                Text(source).font(.caption2).foregroundStyle(.tertiary).padding(.top, 8)
            }
        }
    }

    private func connectionRows(_ connections: CargoTitleConnections) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // One title can sit in two categories. It shows once here.
            ForEach(Self.first(Self.connectionPreview, of: connections)) { item in
                CargoConnectionRow(item: item, openingID: $openingID)
                Divider()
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
