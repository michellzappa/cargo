import CargoRemoteKit
import SwiftUI

/// Renders the sections of `CargoTitleMenu` on Apple TV: a divider between groups and a Menu for
/// Watch Status. A page supplies the button for each item it runs.
struct CargoTVOSMenuSections<Row: View>: View {
    let sections: [CargoTitleMenuSection]
    @ViewBuilder let row: (CargoTitleMenuItem) -> Row

    var body: some View {
        ForEach(sections) { section in
            Section {
                if let name = section.title, let symbol = section.symbolName {
                    Menu(name, systemImage: symbol) {
                        ForEach(section.items) { row($0) }
                    }
                } else {
                    ForEach(section.items) { row($0) }
                }
            }
        }
    }
}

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

    /// Open, Play and Get have their own place on a title page. Watchlist is in the menu when the page
    /// can run it, next to its own button.
    private var supported: Set<CargoTitleAction> {
        var supported: Set<CargoTitleAction> = [.watched, .notInterested, .keep]
        if watchlist != nil { supported.insert(.watchlist) }
        return supported
    }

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

    private var sections: [CargoTitleMenuSection] {
        guard let state, personal != nil else { return [] }
        return CargoTitleMenu.sections(for: state, supported: supported)
    }

    private var hasMenuItems: Bool { !sections.isEmpty }

    @ViewBuilder
    private var moreItems: some View {
        if let startOver {
            Section {
                Button("Start Over", systemImage: "arrow.counterclockwise", action: startOver)
            }
        }
        if let personal, let state {
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .watchlist:
                    if let watchlist {
                        Button(entry.title, systemImage: entry.symbolName, action: watchlist.toggle)
                    }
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
