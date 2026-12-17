import CargoRemoteKit
import SwiftUI

// MARK: - Play control

/// The one Play control for a movie or an episode. With no screen it plays on
/// this device. With a screen it asks where. A saved position adds the choice
/// between Resume and Start from Beginning.
struct CargoPlayButton: View {
    /// `action` sits beside other action buttons (YouTube Get) and has their size.
    enum Style { case card, row, action, menu }

    @Environment(CargoClientModel.self) private var model
    let itemID: String
    var season: Int? = nil
    var episode: Int? = nil
    var style: Style = .card
    var busy = false
    var menuItem: CargoTitleMenuItem?
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        if model.isConnected {
            switch style {
            case .card:
                control
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .disabled(busy)
            case .row:
                control
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(busy)
            case .action:
                control
                    .buttonStyle(.glass)
                    .controlSize(.regular)
                    .disabled(busy)
            case .menu:
                control.disabled(busy)
            }
        }
    }

    @ViewBuilder
    private var control: some View {
        let position = model.playbackPosition(itemID: itemID, season: season, episode: episode)
        let targets = model.orderedPlayTargets
        if targets.count == 1, position == nil {
            Button { play(nil, on: .thisDevice) } label: { label }
        } else {
            if model.frontTargetScreen != nil {
                // An Apple TV in front is the target: a tap plays there, a long press lists the screens.
                Menu { targetChoices(targets, position: position) } label: { label } primaryAction: {
                    play(position, on: model.currentTarget)
                }
            } else {
                Menu { targetChoices(targets, position: position) } label: { label }
            }
        }
    }

    @ViewBuilder
    private func targetChoices(_ targets: [CargoPlayScreen], position: Double?) -> some View {
        if targets.count == 1 {
            resumeChoices(position, on: .thisDevice)
        } else {
            ForEach(targets) { screen in
                if position != nil {
                    Section(screen.name) { resumeChoices(position, on: screen.target) }
                } else {
                    Button(screen.name, systemImage: screen.target == .thisDevice ? model.deviceSymbol : "tv") {
                        play(nil, on: screen.target)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        let title = busy ? "Opening Player…" : menuItem?.title ?? "Play"
        let symbol = menuItem?.symbolName ?? "play.fill"
        if style == .card {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        } else if style == .action {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 34)
        } else {
            Label(title, systemImage: symbol)
        }
    }

    @ViewBuilder
    private func resumeChoices(_ position: Double?, on target: CargoPlayTarget) -> some View {
        if let position {
            Button(CargoPlaybackRequest.resumeTitle(position: position), systemImage: "play.fill") {
                play(position, on: target)
            }
            Button("Start from Beginning", systemImage: "arrow.counterclockwise") {
                play(nil, on: target)
            }
        }
    }

    private func play(_ position: Double?, on target: CargoPlayTarget) {
        model.play(
            .init(itemID: itemID, season: season, episode: episode, startPosition: position),
            on: target, local: onLocal
        )
    }
}

/// Play in a long-press menu, for a title that is a movie in the Library.
/// A series plays from its episode rows.
struct CargoPlayMenuItem: View {
    @Environment(CargoClientModel.self) private var model
    let item: CargoRemoteLibraryItem?
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        if let item, item.kind == .movie {
            let menuItem = model.titleState(for: item.personalTitle).flatMap {
                CargoTitleMenu.items(for: $0, supported: [.play]).first
            }
            CargoPlayButton(itemID: item.id, style: .menu, busy: busy, menuItem: menuItem, onLocal: onLocal)
        }
    }
}

// MARK: - Mini player

struct CargoMiniPlayer: View {
    @Environment(CargoClientModel.self) private var model
    let player: CargoRemotePlayerState
    let onOpen: () -> Void
    var onOpenTitle: ((CargoNowPlayingDestination) -> Void)? = nil
    @State private var haptic = CargoHapticPulse()

    private var subtitle: String {
        var parts: [String] = []
        if let season = player.season, let episode = player.episode {
            parts.append(CargoEpisodeCode.text(season: season, episode: episode))
        }
        parts.append(player.status == .loading ? "\(player.screenName), loading" : player.screenName)
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    CargoPosterImage(urlString: model.posterURL(for: player), cornerRadius: 6)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.title ?? "Now Playing")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(subtitle)
                                .lineLimit(1)
                            elapsed
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now playing on \(player.screenName)")
            .accessibilityHint("Opens the remote")

            if model.status(of: player) == .loading {
                ProgressView()
            } else {
                Button {
                    haptic.play(.tap)
                    Task { await model.togglePlayPause(player) }
                } label: {
                    Image(systemName: model.status(of: player) == .playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.status(of: player) == .playing ? "Pause" : "Play")
            }
        }
        .padding(.horizontal, 12)
        .overlay(alignment: .bottom) { progressLine }
        .cargoHaptics(haptic)
        .contextMenu {
            if let onOpenTitle, let destination = model.nowPlayingDestination(for: player) {
                Button {
                    onOpenTitle(destination)
                } label: {
                    Label(destination.openTitle, systemImage: destination.openSymbol)
                }
            }
        }
    }

    /// Elapsed time and duration, like the remote sheet. The time moves while the screen plays.
    private var elapsed: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = model.position(of: player, at: context.date)
            if let duration = player.durationSeconds, duration > 0 {
                Text("\(CargoClock.text(position)) / \(CargoClock.text(duration))")
            } else {
                Text(CargoClock.text(position))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    /// A thin line that shows how far the title has played.
    private var progressLine: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let duration = player.durationSeconds ?? 0
            let fraction = duration > 0 ? min(1, model.position(of: player, at: context.date) / duration) : 0
            GeometryReader { proxy in
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * fraction, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Apple TV bar

/// The slim bar while an Apple TV is the target and nothing plays. It opens the remote.
struct CargoTVBar: View {
    @Environment(CargoClientModel.self) private var model
    let screen: CargoRemotePlayerState
    let onOpen: () -> Void

    private var title: String {
        model.frontScreenIDs.count > 1 ? "\(screen.screenName) · Cargo open" : "Apple TV · Cargo open"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "tv")
                    .font(.title3)
                    .frame(width: 24)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Opens the remote")
    }
}

/// What the bar above the tab bar shows: the mini player, else the Apple TV bar.
struct CargoRemoteBar: View {
    let player: CargoRemotePlayerState?
    let screen: CargoRemotePlayerState?
    let onOpen: () -> Void
    var onOpenTitle: ((CargoNowPlayingDestination) -> Void)? = nil

    var body: some View {
        if let player {
            CargoMiniPlayer(player: player, onOpen: onOpen, onOpenTitle: onOpenTitle)
        } else if let screen {
            CargoTVBar(screen: screen, onOpen: onOpen)
        }
    }
}

// MARK: - Remote sheet

extension CargoNowPlayingDestination {
    var openSymbol: String {
        switch self {
        case .title: "info.circle"
        case .youtubeVideo: "play.rectangle"
        }
    }

    var accessibilityHint: String {
        switch self {
        case .title: "Opens the title page"
        case .youtubeVideo: "Opens the video page"
        }
    }
}

struct CargoRemoteSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let initialDestination: CargoNowPlayingDestination?
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedID: UUID
    @State private var path = NavigationPath()
    @State private var didApplyInitialDestination = false
    @State private var dragPosition: Double?
    @State private var haptic = CargoHapticPulse()
    /// The screen whose file the subtitle search sheet searches (cargo#523).
    @State private var subtitleSearchScreen: CargoRemotePlayerState?
    /// The title that the selected screen plays, for the cast, trivia and connections foldouts (cargo#526).
    @State private var loadedTitle: CargoIMDbLiteTitle?
    /// The open foldout. The poster gets small while one is open.
    @State private var openFold: CargoNowPlayingFold?
    /// False while a pushed page covers Now Playing. The sheet then stays open when playback stops.
    @State private var isRootShown = true

    init(initialScreenID: UUID, initialDestination: CargoNowPlayingDestination? = nil) {
        _selectedID = State(initialValue: initialScreenID)
        self.initialDestination = initialDestination
    }

    /// The player on screen in this sheet, only while it plays something.
    private var playing: CargoRemotePlayerState? {
        guard let player, model.activePlayers.contains(where: { $0.screenID == player.screenID }) else { return nil }
        return player
    }

    private var player: CargoRemotePlayerState? {
        model.snapshot?.players.first { $0.screenID == selectedID }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 20) {
                if let playing {
                    // The page fits the screen: the poster takes the room that the controls leave.
                    // It scrolls only on a screen too short for the controls, as in landscape.
                    GeometryReader { space in
                        ScrollView(.vertical) {
                            VStack(spacing: 16) {
                                screenMenu(playing)
                                content(playing)
                                Spacer(minLength: 0).layoutPriority(-1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: max(space.size.height, openFold == nil ? 540 : 680))
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollIndicators(.hidden)
                    }
                } else if let player {
                    if model.activePlayers.count > 1 { screenMenu(player) }
                    idleContent(player)
                } else {
                    Text("Nothing is playing.")
                        .foregroundStyle(.secondary)
                        .frame(maxHeight: .infinity)
                }
                if let error = model.playerError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            .padding(20)
            .onAppear { isRootShown = true }
            .onDisappear { isRootShown = false }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: CargoNowPlayingDestination.self) { destination in
                switch destination {
                case .title(let itemID):
                    if let item = model.snapshot?.library.first(where: { $0.id == itemID }) {
                        CargoTitleDetailView(detail: model.titleDetail(for: item), embedsNavigationStack: false) { action in
                            if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                                Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                            }
                        }
                        .toolbar(.visible, for: .navigationBar)
                    } else {
                        ContentUnavailableView("Title unavailable", systemImage: "film")
                            .toolbar(.visible, for: .navigationBar)
                    }
                case .youtubeVideo(let videoID):
                    CargoYouTubeVideoPage(videoID: videoID)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .cargoHaptics(haptic)
        // The side buttons of the iPhone change the volume of the playing screen (#521).
        .background {
            if scenePhase == .active, let playing {
                CargoVolumeButtons { changeVolume($0, playing) }
                    .frame(width: 1, height: 1)
                    .opacity(0.02)
                    // Off the screen: its slider draws larger than its frame and showed as a gray dot.
                    .offset(x: -3000, y: -3000)
                    .accessibilityHidden(true)
            }
        }
        .sheet(item: $subtitleSearchScreen) { screen in
            CargoSubtitleSearchView(
                service: model.subtitleSearchService(forScreen: screen),
                onSaved: { saved, _ in
                    // The screen saves the language and opens the title again at the same position.
                    Task { await model.command(.useSubtitle(language: saved.language), to: screen) }
                    subtitleSearchScreen = nil
                },
                onCancel: { subtitleSearchScreen = nil }
            )
        }
        .onAppear {
            model.remoteSheetOpen = true
            if !didApplyInitialDestination, let initialDestination {
                didApplyInitialDestination = true
                path.append(initialDestination)
            }
        }
        .onDisappear { model.remoteSheetOpen = false }
        .task(id: player?.libraryItemID) { await loadTitle() }
        .onChange(of: model.activePlayers.isEmpty) { _, empty in
            if empty, model.frontTargetScreen == nil, path.isEmpty, isRootShown { dismiss() }
        }
        .onChange(of: model.frontTargetScreen?.screenID) { _, id in
            if id == nil, model.activePlayers.isEmpty, path.isEmpty, isRootShown { dismiss() }
        }
        .onChange(of: model.activePlayers.map(\.screenID)) { _, ids in
            if !ids.contains(selectedID), let first = ids.first { selectedID = first }
        }
        .onChange(of: model.requestedDiscoverGenre) { _, genre in
            if genre != nil { dismiss() }
        }
        .onChange(of: model.requestedDiscoverSource) { _, source in
            if source != nil { dismiss() }
        }
        .onChange(of: model.requestedLibraryItem?.id) { _, id in
            if id != nil { dismiss() }
        }
    }

    /// Cargo is open on the Apple TV and nothing plays. Up Next titles start there.
    @ViewBuilder
    private func idleContent(_ player: CargoRemotePlayerState) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "tv").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(player.screenName)
                .font(.title3.weight(.semibold))
                .padding(.top, 8)
            Text("Cargo is open. Nothing is playing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        let entries = Array((model.snapshot?.continueWatching ?? []).prefix(8))
        if entries.isEmpty {
            Spacer(minLength: 0)
        } else {
            List(entries) { entry in
                Button {
                    haptic.play(.tap)
                    model.play(
                        .init(
                            itemID: entry.libraryItem.id, season: entry.season, episode: entry.episode,
                            startPosition: entry.progress?.positionSeconds
                        ),
                        on: .screen(player.screenID), local: { _ in }
                    )
                } label: {
                    HStack {
                        Text(entry.libraryItem.title).lineLimit(1)
                        Spacer(minLength: 8)
                        if let season = entry.season, let episode = entry.episode {
                            Text(CargoEpisodeCode.text(season: season, episode: episode))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }

    /// The screen this sheet controls. Its menu switches screen, sends the title to another screen
    /// and continues it on this device.
    private func screenMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            let active = model.activePlayers
            if active.count > 1 {
                Picker("Screen", selection: $selectedID) {
                    ForEach(active) { Text($0.screenName).tag($0.screenID) }
                }
            }
            if playing != nil {
                let targets = model.handoffTargets(from: player)
                if !targets.isEmpty {
                    Section("Send to") {
                        ForEach(targets) { screen in
                            Button(screen.name, systemImage: "tv") {
                                haptic.play(.tap)
                                Task { await model.move(player, to: screen) }
                            }
                        }
                    }
                }
                Section {
                    Button("Continue Here", systemImage: model.deviceSymbol) {
                        haptic.play(.tap)
                        dismiss()
                        model.continueHere(player)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "tv")
                Text(player.screenName).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .accessibilityLabel("Screen: \(player.screenName)")
    }

    @ViewBuilder
    private func content(_ player: CargoRemotePlayerState) -> some View {
        let destination = model.nowPlayingDestination(for: player)
        let header = VStack(spacing: 4) {
            CargoPosterImage(urlString: model.posterURL(for: player), cornerRadius: 12)
                .frame(minHeight: 72, maxHeight: openFold == nil ? 340 : 110)
            HStack(spacing: 4) {
                Text(player.title ?? "Now Playing")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if destination != nil {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.top, 8)
            if let season = player.season, let episode = player.episode {
                Text(CargoEpisodeCode.text(season: season, episode: episode))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        if let destination {
            NavigationLink(value: destination) {
                header.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(destination.accessibilityHint)
        } else {
            header
        }
        scrubber(player)
        transportRow(player)
        toolRow(player)
        if let loadedTitle {
            CargoNowPlayingFolds(title: loadedTitle, openFold: $openFold)
        }
    }

    /// Stop and Next Episode sit at the ends, dimmed, so the three play controls lead.
    private func transportRow(_ player: CargoRemotePlayerState) -> some View {
        HStack(spacing: 0) {
            sideTransport("stop.fill", "Stop") { send(.stop, player) }
            Spacer()
            transport("gobackward.10", "Back 10 seconds") { .skip(seconds: -10) }
            Spacer()
            Button {
                haptic.play(.tap)
                Task { await model.togglePlayPause(player) }
            } label: {
                if model.status(of: player) == .loading {
                    ProgressView().frame(width: 64, height: 64)
                } else {
                    Image(systemName: model.status(of: player) == .playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.status(of: player) == .playing ? "Pause" : "Play")
            Spacer()
            transport("goforward.30", "Forward 30 seconds") { .skip(seconds: 30) }
            Spacer()
            // A movie has no next episode. The space stays, so play stays in the middle.
            sideTransport("forward.end.fill", "Next Episode") { send(.nextEpisode, player) }
                .opacity(player.season == nil ? 0 : 1)
                .disabled(player.season == nil)
                .accessibilityHidden(player.season == nil)
        }
    }

    private func toolRow(_ player: CargoRemotePlayerState) -> some View {
        HStack(alignment: .top, spacing: 0) {
            subtitleMenu(player).frame(maxWidth: .infinity)
            if !player.audioTracks.isEmpty {
                audioMenu(player).frame(maxWidth: .infinity)
            }
            Button {
                send(.mute(!player.isMuted), player)
            } label: {
                toolLabel(
                    player.isMuted ? CargoSoundText.unmute : CargoSoundText.mute,
                    player.isMuted ? "speaker.slash.fill" : "speaker.fill"
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .tint(.primary)
    }

    private func toolLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .frame(height: 26)
                .foregroundStyle(.primary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 64)
        .contentShape(Rectangle())
    }

    private func sideTransport(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button {
            haptic.play(.tap)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// A video has no TMDB or IMDb title, so it shows no foldouts.
    private func loadTitle() async {
        loadedTitle = nil
        openFold = nil
        guard model.isConnected, let id = player?.libraryItemID,
              let item = model.snapshot?.library.first(where: { $0.id == id }),
              item.kind != .video, let key = item.personalTitle?.key,
              let title = try? await model.imdbLiteTitle(key: key), !Task.isCancelled else { return }
        loadedTitle = title
    }

    private func transport(_ icon: String, _ label: String, _ action: () -> CargoRemotePlayerAction) -> some View {
        let built = action()
        return Button {
            haptic.play(.tap)
            if let player { Task { await model.command(built, to: player) } }
        } label: {
            Image(systemName: icon).font(.system(size: 30)).frame(width: 52, height: 52)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// A volume press also ends a mute, as it does on a TV remote.
    private func changeVolume(_ step: Int, _ player: CargoRemotePlayerState) {
        haptic.play(.tap)
        Task {
            if player.isMuted { await model.command(.mute(false), to: player) }
            await model.command(.volume(step: step), to: player)
        }
    }

    private func scrubber(_ player: CargoRemotePlayerState) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(player.durationSeconds ?? 0, 0)
            let position = dragPosition ?? model.position(of: player, at: context.date)
            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { position }, set: { dragPosition = $0 }),
                    in: 0...max(duration, 1)
                ) { editing in
                    if !editing, let value = dragPosition {
                        haptic.play(.tap)
                        Task {
                            await model.command(.seek(seconds: value), to: player)
                            dragPosition = nil
                        }
                    }
                }
                .disabled(duration <= 0)
                HStack {
                    Text(Self.clock(position))
                    Spacer()
                    Text(duration > 0 ? "-" + Self.clock(max(0, duration - position)) : "")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func subtitleMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            CargoMenuChoice(title: "Off", isSelected: player.subtitleTrackID == nil) {
                send(.setSubtitle(trackID: nil), player)
            }
            ForEach(player.subtitleTracks) { track in
                CargoMenuChoice(title: track.label, isSelected: player.subtitleTrackID == track.id) {
                    send(.setSubtitle(trackID: track.id), player)
                }
            }
            if player.libraryItemID.map(CargoSubtitleSearch.canSearch(libraryItemID:)) == true {
                Divider()
                Button(CargoSubtitleSearch.menuTitle, systemImage: CargoSubtitleSearch.symbol) {
                    haptic.play(.tap)
                    subtitleSearchScreen = player
                }
            }
        } label: {
            toolLabel("Subtitles", "captions.bubble")
        }
        .buttonStyle(.plain)
    }

    private func audioMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            ForEach(player.audioTracks) { track in
                CargoMenuChoice(title: track.label, isSelected: player.audioTrackID == track.id) {
                    send(.setAudio(trackID: track.id), player)
                }
            }
        } label: {
            toolLabel("Audio", "waveform")
        }
        .buttonStyle(.plain)
    }

    private func send(_ action: CargoRemotePlayerAction, _ player: CargoRemotePlayerState) {
        haptic.play(.tap)
        Task { await model.command(action, to: player) }
    }

    private static func clock(_ seconds: Double) -> String { CargoClock.text(seconds) }
}

/// Playback time as `m:ss` or `h:mm:ss`.
enum CargoClock {
    static func text(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, total % 60)
            : String(format: "%d:%02d", minutes, total % 60)
    }
}
