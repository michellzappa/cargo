import AppKit
import CargoRemoteKit
import HouseKit

/// Settings > My services: the streaming services mz has.
final class ServicesPage: CargoPage {
    private let servicesStack = NSStackView()
    private var controls: [(providerID: Int, name: String, check: NSButton)] = []

    override func build() {
        servicesStack.orientation = .vertical
        servicesStack.alignment = .leading
        servicesStack.spacing = 6
        section("My Services")
        row(nil, servicesStack)
        info("Tick the services you have. Cargo marks them on title pages and in the Watchlist.")
        row(nil, statusLabel)
        replace(with: [SettingsForm.caption("Loading services…")])
        Task { await loadServices() }
    }

    private func replace(with views: [NSView]) {
        for view in servicesStack.arrangedSubviews {
            servicesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        views.forEach(servicesStack.addArrangedSubview)
    }

    private func loadServices() async {
        do {
            let config = try await coordinator.servicesConfig()
            let mine = Set(config.services.map(\.providerID))
            controls = []
            var rows: [NSView] = []
            let region = Locale.current.localizedString(forRegionCode: config.region) ?? config.region
            rows.append(SettingsForm.caption("Streaming services in \(region)"))
            for option in config.options {
                let check = NSButton(checkboxWithTitle: option.name, target: self, action: #selector(serviceChanged))
                check.controlSize = .small
                check.state = mine.contains(option.providerID) ? .on : .off
                rows.append(check)
                controls.append((option.providerID, option.name, check))
            }
            if config.options.isEmpty {
                rows.append(SettingsForm.caption("No services found. Add a TMDB API key in Library settings."))
            }
            replace(with: rows)
        } catch {
            replace(with: [SettingsForm.caption("Services are not available: \(error.localizedDescription)")])
        }
    }

    @objc private func serviceChanged() {
        let services = controls.filter { $0.check.state == .on }.map {
            CargoMyService(providerID: $0.providerID, name: $0.name)
        }
        Task {
            do {
                _ = try await coordinator.setServices(services)
                statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
    }
}
