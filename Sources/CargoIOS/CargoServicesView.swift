import CargoRemoteKit
import SwiftUI

/// Settings > My Services: the services mz pays for, their monthly prices, and the advisor.
struct CargoServicesView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var config: CargoServicesConfig?
    @State private var selected: Set<Int> = []
    @State private var prices: [Int: String] = [:]
    @State private var report: CargoAdvisorReport?
    @State private var loadError: String?
    @State private var isLoadingReport = false

    var body: some View {
        Form {
            if let config {
                Section {
                    ForEach(config.options) { option in
                        HStack {
                            Toggle(option.name, isOn: binding(for: option))
                            if selected.contains(option.providerID) {
                                TextField("€ / month", text: priceBinding(for: option.providerID))
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                                    .onSubmit { save() }
                            }
                        }
                    }
                } header: {
                    Text("Streaming services in \(Locale.current.localizedString(forRegionCode: config.region) ?? config.region)")
                } footer: {
                    Text("Tick the services you pay for and enter the monthly price in euros. Cargo marks them on title pages and in the Watchlist.")
                }
            }
            Section("Advisor") {
                if let report {
                    ForEach(report.suggestions, id: \.self) { Text($0) }
                    ForEach(report.rows) { row in
                        LabeledContent(row.isMine ? "\(row.name) (yours)" : row.name) {
                            Text(detail(of: row, total: report.watchlistCount))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if isLoadingReport {
                    ProgressView()
                }
                Button("Check Watchlist Again") { Task { await loadReport() } }
            }
            if let loadError {
                Section { Text(loadError).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("My Services")
        .task {
            await loadConfig()
            await loadReport()
        }
        .onDisappear { save() }
    }

    private func detail(of row: CargoAdvisorServiceRow, total: Int) -> String {
        var text = "\(row.titleCount) of \(total)"
        if let cost = row.costPerTitle { text += ", \(CargoServiceAdvisor.euro(cost)) each" }
        return text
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

    private func priceBinding(for id: Int) -> Binding<String> {
        Binding(get: { prices[id] ?? "" }, set: { prices[id] = $0 })
    }

    private func loadConfig() async {
        do {
            let loaded = try await model.servicesConfig()
            config = loaded
            selected = Set(loaded.services.map(\.providerID))
            prices = Dictionary(uniqueKeysWithValues: loaded.services.compactMap { service in
                service.monthlyPrice.map { (service.providerID, $0.formatted(.number.precision(.fractionLength(0...2)))) }
            })
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadReport() async {
        isLoadingReport = true
        defer { isLoadingReport = false }
        report = try? await model.refreshAdvisor()
    }

    private func save() {
        guard let config else { return }
        let services = config.options.filter { selected.contains($0.providerID) }.map { option in
            let text = (prices[option.providerID] ?? "").replacingOccurrences(of: ",", with: ".")
            return CargoMyService(providerID: option.providerID, name: option.name, monthlyPrice: Double(text))
        }
        Task {
            do {
                _ = try await model.setServices(services)
                await loadReport()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}
