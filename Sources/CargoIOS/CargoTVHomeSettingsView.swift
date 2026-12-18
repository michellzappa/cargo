import CargoRemoteKit
import SwiftUI

/// Settings > Apple TV Home: resident-synced row visibility, row order, pinned Discover views and
/// custom shelf inclusion. Changes apply across every paired Apple TV.
struct CargoTVHomeSettingsView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var layout: CargoTVHomeLayout = .default
    @State private var saveError: String?

    private var savedViews: [CargoSavedDiscoverView] {
        model.snapshot?.savedDiscoverViews ?? []
    }

    private var shelves: [CargoShelf] {
        model.snapshot?.shelves ?? []
    }

    var body: some View {
        List {
            Section {
                ForEach(layout.normalizedOrder(shelves: shelves)) { row in
                    Toggle(isOn: rowBinding(row)) {
                        Label(row.title(shelves: shelves), systemImage: row.symbolName(shelves: shelves))
                    }
                    .disabled(!model.isConnected)
                }
                .onMove(perform: moveRows)
            } header: {
                Text("Home Rows")
            } footer: {
                Text("Turn on Movies, TV Shows, or custom shelves to give them their own rows on Apple TV Home. Tap Edit to reorder. Changes apply across every Apple TV.")
            }

            if !savedViews.isEmpty {
                Section {
                    ForEach(savedViews) { view in
                        Toggle(view.name, isOn: pinnedViewBinding(view))
                            .disabled(!model.isConnected)
                    }
                } header: {
                    Text("Pinned Discover Views")
                } footer: {
                    Text("Pinned views appear in the Pinned Discover Views section of Apple TV Home.")
                }
            }

            if !shelves.isEmpty {
                Section {
                    ForEach(shelves) { shelf in
                        Toggle(isOn: shelfHomeBinding(shelf)) {
                            Label(shelf.name, systemImage: shelf.displaySymbol)
                        }
                        .disabled(!model.isConnected)
                    }
                } header: {
                    Text("Include Shelf Titles in Combined Rows")
                } footer: {
                    Text("Off keeps a shelf's titles out of On Your Watchlist, Recently Added, and the iPhone All scope.")
                }
            }

            if let saveError {
                Section {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset Home Rows to Default") {
                    apply(.default)
                }
                .disabled(!model.isConnected || layout.isDefault(shelves: shelves))
            }
        }
        .navigationTitle("Apple TV Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
                    .disabled(!model.isConnected)
            }
        }
        .onAppear { layout = model.tvHomeLayout }
        .onChange(of: model.tvHomeLayout) { _, updated in
            layout = updated
        }
    }

    private func rowBinding(_ row: CargoTVHomeRow) -> Binding<Bool> {
        Binding(
            get: { layout.isShown(row) },
            set: { shown in
                var next = layout
                next.setShown(row, shown, shelves: shelves)
                apply(next)
            }
        )
    }

    private func moveRows(from offsets: IndexSet, to destination: Int) {
        var next = layout
        next.move(fromOffsets: offsets, toOffset: destination, shelves: shelves)
        apply(next)
    }

    private func apply(_ next: CargoTVHomeLayout) {
        let normalized = next.normalized()
        layout = normalized
        saveError = nil
        Task {
            await model.setTVHomeLayout(normalized)
            if let error = model.actionError { saveError = error }
        }
    }

    private func pinnedViewBinding(_ view: CargoSavedDiscoverView) -> Binding<Bool> {
        Binding(
            get: { view.pinnedOnHome },
            set: { pinned in
                var updated = view
                updated.pinnedOnHome = pinned
                saveError = nil
                Task {
                    do {
                        _ = try await model.discoverSavedViews(.init(action: .save, view: updated))
                        await model.refresh()
                    } catch {
                        saveError = error.localizedDescription
                    }
                }
            }
        )
    }

    private func shelfHomeBinding(_ shelf: CargoShelf) -> Binding<Bool> {
        Binding(
            get: { shelf.showsInHome },
            set: { showInHome in
                var updated = shelf
                updated.showInHome = showInHome
                saveError = nil
                Task {
                    await model.execute(.saveShelf(updated))
                }
            }
        )
    }
}
