import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI

struct CargoTVOSPlayerView: View {
    let controller: CargoTVOSPlayerController
    let startPosition: Double?
    let onCheckpoint: (Double, Bool) async -> Bool
    let onFinish: () async -> Void
    let onClose: () -> Void

    @State private var isPreparingResume = false
    @State private var resumeFailed = false
    @State private var lastSavedPosition: Double?

    private var session: CargoRemotePlaybackSession { controller.session }
    private var player: AVPlayer? { controller.player }
    private var subtitleGroup: AVMediaSelectionGroup? { controller.subtitleGroup }
    private var subtitleOptions: [AVMediaSelectionOption] { controller.subtitleOptions }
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

    private var playbackTitle: String {
        guard let season = session.season, let episode = session.episode else { return session.title }
        return "\(session.title)  ·  \(String(format: "S%02d E%02d", season, episode))"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVPlayerItem.didPlayToEndTimeNotification,
                        object: player.currentItem
                    )) { _ in
                        completed = true
                        checkpoint()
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

            VStack(spacing: 0) {
                HStack(spacing: 24) {
                    Button(action: onClose) {
                        Label("Done", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)

                    Text(playbackTitle)
                        .font(.headline)
                        .lineLimit(1)

                    Spacer()

                    if subtitleGroup != nil {
                        subtitleMenu
                    }
                }
                .padding(.horizontal, 56)
                .padding(.top, 36)

                Spacer()
            }

            if let banner = controller.bannerText {
                VStack {
                    Text(banner)
                        .font(.headline)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 14)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 120)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if let failure {
                VStack(spacing: 18) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Color.cargoTVOSAccent)
                    Text("Can’t Play This Title")
                        .font(.title2.weight(.semibold))
                    Text(failure)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 700)
                    Button("Done", action: onClose)
                        .buttonStyle(.borderedProminent)
                }
                .padding(48)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            } else if resumeFailed {
                VStack(spacing: 20) {
                    Text("The saved position is still buffering.")
                        .font(.title3)
                    Button("Try Resume Again") {
                        resumeFailed = false
                        Task { await seekAndPlay() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Start from Beginning") {
                        resumeFailed = false
                        Task { await startFromBeginning() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(42)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            } else if !isReady {
                ProgressView(isPreparingResume ? "Preparing to Resume…" : "Opening Cargo Stream…")
                    .padding(26)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .task(id: session.id) { await preparePlayer() }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            if player?.timeControlStatus == .playing { checkpoint() }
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

    private var subtitleMenu: some View {
        Menu {
            Button {
                chooseSubtitle(.system)
            } label: {
                subtitleLabel("System default", selected: subtitlePreference == .system)
            }
            Button {
                chooseSubtitle(.off)
            } label: {
                subtitleLabel("Off", selected: subtitlePreference == .off)
            }
            .disabled(!(subtitleGroup?.allowsEmptySelection ?? false))

            ForEach(subtitleOptions.indices, id: \.self) { index in
                let option = subtitleOptions[index]
                if let languageCode = CargoPlaybackSubtitlePreference.languageCode(from: option.extendedLanguageTag) {
                    Button {
                        chooseSubtitle(.language(languageCode))
                    } label: {
                        subtitleLabel(
                            option.displayName,
                            selected: subtitlePreference == .language(languageCode)
                        )
                    }
                }
            }
        } label: {
            Label("Subtitles", systemImage: "captions.bubble")
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func subtitleLabel(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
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

    private func chooseSubtitle(_ preference: CargoPlaybackSubtitlePreference) {
        subtitlePreferenceValue = preference.storageValue
        guard let item = player?.currentItem, let subtitleGroup else { return }
        applySubtitlePreference(preference, to: item, in: subtitleGroup)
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
