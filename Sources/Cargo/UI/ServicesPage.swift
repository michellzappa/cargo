import AppKit
import CargoRemoteKit
import HouseKit

/// Settings > Services: the streaming services mz pays for, their prices, and the advisor.
final class ServicesPage: CargoPage, NSTextFieldDelegate {
    private let servicesStack = ServicesPage.verticalStack()
    private let advisorStack = ServicesPage.verticalStack()
    private var config: CargoServicesConfig?
    private var controls: [(providerID: Int, name: String, check: NSButton, price: NSTextField)] = []

    private static func verticalStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    override func build() {
        section("My Services")
        row(nil, servicesStack)
        note("Tick the services you pay for and enter the monthly price in euros. Cargo marks them on title pages and in the Watchlist.")
        section("Advisor")
        row(nil, advisorStack)
        row(nil, SettingsForm.button("Check Watchlist Again", target: self, action: #selector(loadAdvisorAction)))
        row(nil, statusLabel)
        setPlaceholder(servicesStack, "Loading services…")
        setPlaceholder(advisorStack, "Loading advisor…")
        Task { await loadServices() }
        Task { await loadAdvisor() }
    }

    private func setPlaceholder(_ stack: NSStackView, _ text: String) {
        replace(stack, with: [SettingsForm.caption(text)])
    }

    private func replace(_ stack: NSStackView, with views: [NSView]) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        views.forEach(stack.addArrangedSubview)
    }

    private func loadServices() async {
        do {
            let config = try await coordinator.servicesConfig()
            self.config = config
            let mine = Dictionary(config.services.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
            controls = []
            var rows: [NSView] = []
            let region = Locale.current.localizedString(forRegionCode: config.region) ?? config.region
            rows.append(SettingsForm.caption("Streaming services in \(region)"))
            for option in config.options {
                let check = NSButton(checkboxWithTitle: option.name, target: self, action: #selector(serviceChanged))
                check.controlSize = .small
                check.state = mine[option.providerID] != nil ? .on : .off
                let price = SettingsForm.textField(placeholder: "€ / month", width: 90)
                if let value = mine[option.providerID]?.monthlyPrice { price.stringValue = Self.priceText(value) }
                price.delegate = self
                let line = NSStackView(views: [check, price])
                line.orientation = .horizontal
                line.alignment = .centerY
                line.spacing = 8
                check.widthAnchor.constraint(equalToConstant: 200).isActive = true
                rows.append(line)
                controls.append((option.providerID, option.name, check, price))
            }
            if config.options.isEmpty {
                rows.append(SettingsForm.caption("No services found. Add a TMDB API key in Library settings."))
            }
            replace(servicesStack, with: rows)
        } catch {
            replace(servicesStack, with: [SettingsForm.caption("Services are not available: \(error.localizedDescription)")])
        }
    }

    private func loadAdvisor() async {
        do {
            let report = try await coordinator.refreshAdvisor()
            var views: [NSView] = report.suggestions.map { SettingsForm.label($0, wraps: true) }
            for row in report.rows {
                var text = "\(row.name)\(row.isMine ? " (yours)" : ""): \(row.titleCount) of \(report.watchlistCount) titles"
                if let cost = row.costPerTitle { text += ", \(CargoServiceAdvisor.euro(cost)) per title" }
                views.append(SettingsForm.caption(text))
            }
            replace(advisorStack, with: views)
        } catch {
            replace(advisorStack, with: [SettingsForm.caption("The advisor is not available: \(error.localizedDescription)")])
        }
    }

    @objc private func loadAdvisorAction() {
        setPlaceholder(advisorStack, "Checking the Watchlist…")
        Task { await loadAdvisor() }
    }

    @objc private func serviceChanged() { saveServices() }

    func controlTextDidEndEditing(_ notification: Notification) { saveServices() }

    private func saveServices() {
        let services = controls.filter { $0.check.state == .on }.map { control -> CargoMyService in
            let text = control.price.stringValue.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "€", with: "").replacingOccurrences(of: ",", with: ".")
            return CargoMyService(providerID: control.providerID, name: control.name, monthlyPrice: Double(text))
        }
        Task {
            do {
                _ = try await coordinator.setServices(services)
                statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
                await loadAdvisor()
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
    }

    private static func priceText(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }
}
