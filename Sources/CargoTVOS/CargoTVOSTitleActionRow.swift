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
/// of `CargoTitleMenu.pageRow`. The page supplies what the main button does (and any
/// extra button). `CargoTitleMenu.pageRow` names it. The Watchlist button shows only
/// for a title that is not in the Library. The More menu is the same list as the long-press menu, with the
/// page extras first.
struct CargoTVOSTitleActionRow<Primary: View, Extra: View>: View {
    @Environment(CargoTVOSClientModel.self) private var model

    let personal: CargoPersonalTitle?
    let state: CargoTitleState?
    /// Saves or removes the title. The argument is the new saved state. Nil when the page cannot
    /// run it (no TMDB ID). `CargoTitleMenu.pageRow` decides when the button and the menu item show.
    var watchlist: ((_ saved: Bool) -> Void)?
    /// The name of the main button when the page knows what plays ("Resume at 1:02:13").
    var playTitle: String?
    /// The main button while the page has no title state yet.
    let fallbackPrimary: CargoTitleMenuItem
    /// Nil hides Start Over.
    var startOver: (() -> Void)?
    /// The Library item that Trash moves, and what the page does once it is queued. Nil hides Trash.
    var trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)?
    /// Plays the trailer. Nil hides Watch Trailer.
    var trailer: (() -> Void)?
    /// The page draws the main button from the item `CargoTitleMenu.pageRow` names.
    let primary: (CargoTitleMenuItem) -> Primary
    let extra: Extra

    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: ((_ saved: Bool) -> Void)? = nil, playTitle: String? = nil,
        fallbackPrimary: CargoTitleMenuItem, startOver: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)? = nil,
        trailer: (() -> Void)? = nil,
        @ViewBuilder primary: @escaping (CargoTitleMenuItem) -> Primary, @ViewBuilder extra: () -> Extra
    ) {
        self.personal = personal
        self.state = state
        self.watchlist = watchlist
        self.playTitle = playTitle
        self.fallbackPrimary = fallbackPrimary
        self.startOver = startOver
        self.trash = trash
        self.trailer = trailer
        self.primary = primary
        self.extra = extra()
    }

    /// Open has no place on a title page. Watchlist is in the Watch Status menu when the page can run it.
    private var supported: Set<CargoTitleAction> {
        var supported: Set<CargoTitleAction> = [.play, .get, .dismiss, .watched, .notInterested, .keep, .extensionAction]
        if watchlist != nil { supported.insert(.watchlist) }
        if startOver != nil { supported.insert(.startOver) }
        if trash != nil { supported.insert(.trash) }
        if trailer != nil { supported.insert(.watchTrailer) }
        return supported
    }

    var body: some View {
        HStack(spacing: 28) {
            primary(row?.primary ?? fallbackPrimary)
            extra
            if let item = row?.watchlist, let watchlist {
                Button { watchlist(state?.savedInCargo != true) } label: {
                    Label(item.title, systemImage: item.symbolName)
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
                .accessibilityLabel(item.title)
            }
            if startOver != nil || trailer != nil || hasMenuItems {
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
        return CargoTitleMenu.pageRow(
            for: state, supported: supported, playTitle: playTitle,
            extensionActions: model.snapshot?.titleExtensionActions(for: state) ?? [],
            cleanup: model.snapshot?.libraryCleanup
        )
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
                case .watchTrailer:
                    if let trailer {
                        Button(entry.title, systemImage: entry.symbolName, action: trailer)
                    }
                case .watchlist:
                    if let watchlist {
                        Button(entry.title, systemImage: entry.symbolName) { watchlist(!state.savedInCargo) }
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
                case .extensionAction:
                    if let action = entry.extensionAction {
                        Button(entry.title, systemImage: entry.symbolName) {
                            model.presentExtensionAction(action, title: personal)
                        }
                    }
                default: EmptyView()
                }
            }
        } else {
            // No title state yet: the page still knows the title has progress or a trailer.
            if let startOver {
                let item = CargoTitleMenu.startOver
                Button(item.title, systemImage: item.symbolName, action: startOver)
            }
            if let trailer {
                let item = CargoTitleMenu.watchTrailer
                Button(item.title, systemImage: item.symbolName, action: trailer)
            }
        }
    }
}

extension CargoTVOSTitleActionRow where Extra == EmptyView {
    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: ((_ saved: Bool) -> Void)? = nil, playTitle: String? = nil,
        fallbackPrimary: CargoTitleMenuItem, startOver: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, onQueued: () -> Void)? = nil,
        trailer: (() -> Void)? = nil,
        @ViewBuilder primary: @escaping (CargoTitleMenuItem) -> Primary
    ) {
        self.init(
            personal: personal, state: state, watchlist: watchlist, playTitle: playTitle,
            fallbackPrimary: fallbackPrimary, startOver: startOver, trash: trash,
            trailer: trailer, primary: primary, extra: { EmptyView() }
        )
    }
}

/// The title artwork as a second entry point for the trailer (#265), like the iPhone artwork from #229.
/// With a trailer the artwork is a focusable button with a play badge, named Watch Trailer for VoiceOver.
/// Without one it is plain artwork that focus skips. Play or Get stays the primary action and keeps the
/// default focus.
struct CargoTVOSTrailerArtwork<Artwork: View>: View {
    /// Nil when the title has no playable trailer.
    let play: (() -> Void)?
    var busy = false
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        if let play {
            Button(action: play) {
                artwork()
                    .overlay {
                        if busy {
                            ProgressView()
                        } else {
                            Image(systemName: "play.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 72, height: 72)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                    }
                    .cargoFocusedArtwork()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(CargoTrailerPlay.item.title)
            .accessibilityHint("Plays the trailer")
        } else {
            artwork().accessibilityHidden(true)
        }
    }
}
