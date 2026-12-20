import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI
import UIKit

struct CargoPlaybackRequest: Equatable {
    let itemID: String
    var season: Int? = nil
    var episode: Int? = nil
    var startPosition: Double? = nil

    static func resumeTitle(position: Double) -> String {
        let seconds = Int(position.rounded(.down))
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        let time = hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
        return "Resume at \(time)"
    }
}

extension View {
    func cargoPlayback(_ request: Binding<CargoPlaybackRequest?>) -> some View {
        modifier(CargoMoviePlaybackPresentation(request: request))
    }
}

private struct CargoMoviePlaybackPresentation: ViewModifier {
    @Environment(CargoClientModel.self) private var model
    @Binding var request: CargoPlaybackRequest?
    @State private var session: CargoRemotePlaybackSession?
    @State private var startPosition: Double?
    @State private var openedRequest: CargoPlaybackRequest?
    @State private var error: String?
    /// New sessions the open player got after the resident lost one.
    @State private var recoveries = 0
    /// True when the open session replaced one to add a downloaded subtitle (cargo#481).
    /// Set when the next player replaces this one for a subtitle or an audio track.
    @State private var reloadMessage: String?

    /// The episode after the one that plays now, when it is on the SSD.
    private func nextEpisode(after opened: CargoPlaybackRequest?) -> CargoPlaybackRequest? {
        guard let opened, let season = opened.season, let episode = opened.episode,
              let snapshot = model.snapshot, let item = snapshot.library.first(where: { $0.id == opened.itemID }) else { return nil }
        let current = CargoEpisodeKey(season: season, episode: episode)
        return snapshot.libraryEpisodes(of: item).first { $0 > current }.map {
            CargoPlaybackRequest(itemID: opened.itemID, season: $0.season, episode: $0.episode, startPosition: 0)
        }
    }

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let opening = request else { return }
                defer { if request == opening { request = nil } }
                do {
                    let loaded = try await model.startPlayback(opening)
                    guard !Task.isCancelled else {
                        Task { await model.closePlayback(loaded) }
                        return
                    }
                    startPosition = opening.startPosition
                    openedRequest = opening
                    recoveries = 0
                    reloadMessage = nil
                    session = loaded
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
            // The cover keys on "a player is open". A recovered session swaps
            // the player view inside it and never closes the cover.
            .fullScreenCover(isPresented: Binding(
                get: { session != nil },
                set: { if !$0 { session = nil } }
            )) {
                if let loaded = session {
                    CargoIOSMoviePlayerView(
                        session: loaded, startPosition: startPosition, request: openedRequest,
                        recoveries: recoveries,
                        reloadMessage: reloadMessage,
                        onCheckpoint: { position, completed in
                            await model.savePlaybackPosition(loaded, position: position, completed: completed)
                        },
                        onRecover: { position in await recover(from: loaded, at: position) },
                        onReload: { position, message in await recover(from: loaded, at: position, reloadMessage: message) },
                        onFinish: { await model.closePlayback(loaded) },
                        onClose: { session = nil },
                        onPlayNext: nextEpisode(after: openedRequest).map { next in
                            { session = nil; request = next }
                        },
                        onReplace: { next in await replace(loaded, with: next) }
                    )
                    .id(loaded.id)
                }
            }
            .alert(CargoErrorCopy.cantStartPlayback, isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
    }

    /// Plays another title or episode in the open player, for a play or Next
    /// Episode command from another device (#65). The cover stays open: only
    /// the player view inside it changes, as after a recovery.
    private func replace(_ old: CargoRemotePlaybackSession, with next: CargoPlaybackRequest) async -> Bool {
        guard session?.id == old.id, let fresh = try? await model.startPlayback(next) else { return false }
        guard session?.id == old.id else {
            await model.closePlayback(fresh)
            return false
        }
        startPosition = next.startPosition
        openedRequest = next
        recoveries = 0
        reloadMessage = nil
        session = fresh
        return true
    }

    /// Opens a new session for the same item and resumes at `position`. A new
    /// subtitle (cargo#481) or another audio track uses the same path: a running
    /// HLS stream cannot change its tracks. Those are not recoveries.
    private func recover(
        from old: CargoRemotePlaybackSession, at position: Double, reloadMessage message: String? = nil
    ) async -> Bool {
        guard session?.id == old.id, let fresh = await model.restartPlayback(old) else { return false }
        guard session?.id == old.id else {
            await model.closePlayback(fresh)
            return false
        }
        // A new live session has its own window. It starts at the live edge.
        startPosition = position > 0 && !fresh.isLiveStream ? position : nil
        if message == nil { recoveries += 1 }
        reloadMessage = message
        session = fresh
        return true
    }
}

struct CargoIOSMoviePlayerView: View {
    let session: CargoRemotePlaybackSession
    let startPosition: Double?
    /// What this player opened. It lets Send to move the title to a screen.
    var request: CargoPlaybackRequest?
    /// New sessions this player had after the resident lost one. Above zero,
    /// the player opens in its "Reconnecting" state.
    var recoveries = 0
    /// Set when this session replaced one for a subtitle or an audio track. The player
    /// opens with this instead of "Reconnecting".
    var reloadMessage: String?
    let onCheckpoint: (Double, Bool) async -> Bool
    /// Opens a new session for the same item at a position. False: refused.
    let onRecover: (Double) async -> Bool
    /// Opens a new session at a position for a new subtitle or audio track. False: refused.
    var onReload: (Double, String) async -> Bool = { _, _ in false }
    let onFinish: () async -> Void
    let onClose: () -> Void
    /// Plays the next episode of the show, or nil when the title has none on the SSD (#334).
    var onPlayNext: (() -> Void)?
    /// Opens another title in this player. False: refused.
    var onReplace: (CargoPlaybackRequest) async -> Bool = { _ in false }

    @Environment(CargoClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// The playback logic this screen shares with the Apple TV player.
    @State private var core: CargoPlayerCore
    /// Held by the view: a timer made in `body` restarts with every redraw and never fires.
    @State private var checkpointClock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()
    @State private var secondClock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var controlsVisible = false
    @State private var controlActivity = 0
    @State private var isPlaying = false
    @State private var isScrubbing = false
    @State private var playhead = 0.0
    @State private var playbackSpeed: Float = 1
    @State private var showsSubtitleSearch = false
    @State private var resumesAfterSearch = false
    /// True from a saved subtitle until the new session replaces this player.
    @State private var reloadingWith: String?
    /// This player as a Cargo screen while it is open (#65).
    @State private var screenPlayer = CargoIOSScreenPlayer()
    @AppStorage(CargoPlaybackSubtitlePreference.storageKey)
    private var subtitlePreferenceValue = "system"

    private var subtitlePreference: CargoPlaybackSubtitlePreference {
        CargoPlaybackSubtitlePreference(storageValue: subtitlePreferenceValue)
    }

    init(
        session: CargoRemotePlaybackSession,
        startPosition: Double?,
        request: CargoPlaybackRequest? = nil,
        recoveries: Int = 0,
        reloadMessage: String? = nil,
        onCheckpoint: @escaping (Double, Bool) async -> Bool,
        onRecover: @escaping (Double) async -> Bool,
        onReload: @escaping (Double, String) async -> Bool = { _, _ in false },
        onFinish: @escaping () async -> Void,
        onClose: @escaping () -> Void,
        onPlayNext: (() -> Void)? = nil,
        onReplace: @escaping (CargoPlaybackRequest) async -> Bool = { _ in false }
    ) {
        self.session = session
        self.startPosition = startPosition
        self.request = request
        self.recoveries = recoveries
        self.reloadMessage = reloadMessage
        self.onCheckpoint = onCheckpoint
        self.onRecover = onRecover
        self.onReload = onReload
        self.onFinish = onFinish
        self.onClose = onClose
        self.onPlayNext = onPlayNext
        self.onReplace = onReplace
        let core = CargoPlayerCore(session: session, itemID: request?.itemID, platform: "iOS")
        core.recoveries = recoveries
        _core = State(initialValue: core)
    }

    private var player: AVPlayer? { core.player }
    private var skipPlayback: CargoSkipPlayback { core.skipPlayback }
    private var subtitleGroup: AVMediaSelectionGroup? { core.subtitleGroup }
    private var subtitleNames: [String] { core.subtitleNames }
    private var audioGroup: AVMediaSelectionGroup? { core.audioGroup }
    private var ready: Bool { core.isReady }
    private var failure: String? { core.failure }
    private var reconnecting: Bool { core.isReconnecting }
    private var isMuted: Bool { core.isMuted }
    private var completed: Bool {
        get { core.completed }
        nonmutating set { core.completed = newValue }
    }
    private var sleepTimer: CargoSleepTimer? {
        get { core.sleepTimer }
        nonmutating set { core.sleepTimer = newValue }
    }

    private var controlsDismissal: Int? {
        guard controlsVisible, isPlaying, !isScrubbing, !UIAccessibility.isVoiceOverRunning else { return nil }
        return controlActivity
    }

    private var duration: Double? {
        [player?.currentItem?.duration.seconds, session.durationSeconds].compactMap { $0 }
            .first { $0.isFinite && $0 > 0 }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player, let item = player.currentItem {
                if ready, failure == nil {
                    CargoAVKitMoviePlayer(player: player)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Button(action: toggleControls) { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(controlsVisible ? "Hide playback controls" : "Show playback controls")
                        .ignoresSafeArea()
                }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .readyToPlay { core.itemReady = true }
                        if status == .failed { handleTrouble(.itemFailed) }
                    }
                    .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) {
                        isPlaying = $0 != .paused
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.failedToPlayToEndTimeNotification,
                        object: item
                    ).receive(on: DispatchQueue.main)) { _ in
                        handleTrouble(.itemFailed)
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.newErrorLogEntryNotification,
                        object: item
                    ).receive(on: DispatchQueue.main)) { _ in
                        guard let event = item.errorLog()?.events.last,
                              CargoPlaybackRecovery.isSessionGone(statusCode: event.errorStatusCode) else { return }
                        handleTrouble(.sessionGone)
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.didPlayToEndTimeNotification,
                        object: item
                    ).receive(on: DispatchQueue.main)) { _ in
                        completed = true
                        sleepTimer = nil
                        controlsVisible = true
                        refreshPlayhead()
                        core.checkpoint()
                    }
            }
            if let failure {
                ContentUnavailableView(CargoErrorCopy.cantStartPlayback, systemImage: "exclamationmark.triangle", description: Text(failure))
                    .background(Color.black)
            } else if core.resumeFailed {
                VStack(spacing: 12) {
                    Text("The saved position is still buffering.")
                    Button("Try Resume Again") { core.retryStart(fromStart: false) }
                    .buttonStyle(.bordered)
                    Button("Start from Beginning") { core.retryStart(fromStart: true) }
                    .buttonStyle(.bordered)
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if let message = reloadingWith ?? (ready ? nil : reloadMessage) {
                ProgressView(message)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            } else if reconnecting || (recoveries > 0 && !ready) {
                ProgressView("Reconnecting to \(model.residentDisplayName)…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            } else if !ready {
                ProgressView(startPosition == nil || startPosition == 0 || core.startOver
                    ? "Opening Player…" : "Preparing to Resume…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if ready, failure == nil {
                if controlsVisible { playbackControls }
            } else {
                VStack {
                    HStack {
                        closeButton
                        Spacer()
                    }
                    Spacer()
                }
                .padding()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Skip Intro, Skip Recap, Skip Preview, Next Episode or Skip Credits (#334).
            if let skipButton = skipPlayback.button {
                Button(skipButton.label, systemImage: skipButton.playsNextEpisode ? "forward.end.fill" : "forward.fill") {
                    skipPlayback.pressButton()
                }
                .buttonStyle(.borderedProminent)
                .tint(.white.opacity(0.85))
                .foregroundStyle(.black)
                .padding(.trailing)
                .padding(.bottom, controlsVisible ? 120 : 24)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: skipPlayback.button)
        .overlay(alignment: .bottom) {
            // The skip toast uses the shared toast view. Back seeks to the start of the skipped segment.
            CargoToastStackView(toasts: [skipPlayback.toast]) { _ in skipPlayback.back() }
                .padding(.horizontal)
                .padding(.bottom, controlsVisible ? 120 : 24)
        }
        .sheet(isPresented: $showsSubtitleSearch, onDismiss: {
            if resumesAfterSearch, reloadingWith == nil { player?.play() }
            resumesAfterSearch = false
        }) {
            CargoSubtitleSearchView(
                choices: CargoSubtitleChoice.make(
                    names: subtitleNames,
                    selectedID: core.selectedSubtitleID
                ),
                onChoose: { trackID in
                    core.selectSubtitle(trackID: trackID)
                    showsSubtitleSearch = false
                },
                service: canSearchSubtitles ? model.subtitleSearchService(for: session) : nil,
                onSaved: { saved, _ in useSavedSubtitle(saved) },
                onCancel: { showsSubtitleSearch = false }
            )
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityAction(.escape, onClose)
        .task(id: controlsDismissal) {
            guard controlsDismissal != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
        .task {
            core.onFailure = { [model] report in model.reportPlaybackError(report) }
            core.onHealth = { [model] report in model.reportPlaybackHealth(report) }
            core.onCheckpoint = onCheckpoint
            core.onRecover = onRecover
            core.onUseSubtitle = { useSubtitle(language: $0) }
            core.onUseAudio = { useAudio(track: $0) }
            await core.preparePlayer(nextEpisode: onPlayNext, prepareItem: { applySubtitleStyle(to: $0) })
        }
        .task(id: player?.currentItem) { await core.loadAudio() }
        .task(id: core.itemReady ? core.resumeAttempt : nil) {
            if core.itemReady, !ready, failure == nil { await core.seekAndPlay(from: startPosition) }
        }
        .onReceive(checkpointClock) { _ in
            if player?.timeControlStatus == .playing { core.checkpoint() }
        }
        .onReceive(secondClock) { now in
            if controlsVisible, !isScrubbing { refreshPlayhead() }
            core.watchForStall(now: now, residentName: model.residentDisplayName)
            // The sleep timer pauses this player. The position saves with the next checkpoint.
            if let sleepTimer, sleepTimer.isDue(at: now) {
                self.sleepTimer = nil
                player?.pause()
                core.checkpoint()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { core.checkpoint() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.closedCaptioningStatusDidChangeNotification)) { _ in
            if let item = player?.currentItem {
                applySubtitleStyle(to: item)
                core.applySubtitlePick()
            }
        }
        .onAppear(perform: connectScreen)
        .onDisappear {
            model.detachScreenPlayer(screenPlayer)
            screenPlayer.clear()
            let report = core.close()
            Task {
                if let report { _ = await onCheckpoint(report.position, report.completed) }
                await onFinish()
            }
        }
    }

    private var closeButton: some View {
        Button("Close Player", systemImage: "xmark", action: onClose)
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
    }

    private var playbackControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                closeButton
                Spacer()
                if subtitleGroup != nil || canSearchSubtitles { subtitleMenu(subtitleGroup) }
                moreMenu
            }
            .padding(8)
            .background(.regularMaterial, in: Capsule())

            Spacer()

            VStack(spacing: 4) {
                HStack(spacing: 24) {
                    if !session.isLiveStream {
                        Button("Back 15 Seconds", systemImage: "gobackward.15") { skip(-15) }
                    }
                    Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                        togglePlayback()
                    }
                    if !session.isLiveStream {
                        Button("Forward 15 Seconds", systemImage: "goforward.15") { skip(15) }
                    }
                    Button(
                        isMuted ? CargoSoundText.unmute : CargoSoundText.mute,
                        systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    ) { core.setMuted(!isMuted) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)

                if session.isLiveStream { CargoLiveBadge() }

                if let duration {
                    Slider(value: $playhead, in: 0...duration, onEditingChanged: finishScrubbing)
                        .accessibilityLabel("Playback position")
                        .accessibilityValue(Self.playbackTime(playhead))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: skip(15)
                            case .decrement: skip(-15)
                            @unknown default: break
                            }
                        }
                    HStack {
                        Text(Self.playbackTime(playhead))
                        Spacer()
                        Text(Self.playbackTime(duration))
                    }
                    .font(.caption.monospacedDigit())
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
        .padding()
        .tint(.white)
        .environment(\.colorScheme, .dark)
    }

    /// A Library file can get a subtitle from OpenSubtitles. Play now and extension videos cannot.
    private var canSearchSubtitles: Bool {
        guard let request, !session.isLiveStream else { return false }
        return CargoSubtitleSearch.canSearch(libraryItemID: request.itemID)
    }

    /// System default, Off and every subtitle by name, then All Subtitles (cargo#481).
    private func subtitleMenu(_ group: AVMediaSelectionGroup?) -> some View {
        Menu {
            if let group {
                CargoMenuChoice(title: "System default", isSelected: subtitlePreference == .system) {
                    core.choose(.system)
                }
                CargoMenuChoice(title: "Off", isSelected: subtitlePreference == .off) { core.choose(.off) }
                    .disabled(!group.allowsEmptySelection)
                ForEach(CargoSubtitleChoice.make(names: subtitleNames, selectedID: core.selectedSubtitleID)) { choice in
                    CargoMenuChoice(
                        title: [choice.title, choice.detail].compactMap { $0 }.joined(separator: CargoSubtitleFiles.nameSeparator),
                        isSelected: choice.isSelected && subtitlePreference != .system
                    ) { core.selectSubtitle(trackID: choice.id) }
                }
            }
            if canSearchSubtitles {
                Divider()
                Button(CargoSubtitleSearch.allTitle, systemImage: CargoSubtitleSearch.symbol, action: openSubtitleSearch)
                    .disabled(!ready || reloadingWith != nil)
            }
            if UIAccessibility.isClosedCaptioningEnabled {
                Text("iPhone caption settings take priority when playback opens.")
            }
        } label: {
            Label("Subtitles", systemImage: "captions.bubble")
                .labelStyle(.iconOnly)
        }
    }

    private func openSubtitleSearch() {
        resumesAfterSearch = isPlaying
        player?.pause()
        showsSubtitleSearch = true
    }

    /// The resident saved a subtitle next to the file. A running stream cannot add a
    /// track, so a new session at the same position carries it. The saved choice of
    /// language makes the new player select it.
    private func useSavedSubtitle(_ saved: CargoSubtitleGetResult) {
        useSubtitle(language: saved.language)
    }

    /// The one copy of the reload for a new subtitle: the search sheet and the
    /// remote `useSubtitle` command (cargo#523) both call it.
    private func useSubtitle(language: String) {
        core.preferSubtitleLanguage(language)
        showsSubtitleSearch = false
        reload(CargoSubtitleSearch.adding)
    }

    /// Streams another audio track of the file. The pick holds for this title.
    private func useAudio(track: Int) {
        guard reloadingWith == nil, track != session.audioTrack else { return }
        CargoSessionAudio.remember(track, for: core.choiceKey)
        reload(CargoAudioTracks.switching)
    }

    /// A running stream cannot change its tracks: a new session at the same position.
    private func reload(_ message: String) {
        let position = player?.currentTime().seconds ?? playhead
        reloadingWith = message
        player?.pause()
        Task {
            if await onReload(position.isFinite ? position : 0, message) { return }
            // No new session: the change shows on the next play.
            reloadingWith = nil
            player?.play()
        }
    }

    /// Audio and Send to for this local player.
    private var moreMenu: some View {
        Menu {
            if let tracks = session.audioTracks {
                Menu(CargoAudioTracks.menuTitle, systemImage: CargoAudioTracks.symbol) {
                    ForEach(tracks) { track in
                        CargoMenuChoice(title: track.label, isSelected: session.audioTrack == track.id) {
                            useAudio(track: track.id)
                        }
                    }
                }
            } else if let audioGroup, audioGroup.options.count > 1 {
                Menu(CargoAudioTracks.menuTitle, systemImage: CargoAudioTracks.symbol) {
                    ForEach(core.audioTracks) { track in
                        CargoMenuChoice(title: track.label, isSelected: core.selectedAudioID == track.id) {
                            core.selectAudio(trackID: track.id)
                            controlActivity += 1
                        }
                    }
                }
            }
            Menu("Playback Speed", systemImage: "speedometer") {
                ForEach([Float(0.5), 1, 1.25, 1.5, 2], id: \.self) { speed in
                    CargoMenuChoice(title: "\(speed.formatted())×", isSelected: playbackSpeed == speed) {
                        playbackSpeed = speed
                        player?.defaultRate = speed
                        if isPlaying { player?.rate = speed }
                        controlActivity += 1
                    }
                }
            }
            let screens = model.onlineScreens
            if let request, ready, !screens.isEmpty {
                Menu {
                    ForEach(screens) { screen in
                        Button(screen.name, systemImage: "tv") { send(request, to: screen) }
                    }
                } label: {
                    Label("Send to", systemImage: "arrow.right.circle")
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible { refreshPlayhead() }
    }

    private func refreshPlayhead() {
        guard let position = player?.currentTime().seconds, position.isFinite else { return }
        playhead = min(max(position, 0), duration ?? .infinity)
    }

    private func togglePlayback() {
        guard let player else { return }
        controlActivity += 1
        if player.timeControlStatus != .paused {
            player.pause()
            core.checkpoint()
        } else if completed {
            completed = false
            seek(to: 0)
            player.play()
        } else {
            player.play()
        }
    }

    private func skip(_ delta: Double) {
        refreshPlayhead()
        seek(to: playhead + delta)
    }

    private func finishScrubbing(_ editing: Bool) {
        isScrubbing = editing
        if !editing { seek(to: playhead) }
    }

    private func seek(to position: Double) {
        guard failure == nil else { return }
        let target = min(max(position, 0), duration ?? .infinity)
        controlActivity += 1
        if let duration, target < duration { completed = false }
        playhead = target
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private static func playbackTime(_ position: Double) -> String {
        let seconds = Int(position.rounded(.down))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Screen role (#65)

    /// Makes this player a Cargo screen. Other devices list it and send it
    /// commands while it is open and the app runs in front.
    private func connectScreen() {
        let bridge = screenPlayer
        bridge.report = { core.screenReport }
        bridge.onPause = { remotePause() }
        bridge.onResume = { remoteResume() }
        bridge.onSeek = { seconds in if ready { seek(to: seconds) } }
        bridge.onSubtitle = { trackID in core.selectSubtitle(trackID: trackID) }
        bridge.onAudio = { trackID in core.selectAudio(trackID: trackID) }
        bridge.onSleepTimer = { setting in sleepTimer = CargoSleepTimer(setting, now: Date()) }
        bridge.onStepVolume = { step in stepVolume(step) }
        bridge.onMuted = { muted in core.setMuted(muted) }
        bridge.onUseSubtitle = { language in useSubtitle(language: language) }
        bridge.onPlay = { next in await onReplace(next) }
        bridge.onClose = { onClose() }
        model.attachScreenPlayer(bridge)
    }

    /// A remote volume step changes the level of this player, not of the iPhone.
    private func stepVolume(_ step: Int) {
        guard let player else { return }
        player.volume = min(max(player.volume + Float(step) * 0.1, 0), 1)
    }

    private func remotePause() {
        guard let player, player.timeControlStatus != .paused else { return }
        player.pause()
        core.checkpoint()
    }

    private func remoteResume() {
        guard let player, ready, failure == nil, player.timeControlStatus == .paused else { return }
        togglePlayback()
    }

    /// Moves playback to a screen at the current position. This player closes
    /// after the screen accepted the command.
    private func send(_ request: CargoPlaybackRequest, to screen: CargoPlayScreen) {
        let position = player?.currentTime().seconds ?? 0
        let duration = player?.currentItem?.duration.seconds
        player?.pause()
        Task {
            let sent = await model.sendLocal(
                request, position: position.isFinite ? position : 0,
                durationSeconds: duration.flatMap { $0.isFinite ? $0 : nil } ?? session.durationSeconds, to: screen
            )
            if sent { onClose() } else { player?.play() }
        }
    }

    private func applySubtitleStyle(to item: AVPlayerItem) {
        // AVKit uses these defaults for WebVTT tracks. Keep the system style
        // for viewers who enabled closed-caption accessibility.
        item.textStyleRules = UIAccessibility.isClosedCaptioningEnabled
            ? nil
            : AVTextStyleRule(textMarkupAttributes: [
                kCMTextMarkupAttribute_ForegroundColorARGB as String: [1, 245.0 / 255, 185.0 / 255, 66.0 / 255],
                kCMTextMarkupAttribute_RelativeFontSize as String: 80,
                kCMTextMarkupAttribute_CharacterEdgeStyle as String: kCMTextMarkupCharacterEdgeStyle_Uniform
            ], textSelector: "::cue").map { [$0] }
    }

    private func handleTrouble(_ trigger: CargoPlaybackRecovery.Trigger) {
        core.handleTrouble(trigger, startPosition: startPosition, residentName: model.residentDisplayName)
    }
}

private struct CargoAVKitMoviePlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = false
        controller.videoGravity = .resizeAspect
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

/// The open iPhone player as a Cargo screen (#65). The player view fills in
/// the closures. `CargoScreenChannel` runs remote commands through it.
@MainActor
final class CargoIOSScreenPlayer: CargoScreenPlayer {
    var report: @MainActor () -> CargoScreenPlayerReport = { CargoScreenPlayerReport(status: .loading) }
    var onPause: @MainActor () -> Void = {}
    var onResume: @MainActor () -> Void = {}
    var onSeek: @MainActor (Double) -> Void = { _ in }
    var onSubtitle: @MainActor (String?) -> Void = { _ in }
    var onAudio: @MainActor (String) -> Void = { _ in }
    var onSleepTimer: @MainActor (CargoSleepTimerSetting) -> Void = { _ in }
    var onStepVolume: @MainActor (Int) -> Void = { _ in }
    var onMuted: @MainActor (Bool) -> Void = { _ in }
    var onUseSubtitle: @MainActor (String) -> Void = { _ in }
    var onPlay: @MainActor (CargoPlaybackRequest) async -> Bool = { _ in false }
    var onClose: @MainActor () -> Void = {}

    var screenReport: CargoScreenPlayerReport { report() }

    func pause() { onPause() }
    func resume() { onResume() }
    func seek(to seconds: Double) async { onSeek(seconds) }
    func skip(by seconds: Double) async { onSeek(report().positionSeconds + seconds) }
    func selectSubtitle(trackID: String?) { onSubtitle(trackID) }
    func selectAudio(trackID: String) { onAudio(trackID) }
    func setSleepTimer(_ setting: CargoSleepTimerSetting) { onSleepTimer(setting) }
    func stepVolume(_ step: Int) { onStepVolume(step) }
    func setMuted(_ muted: Bool) { onMuted(muted) }
    func useSubtitle(language: String) { onUseSubtitle(language) }

    /// Opens another title in this player. False: refused.
    func play(_ request: CargoPlaybackRequest) async -> Bool { await onPlay(request) }

    func close() { onClose() }

    /// Drops the closures when the player view goes, so the view state is freed.
    func clear() {
        report = { CargoScreenPlayerReport(status: .loading) }
        onPause = {}
        onResume = {}
        onSeek = { _ in }
        onSubtitle = { _ in }
        onAudio = { _ in }
        onSleepTimer = { _ in }
        onStepVolume = { _ in }
        onMuted = { _ in }
        onUseSubtitle = { _ in }
        onPlay = { _ in false }
        onClose = {}
    }
}
