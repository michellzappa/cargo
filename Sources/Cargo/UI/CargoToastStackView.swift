import AppKit
import struct CargoRemoteKit.CargoToast

/// One toast card. It matches the SwiftUI card on iPhone and Apple TV.
private final class CargoToastCardView: NSVisualEffectView {
    private let toast: CargoToast
    private let onAction: (CargoToast) -> Void

    init(toast: CargoToast, onAction: @escaping (CargoToast) -> Void) {
        self.toast = toast
        self.onAction = onAction
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false

        let lead: NSView
        if toast.showsProgress {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.startAnimation(nil)
            lead = spinner
        } else {
            let image = NSImageView(image: NSImage(systemSymbolName: toast.symbol, accessibilityDescription: nil) ?? NSImage())
            image.contentTintColor = Self.tint(toast.tint)
            lead = image
        }

        let text = NSStackView(views: [Theme.label(toast.message, style: .body, wraps: true)])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        if let detail = toast.detail {
            text.addArrangedSubview(Theme.label(detail, style: .caption))
        }

        var views: [NSView] = [lead, text]
        if let label = toast.actionLabel {
            let button = NSButton(title: label, target: self, action: #selector(didTapAction))
            button.bezelStyle = .rounded
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(button)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        setAccessibilityElement(true)
        setAccessibilityLabel([toast.message, toast.detail].compactMap { $0 }.joined(separator: ". "))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func didTapAction() { onAction(toast) }

    private static func tint(_ tint: CargoToast.Tint) -> NSColor {
        switch tint {
        case .accent: Theme.accentColor
        case .warning: .systemOrange
        case .success: .systemGreen
        }
    }
}

/// The toast host for the main window. Connection first, then undo, then errors.
final class CargoToastStackView: NSStackView {
    var onAction: ((CargoToast) -> Void)?
    private var shown: [CargoToast] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .trailing
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ toasts: [CargoToast?]) {
        let ordered = CargoToast.ordered(toasts)
        guard ordered != shown else { return }
        shown = ordered
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        for toast in ordered {
            addArrangedSubview(CargoToastCardView(toast: toast) { [weak self] in self?.onAction?($0) })
        }
        isHidden = ordered.isEmpty
    }
}
