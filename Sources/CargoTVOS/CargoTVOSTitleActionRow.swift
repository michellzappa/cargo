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
/// page: the main button, the Watch Status button and one More menu, in the order
/// of `CargoTitleMenu.pageRow`. The page supplies what the main button does (and any
/// extra button). `CargoTitleMenu.pageRow` names it. The Watch Status button is a focusable
/// bookmark menu that holds every watch action. The More menu is the long-press menu without the
/// watch actions, with the page extras first. The artwork plays the trailer (`CargoTVOSTrailerArtwork`).
struct CargoTVOSTitleActionRow<Primary: View, Extra: View>: View {
    @Environment(CargoTVOSClientModel.self) private var model

    let personal: CargoPersonalTitle?
    let state: CargoTitleState?
    /// Saves or removes the title. The argument is the new saved state. Nil when the page cannot
    /// run it (no TMDB ID). `CargoTitleMenu.pageRow` decides when the button and the menu item show.
    var watchlist: ((_ saved: Bool) -> Void)?
    /// The name of the main button when the page knows what plays ("Resume at 1:02:13").
    var playTitle: String?
    /// The other screen that plays the title. The main button then names it.
    var playingOn: CargoRemotePlayerState?
    /// The main button while the page has no title state yet.
    let fallbackPrimary: CargoTitleMenuItem
    /// Nil hides Start Over.
    var startOver: (() -> Void)?
    /// Opens the release list narrowed to releases that beat the movie file. Nil hides Find Better Release.
    var findBetter: (() -> Void)?
    /// The Library item that Trash moves, and whether queueing it closes the page. Nil hides Trash.
    var trash: (item: CargoRemoteLibraryItem, dismissesPage: Bool)?
    /// The page draws the main button from the item `CargoTitleMenu.pageRow` names.
    let primary: (CargoTitleMenuItem) -> Primary
    let extra: Extra

    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: ((_ saved: Bool) -> Void)? = nil, playTitle: String? = nil,
        playingOn: CargoRemotePlayerState? = nil,
        fallbackPrimary: CargoTitleMenuItem, startOver: (() -> Void)? = nil, findBetter: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, dismissesPage: Bool)? = nil,
        @ViewBuilder primary: @escaping (CargoTitleMenuItem) -> Primary, @ViewBuilder extra: () -> Extra
    ) {
        self.findBetter = findBetter
        self.personal = personal
        self.state = state
        self.watchlist = watchlist
        self.playTitle = playTitle
        self.playingOn = playingOn
        self.fallbackPrimary = fallbackPrimary
        self.startOver = startOver
        self.trash = trash
        self.primary = primary
        self.extra = extra()
    }

    /// Open has no place on a title page. Watchlist is in the Watch Status menu when the page can run it.
    private var supported: Set<CargoTitleAction> {
        var supported: Set<CargoTitleAction> = [
            .play, .get, .follow, .dismiss, .watched, .notInterested, .logAnotherWatch, .keep, .extensionAction,
        ]
        if watchlist != nil { supported.insert(.watchlist) }
        if startOver != nil { supported.insert(.startOver) }
        if findBetter != nil { supported.insert(.findBetter) }
        if trash != nil { supported.insert(.trash) }
        return supported
    }

    var body: some View {
        HStack(spacing: 28) {
            primary(row?.primary ?? fallbackPrimary)
            extra
            if let watchStatus = row?.watchStatus {
                Menu {
                    // The button is the submenu: its items sit in the menu itself.
                    ForEach(watchStatus.items) { entry in menuButton(entry) }
                } label: {
                    Label(CargoTitleMenu.watchStatusTitle, systemImage: watchStatus.symbolName ?? "bookmark")
                }
                .accessibilityLabel(CargoTitleMenu.watchStatusTitle)
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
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
        return CargoTitleMenu.pageRow(
            for: state, supported: supported, playTitle: playTitle,
            extensionActions: model.snapshot?.titleExtensionActions(for: state) ?? [],
            cleanup: model.snapshot?.libraryCleanup,
            playingOn: playingOn
        )
    }

    private var sections: [CargoTitleMenuSection] { row?.more ?? [] }

    private var hasMenuItems: Bool { !sections.isEmpty }

    @ViewBuilder
    private var moreItems: some View {
        if hasMenuItems {
            CargoTVOSMenuSections(sections: sections) { entry in menuButton(entry) }
        } else if let startOver {
            // No title state yet: the page still knows the title has progress.
            let item = CargoTitleMenu.startOver
            Button(item.title, systemImage: item.symbolName, action: startOver)
        }
    }

    /// The button of one menu item, in the More menu and the Watch Status menu.
    @ViewBuilder
    private func menuButton(_ entry: CargoTitleMenuItem) -> some View {
        if let personal, let state {
            switch entry.action {
            case .startOver:
                if let startOver {
                    Button(entry.title, systemImage: entry.symbolName, action: startOver)
                }
            case .findBetter:
                if let findBetter {
                    Button(entry.title, systemImage: entry.symbolName, action: findBetter)
                }
            case .watchlist:
                if let watchlist {
                    Button(entry.title, systemImage: entry.symbolName) { watchlist(!state.savedInCargo) }
                }
            case .follow:
                Button(entry.title, systemImage: entry.symbolName) {
                    Task { await model.toggleFollow(personal) }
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
            case .logAnotherWatch:
                Button(entry.title, systemImage: entry.symbolName) {
                    Task { await model.recordRewatch(personal) }
                }
            case .keep:
                Button(entry.title, systemImage: entry.symbolName) {
                    Task { await model.setKeepForever(personal, !state.isKept) }
                }
            case .trash:
                if let trash {
                    CargoTVOSTrashButton(item: trash.item, entry: entry, dismissesPage: trash.dismissesPage)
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
    }
}

extension CargoTVOSTitleActionRow where Extra == EmptyView {
    init(
        personal: CargoPersonalTitle?, state: CargoTitleState?,
        watchlist: ((_ saved: Bool) -> Void)? = nil, playTitle: String? = nil,
        playingOn: CargoRemotePlayerState? = nil,
        fallbackPrimary: CargoTitleMenuItem, startOver: (() -> Void)? = nil, findBetter: (() -> Void)? = nil,
        trash: (item: CargoRemoteLibraryItem, dismissesPage: Bool)? = nil,
        @ViewBuilder primary: @escaping (CargoTitleMenuItem) -> Primary
    ) {
        self.init(
            personal: personal, state: state, watchlist: watchlist, playTitle: playTitle, playingOn: playingOn,
            fallbackPrimary: fallbackPrimary, startOver: startOver, findBetter: findBetter, trash: trash,
            primary: primary, extra: { EmptyView() }
        )
    }
}

/// The title artwork is the trailer entry point (#265), like the iPhone and Mac artwork. No menu lists the
/// trailer. With a trailer the artwork is a focusable button with the "Watch Trailer" capsule, named
/// "Play trailer" for VoiceOver.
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
                            Label(CargoTrailerPlay.item.title, systemImage: "play.fill")
                                .font(.cargoMetadata.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 14)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                        }
                    }
                    .cargoFocusedArtwork()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(CargoTrailerPlay.accessibilityLabel)
            .accessibilityHint("Plays the trailer")
        } else {
            artwork().accessibilityHidden(true)
        }
    }
}
