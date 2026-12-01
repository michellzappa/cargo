import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI
import UIKit

struct CargoMoviePlaybackRequest: Equatable {
    let itemID: String
}

extension View {
    func cargoMoviePlayback(_ request: Binding<CargoMoviePlaybackRequest?>) -> some View {
        modifier(CargoMoviePlaybackPresentation(request: request))
    }
}

private struct CargoMoviePlaybackPresentation: ViewModifier {
    @Environment(CargoClientModel.self) private var model
    @Binding var request: CargoMoviePlaybackRequest?
    @State private var session: CargoRemotePlaybackSession?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let opening = request else { return }
                defer { if request == opening { request = nil } }
                do {
                    let loaded = try await model.startPlayback(itemID: opening.itemID)
                    guard !Task.isCancelled else {
                        Task { await model.closePlayback(loaded) }
                        return
                    }
                    session = loaded
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
            .fullScreenCover(item: $session) { loaded in
                CargoIOSMoviePlayerView(session: loaded) { session = nil }
                    .onDisappear { Task { await model.closePlayback(loaded) } }
            }
            .alert("Can’t Play Movie", isPresented: Binding(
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
    var onClose: () -> Void = {}

    @State private var player: AVPlayer?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var subtitleTracks: [CargoIOSSubtitleTrack] = []
    @State private var ready = false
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
                        .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                            if status == .readyToPlay { ready = true }
                            if status == .failed { showFailure() }
                        }
                        .onReceive(NotificationCenter.default.publisher(
                            for: AVPlayerItem.failedToPlayToEndTimeNotification,
                            object: item
                        ).receive(on: DispatchQueue.main)) { _ in
                            showFailure()
                        }
                }
                if let failure {
                    ContentUnavailableView("Can’t Play Movie", systemImage: "exclamationmark.triangle", description: Text(failure))
                        .background(Color.black)
                } else if !ready {
                    ProgressView("Opening Movie…")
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
            newPlayer.play()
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
            player?.pause()
            player?.replaceCurrentItem(with: nil)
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
            ? "Playback expired. Close the player and open the movie again."
            : "Check the connection to your Cargo Mac, then open the movie again."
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
