import CargoRemoteKit
import SwiftUI

/// The Connections section of the iPhone title page: the IMDb movie connections of a title
/// (Follows, Followed by, References, and so on), a few per category, with Show All. A tap on a
/// connected title hands its Discover hit to `onOpen`. It loads when the page opens and never blocks
/// the page. It shows nothing for a title without an IMDb ID, a failed read or a title without connections.
struct CargoTitleConnectionsSection: View {
    @Environment(CargoClientModel.self) private var model
    let imdbID: String?
    let onOpen: (CargoIMDbLiteSearchHit) -> Void

    @State private var connections: CargoTitleConnections?
    @State private var isLoading = false
    @State private var showAll = false
    @State private var openingID: String?

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let connections, !connections.isEmpty {
                content(connections)
            } else if isLoading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connections").font(.headline)
                    Label("Loading connections from IMDb", systemImage: "ellipsis")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if connections?.imdbID == imdbID, connections?.isEmpty == false { return }
            showAll = false
            isLoading = true
            defer { if !Task.isCancelled { isLoading = false } }
            if let loaded = try? await model.titleConnections(imdbID: imdbID), !Task.isCancelled {
                connections = loaded
            }
        }
    }

    private func content(_ connections: CargoTitleConnections) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("Connections").font(.headline)
            ForEach(connections.shownGroups(showAll: showAll)) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.name).font(.caption).foregroundStyle(.secondary)
                    ForEach(group.items) { item in
                        row(item)
                    }
                }
            }
            if connections.hasMore, !showAll {
                Button(connections.showAllTitle) { withAnimation { showAll = true } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Text("From IMDb").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func row(_ item: CargoConnectionItem) -> some View {
        Button {
            open(item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.line).font(.subheadline)
                if let note = item.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(openingID != nil)
        .accessibilityHint("Opens the title page.")
    }

    /// Resolves the connected title to a Discover hit and opens it. A title that is not a movie or a show stays closed.
    private func open(_ item: CargoConnectionItem) {
        openingID = item.imdbID
        Task {
            defer { openingID = nil }
            if let hit = try? await model.imdbLiteTitle(key: item.imdbID).searchHit { onOpen(hit) }
        }
    }
}
