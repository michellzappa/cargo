import CargoRemoteKit
import SwiftUI

/// The action row of a title page, shared by the Library page and the Get
/// page: the main button, a Watchlist button and one More menu. The page
/// supplies the main button (and any extra button). The More menu comes from
/// `CargoTitleMenu`, the same list as the long-press menu.
struct CargoTVOSTitleActionRow<Primary: View, Extra: View>: View {
    @Environment(CargoTVOSClientModel.self) private var model

    let personal: CargoPersonalTitle?
    let state: CargoTitleState?
    /// Nil hides the button, for example for a title from the imported list.
    var watchlist: (saved: Bool, toggle: () -> Void)?
    /// Nil hides Start Over.
    var startOver: (() -> Void)?
    let primary: Primary
    let extra: Extra

    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: (saved: Bool, toggle: () -> Void)? = nil, startOver: (() -> Void)? = nil,
        @ViewBuilder primary: () -> Primary, @ViewBuilder extra: () -> Extra
    ) {
        self.personal = personal
        self.state = state
        self.watchlist = watchlist
        self.startOver = startOver
        self.primary = primary()
        self.extra = extra()
    }

    /// Open, Play, Get and Watchlist have their own place on a title page.
    private static var supported: Set<CargoTitleAction> { [.watched, .notInterested, .keep] }

    var body: some View {
        HStack(spacing: 28) {
            primary
            extra
            if let watchlist, state?.isWatched != true {
                Button(action: watchlist.toggle) {
                    Label(watchlist.saved ? "Remove from Watchlist" : "Add to Watchlist",
                          systemImage: watchlist.saved ? "checkmark" : "plus")
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
            }
            if startOver != nil || hasMenuItems {
                Menu {
                    moreItems
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
            }
        }
        .focusSection()
    }

    private var menuItems: [CargoTitleMenuItem] {
        guard let state, personal != nil else { return [] }
        return CargoTitleMenu.items(for: state, supported: Self.supported)
    }

    private var hasMenuItems: Bool { !menuItems.isEmpty }

    @ViewBuilder
    private var moreItems: some View {
        if let startOver {
            Button("Start Over", systemImage: "arrow.counterclockwise", action: startOver)
        }
        if let personal, let state {
            ForEach(menuItems) { entry in
                switch entry.action {
                case .watched:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setWatched(personal, watched: !state.isWatched) }
                    }
                case .notInterested:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setNotInterested(personal, !state.isNotInterested) }
                    }
                case .keep:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setKeepForever(personal, !state.isKept) }
                    }
                default: EmptyView()
                }
            }
        }
    }
}

extension CargoTVOSTitleActionRow where Extra == EmptyView {
    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: (saved: Bool, toggle: () -> Void)? = nil, startOver: (() -> Void)? = nil,
        @ViewBuilder primary: () -> Primary
    ) {
        self.init(
            personal: personal, state: state, watchlist: watchlist, startOver: startOver,
            primary: primary, extra: { EmptyView() }
        )
    }
}
