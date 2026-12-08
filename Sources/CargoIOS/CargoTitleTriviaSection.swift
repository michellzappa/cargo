import CargoRemoteKit
import SwiftUI

/// The Trivia section of the iPhone title page: a few IMDb trivia items, Show All, and spoilers
/// hidden until the person taps them. It loads when the page opens and never blocks the page.
/// It shows nothing for a title without an IMDb ID, a failed read or a title without trivia.
struct CargoTitleTriviaSection: View {
    @Environment(CargoClientModel.self) private var model
    let imdbID: String?

    @State private var trivia: CargoTitleTrivia?
    @State private var isLoading = false
    @State private var showAll = false
    @State private var revealed: Set<String> = []

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let trivia, !trivia.items.isEmpty {
                content(trivia)
            } else if isLoading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Trivia").font(.headline)
                    Label("Loading trivia from IMDb", systemImage: "ellipsis")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if trivia?.imdbID == imdbID, trivia?.items.isEmpty == false { return }
            showAll = false
            revealed = []
            isLoading = true
            defer { if !Task.isCancelled { isLoading = false } }
            if let loaded = try? await model.titleTrivia(imdbID: imdbID), !Task.isCancelled {
                trivia = loaded
            }
        }
    }

    private func content(_ trivia: CargoTitleTrivia) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("Trivia").font(.headline)
            ForEach(trivia.shownItems(showAll: showAll)) { item in
                row(item)
            }
            if trivia.hasMore, !showAll {
                Button(trivia.showAllTitle) { withAnimation { showAll = true } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Text("From IMDb").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func row(_ item: CargoTriviaItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let caption = item.isSpoiler ? "Spoiler" : item.category {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            if item.isSpoiler, !revealed.contains(item.id) {
                Button {
                    withAnimation { _ = revealed.insert(item.id) }
                } label: {
                    Label("Tap to Show Spoiler", systemImage: "eye.slash")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("The trivia item reveals part of the story.")
            } else {
                Text(item.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let line = item.interestLine {
                    Text(line).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
