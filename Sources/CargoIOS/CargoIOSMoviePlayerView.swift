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
    /// Who watches. Nil means Me.
    var audience: CargoAudienceID? = nil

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
                    session = loaded
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
            .fullScreenCover(item: $session) { loaded in
                CargoIOSMoviePlayerView(
                    session: loaded, startPosition: startPosition, request: openedRequest,
                    onCheckpoint: { position, completed in
                        await model.savePlaybackPosition(loaded, position: position, completed: completed)
                    },
                    onFinish: { await model.closePlayback(loaded) },
                    onClose: { session = nil },
                    onSwitchAudience: { audience, position in
                        guard var next = openedRequest else { return }
                        next.audience = audience
                        next.startPosition = position > 0 ? position : nil
                        session = nil
                        request = next
                    }
                )
            }
            .alert("Can’t Start Playback", isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
    }
}

struct CargoIOSMoviePlayerView: View {
    let session: CargoRemotePlaybackSession
    let startPosition: Double?
    /// What this player opened. It lets Send to move the title to a screen.
    var request: CargoPlaybackRequest?
    let onCheckpoint: (Double, Bool) async -> Bool
    let onFinish: () async -> Void
    let onClose: () -> Void
    /// Plays the same title again for another audience, from the current position.
    var onSwitchAudience: ((CargoAudienceID, Double) -> Void)?

    @Environment(CargoClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var sleepTimer: CargoSleepTimer?
    @State private var player: AVPlayer?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var subtitleTracks: [CargoIOSSubtitleTrack] = []
    @State private var ready = false
    @State private var itemReady = false
    @State private var resumeAttempt = 0
    @State private var resumeFailed = false
    @State private var completed = false
    @State private var isChangingAudience = false
    @State private var lastSavedPosition: Double?
    @State private var failure: String?
    @AppStorage(CargoPlaybackSubtitlePreference.storageKey)
    private var subtitlePreferenceValue = "system"

    private var subtitlePreference: CargoPlaybackSubtitlePreference {
        CargoPlaybackSubtitlePreference(storageValue: subtitlePreferenceValue)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player, let item = player.currentItem {
                    CargoAVKitMoviePlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(ready)
                        .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                            if status == .readyToPlay { itemReady = true }
                            if status == .failed { showFailure() }
                        }
                        .onReceive(NotificationCenter.default.publisher(
                            for: AVPlayerItem.failedToPlayToEndTimeNotification,
                            object: item
                        ).receive(on: DispatchQueue.main)) { _ in
                            showFailure()
                        }
                        .onReceive(NotificationCenter.default.publisher(
                            for: AVPlayerItem.didPlayToEndTimeNotification,
                            object: item
                        ).receive(on: DispatchQueue.main)) { _ in
                            completed = true
                            sleepTimer = nil
                            checkpoint()
                        }
                }
                if let failure {
                    ContentUnavailableView("Can’t Start Playback", systemImage: "exclamationmark.triangle", description: Text(failure))
                        .background(Color.black)
                } else if resumeFailed {
                    VStack(spacing: 12) {
                        Text("The saved position is still buffering.")
                        Button("Try Resume Again") {
                            resumeFailed = false
                            resumeAttempt += 1
                        }
                        .buttonStyle(.bordered)
                        Button("Start from Beginning") {
                            resumeFailed = false
                            player?.seek(to: .zero)
                            beginPlayback()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else if !ready {
                    ProgressView(startPosition == nil ? "Opening Player…" : "Preparing to Resume…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle(session.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: onClose)
                }
                ToolbarItem(placement: .principal) {
                    CargoAudienceChip(audience: session.audience, names: model.audienceNames, owner: model.ownerPerson, compact: true) { next in
                        guard !isChangingAudience, let onSwitchAudience else { return }
                        let position = player?.currentTime().seconds ?? 0
                        isChangingAudience = true
                        player?.pause()
                        onSwitchAudience(next, position.isFinite ? position : 0)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                ToolbarItem(placement: .topBarTrailing) { moreMenu }
                if let subtitleGroup {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Section("Subtitle preference") {
                                Button {
                                    chooseSubtitlePreference(.system)
                                } label: {
                                    subtitlePreferenceLabel("System default", selected: subtitlePreference == .system)
                                }
                                Button {
                                    chooseSubtitlePreference(.off)
                                } label: {
                                    subtitlePreferenceLabel("Off", selected: subtitlePreference == .off)
                                }
                                .disabled(!subtitleGroup.allowsEmptySelection)

                                ForEach(subtitleTracks) { track in
                                    Button {
                                        chooseSubtitlePreference(.language(track.languageCode))
                                    } label: {
                                        subtitlePreferenceLabel(
                                            track.title,
                                            selected: subtitlePreference == .language(track.languageCode)
                                        )
                                    }
                                }
                            }
                            if UIAccessibility.isClosedCaptioningEnabled {
                                Text("iPhone caption settings take priority when playback opens.")
                            }
                        } label: {
                            Label("Subtitles", systemImage: "captions.bubble")
                        }
                    }
                }
            }
        }
        .task {
            guard player == nil else { return }
            guard let url = URL(string: session.playbackURL), url.host != nil else {
                failure = "The resident returned an invalid playback address."
                return
            }
            let asset = AVURLAsset(url: url)
            let loadedSubtitleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled else { return }

            let item = AVPlayerItem(asset: asset)
            applySubtitleStyle(to: item)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.allowsExternalPlayback = false
            subtitleGroup = loadedSubtitleGroup
            subtitleTracks = Self.subtitleTracks(in: loadedSubtitleGroup)
            player = newPlayer

            // The automatic track is chosen by AVFoundation. Apply a saved
            // explicit choice only when caption accessibility is not active.
            if subtitlePreference != .system, let loadedSubtitleGroup {
                applySubtitlePreference(
                    subtitlePreference,
                    to: item,
                    in: loadedSubtitleGroup,
                    allowAccessibilityOverride: false
                )
            }
        }
        .task(id: itemReady ? resumeAttempt : nil) { if itemReady, !ready { await seekToStartPosition() } }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            if player?.timeControlStatus == .playing { checkpoint() }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now in
            // The sleep timer pauses this player. The position saves with the next checkpoint.
            if let sleepTimer, sleepTimer.isDue(at: now) {
                self.sleepTimer = nil
                player?.pause()
                checkpoint()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { checkpoint() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.closedCaptioningStatusDidChangeNotification)) { _ in
            if let item = player?.currentItem {
                applySubtitleStyle(to: item)
                if UIAccessibility.isClosedCaptioningEnabled, let subtitleGroup {
                    item.selectMediaOptionAutomatically(in: subtitleGroup)
                }
            }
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

    /// Sleep timer and Send to for this local player.
    private var moreMenu: some View {
        Menu {
            Menu {
                ForEach(CargoSleepTimerSetting.menuChoices, id: \.self) { choice in
                    Button(choice == .endOfItem ? (session.season == nil ? "End of this movie" : choice.title) : choice.title) {
                        sleepTimer = CargoSleepTimer(choice, now: Date())
                    }
                }
                if sleepTimer != nil {
                    Button("Turn Off", role: .destructive) { sleepTimer = nil }
                }
            } label: {
                Label(sleepTimer?.label(at: Date()) ?? "Sleep Timer", systemImage: "moon.zzz")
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
        }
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

    private func seekToStartPosition() async {
        guard let player, let item = player.currentItem else { return }
        if let position = startPosition {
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
        beginPlayback()
    }

    private func beginPlayback() {
        ready = true
        player?.play()
    }

    private func checkpointPosition() -> Double? {
        if completed { return 0 }
        guard !isChangingAudience, ready, let position = player?.currentTime().seconds,
              position.isFinite, position >= 0 else { return nil }
        if let lastSavedPosition {
            guard abs(position - lastSavedPosition) >= 1 else { return nil }
        } else if position < 3 {
            // Opening a movie and backing out leaves its earlier position intact.
            return nil
        }
        return position
    }

    private func checkpoint() {
        guard let position = checkpointPosition() else { return }
        let didComplete = completed
        Task {
            if await onCheckpoint(position, didComplete) {
                lastSavedPosition = position
            }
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

    private func chooseSubtitlePreference(_ preference: CargoPlaybackSubtitlePreference) {
        // AVPlayerItem.mediaSelectionDidChangeNotification reports a selection
        // change but not its source. Persist only this explicit menu action.
        subtitlePreferenceValue = preference.storageValue
        guard let item = player?.currentItem, let subtitleGroup else { return }
        applySubtitlePreference(
            preference,
            to: item,
            in: subtitleGroup,
            allowAccessibilityOverride: true
        )
    }

    private func applySubtitlePreference(
        _ preference: CargoPlaybackSubtitlePreference,
        to item: AVPlayerItem,
        in group: AVMediaSelectionGroup,
        allowAccessibilityOverride: Bool
    ) {
        guard allowAccessibilityOverride || !UIAccessibility.isClosedCaptioningEnabled else { return }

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

    @ViewBuilder
    private func subtitlePreferenceLabel(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private static func subtitleTracks(in group: AVMediaSelectionGroup?) -> [CargoIOSSubtitleTrack] {
        guard let group else { return [] }
        var seenLanguages = Set<String>()
        return group.options.compactMap { option in
            guard let languageCode = CargoPlaybackSubtitlePreference.languageCode(from: option.extendedLanguageTag),
                  seenLanguages.insert(languageCode).inserted
            else {
                return nil
            }
            return CargoIOSSubtitleTrack(languageCode: languageCode, title: option.displayName)
        }
    }

    private func showFailure() {
        player?.pause()
        failure = session.expiresAt <= Date()
            ? "Playback expired. Close the player and open the title again."
            : "Check the connection to your Cargo Mac, then open the title again."
    }
}

private struct CargoIOSSubtitleTrack: Identifiable {
    let languageCode: String
    let title: String

    var id: String { languageCode }
}

private struct CargoAVKitMoviePlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = .resizeAspect
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
