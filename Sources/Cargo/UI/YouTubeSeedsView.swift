import AppKit
import CargoRemoteKit
import HouseKit

/// Settings > Accounts and sources > YouTube Discover: the seeds that mz injects into the mix. Add, edit and remove.
/// The list comes from the resident (own or paired). A removal goes through `CargoUndoQueue`.
@MainActor
final class YouTubeSeedsView: NSStackView, NSTextFieldDelegate {
    private let coordinator: CargoCoordinator
    private let onStatus: (String) -> Void
    private let listStack = NSStackView()
    private let costLabel = SettingsForm.caption("")
    private let field = SettingsForm.textField(placeholder: "A topic, a @channel or a playlist link", width: 300)
    private lazy var boostBox: NSButton = {
        let box = NSButton(checkboxWithTitle: "Boost", target: nil, action: nil)
        box.controlSize = .small
        return box
    }()
    private lazy var addButton = SettingsForm.button("Add", target: self, action: #selector(add))
    private var current: CargoYouTubeSeedList?

    init(coordinator: CargoCoordinator, onStatus: @escaping (String) -> Void) {
        self.coordinator = coordinator
        self.onStatus = onStatus
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        field.delegate = self
        addArrangedSubview(listStack)
        addArrangedSubview(NSStackView(views: [field, boostBox, addButton]))
        addArrangedSubview(costLabel)
        NotificationCenter.default.addObserver(
            self, selector: #selector(render), name: CargoCoordinator.didChange, object: coordinator
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Reads the seeds from the resident.
    func reload() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.current = try await self.coordinator.loadYouTubeSeeds(CargoYouTubeSeedRequest(action: .list))
            } catch {
                self.current = nil
                self.costLabel.stringValue = error.localizedDescription
            }
            self.render()
        }
    }

    @objc private func render() {
        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let seeds = (current?.seeds ?? []).filter { !coordinator.undoQueue.hides(.discoverSeed($0.id)) }
        if seeds.isEmpty {
            listStack.addArrangedSubview(SettingsForm.caption("No seeds yet"))
        }
        for seed in seeds {
            let name = SettingsForm.label(seed.title)
            let detail = SettingsForm.caption(seed.summary)
            let edit = SettingsForm.button("Edit…", target: self, action: #selector(edit(_:)))
            edit.identifier = NSUserInterfaceItemIdentifier(seed.id)
            let remove = SettingsForm.button("Remove", target: self, action: #selector(remove(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(seed.id)
            listStack.addArrangedSubview(NSStackView(views: [name, detail, edit, remove]))
        }
        if let current { costLabel.stringValue = current.costLine }
    }

    @objc private func add() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let weight: CargoYouTubeSeedWeight = boostBox.state == .on ? .boost : .normal
        addButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.addButton.isEnabled = true }
            do {
                self.current = try await self.coordinator.loadYouTubeSeeds(
                    CargoYouTubeSeedRequest(action: .add, text: text, weight: weight)
                )
                self.field.stringValue = ""
                self.boostBox.state = .off
                self.onStatus("Seed added")
            } catch {
                self.onStatus(error.localizedDescription)
            }
            self.render()
        }
    }

    @objc private func remove(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let seed = current?.seeds.first(where: { $0.id == id }) else { return }
        let coordinator = coordinator
        coordinator.undoQueue.enqueue(.discoverSeed(id), message: "Removing seed \(seed.title)…") { [weak self] in
            do {
                self?.current = try await coordinator.loadYouTubeSeeds(CargoYouTubeSeedRequest(action: .remove, id: id))
            } catch {
                self?.onStatus(error.localizedDescription)
            }
            self?.render()
        }
        render()
    }

    @objc private func edit(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let seed = current?.seeds.first(where: { $0.id == id }) else { return }
        let weight = NSPopUpButton(frame: .zero, pullsDown: false)
        weight.addItems(withTitles: CargoYouTubeSeedWeight.allCases.map(\.title))
        weight.selectItem(at: CargoYouTubeSeedWeight.allCases.firstIndex(of: seed.weight) ?? 0)
        let noEnd = NSButton(checkboxWithTitle: "No end date", target: nil, action: nil)
        noEnd.state = seed.until == nil ? .on : .off
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.timeZone = CargoYouTubeQuota.timeZone
        picker.dateValue = seed.until ?? Date().addingTimeInterval(7 * 86_400)
        let stack = NSStackView(views: [weight, picker, noEnd])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 220, height: 80)
        let alert = NSAlert()
        alert.messageText = "Edit \(seed.title)"
        alert.informativeText = "Weight and last day. The last day counts until the end of that day, Pacific time."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let chosen = CargoYouTubeSeedWeight.allCases[max(0, weight.indexOfSelectedItem)]
        let clear = noEnd.state == .on
        let day = clear ? nil : CargoYouTubeSeedText.isoDay(picker.dateValue)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.current = try await self.coordinator.loadYouTubeSeeds(
                    CargoYouTubeSeedRequest(action: .edit, id: id, weight: chosen, until: day, clearUntil: clear)
                )
                self.onStatus("Seed saved")
            } catch {
                self.onStatus(error.localizedDescription)
            }
            self.render()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if (notification.userInfo?["NSTextMovement"] as? Int) == NSReturnTextMovement { add() }
    }
}
