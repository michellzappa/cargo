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

    /// The sidebar panel while it is hidden at launch.
    private static var hiddenPanel: UIView?
    private static var hiddenLayers: [CALayer] = []
    private static var frameObserver: CFRunLoopObserver?
    private static var didWatchLaunch = false
    /// The frames of the hidden sidebar at the last look, and how many looks in a row found them unchanged.
    private static var lastPanelFrames: [CGRect] = []
    private static var stillLooks = 0

    /// Hides the open sidebar before the first frame reaches the screen. A run loop observer looks just before
    /// each frame is committed, until the sidebar is found or `take()` ends. Call it before the sidebar exists.
    /// It acts once per launch.
    static func hideSidebarAtLaunch() {
        guard !didWatchLaunch else { return }
        didWatchLaunch = true
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_999
        ) { _, _ in
            MainActor.assumeIsolated {
                hideOpenSidebar()
                if hiddenPanel != nil { stopObserving() }
            }
        }
        frameObserver = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private static func stopObserving() {
        guard let frameObserver else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), frameObserver, .commonModes)
        self.frameObserver = nil
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    /// Hides the open sidebar while nothing has the focus: the list, and the layers SwiftUI draws for it
    /// between the page and the list (the dim over the page, the shadow, the glass and the panel).
    private static func hideOpenSidebar() {
        guard hiddenPanel == nil, let window = keyWindow,
              UIFocusSystem.focusSystem(for: window)?.focusedItem == nil,
              let panel = sidebarList(in: window)?.superview else { return }
        panel.isHidden = true
        hiddenPanel = panel
        hiddenLayers = []
        if let layers = panel.superview?.layer.sublayers, var index = layers.firstIndex(of: panel.layer) {
            while index > 0, !(layers[index - 1].delegate is UIView) {
                index -= 1
                layers[index].isHidden = true
                hiddenLayers.append(layers[index])
            }
        }
    }

    /// True when the hidden sidebar has closed and has stopped moving for three looks (60 ms): SwiftUI animates
    /// the close frame by frame, so a panel shown earlier shrinks on screen.
    private static func hiddenSidebarHasSettled(closed: Bool) -> Bool {
        guard let panel = hiddenPanel else { return true }
        let frames = ([panel.layer] + hiddenLayers).map { $0.convert($0.bounds, to: nil) }
        stillLooks = frames == lastPanelFrames ? stillLooks + 1 : 0
        lastPanelFrames = frames
        return closed && stillLooks >= 3
    }

    private static func showSidebar() {
        hiddenPanel?.isHidden = false
        hiddenPanel = nil
        hiddenLayers.forEach { $0.isHidden = false }
        hiddenLayers = []
        lastPanelFrames = []
        stillLooks = 0
    }

    /// Keeps the open sidebar off the screen at launch, and takes the focus back when the sidebar holds it at
    /// launch or on a return to the app. SwiftUI draws the sidebar open until the page has the focus, and tvOS
    /// gives the first focus to the sidebar. So while nothing has the focus, the sidebar panel is hidden and the
    /// page takes the focus. The panel shows again when it has closed, and always when the watch ends.
    /// The watch lasts three seconds: every 20 ms for the first second, then every 100 ms.
    static func take() async {
        defer {
            stopObserving()
            showSidebar()
        }
        for step in 0..<100 {
            if step > 0 { try? await Task.sleep(for: .milliseconds(step < 50 ? 20 : 100)) }
            guard !Task.isCancelled else { return }
            guard let window = keyWindow else { continue }
            let list = sidebarList(in: window)
            guard let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem else {
                if step < 50 {
                    hideOpenSidebar()
                    if hiddenPanel != nil { focusPage() }
                } else if hiddenPanel != nil {
                    // The page has nothing to focus: give the sidebar back, so the focus can go there.
                    showSidebar()
                    window.setNeedsFocusUpdate()
                    window.updateFocusIfNeeded()
                }
                continue
            }
            // An open sidebar is a list on the left edge. SwiftUI has no call to close it.
            guard let row = focused as? UICollectionViewCell,
                  row.convert(row.bounds, to: nil).maxX < window.bounds.width / 3 else {
                // The page holds the focus. Show the panel once it has closed.
                if hiddenSidebarHasSettled(closed: list == nil) { showSidebar() }
                // The sidebar may still take the focus in the first second, so keep looking.
                if step < 50 || hiddenPanel != nil { continue }
                return
            }
            focusPage()
        }
    }

    /// The region that had the focus last takes it, else the top region.
    private static func focusPage() {
        let used = regions.values.filter { $0.focusedAt != nil }
            .max { ($0.focusedAt ?? .distantPast) < ($1.focusedAt ?? .distantPast) }
        (used ?? regions.values.min { $0.top < $1.top })?.focus()
    }

    /// The sidebar list: a collection view on the left third of the window, as tall as half the window or more.
    private static func sidebarList(in window: UIWindow) -> UIView? {
        var queue: [UIView] = [window]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if view is UICollectionView {
                let frame = view.convert(view.bounds, to: nil)
                if frame.maxX < window.bounds.width / 3, frame.height > window.bounds.height / 2 { return view }
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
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
