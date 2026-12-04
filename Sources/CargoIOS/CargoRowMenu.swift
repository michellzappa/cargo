import SwiftUI
import UIKit
import CargoRemoteKit

func releaseDetails(_ release: CargoRemoteSearchResult) -> CargoTitleDetail {
    let info = release.releaseInfo
    let traits = [release.indexer, info?.resolution, info?.quality, info?.source, info?.codec]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    return CargoTitleDetail(
        id: "release-\(release.id)", title: release.title, subtitle: traits, posterURL: nil, rating: nil, overview: nil,
        metadataLine: "\(release.seeders) seeders · \(ByteCountFormatter.string(fromByteCount: release.size, countStyle: .file))",
        action: nil, subscribeSeries: nil,
        episodes: [], imdbLiteKey: release.imdbID
    )
}

struct CargoCopyAction: View {
    let title: String
    let value: String

    var body: some View {
        Button {
            UIPasteboard.general.string = value
        } label: {
            Label(title, systemImage: "document.on.document")
        }
        .disabled(value.isEmpty)
    }
}

struct CargoSeriesSubscriptionMenuAction: View {
    @Environment(CargoClientModel.self) private var model
    @State private var changing = false
    let action: CargoTitleDetailAction?
    let item: CargoTitleMenuItem

    var body: some View {
        if case .subscribeSeries(let imdbID, let tmdbID, let title, let year)? = action {
            Button(item.title, systemImage: item.symbolName) {
                changing = true
                Task {
                    await model.toggleSeriesSubscription(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
                    changing = false
                }
            }
            .disabled(changing || !model.isConnected)
            .accessibilityHint("Changes whether Cargo follows new episodes")
        }
    }
}

struct CargoRowConfirmation {
    let title: String
    let detail: String
    let button: String
    var destructive = true
    let action: () -> Void
}

extension View {
    func cargoConfirm(_ pending: Binding<CargoRowConfirmation?>) -> some View {
        confirmationDialog(
            pending.wrappedValue?.title ?? "Confirm action",
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: pending.wrappedValue
        ) { request in
            Button(request.button, role: request.destructive ? .destructive : nil, action: request.action)
        } message: { request in
            Text(request.detail)
        }
    }
}

enum CargoListSort: String, CaseIterable, Identifiable {
    case newest, oldest, title

    var id: Self { self }

    var label: String {
        switch self {
        case .newest: "Newest First"
        case .oldest: "Oldest First"
        case .title: "Title A–Z"
        }
    }

    func ordered<Item>(_ items: [Item], date: (Item) -> Date?, title: (Item) -> String) -> [Item] {
        items.sorted { first, second in
            if self != .title, date(first) != date(second) {
                switch (date(first), date(second)) {
                case (let first?, let second?): return self == .newest ? first > second : first < second
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): break
                }
            }
            return title(first).localizedStandardCompare(title(second)) == .orderedAscending
        }
    }
}

struct CargoSortMenu: View {
    @Binding var selection: CargoListSort

    var body: some View {
        Menu {
            Picker("Sort by", selection: $selection) {
                ForEach(CargoListSort.allCases) { sort in Text(sort.label).tag(sort) }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort by")
        .accessibilityValue(selection.label)
        .sensoryFeedback(.selection, trigger: selection)
    }
}
