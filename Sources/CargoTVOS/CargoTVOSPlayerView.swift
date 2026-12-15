import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI
import UIKit

/// The full-screen player. The system player UI owns the transport bar,
/// scrubbing, the info panel and the subtitle and audio menus. Cargo adds
/// the title metadata, the Next Episode action near the end, an Up Next
/// countdown that plays the next episode, an Episodes tab, a Sleep Timer
/// menu, Search Subtitles (cargo#481), and its panels for a failure or a resume that cannot seek yet.
///
/// A lost stream recovers without a click (#195). When the item fails, the
/// error log shows HTTP 410, or the player stalls, the view checks the stream
/// URL. A gone session gets a new one at the same position, with a short
/// "Reconnecting" state. A control outage alone never covers the video (#202).
struct CargoTVOSPlayerView: View {
    let controller: CargoTVOSPlayerController
    let startPosition: Double?
    let residentName: String?
    let artworkURL: URL?
    let overview: String?
    let genres: [String]
    let contentRating: String?
    let nextEpisode: CargoEpisodeKey?
    /// The episodes of the current season that are in the Library.
    let seasonEpisodes: [CargoEpisodeKey]
    let onPlayEpisode: (CargoEpisodeKey) -> Void
    let onCheckpoint: (Double, Bool) async -> Bool
    let onPlayNext: () -> Void
    /// Opens a new session for the same item at a position. False: refused.
    let onRecover: (Double) async -> Bool
    /// The subtitle search of a Library file (cargo#481). Nil hides it.
    let subtitleSearch: CargoSubtitleSearchService?
    /// Opens a new session at a position to show a new subtitle. False: refused.
    let onReload: (Double) async -> Bool
    let onFinish: () async -> Void
    let onClose: () -> Void

    @State private var itemReady = false
    @State private var resumeAttempt = 0
    @State private var resumeFailed = false
    @State private var startOver = false
    @State private var lastSavedPosition: Double?
    @State private var showsUpNext = false
    @State private var autoplayStarted = false
    @State private var autoplayCountdown: Int?
    @State private var showsOpening = false
    @State private var stallStartedAt: Date?
    @State private var recoveryTask: Task<Void, Never>?
    @State private var showsSubtitleSearch = false
    @State private var resumesAfterSearch = false
    /// True from a saved subtitle until the new session replaces this player.
    @State private var reloadingForSubtitle = false
    /// True while Get Best Subtitle waits for the resident (cargo#525).
    @State private var findingBestSubtitle = false
    /// The one-line error of Get Best Subtitle. It hides after a few seconds.
    @State private var bestSubtitleFailure: String?

    /// Seconds of the Up Next countdown after the episode ends.
    private static let autoplaySeconds = 10
    /// The HIG asks for the loader only after a short wait.
    private static let openingDelay: Duration = .seconds(2)

    private var session: CargoRemotePlaybackSession { controller.session }
    private var player: AVPlayer? { controller.player }
    private var subtitleGroup: AVMediaSelectionGroup? { controller.subtitleGroup }
    private var isReady: Bool {
        get { controller.isReady }
        nonmutating set { controller.isReady = newValue }
    }
    private var completed: Bool {
        get { controller.completed }
        nonmutating set { controller.completed = newValue }
    }
    private var failure: String? {
        get { controller.failure }
        nonmutating set { controller.failure = newValue }
    }
    private var episodeSubtitle: String? {
        guard let season = session.season, let episode = session.episode else { return nil }
        return "Season \(season), Episode \(episode)"
    }

    var body: some View {
        subtitleSearchSheet(playerBody)
    }

    private var playerBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player, let item = player.currentItem {
                if isReady, failure == nil {
                    CargoTVOSSystemPlayer(
                        player: player,
                        playback: controller,
                        nextEpisodeTitle: showsUpNext ? nextEpisode.map { "Play \($0.label)" } : nil,
                        showsCancel: autoplayStarted,
                        skipButtonTitle: controller.skipPlayback.button.flatMap { button in
                            // The Up Next action already plays the next episode.
                            button.playsNextEpisode && showsUpNext ? nil : button.label
                        },
                        onSkip: { controller.skipPlayback.pressButton() },
                        sleepTimer: controller.sleepTimer,
                        episodes: seasonEpisodes,
                        currentEpisode: session.season.flatMap { season in
                            session.episode.map { CargoEpisodeKey(season: season, episode: $0) }
                        },
                        onPlayNext: onPlayNext,
                        onCancel: cancelAutoplay,
                        onPlayEpisode: onPlayEpisode,
                        onSetSleepTimer: { controller.setSleepTimer($0) },
                        onBestSubtitle: bestSubtitleAction,
                        onSearchSubtitles: searchSubtitlesAction
                    )
                    .ignoresSafeArea()
                }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .readyToPlay { itemReady = true }
                        if status == .failed { handleTrouble(.itemFailed, item: item) }
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.didPlayToEndTimeNotification,
                        object: item
                    )) { _ in
                        completed = true
                        let stopsAtEnd = controller.sleepTimer?.atEndOfItem == true
                        // The sleep timer for "End of this episode" is done: the player closes next.
                        controller.sleepTimer = nil
                        checkpoint()
                        if nextEpisode != nil, !stopsAtEnd {
                            // Up Next: the countdown task plays the next episode.
                            autoplayStarted = true
                        } else {
                            // Back to the title page. Its main button now offers the next episode.
                            Task {
                                try? await Task.sleep(for: .seconds(3))
                                if completed { onClose() }
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.failedToPlayToEndTimeNotification,
                        object: item
                    )) { _ in
                        handleTrouble(.itemFailed, item: item)
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.newErrorLogEntryNotification,
                        object: item
                    ).receive(on: DispatchQueue.main)) { _ in
                        guard let event = item.errorLog()?.events.last,
                              CargoPlaybackRecovery.isSessionGone(statusCode: event.errorStatusCode) else { return }
                        handleTrouble(.sessionGone, item: item)
                    }
            }

            // The skip toast. The player has no focus for a button, so a rewind into the segment plays it.
            CargoToastStackView(
                toasts: [controller.skipPlayback.toast.map(\.withoutAction)], style: .tv, showsActions: false
            ) { _ in }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 40)
                .scaleEffect(0.8, anchor: .bottom)
                .allowsHitTesting(false)

            if let banner = controller.bannerText {
                VStack {
                    Text(banner)
                        .font(.cargoMetadata)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 16)
                        .cargoPanel(in: Capsule())
                        .padding(.top, 40)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            // No connection toast covers the video. The stream does not need the
            // control link, and a lost stream shows "Reconnecting" below.

            if let autoplayCountdown, let nextEpisode {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("Next episode in \(autoplayCountdown) s")
                                .font(.cargoSection)
                            Text(nextEpisode.label)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 40)
                        .padding(.vertical, 24)
                        .cargoPanel(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                    }
                }
                .padding(60)
                .allowsHitTesting(false)
            }

            if let failure {
                VStack(spacing: 18) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(CargoTVOSTheme.accent)
                    Text("Can’t Play This Title")
                        .font(.cargoSection)
                    Text(failure)
                        .font(.cargoBody)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 800)
                    Button("Done", action: onClose)
                        .cargoPrimaryButtonStyle()
                }
                .padding(56)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
            } else if resumeFailed {
                VStack(spacing: 20) {
                    Text("The saved position is still buffering.")
                        .font(.cargoSection)
                    HStack(spacing: 28) {
                        Button("Try Resume Again") {
                            resumeFailed = false
                            resumeAttempt += 1
                        }
                        .cargoPrimaryButtonStyle()
                        Button(CargoTitleMenu.startOver.title) {
                            resumeFailed = false
                            startOver = true
                            resumeAttempt += 1
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
                .padding(56)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
            } else if reloadingForSubtitle || (controller.isReconnecting && controller.isAddingSubtitles) {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(CargoSubtitleSearch.adding)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                .padding(48)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .allowsHitTesting(false)
            } else if findingBestSubtitle {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(CargoSubtitleSearch.findingBest)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                .padding(48)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .allowsHitTesting(false)
            } else if let bestSubtitleFailure {
                VStack(spacing: 24) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(bestSubtitleFailure)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 800)
                }
                .padding(48)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .allowsHitTesting(false)
            } else if controller.isReconnecting {
                VStack(spacing: 24) {
                    ProgressView()
                    Text("Reconnecting to \(residentName ?? "your Mac")…")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                .padding(48)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .allowsHitTesting(false)
            } else if !isReady, showsOpening {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(startPosition == nil || startPosition == 0 || startOver
                        ? "Opening \(session.title)…" : "Preparing to Resume…")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: session.id) {
            controller.onUseSubtitle = { useSubtitle(language: $0) }
            await preparePlayer()
        }
        .task(id: session.id) {
            try? await Task.sleep(for: Self.openingDelay)
            if !Task.isCancelled { showsOpening = true }
        }
        .task(id: autoplayStarted) {
            guard autoplayStarted else { return }
            for seconds in (1...Self.autoplaySeconds).reversed() {
                autoplayCountdown = seconds
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            autoplayCountdown = nil
            onPlayNext()
        }
        .task(id: player?.currentItem) {
            guard let item = player?.currentItem else { return }
            await applyExternalMetadata(to: item)
        }
        .task(id: player?.currentItem) {
            guard let item = player?.currentItem, let asset = item.asset as? AVURLAsset else { return }
            await loadAudio(from: asset)
        }
        .task(id: player?.currentItem) {
            guard let item = player?.currentItem, subtitleGroup == nil,
                  let asset = item.asset as? AVURLAsset else { return }
            await loadSubtitles(from: asset, for: item)
        }
        .task(id: itemReady ? resumeAttempt : nil) {
            if itemReady, !isReady, failure == nil { await seekAndPlay() }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            if player?.timeControlStatus == .playing { checkpoint() }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now in
            updateUpNext()
            watchForStall(now: now)
        }
        .onDisappear {
            recoveryTask?.cancel()
            controller.onUseSubtitle = nil
            let report = checkpointPosition()
            let didComplete = completed
            controller.stopHealthMonitor()
            controller.skipPlayback.detach()
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            Task {
                if let report { _ = await onCheckpoint(report, didComplete) }
                await onFinish()
            }
        }
    }

    /// The transport bar action, or nil when this title has no search.
    private var searchSubtitlesAction: (() -> Void)? {
        guard subtitleSearch != nil, !reloadingForSubtitle, !findingBestSubtitle else { return nil }
        return { openSubtitleSearch() }
    }

    /// Get Best Subtitle (cargo#525), or nil while a best request or a reload runs.
    private var bestSubtitleAction: (() -> Void)? {
        guard subtitleSearch != nil, !reloadingForSubtitle, !findingBestSubtitle else { return nil }
        return { getBestSubtitle() }
    }

    /// One tap, no list: the resident searches in its subtitle setting language and
    /// saves the first result. The player then reloads as after a pick in the sheet.
    private func getBestSubtitle() {
        guard let subtitleSearch, !findingBestSubtitle, !reloadingForSubtitle else { return }
        let resumes = player?.timeControlStatus != .paused
        controller.pause()
        bestSubtitleFailure = nil
        findingBestSubtitle = true
        Task {
            do {
                let result = try await subtitleSearch.best(nil)
                findingBestSubtitle = false
                useSubtitle(language: result.saved.language)
            } catch {
                findingBestSubtitle = false
                let message = CargoSubtitleSearchView.message(for: error)
                bestSubtitleFailure = message
                if resumes { controller.resume() }
                try? await Task.sleep(for: .seconds(5))
                if bestSubtitleFailure == message { bestSubtitleFailure = nil }
            }
        }
    }

    private func openSubtitleSearch() {
        resumesAfterSearch = player?.timeControlStatus != .paused
        controller.pause()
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
        controller.preferSubtitleLanguage(language)
        let position = controller.positionSeconds
        reloadingForSubtitle = true
        showsSubtitleSearch = false
        controller.pause()
        Task {
            if await onReload(position) { return }
            // No new session: the subtitle shows on the next play.
            reloadingForSubtitle = false
            controller.resume()
        }
    }

    /// The subtitle search sheet (cargo#481). A separate function keeps the body simple for the type checker.
    private func subtitleSearchSheet<Content: View>(_ content: Content) -> some View {
        content.sheet(isPresented: $showsSubtitleSearch, onDismiss: {
            if resumesAfterSearch, !reloadingForSubtitle { controller.resume() }
            resumesAfterSearch = false
        }) {
            if let subtitleSearch {
                CargoSubtitleSearchView(
                    service: subtitleSearch,
                    onSaved: { saved, _ in useSavedSubtitle(saved) },
                    onCancel: { showsSubtitleSearch = false }
                )
            }
        }
    }

    /// Menu or Cancel stops the countdown and closes the player, as today.
    private func cancelAutoplay() {
        autoplayStarted = false
        autoplayCountdown = nil
        onClose()
    }

    /// Offers the next episode in the last 45 seconds, as the TV app does.
    private func updateUpNext() {
        guard nextEpisode != nil, isReady, failure == nil, let duration = controller.durationSeconds else {
            if showsUpNext { showsUpNext = false }
            return
        }
        let show = duration - controller.positionSeconds <= 45
        if show != showsUpNext { showsUpNext = show }
    }

    /// Title, episode, description and poster for the info panel and the
    /// system Now Playing.
    private func applyExternalMetadata(to item: AVPlayerItem) async {
        var metadata = [Self.metadataItem(.commonIdentifierTitle, value: session.title as NSString)]
        if let episodeSubtitle {
            metadata.append(Self.metadataItem(.iTunesMetadataTrackSubTitle, value: episodeSubtitle as NSString))
        }
        if let overview, !overview.isEmpty {
            metadata.append(Self.metadataItem(.commonIdentifierDescription, value: overview as NSString))
        }
        if !genres.isEmpty {
            metadata.append(Self.metadataItem(.quickTimeMetadataGenre, value: genres.joined(separator: ", ") as NSString))
        }
        if let contentRating, !contentRating.isEmpty {
            metadata.append(Self.metadataItem(.iTunesMetadataContentRating, value: contentRating as NSString))
        }
        item.externalMetadata = metadata
        guard let artworkURL,
              let loaded = try? await URLSession.shared.data(from: artworkURL),
              (loaded.1 as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return }
        let data = loaded.0
        let artwork = Self.metadataItem(.commonIdentifierArtwork, value: data as NSData, dataType: kCMMetadataBaseDataType_JPEG as String)
        item.externalMetadata = metadata + [artwork]
    }

    private static func metadataItem(
        _ identifier: AVMetadataIdentifier,
        value: NSCopying & NSObjectProtocol,
        dataType: String? = nil
    ) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value
        item.extendedLanguageTag = "und"
        if let dataType { item.dataType = dataType }
        return item
    }

    private func preparePlayer() async {
        guard player == nil else { return }
        guard let url = URL(string: session.playbackURL), url.host != nil else {
            controller.fail("The resident returned an invalid playback address.", item: nil)
            return
        }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.allowsExternalPlayback = false
        await loadSubtitles(from: asset, for: item)
        guard !Task.isCancelled else { return }
        controller.player = newPlayer
        controller.monitorHealth()
        controller.skipPlayback.attach(
            to: newPlayer, segments: session.skipSegments, onNextEpisode: nextEpisode == nil ? nil : onPlayNext
        )
    }

    private func loadAudio(from asset: AVURLAsset) async {
        let group = try? await asset.loadMediaSelectionGroup(for: .audible)
        guard !Task.isCancelled else { return }
        controller.audioGroup = group
    }

    private func loadSubtitles(from asset: AVURLAsset, for item: AVPlayerItem) async {
        let group = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard !Task.isCancelled else { return }
        if let group { controller.configureSubtitles(group, for: item) }
    }

    private func seekAndPlay() async {
        guard let player, let item = player.currentItem, !Task.isCancelled else { return }
        if let position = startOver ? 0 : startPosition, startOver || position != 0 {
            let didSeek = await CargoPlaybackStart.seek(player: player, item: item, position: position, mode: session.mode)
            guard !Task.isCancelled, player.currentItem === item, failure == nil else { return }
            guard didSeek else {
                if startOver {
                    controller.fail("The stream could not seek to its beginning.", item: item)
                } else {
                    resumeFailed = true
                }
                return
            }
        }
        isReady = true
        controller.isReconnecting = false
        controller.isAddingSubtitles = false
        player.play()
    }

    /// A long stall can mean the resident restarted. Check the stream then.
    private func watchForStall(now: Date) {
        guard isReady, failure == nil, !completed, let player, let item = player.currentItem,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
            stallStartedAt = nil
            return
        }
        let since = stallStartedAt ?? now
        stallStartedAt = since
        if now.timeIntervalSince(since) >= CargoPlaybackRecovery.stallSeconds {
            handleTrouble(.stalled, item: item)
        }
    }

    /// Checks the stream after a failure, a 410 or a long stall. A gone
    /// session gets a new one at the current position. A resident that does
    /// not answer gets `giveUpSeconds`, then the failure panel names it.
    private func handleTrouble(_ trigger: CargoPlaybackRecovery.Trigger, item: AVPlayerItem) {
        guard recoveryTask == nil, failure == nil, !completed else { return }
        guard let url = URL(string: session.playbackURL) else {
            showFailure(for: item)
            return
        }
        let position = isReady ? controller.positionSeconds : (startPosition ?? 0)
        let recoveries = controller.recoveries
        recoveryTask = Task {
            var sawOutage = false
            let action = await CargoPlaybackRecovery.decide(
                trigger: trigger,
                recoveries: recoveries,
                check: { await CargoPlaybackRecovery.check(url) },
                onWaiting: {
                    sawOutage = true
                    controller.isReconnecting = true
                }
            )
            guard !Task.isCancelled else { return }
            switch action {
            case .recreate:
                controller.isReconnecting = true
                player?.pause()
                // On success the model swaps in a new player view.
                if await onRecover(position) { return }
                controller.isReconnecting = false
                controller.fail("Cargo could not restart this stream. Open the title again.", item: item)
            case .keepPlaying:
                controller.isReconnecting = false
                stallStartedAt = nil
                // The item can fail during the check. That failure fired while the check ran.
                if item.status == .failed {
                    recoveryTask = nil
                    showFailure(for: item)
                    return
                }
            case .fail, .wait:
                controller.isReconnecting = false
                if sawOutage {
                    let name = residentName ?? "your Mac"
                    controller.fail(CargoErrorCopy.cantReachWithHint(name), item: item)
                } else {
                    showFailure(for: item)
                }
            }
            recoveryTask = nil
        }
    }

    private func showFailure(for item: AVPlayerItem) {
        controller.fail(item.error?.localizedDescription ?? "The video could not be played.", item: item)
    }

    private func checkpointPosition() -> Double? {
        if completed { return 0 }
        guard isReady, let position = player?.currentTime().seconds,
              position.isFinite, position >= 0 else { return nil }
        if let lastSavedPosition {
            guard abs(position - lastSavedPosition) >= 1 else { return nil }
        } else if position < 3 {
            return nil
        }
        return position
    }

    private func checkpoint() {
        guard let position = checkpointPosition() else { return }
        let didComplete = completed
        Task {
            if await onCheckpoint(position, didComplete) { lastSavedPosition = position }
        }
    }

}

/// `AVPlayerViewController` with no Cargo controls drawn over it. Next
/// Episode and Cancel are system contextual actions. Sleep Timer is a
/// transport bar menu and Search Subtitles a transport bar item. Episodes is
/// a tab in the info panel.
private struct CargoTVOSSystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let playback: CargoTVOSPlayerController
    let nextEpisodeTitle: String?
    let showsCancel: Bool
    /// The Skip Intro, Skip Credits or Next Episode button of the markers (#334), or nil.
    let skipButtonTitle: String?
    let onSkip: () -> Void
    let sleepTimer: CargoSleepTimer?
    let episodes: [CargoEpisodeKey]
    let currentEpisode: CargoEpisodeKey?
    let onPlayNext: () -> Void
    let onCancel: () -> Void
    let onPlayEpisode: (CargoEpisodeKey) -> Void
    let onSetSleepTimer: (CargoSleepTimerSetting) -> Void
    /// Gets the best subtitle with one tap (cargo#525). Nil hides the item.
    let onBestSubtitle: (() -> Void)?
    /// Opens the subtitle search (cargo#481). Nil hides the item.
    let onSearchSubtitles: (() -> Void)?

    @MainActor
    final class Coordinator: NSObject, @MainActor AVPlayerViewControllerDelegate {
        var playback: CargoTVOSPlayerController

        init(playback: CargoTVOSPlayerController) {
            self.playback = playback
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            didSelect option: AVMediaSelectionOption?,
            in group: AVMediaSelectionGroup
        ) {
            playback.userSelectedMediaOption(option, in: group)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(playback: playback) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        // Match the display to the frame rate and dynamic range of the file.
        controller.appliesPreferredDisplayCriteriaAutomatically = true
        controller.transportBarIncludesTitleView = true
        if episodes.count > 1, currentEpisode != nil {
            let list = UIHostingController(rootView: CargoTVOSEpisodesTab(
                episodes: episodes, current: currentEpisode, onPlay: onPlayEpisode
            ))
            list.title = "Episodes"
            controller.customInfoViewControllers = [list]
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.playback = playback
        if controller.player !== player { controller.player = player }
        var menuItems: [UIMenuElement] = []
        // The system owns the Subtitles menu. Get Best Subtitle (cargo#525) and
        // Search Subtitles (cargo#481) sit next to it as two items: the best match is one tap.
        if let onBestSubtitle {
            menuItems.append(UIAction(
                title: CargoSubtitleSearch.bestTitle, image: UIImage(systemName: CargoSubtitleSearch.bestSymbol)
            ) { _ in onBestSubtitle() })
        }
        if let onSearchSubtitles {
            menuItems.append(UIAction(
                title: CargoSubtitleSearch.transportTitle, image: UIImage(systemName: CargoSubtitleSearch.symbol)
            ) { _ in onSearchSubtitles() })
        }
        menuItems.append(sleepTimerMenu())
        controller.transportBarCustomMenuItems = menuItems
        var actions: [UIAction] = []
        if let skipButtonTitle {
            actions.append(UIAction(title: skipButtonTitle, image: UIImage(systemName: "forward.fill")) { _ in
                onSkip()
            })
        }
        if let nextEpisodeTitle {
            actions.append(UIAction(title: nextEpisodeTitle, image: UIImage(systemName: "forward.end.fill")) { _ in
                onPlayNext()
            })
        }
        if showsCancel {
            actions.append(UIAction(title: "Cancel", image: UIImage(systemName: "xmark")) { _ in
                onCancel()
            })
        }
        guard controller.contextualActions.map(\.title) != actions.map(\.title) else { return }
        controller.contextualActions = actions
    }

    /// Off plus the choices a remote offers. The mark follows the running timer.
    private func sleepTimerMenu() -> UIMenu {
        let active: CargoSleepTimerSetting? = switch sleepTimer {
        case nil: .off
        case let timer? where timer.atEndOfItem: .endOfItem
        default: nil
        }
        let children = ([CargoSleepTimerSetting.off] + CargoSleepTimerSetting.menuChoices).map { setting in
            UIAction(title: setting.title, state: setting == active ? .on : .off) { _ in
                onSetSleepTimer(setting)
            }
        }
        return UIMenu(title: "Sleep Timer", image: UIImage(systemName: "moon.zzz"), children: children)
    }
}

/// The Episodes tab: the Library episodes of the season that plays now.
private struct CargoTVOSEpisodesTab: View {
    let episodes: [CargoEpisodeKey]
    let current: CargoEpisodeKey?
    let onPlay: (CargoEpisodeKey) -> Void

    var body: some View {
        List(episodes, id: \.self) { key in
            Button {
                onPlay(key)
            } label: {
                HStack {
                    Text("Episode \(key.episode)")
                    Spacer()
                    if key == current {
                        Label("Playing", systemImage: "play.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(key == current)
        }
    }
}
