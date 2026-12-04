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
/// menu, and its panels for a failure or a resume that cannot seek yet.
struct CargoTVOSPlayerView: View {
    let controller: CargoTVOSPlayerController
    let startPosition: Double?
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
    @AppStorage(CargoPlaybackSubtitlePreference.storageKey) private var subtitlePreferenceValue = "system"

    private var subtitlePreference: CargoPlaybackSubtitlePreference {
        CargoPlaybackSubtitlePreference(storageValue: subtitlePreferenceValue)
    }

    private var episodeSubtitle: String? {
        guard let season = session.season, let episode = session.episode else { return nil }
        return "Season \(season), Episode \(episode)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player, let item = player.currentItem {
                if isReady, failure == nil {
                    CargoTVOSSystemPlayer(
                        player: player,
                        nextEpisodeTitle: showsUpNext ? nextEpisode.map { "Play \($0.label)" } : nil,
                        showsCancel: autoplayStarted,
                        sleepTimer: controller.sleepTimer,
                        episodes: seasonEpisodes,
                        currentEpisode: session.season.flatMap { season in
                            session.episode.map { CargoEpisodeKey(season: season, episode: $0) }
                        },
                        onPlayNext: onPlayNext,
                        onCancel: cancelAutoplay,
                        onPlayEpisode: onPlayEpisode,
                        onSetSleepTimer: { controller.setSleepTimer($0) }
                    )
                    .ignoresSafeArea()
                }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .readyToPlay { itemReady = true }
                        if status == .failed { showFailure(for: item) }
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
                        showFailure(for: item)
                    }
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

            // Full screen playback hides every toast except the connection one,
            // shown small and without a button, so it never takes focus.
            CargoTVOSToastHost(compact: true)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 40)
                .allowsHitTesting(false)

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
                        Button("Start Over") {
                            resumeFailed = false
                            startOver = true
                            resumeAttempt += 1
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
                .padding(56)
                .cargoPanel(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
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
        .task(id: session.id) { await preparePlayer() }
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
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            updateUpNext()
        }
        .onDisappear {
            let report = checkpointPosition()
            let didComplete = completed
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            Task {
                if let report { _ = await onCheckpoint(report, didComplete) }
                await onFinish()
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
            failure = "The resident returned an invalid playback address."
            return
        }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.allowsExternalPlayback = false
        if subtitlePreference != .system {
            await loadSubtitles(from: asset, for: item)
        }
        guard !Task.isCancelled else { return }
        controller.player = newPlayer
    }

    private func loadAudio(from asset: AVURLAsset) async {
        let group = try? await asset.loadMediaSelectionGroup(for: .audible)
        guard !Task.isCancelled else { return }
        controller.audioGroup = group
    }

    private func loadSubtitles(from asset: AVURLAsset, for item: AVPlayerItem) async {
        let group = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard !Task.isCancelled else { return }
        controller.subtitleGroup = group
        if subtitlePreference != .system, let group {
            applySubtitlePreference(subtitlePreference, to: item, in: group)
        }
    }

    private func seekAndPlay() async {
        guard let player, let item = player.currentItem, !Task.isCancelled else { return }
        if let position = startOver ? 0 : startPosition, startOver || position != 0 {
            let didSeek = await CargoPlaybackStart.seek(player: player, item: item, position: position, mode: session.mode)
            guard !Task.isCancelled, player.currentItem === item, failure == nil else { return }
            guard didSeek else {
                if startOver {
                    failure = "The stream could not seek to its beginning."
                } else {
                    resumeFailed = true
                }
                return
            }
        }
        isReady = true
        player.play()
    }

    private func showFailure(for item: AVPlayerItem) {
        player?.pause()
        failure = item.error?.localizedDescription ?? "The video could not be played."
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

    private func applySubtitlePreference(
        _ preference: CargoPlaybackSubtitlePreference,
        to item: AVPlayerItem,
        in group: AVMediaSelectionGroup
    ) {
        let resolved = preference.resolved(for: group.options.map(\.extendedLanguageTag))
        switch resolved {
        case .system:
            item.selectMediaOptionAutomatically(in: group)
        case .off:
            if group.allowsEmptySelection {
                item.select(nil, in: group)
            } else {
                item.selectMediaOptionAutomatically(in: group)
            }
        case let .language(languageCode):
            guard let option = group.options.first(where: {
                CargoPlaybackSubtitlePreference.languageCode(from: $0.extendedLanguageTag) == languageCode
            }) else {
                item.selectMediaOptionAutomatically(in: group)
                return
            }
            item.select(option, in: group)
        }
    }
}

/// `AVPlayerViewController` with no Cargo controls drawn over it. Next
/// Episode and Cancel are system contextual actions. Sleep Timer is a
/// transport bar menu. Episodes is a tab in the info panel.
private struct CargoTVOSSystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let nextEpisodeTitle: String?
    let showsCancel: Bool
    let sleepTimer: CargoSleepTimer?
    let episodes: [CargoEpisodeKey]
    let currentEpisode: CargoEpisodeKey?
    let onPlayNext: () -> Void
    let onCancel: () -> Void
    let onPlayEpisode: (CargoEpisodeKey) -> Void
    let onSetSleepTimer: (CargoSleepTimerSetting) -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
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
        if controller.player !== player { controller.player = player }
        controller.transportBarCustomMenuItems = [sleepTimerMenu()]
        var actions: [UIAction] = []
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
