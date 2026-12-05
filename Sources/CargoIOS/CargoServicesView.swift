import CargoRemoteKit
import SwiftUI

/// Settings > My Services: the streaming services mz has.
struct CargoServicesView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var config: CargoServicesConfig?
    @State private var selected: Set<Int> = []
    @State private var loadError: String?

    var body: some View {
        Form {
            if let config {
                Section {
                    ForEach(config.options) { option in
                        Toggle(option.name, isOn: binding(for: option))
                    }
                } header: {
                    Text("Streaming services in \(Locale.current.localizedString(forRegionCode: config.region) ?? config.region)")
                } footer: {
                    Text("Tick the services you have. Cargo marks them on title pages and in the Watchlist.")
                }
            }
            if let loadError {
                Section { Text(loadError).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("My Services")
        .task { await loadConfig() }
    }

    private func binding(for option: CargoDiscoverStreamer) -> Binding<Bool> {
        Binding(
            get: { selected.contains(option.providerID) },
            set: { isOn in
                if isOn { selected.insert(option.providerID) } else { selected.remove(option.providerID) }
                save()
            }
        )
    }

    private func loadConfig() async {
        do {
            let loaded = try await model.servicesConfig()
            config = loaded
            selected = Set(loaded.services.map(\.providerID))
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save() {
        guard let config else { return }
        let services = config.options.filter { selected.contains($0.providerID) }.map {
            CargoMyService(providerID: $0.providerID, name: $0.name)
        }
        Task {
            do {
                _ = try await model.setServices(services)
                _ = try? await model.refreshWatchlistServices()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}
