import AVKit
import CargoRemoteKit
import Combine
import CoreMedia
import SwiftUI
import UIKit

struct CargoIOSMoviePlayerView: View {
    let session: CargoRemotePlaybackSession
    var onClose: () -> Void = {}

    @State private var player: AVPlayer?
    @State private var ready = false
    @State private var failure: String?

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
            }
        }
        .task {
            guard player == nil else { return }
            guard let url = URL(string: session.playbackURL), url.host != nil else {
                failure = "The resident returned an invalid playback address."
                return
            }
            let item = AVPlayerItem(url: url)
            applySubtitleStyle(to: item)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.allowsExternalPlayback = false
            player = newPlayer
            newPlayer.play()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.closedCaptioningStatusDidChangeNotification)) { _ in
            if let item = player?.currentItem { applySubtitleStyle(to: item) }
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

    private func showFailure() {
        player?.pause()
        failure = session.expiresAt <= Date()
            ? "Playback expired. Close the player and open the movie again."
            : "Check the connection to your Cargo Mac, then open the movie again."
    }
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
