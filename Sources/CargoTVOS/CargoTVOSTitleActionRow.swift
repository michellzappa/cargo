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
/// page: the main button, the Watchlist button and one More menu, in the order
/// of `CargoTitleMenu.pageRow`. The page supplies the main button (and any extra
/// button). The Watchlist button shows only for a title that is not in the
/// Library. The More menu is the same list as the long-press menu, with the
/// page extras first.
struct CargoTVOSTitleActionRow<Primary: View, Extra: View>: View {
    @Environment(CargoTVOSClientModel.self) private var model

    let personal: CargoPersonalTitle?
    let state: CargoTitleState?
    /// Nil hides Watchlist in the menu, for example for a title from the imported list.
    var watchlist: (saved: Bool, toggle: () -> Void)?
    /// Nil hides Start Over.
    var startOver: (() -> Void)?
    /// The Library item that Trash moves, and what the page does once it is queued. Nil hides Trash.
    var trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)?
    let primary: Primary
    let extra: Extra

    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: (saved: Bool, toggle: () -> Void)? = nil, startOver: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)? = nil,
        @ViewBuilder primary: () -> Primary, @ViewBuilder extra: () -> Extra
    ) {
        self.personal = personal
        self.state = state
        self.watchlist = watchlist
        self.startOver = startOver
        self.trash = trash
        self.primary = primary()
        self.extra = extra()
    }

    /// Open, Play and Get have their own place on a title page. Watchlist is in the Watch Status menu
    /// when the page can run it.
    private var supported: Set<CargoTitleAction> {
        var supported: Set<CargoTitleAction> = [.dismiss, .watched, .notInterested, .keep]
        if watchlist != nil { supported.insert(.watchlist) }
        if startOver != nil { supported.insert(.startOver) }
        if trash != nil { supported.insert(.trash) }
        return supported
    }

    var body: some View {
        HStack(spacing: 28) {
            primary
            extra
            if let item = row?.watchlist, let watchlist {
                Button(action: watchlist.toggle) {
                    Label(item.title, systemImage: item.symbolName)
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
                .accessibilityLabel(item.title)
            }
            if startOver != nil || hasMenuItems {
                Menu {
                    moreItems
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .accessibilityLabel("More Title Actions")
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
            }
        }
        .focusSection()
    }

    private var row: CargoTitlePageRow? {
        guard let state, personal != nil else { return nil }
        return CargoTitleMenu.pageRow(for: state, supported: supported, cleanup: model.snapshot?.libraryCleanup)
    }

    private var sections: [CargoTitleMenuSection] { row?.more ?? [] }

    private var hasMenuItems: Bool { !sections.isEmpty }

    @ViewBuilder
    private var moreItems: some View {
        if let personal, let state, hasMenuItems {
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .startOver:
                    if let startOver {
                        Button(entry.title, systemImage: entry.symbolName, action: startOver)
                    }
                case .watchlist:
                    if let watchlist {
                        Button(entry.title, systemImage: entry.symbolName, action: watchlist.toggle)
                    }
                case .dismiss:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setDismissed(personal) }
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
                case .trash:
                    if let trash {
                        CargoTVOSTrashButton(item: trash.item, entry: entry, onQueued: trash.onQueued)
                    }
                default: EmptyView()
                }
            }
        } else if let startOver {
            // No title state yet: the page still knows the title has progress.
            let item = CargoTitleMenu.startOver
            Button(item.title, systemImage: item.symbolName, action: startOver)
        }
    }
}

extension CargoTVOSTitleActionRow where Extra == EmptyView {
    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: (saved: Bool, toggle: () -> Void)? = nil, startOver: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)? = nil,
        @ViewBuilder primary: () -> Primary
    ) {
        self.init(
            personal: personal, state: state, watchlist: watchlist, startOver: startOver, trash: trash,
            primary: primary, extra: { EmptyView() }
        )
    }
}
