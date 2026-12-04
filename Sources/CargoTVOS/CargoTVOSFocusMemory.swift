import SwiftUI

/// Focus memory for a region (a shelf, or a screen with a poster grid).
///
/// The region remembers the last item that had focus. When focus enters the
/// region again, it goes to that item, also after Back from a title page. The
/// first time, it goes to `firstID`. Items opt in with `cargoFocusItem(_:)`.
/// One modifier serves every screen, so no screen keeps its own copy.
private struct CargoTVOSFocusBindingKey: EnvironmentKey {
    nonisolated(unsafe) static var defaultValue: FocusState<String?>.Binding?
}

extension EnvironmentValues {
    fileprivate var cargoFocusBinding: FocusState<String?>.Binding? {
        get { self[CargoTVOSFocusBindingKey.self] }
        set { self[CargoTVOSFocusBindingKey.self] = newValue }
    }
}

private struct CargoTVOSFocusMemory: ViewModifier {
    let firstID: String?
    @FocusState private var focused: String?
    @State private var last: String?

    func body(content: Content) -> some View {
        content
            .environment(\.cargoFocusBinding, $focused)
            .onChange(of: focused) { _, id in
                if let id { last = id }
            }
            .defaultFocus($focused, last ?? firstID, priority: .userInitiated)
    }
}

private struct CargoTVOSFocusItem: ViewModifier {
    @Environment(\.cargoFocusBinding) private var binding
    let id: String

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding, equals: id)
        } else {
            content
        }
    }
}

extension View {
    /// Makes this view a focus memory region. `firstID` gets the focus when
    /// nothing was focused here yet.
    func cargoFocusMemory(firstID: String?) -> some View {
        modifier(CargoTVOSFocusMemory(firstID: firstID))
    }

    /// Marks a focusable item of a focus memory region.
    func cargoFocusItem(_ id: String) -> some View {
        modifier(CargoTVOSFocusItem(id: id))
    }
}
