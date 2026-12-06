import CargoRemoteKit
import SwiftUI

/// The Trivia row of an Apple TV title page: focusable cards in a horizontal row. A card shows a
/// few lines and opens the full text. A spoiler card hides its text until the person selects it.
/// Show All adds the rest of the items to the row. The row loads when the page opens and shows
/// nothing for a title without an IMDb ID, a failed read or a title without trivia.
struct CargoTVOSTriviaRow: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let imdbID: String?

    @State private var trivia: CargoTitleTrivia?
    @State private var showAll = false
    @State private var opened: CargoTriviaItem?

    private static let cardWidth: CGFloat = 620
    private static let cardHeight: CGFloat = 300

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    var body: some View {
        Group {
            if let trivia, !trivia.items.isEmpty {
                row(trivia)
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if trivia?.imdbID == imdbID, trivia?.items.isEmpty == false { return }
            showAll = false
            if let loaded = try? await model.titleTrivia(imdbID: imdbID), !Task.isCancelled {
                trivia = loaded
            }
        }
        .sheet(item: $opened) { item in
            VStack(alignment: .leading, spacing: 28) {
                Text(item.isSpoiler ? "Spoiler" : item.category ?? "Trivia").font(.cargoSection)
                Text(item.text).font(.cargoBody)
                if let line = item.interestLine {
                    Text(line).font(.cargoMetadata).foregroundStyle(.secondary)
                }
                Text("From IMDb").font(.cargoMetadata).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(60)
        }
    }

    private func row(_ trivia: CargoTitleTrivia) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Trivia").font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    ForEach(trivia.shownItems(showAll: showAll)) { item in
                        card(item)
                    }
                    if trivia.hasMore, !showAll {
                        Button { showAll = true } label: {
                            Label(trivia.showAllTitle, systemImage: "ellipsis")
                                .font(.cargoCardTitle)
                                .frame(width: 320, height: Self.cardHeight)
                        }
                        .buttonStyle(.card)
                    }
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }

    private func card(_ item: CargoTriviaItem) -> some View {
        Button { opened = item } label: {
            VStack(alignment: .leading, spacing: 14) {
                if let caption = item.isSpoiler ? "Spoiler" : item.category {
                    Text(caption).font(.cargoMetadata).foregroundStyle(.secondary).lineLimit(1)
                }
                if item.isSpoiler {
                    Label("Select to Show Spoiler", systemImage: "eye.slash")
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
            .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .topLeading)
        }
        .buttonStyle(.card)
        .accessibilityLabel(item.isSpoiler ? "Spoiler. Select to show it." : item.text)
    }
}
