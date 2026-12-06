import Foundation

// The first-load rule of every poster view (#269): Library and Discover rows and grids on the Mac, the
// iPhone and the Apple TV. During the first load a view shows poster-shaped placeholders in the layout
// the posters take, so the grid or row does not jump when the titles arrive. A refresh keeps the loaded
// cards. A real empty state and a real error state stay distinct from loading. Each platform only renders
// the phase.

/// What a poster view shows.
public enum CargoPosterLoadPhase: Equatable, Sendable {
    /// The first load runs: `count` poster-shaped placeholders in the row or grid.
    case placeholders(count: Int)
    /// The cards. A refresh or the next page keeps them on screen.
    case content
    /// The load finished with no titles.
    case empty
    /// The load failed and no card is on screen.
    case failed(String)

    public var isPlaceholder: Bool {
        if case .placeholders = self { return true }
        return false
    }
}

public enum CargoPosterPlaceholders {
    /// Width over height of a placeholder: the shape of a poster.
    public static let posterAspect: Double = 2.0 / 3.0
    /// Placeholders in one row, enough to fill a screen width.
    public static let rowCount = 8
    /// Placeholders in a grid: two rows on the widest screen.
    public static let gridCount = 12
    /// The one name assistive technology reads for a set of placeholders.
    public static let accessibilityLabel = "Loading titles"

    /// The phase of a poster view.
    ///
    /// - Cards on screen always win, so a refresh never blanks a loaded view.
    /// - An error with no cards is the error state, unless a new try runs.
    /// - Before the first answer, or while a load runs with no cards, the view shows placeholders.
    /// - A finished load with no titles is the empty state.
    public static func phase(
        itemCount: Int, isLoading: Bool, hasLoaded: Bool, error: String? = nil, count: Int = gridCount
    ) -> CargoPosterLoadPhase {
        if itemCount > 0 { return .content }
        if let error, !error.isEmpty, !isLoading { return .failed(error) }
        if isLoading || !hasLoaded { return .placeholders(count: max(1, count)) }
        return .empty
    }
}
