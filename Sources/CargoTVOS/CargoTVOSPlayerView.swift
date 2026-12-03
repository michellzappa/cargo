import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI
import UIKit

/// The full-screen player. The system player UI owns the transport bar,
/// scrubbing, the info panel and the subtitle and audio menus. Cargo adds
/// the title metadata, the Next Episode action near the end, and its
/// panels for a failure or a resume that cannot seek yet.
struct CargoTVOSPlayerView: View {
    let controller: CargoTVOSPlayerController
    let startPosition: Double?
    let artworkURL: URL?
    let overview: String?
    let nextEpisode: CargoEpisodeKey?
    let onCheckpoint: (Double, Bool) async -> Bool
    let onPlayNext: () -> Void
    /// Who watches, and who it switches to. The transport bar has one button for it.
    let audience: CargoAudienceID
    let audienceNames: CargoAudienceNames
    let onSwitchAudience: (CargoAudienceID) -> Void
    let onFinish: () async -> Void
    let onClose: () -> Void

    @State private var isPreparingResume = false
    @State private var resumeFailed = false
    @State private var lastSavedPosition: Double?
    @State private var showsUpNext = false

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

            if let player {
                CargoTVOSSystemPlayer(
                    player: player,
                    nextEpisodeTitle: showsUpNext ? nextEpisode.map { "Play \($0.label)" } : nil,
                    onPlayNext: onPlayNext,
                    audienceTitle: "Watching: \(audienceNames.name(for: audience)). Switch to \(audienceNames.name(for: audience.next()))",
                    onSwitchAudience: { onSwitchAudience(audience.next()) }
                )
                .ignoresSafeArea()
                .onReceive(NotificationCenter.default.publisher(
                    for: AVPlayerItem.didPlayToEndTimeNotification,
                    object: player.currentItem
                )) { _ in
                    completed = true
                    // The sleep timer for "End of this episode" is done: the player closes next.
                    controller.sleepTimer = nil
                    checkpoint()
                    // Back to the title page. Its main button now offers the next episode.
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        if completed { onClose() }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: AVPlayerItem.failedToPlayToEndTimeNotification,
                    object: player.currentItem
                )) { _ in
                    failure = player.currentItem?.error?.localizedDescription ?? "The video could not be played."
                }
            }

            // The audience stays visible. The transport bar button switches it.
            VStack {
                HStack {
                    Spacer()
                    Label(audienceNames.name(for: audience), systemImage: audience.isShared ? "person.2.fill" : "person.fill")
                        .font(.cargoMetadata)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.top, 40)
                        .padding(.trailing, 60)
                }
                Spacer()
            }
            .allowsHitTesting(false)

            if let banner = controller.bannerText {
                VStack {
                    Text(banner)
                        .font(.cargoMetadata)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 16)
                        .glassEffect(.regular, in: Capsule())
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
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
            } else if resumeFailed {
                VStack(spacing: 20) {
                    Text("The saved position is still buffering.")
                        .font(.cargoSection)
                    HStack(spacing: 28) {
                        Button("Try Resume Again") {
                            resumeFailed = false
                            Task { await seekAndPlay() }
                        }
                        .cargoPrimaryButtonStyle()
                        Button("Start Over") {
                            resumeFailed = false
                            Task { await startFromBeginning() }
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
                .padding(56)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
            } else if !isReady {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(isPreparingResume ? "Preparing to Resume…" : "Opening \(session.title)…")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: session.id) { await preparePlayer() }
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
        isPreparingResume = startPosition != nil
        let asset = AVURLAsset(url: url)
        let group = try? await asset.loadMediaSelectionGroup(for: .legible)
        let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        guard !Task.isCancelled else { return }
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.allowsExternalPlayback = false
        controller.subtitleGroup = group
        controller.audioGroup = audible
        controller.player = newPlayer
        if subtitlePreference != .system, let group {
            applySubtitlePreference(subtitlePreference, to: item, in: group)
        }
        Task { await applyExternalMetadata(to: item) }
        await seekAndPlay()
    }

    private func seekAndPlay() async {
        guard let player, let item = player.currentItem else { return }
        if let position = startPosition, position > 0 {
            let target = CMTime(seconds: position, preferredTimescale: 600)
            if session.mode == .hls {
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(15))
                while !item.seekableTimeRanges.contains(where: {
                    let range = $0.timeRangeValue
                    return target >= range.start && target < range.end
                }) {
                    guard !Task.isCancelled else { return }
                    if clock.now >= deadline {
                        resumeFailed = true
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
            let didSeek = await player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
            guard !Task.isCancelled else { return }
            guard didSeek else {
                resumeFailed = true
                return
            }
        }
        isReady = true
        isPreparingResume = false
        player.play()
    }

    private func startFromBeginning() async {
        guard let player else { return }
        let didSeek = await player.seek(to: .zero)
        guard didSeek else {
            failure = "The stream could not seek to its beginning."
            return
        }
        isReady = true
        player.play()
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
/// Episode is a system contextual action.
private struct CargoTVOSSystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let nextEpisodeTitle: String?
    let onPlayNext: () -> Void
    let audienceTitle: String
    let onSwitchAudience: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        if controller.transportBarCustomMenuItems.first?.title != audienceTitle {
            controller.transportBarCustomMenuItems = [
                UIAction(title: audienceTitle, image: UIImage(systemName: "person.2.fill")) { _ in onSwitchAudience() }
            ]
        }
        if let nextEpisodeTitle {
            guard controller.contextualActions.first?.title != nextEpisodeTitle else { return }
            let action = UIAction(title: nextEpisodeTitle, image: UIImage(systemName: "forward.end.fill")) { _ in
                onPlayNext()
            }
            controller.contextualActions = [action]
        } else if !controller.contextualActions.isEmpty {
            controller.contextualActions = []
        }
    }
}
