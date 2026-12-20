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
    /// Reads the titles, stills and text of the season that plays. Nil for a movie or a video.
    let loadSeason: () async -> CargoIMDbLiteSeason?
    let onPlayEpisode: (CargoEpisodeKey) -> Void
    let onCheckpoint: (Double, Bool) async -> Bool
    let onPlayNext: () -> Void
    /// Opens a new session for the same item at a position. False: refused.
    let onRecover: (Double) async -> Bool
    /// The subtitle search of a Library file (cargo#481). Nil hides it.
    let subtitleSearch: CargoSubtitleSearchService?
    /// Opens a new session at a position for a new subtitle or audio track, and shows
    /// the message while it opens. False: refused.
    let onReload: (Double, String) async -> Bool
    let onFinish: () async -> Void
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var season: CargoIMDbLiteSeason?
    @State private var itemReady = false
    @State private var resumeAttempt = 0
    @State private var resumeFailed = false
    @State private var startOver = false
    @State private var lastSavedPosition: Double?
    /// Held by the view: a timer made in `body` restarts with every redraw and never fires.
    @State private var checkpointClock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()
    @State private var secondClock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var showsUpNext = false
    @State private var autoplayStarted = false
    @State private var autoplayCountdown: Int?
    @State private var showsOpening = false
    @State private var stallStartedAt: Date?
    @State private var recoveryTask: Task<Void, Never>?
    /// The open subtitle download, and the line over the video while it works.
    @State private var subtitleDownload: Task<Void, Never>?
    @State private var subtitleProgress: String?
    /// Set from a saved subtitle or a picked audio track until the new session replaces this player.
    @State private var reloadingWith: String?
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
        let place = "Season \(season), Episode \(episode)"
        return [place, episodeDetail?.title].compactMap { $0 }.joined(separator: CargoTitleLine.separator)
    }
    /// The metadata of the episode that plays, once the season has loaded.
    private var episodeDetail: CargoIMDbLiteEpisode? {
        season?.episodes.first { $0.episodeNumber == session.episode }
    }
    /// The Library episodes of the season, with the metadata of each one.
    private var episodeCards: [CargoIMDbLiteEpisode] {
        guard let number = session.season else { return [] }
        let inLibrary = Set(seasonEpisodes.map(\.episode))
        return CargoIMDbLiteEpisode.seasonEpisodes(
            season: number, metadata: season?.episodes ?? [], libraryNumbers: Array(inLibrary)
        )
        .filter { inLibrary.contains($0.episodeNumber) }
    }
    /// The text of the Info tab: the air date and the rating, then the story of the episode or the movie.
    private var infoDescription: String? {
        guard let episodeDetail else { return overview }
        let facts = [
            episodeDetail.airDate.map { "Aired \($0)" },
            episodeDetail.tmdbRating.flatMap { $0 > 0 ? "TMDB \($0.formatted(.number.precision(.fractionLength(1))))" : nil }
        ]
        .compactMap { $0 }
        .joined(separator: CargoTitleLine.separator)
        return [facts, episodeDetail.overview ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player, let item = player.currentItem {
                if isReady, failure == nil {
                    CargoTVOSSystemPlayer(
                        player: player,
                        playback: controller,
                        nextEpisodeTitle: showsUpNext ? nextEpisode.map { "Play \($0.label)" } : nil,
                        skipButtonTitle: controller.skipPlayback.button.flatMap { button in
                            // The Up Next action already plays the next episode.
                            button.playsNextEpisode && showsUpNext ? nil : button.label
                        },
                        onSkip: { controller.skipPlayback.pressButton() },
                        episodes: episodeCards,
                        currentEpisode: session.season.flatMap { season in
                            session.episode.map { CargoEpisodeKey(season: season, episode: $0) }
                        },
                        onPlayNext: onPlayNext,
                        onPlayEpisode: onPlayEpisode,
                        audioTracks: session.audioTracks ?? [],
                        selectedAudioTrack: session.audioTrack,
                        onSelectAudio: { track in
                            if reloadingWith == nil, track != session.audioTrack { useAudio(track: track) }
                        },
                        subtitleChoices: subtitleChoices,
                        onChooseSubtitle: { controller.selectSubtitle(trackID: $0) },
                        onDownloadSubtitles: downloadSubtitlesAction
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

            if controller.isMuted {
                Label(CargoSoundText.muted, systemImage: "speaker.slash.fill")
                    .font(.cargoMetadata)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 16)
                    .cargoPanel(in: Capsule())
                    .padding(60)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
            }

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

            if let autoplayCountdown, nextEpisode != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("Next episode in \(autoplayCountdown) s")
                            .font(.cargoSection)
                            .padding(.horizontal, 40)
                            .padding(.vertical, 24)
                            .cargoPanel(in: Capsule())
                    }
                }
                .padding(.horizontal, 60)
                // Above the system's Play button, which sits in the bottom right corner.
                .padding(.bottom, 220)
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
            } else if let message = subtitleProgress ?? reloadingWith
                        ?? (controller.isReconnecting ? controller.reloadMessage : nil) {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(message)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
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
            controller.onUseAudio = { useAudio(track: $0) }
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
        .task(id: session.id) { season = await loadSeason() }
        .task(id: MetadataKey(item: player?.currentItem, hasEpisode: episodeDetail != nil)) {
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
        .onReceive(checkpointClock) { _ in
            if player?.timeControlStatus == .playing { checkpoint() }
        }
        // The Home button leaves the player on screen: save before the system can end the app.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { checkpoint() }
        }
        .onReceive(secondClock) { now in
            updateUpNext()
            watchForStall(now: now)
        }
        .onDisappear {
            recoveryTask?.cancel()
            subtitleDownload?.cancel()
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

    /// The tracks of the Subtitles menu. None while a new session opens.
    private var subtitleChoices: [CargoSubtitleChoice] {
        guard reloadingWith == nil else { return [] }
        return CargoSubtitleChoice.make(names: controller.subtitleNames, selectedID: controller.selectedSubtitleID)
    }

    /// The Download item of the menu, or nil when this title has no search.
    private var downloadSubtitlesAction: ((UIViewController) -> Void)? {
        guard let subtitleSearch, reloadingWith == nil else { return nil }
        return { downloadSubtitles(subtitleSearch, from: $0) }
    }

    /// The video pauses while the person picks. The resident saves the pick next to the
    /// file. A running stream cannot add a track, so a new session at the same position
    /// carries it, and the saved choice of language makes the new player select it.
    private func downloadSubtitles(_ service: CargoSubtitleSearchService, from presenter: UIViewController) {
        guard subtitleDownload == nil else { return }
        let resumes = player?.timeControlStatus != .paused
        controller.pause()
        subtitleDownload = Task {
            let download = CargoTVOSSubtitleDownload(service: service, progress: { subtitleProgress = $0 })
            let saved = await download.run(from: presenter)
            subtitleDownload = nil
            guard !Task.isCancelled else { return }
            if let saved {
                useSubtitle(language: saved.language)
            } else if resumes {
                controller.resume()
            }
        }
    }

    /// The one copy of the reload for a new subtitle: the download and the
    /// remote `useSubtitle` command (cargo#523) both call it.
    private func useSubtitle(language: String) {
        controller.preferSubtitleLanguage(language)
        reload(CargoSubtitleSearch.adding)
    }

    /// Streams another audio track of the file. The pick holds for this title.
    private func useAudio(track: Int) {
        CargoSessionAudio.remember(track, for: controller.choiceKey)
        reload(CargoAudioTracks.switching)
    }

    /// A running stream cannot change its tracks: a new session at the same position.
    private func reload(_ message: String) {
        let position = controller.positionSeconds
        reloadingWith = message
        controller.pause()
        Task {
            if await onReload(position, message) { return }
            // No new session: the change shows on the next play.
            reloadingWith = nil
            controller.resume()
        }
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
        if let infoDescription, !infoDescription.isEmpty {
            metadata.append(Self.metadataItem(.commonIdentifierDescription, value: infoDescription as NSString))
        }
        if !genres.isEmpty {
            metadata.append(Self.metadataItem(.quickTimeMetadataGenre, value: genres.joined(separator: ", ") as NSString))
        }
        if let contentRating, !contentRating.isEmpty {
            metadata.append(Self.metadataItem(.iTunesMetadataContentRating, value: contentRating as NSString))
        }
        item.externalMetadata = metadata
        guard let artworkURL = CargoTVOSTheme.imageURL(episodeDetail?.stillURL, width: "w780") ?? artworkURL,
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

    /// The player item gets its metadata again when the episode metadata arrives.
    private struct MetadataKey: Equatable {
        let item: AVPlayerItem?
        let hasEpisode: Bool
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
        // With automatic criteria on, AVPlayer applied them again about 1 s after play and cleared the
        // subtitle that `configureSubtitles` picked (traced on the device, 2026-12-20).
        newPlayer.appliesMediaSelectionCriteriaAutomatically = false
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
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
        let names = await CargoScreenTracks.names(of: group)
        guard !Task.isCancelled else { return }
        controller.configureSubtitles(group, names: names, for: item)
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
        controller.reloadMessage = nil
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
/// Episode is a system contextual action, and Back stops its countdown. Subtitles and
/// Audio are transport bar menus. Episodes is a tab in
/// the info panel.
private struct CargoTVOSSystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let playback: CargoTVOSPlayerController
    let nextEpisodeTitle: String?
    /// The Skip Intro, Skip Credits or Next Episode button of the markers (#334), or nil.
    let skipButtonTitle: String?
    let onSkip: () -> Void
    let episodes: [CargoIMDbLiteEpisode]
    let currentEpisode: CargoEpisodeKey?
    let onPlayNext: () -> Void
    let onPlayEpisode: (CargoEpisodeKey) -> Void
    /// The audio tracks of the file, when the stream carries one of several.
    let audioTracks: [CargoRemoteAudioTrack]
    let selectedAudioTrack: Int?
    let onSelectAudio: (Int) -> Void
    /// Every subtitle of the title by name (cargo#481), and the pick. Nil is Off.
    let subtitleChoices: [CargoSubtitleChoice]
    let onChooseSubtitle: (String?) -> Void
    /// Opens the download sheets over the player. Nil hides the item.
    let onDownloadSubtitles: ((UIViewController) -> Void)?

    @MainActor
    final class Coordinator: NSObject, @MainActor AVPlayerViewControllerDelegate {
        var playback: CargoTVOSPlayerController
        /// What the transport bar menus show now. A new menu would close an open one.
        var menuState: [String] = []
        var episodesTab: UIHostingController<CargoTVOSEpisodesTab>?
        var shownEpisodes: [CargoIMDbLiteEpisode] = []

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
            let tab = UIHostingController(rootView: episodesView)
            tab.title = "Episodes"
            tab.view.backgroundColor = .clear
            tab.preferredContentSize = CGSize(width: 0, height: CargoTVOSEpisodesTab.height)
            context.coordinator.episodesTab = tab
            context.coordinator.shownEpisodes = episodes
            controller.customInfoViewControllers = [tab]
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.playback = playback
        if controller.player !== player { controller.player = player }
        if let tab = context.coordinator.episodesTab, context.coordinator.shownEpisodes != episodes {
            context.coordinator.shownEpisodes = episodes
            tab.rootView = episodesView
        }
        updateMenus(of: controller, coordinator: context.coordinator)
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
        guard controller.contextualActions.map(\.title) != actions.map(\.title) else { return }
        controller.contextualActions = actions
    }

    private var episodesView: CargoTVOSEpisodesTab {
        CargoTVOSEpisodesTab(episodes: episodes, current: currentEpisode, onPlay: onPlayEpisode)
    }

    private func updateMenus(of controller: AVPlayerViewController, coordinator: Coordinator) {
        let showsSubtitles = !subtitleChoices.isEmpty || onDownloadSubtitles != nil
        let state = subtitleChoices.map { "\($0.title) \($0.detail ?? "") \($0.isSelected)" }
            + audioTracks.map { "\($0.id) \($0.label)" }
            + ["\(selectedAudioTrack ?? -1)", "\(onDownloadSubtitles != nil)"]
        guard coordinator.menuState != state else { return }
        coordinator.menuState = state
        // The Subtitles menu lists every track by name, so the system button goes away.
        // AVKit has no switch for the button: a filter that no track passes is the one way.
        controller.allowedSubtitleOptionLanguages = showsSubtitles ? ["zxx"] : nil
        var items: [UIMenuElement] = []
        if showsSubtitles { items.append(subtitleMenu(of: controller)) }
        if audioTracks.count > 1 { items.append(audioMenu()) }
        controller.transportBarCustomMenuItems = items
    }

    /// One flat list: AVKit ignores a menu inside a player menu.
    private func subtitleMenu(of controller: AVPlayerViewController) -> UIMenu {
        var children: [UIAction] = []
        if !subtitleChoices.isEmpty {
            let isOff = !subtitleChoices.contains(where: \.isSelected)
            children.append(UIAction(title: CargoSubtitleSearch.offTitle, state: isOff ? .on : .off) { _ in
                onChooseSubtitle(nil)
            })
            children += subtitleChoices.map { choice in
                UIAction(title: choice.title, subtitle: choice.detail, state: choice.isSelected ? .on : .off) { _ in
                    onChooseSubtitle(choice.id)
                }
            }
        }
        if let onDownloadSubtitles {
            children.append(UIAction(
                title: CargoSubtitleSearch.downloadItem, image: UIImage(systemName: "arrow.down.circle")
            ) { [weak controller] _ in
                if let controller { onDownloadSubtitles(controller) }
            })
        }
        return UIMenu(
            title: CargoSubtitleSearch.sheetTitle, image: UIImage(systemName: "captions.bubble"), children: children
        )
    }

    private func audioMenu() -> UIMenu {
        let children = audioTracks.map { track in
            UIAction(title: track.label, state: track.id == selectedAudioTrack ? .on : .off) { _ in
                onSelectAudio(track.id)
            }
        }
        return UIMenu(
            title: CargoAudioTracks.menuTitle, image: UIImage(systemName: CargoAudioTracks.symbol), children: children
        )
    }
}

/// The Episodes tab: the Library episodes of the season that plays now, as a row of stills.
private struct CargoTVOSEpisodesTab: View {
    static let height: CGFloat = 340
    private static let cardWidth: CGFloat = 323

    let episodes: [CargoIMDbLiteEpisode]
    let current: CargoEpisodeKey?
    let onPlay: (CargoEpisodeKey) -> Void

    @FocusState private var focused: Int?

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    ForEach(episodes) { episode in
                        card(episode).id(episode.episodeNumber)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .defaultFocus($focused, current?.episode)
            .onAppear {
                if let current { reader.scrollTo(current.episode, anchor: .center) }
            }
        }
    }

    private func card(_ episode: CargoIMDbLiteEpisode) -> some View {
        let isCurrent = episode.episodeNumber == current?.episode
        let name = episode.title == "Episode \(episode.episodeNumber)"
            ? episode.title : "\(episode.episodeNumber). \(episode.title)"
        return VStack(alignment: .leading, spacing: 14) {
            // The playing episode keeps its focus place. Selecting it does nothing.
            Button {
                if !isCurrent { onPlay(CargoEpisodeKey(season: episode.seasonNumber, episode: episode.episodeNumber)) }
            } label: {
                CargoTVOSArtwork(url: CargoTVOSTheme.imageURL(episode.stillURL, width: "w500"), symbol: "tv")
                    .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        if isCurrent {
                            Label("Playing", systemImage: "play.fill")
                                .font(.cargoTileMeta)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.7), in: Capsule())
                                .padding(12)
                        }
                    }
            }
            .buttonStyle(.card)
            .focused($focused, equals: episode.episodeNumber)
            .accessibilityLabel(isCurrent ? "\(name), Playing" : name)
            Text(name)
                .font(.cargoTileMeta)
                .lineLimit(1)
        }
        .frame(width: Self.cardWidth)
    }
}
