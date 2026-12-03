import SwiftUI

/// The toast look for iPhone and Apple TV. The Mac draws the same card in AppKit.
public struct CargoToastView: View {
    public enum Style: Sendable { case standard, tv }

    let toast: CargoToast
    let style: Style
    let showsAction: Bool
    let perform: (CargoToast) -> Void

    public init(toast: CargoToast, style: Style = .standard, showsAction: Bool = true, perform: @escaping (CargoToast) -> Void) {
        self.toast = toast
        self.style = style
        self.showsAction = showsAction
        self.perform = perform
    }

    private var tv: Bool { style == .tv }

    private var tint: Color {
        switch toast.tint {
        case .accent: .accentColor
        case .warning: .orange
        case .success: .green
        }
    }

    public var body: some View {
        HStack(spacing: tv ? 20 : 10) {
            if toast.showsProgress {
                ProgressView().accessibilityHidden(true)
            } else {
                Image(systemName: toast.symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.message)
                    .font(tv ? .callout.weight(.semibold) : .footnote.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                if let detail = toast.detail {
                    Text(detail)
                        .font(tv ? .caption : .caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if showsAction, let label = toast.actionLabel {
                Button(label) { perform(toast) }
                    #if !os(tvOS)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #endif
            }
        }
        .padding(.horizontal, tv ? 28 : 14)
        .padding(.vertical, tv ? 16 : 10)
        .foregroundStyle(.primary)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }
}

/// A small stack of toasts. Connection first, then undo, then errors.
public struct CargoToastStackView: View {
    let toasts: [CargoToast]
    let style: CargoToastView.Style
    let showsActions: Bool
    let perform: (CargoToast) -> Void

    public init(
        toasts: [CargoToast?],
        style: CargoToastView.Style = .standard,
        showsActions: Bool = true,
        perform: @escaping (CargoToast) -> Void
    ) {
        self.toasts = CargoToast.ordered(toasts)
        self.style = style
        self.showsActions = showsActions
        self.perform = perform
    }

    public var body: some View {
        VStack(spacing: style == .tv ? 12 : 8) {
            ForEach(toasts) { toast in
                CargoToastView(toast: toast, style: style, showsAction: showsActions, perform: perform)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: toasts.map(\.id))
    }
}
