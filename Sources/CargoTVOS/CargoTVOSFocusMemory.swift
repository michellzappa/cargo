import SwiftUI
import UIKit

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
    @State private var region = CargoTVOSFocusRegion()

    func body(content: Content) -> some View {
        content
            .environment(\.cargoFocusBinding, $focused)
            .onChange(of: focused) { _, id in
                if let id {
                    last = id
                    region.focusedAt = Date()
                }
            }
            .defaultFocus($focused, last ?? firstID, priority: .userInitiated)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { region.top = $0 }
            .onChange(of: firstID) { register() }
            .onAppear { register() }
            .onDisappear { CargoTVOSPageFocus.remove(region) }
    }

    private func register() {
        region.focus = { focused = last ?? firstID }
        CargoTVOSPageFocus.add(region)
    }
}

/// One focus memory region on screen.
@MainActor
private final class CargoTVOSFocusRegion {
    var top = CGFloat.greatestFiniteMagnitude
    var focusedAt: Date?
    var focus: () -> Void = {}
}

/// Gives the focus back to the page when the sidebar holds it at launch or on a return to the app.
/// The region that had the focus last takes it, else the top region.
@MainActor
enum CargoTVOSPageFocus {
    private static var regions: [ObjectIdentifier: CargoTVOSFocusRegion] = [:]

    fileprivate static func add(_ region: CargoTVOSFocusRegion) {
        regions[ObjectIdentifier(region)] = region
    }

    fileprivate static func remove(_ region: CargoTVOSFocusRegion) {
        regions[ObjectIdentifier(region)] = nil
    }

    /// Watches for three seconds, because the sidebar takes the focus a moment after the launch. It looks every
    /// 20 ms for the first second, so the sidebar shows for as short a time as the system allows, then every 100 ms.
    static func take() async {
        for step in 0..<100 {
            try? await Task.sleep(for: .milliseconds(step < 50 ? 20 : 100))
            guard !Task.isCancelled else { return }
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard let window = windows.first(where: \.isKeyWindow),
                  let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem else { continue }
            // SwiftUI draws the sidebar as a list on the left edge and has no call to close it.
            guard let row = focused as? UICollectionViewCell,
                  row.convert(row.bounds, to: nil).maxX < window.bounds.width / 3 else {
                // The page holds the focus. The sidebar may still take it in the first second, so keep looking.
                if step < 50 { continue }
                return
            }
            let used = regions.values.filter { $0.focusedAt != nil }
                .max { ($0.focusedAt ?? .distantPast) < ($1.focusedAt ?? .distantPast) }
            (used ?? regions.values.min { $0.top < $1.top })?.focus()
        }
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
