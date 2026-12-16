import AppKit
import CargoRemoteKit
import HouseKit

/// The service setup card of Mac Settings (cargo#206). It draws a `CargoServiceSetup`: a header with
/// the name and one status word, then numbered steps that unlock in order. A done step shrinks to
/// one line. A secret field is never filled again after a save: the step says "Saved" and offers
/// Replace. The page owns the credentials and the calls. It gives the card a count of done steps
/// and runs the action when the person presses a step button.
@MainActor
final class CargoServiceCardView: NSBox {
    struct Status {
        /// Steps done from the top, as the page knows them. A Get step also counts as done in the card
        /// after its button was pressed.
        var completed: Int
        var testFailed = false
        /// One line under the Test step, such as "Connected as mz00". Empty shows nothing.
        var resultLine = ""
        /// Disconnect shows while a credential is saved.
        var canRemove = false
        /// False in client mode: the resident owns the credential.
        var isEditable = true
        /// Saved values of the fields that are not secret, by field ID, such as a username. The card
        /// fills them in. It never fills a secret field.
        var fieldValues: [String: String] = [:]
    }

    @MainActor
    private final class StepRow {
        let step: CargoServiceStep
        let index: Int
        let icon = NSImageView()
        let title = SettingsForm.label("", font: .systemFont(ofSize: 12, weight: .semibold))
        let detail = SettingsForm.label("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wraps: true)
        let result = SettingsForm.label("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wraps: true)
        let fields: [(CargoServiceField, NSTextField)]
        let fieldStack = NSStackView()
        let action: NSButton
        let replace: NSButton
        let container = NSStackView()
        var isReplacing = false

        init(step: CargoServiceStep, index: Int, target: AnyObject, action selector: Selector, replace replaceSelector: Selector) {
            self.step = step
            self.index = index
            fields = step.fields.map { field in
                let control: NSTextField = field.isSecret ? NSSecureTextField() : NSTextField()
                control.controlSize = .small
                control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                control.placeholderString = field.label
                control.setAccessibilityLabel(field.label)
                control.widthAnchor.constraint(equalToConstant: 300).isActive = true
                return (field, control)
            }
            action = SettingsForm.button(step.actionTitle, target: target, action: selector)
            action.tag = index
            replace = SettingsForm.button("Replace", target: target, action: replaceSelector)
            replace.tag = index
            detail.preferredMaxLayoutWidth = 420
            result.preferredMaxLayoutWidth = 420
            title.stringValue = step.title
            detail.stringValue = step.detail
            fieldStack.orientation = .vertical
            fieldStack.alignment = .leading
            fieldStack.spacing = 6
            fields.forEach { fieldStack.addArrangedSubview($0.1) }
            let buttons = NSStackView(views: [action, replace])
            buttons.orientation = .horizontal
            buttons.spacing = 8
            container.orientation = .vertical
            container.alignment = .leading
            container.spacing = 4
            container.setViews([title, detail, fieldStack, result, buttons], in: .top)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        }
    }

    private let setup: CargoServiceSetup
    private let nameLabel: NSTextField
    private let badge = StatusBadgeView()
    private let removeButton = SettingsForm.button("Disconnect", target: nil, action: nil)
    private var rows: [StepRow] = []
    private var acknowledged: Set<String> = []
    private var last = Status(completed: 0)

    /// The person pressed a step button. `values` holds the field text by field ID.
    var onAction: ((CargoServiceStep, [String: String]) -> Void)?
    var onRemove: (() -> Void)?

    init(setup: CargoServiceSetup) {
        self.setup = setup
        nameLabel = SettingsForm.label(setup.name, font: .systemFont(ofSize: 13, weight: .semibold))
        super.init(frame: .zero)
        boxType = .custom
        cornerRadius = 8
        borderWidth = 1
        borderColor = .separatorColor
        fillColor = .controlBackgroundColor
        contentViewMargins = NSSize(width: 14, height: 12)

        removeButton.target = self
        removeButton.action = #selector(removePressed)
        let header = NSStackView(views: [nameLabel, badge, NSView(), removeButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        let blurb = SettingsForm.label(setup.blurb, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wraps: true)
        blurb.preferredMaxLayoutWidth = 460

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(blurb)
        header.widthAnchor.constraint(equalToConstant: 480).isActive = true

        for (index, step) in setup.steps.enumerated() {
            let row = StepRow(
                step: step,
                index: index,
                target: self,
                action: #selector(actionPressed(_:)),
                replace: #selector(replacePressed(_:))
            )
            rows.append(row)
            let line = NSStackView(views: [row.icon, row.container])
            line.orientation = .horizontal
            line.alignment = .top
            line.spacing = 10
            stack.addArrangedSubview(line)
        }
        contentView = stack
        update(last)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Draws the card for a state of the credential. It never touches a field the person is typing in.
    func update(_ status: Status) {
        last = status
        var done = status.completed
        while done < setup.steps.count, setup.steps[done].kind == .get || setup.steps[done].kind == .signIn,
              acknowledged.contains(setup.steps[done].id) {
            done += 1
        }
        let clamped = min(max(done, 0), setup.steps.count)
        for row in rows {
            for (field, control) in row.fields where !field.isSecret && control.currentEditor() == nil {
                control.stringValue = status.fieldValues[field.id] ?? ""
            }
        }
        badge.badge = setup.status(completed: clamped, testFailed: status.testFailed)
        removeButton.isHidden = !status.canRemove || !status.isEditable
        let tint = NSColor.controlAccentColor

        for row in rows {
            let state = setup.state(ofStep: row.index, completed: clamped)
            switch state {
            case .done:
                row.icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")
                row.icon.contentTintColor = .systemGreen
            case .current:
                row.icon.image = NSImage(systemSymbolName: "\(row.index + 1).circle", accessibilityDescription: "Next step")
                row.icon.contentTintColor = tint
            case .locked:
                row.icon.image = NSImage(systemSymbolName: "\(row.index + 1).circle", accessibilityDescription: "Locked")
                row.icon.contentTintColor = .tertiaryLabelColor
            }
            let isTest = row.step.kind == .test
            let hasFields = !row.fields.isEmpty
            if state != .done { row.isReplacing = false }
            let showsFields = hasFields && state == .current && status.isEditable || row.isReplacing
            row.title.stringValue = hasFields && state == .done && !row.isReplacing ? "\(row.step.title) \u{00B7} Saved" : row.step.title
            row.title.textColor = state == .locked ? .tertiaryLabelColor : .labelColor
            row.detail.isHidden = state == .done
            row.detail.textColor = state == .locked ? .tertiaryLabelColor : .secondaryLabelColor
            row.fieldStack.isHidden = !showsFields
            row.result.isHidden = !(isTest && state != .locked && !status.resultLine.isEmpty)
            row.result.stringValue = status.resultLine
            row.result.textColor = status.testFailed && state != .done ? .systemRed : .secondaryLabelColor
            // The button: the current step always has it. A done Test keeps it to run again.
            // A done step with fields offers Replace. A done Get step has no button.
            let showsAction = status.isEditable && (state == .current || row.isReplacing || (isTest && state == .done))
            row.action.isHidden = !showsAction
            row.replace.isHidden = !(status.isEditable && hasFields && state == .done && !row.isReplacing)
        }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let row = rows[sender.tag]
        var values: [String: String] = [:]
        for (field, control) in row.fields {
            values[field.id] = control.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if row.step.kind == .get || row.step.kind == .signIn { acknowledged.insert(row.step.id) }
        let sent = !row.fields.isEmpty
        onAction?(row.step, values)
        if sent {
            // A saved secret never stays in the field.
            row.fields.filter { $0.0.isSecret }.forEach { $0.1.stringValue = "" }
            row.isReplacing = false
        }
        update(last)
    }

    @objc private func replacePressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        rows[sender.tag].isReplacing = true
        update(last)
        window?.makeFirstResponder(rows[sender.tag].fields.first?.1)
    }

    @objc private func removePressed() {
        acknowledged.removeAll()
        onRemove?()
    }
}
