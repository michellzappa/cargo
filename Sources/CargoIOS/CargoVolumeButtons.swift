import AVFoundation
import MediaPlayer
import SwiftUI

/// Turns the side buttons of the iPhone into volume steps for a screen (#521).
///
/// iOS reports no button press, only its own volume. So this view reads each volume change as
/// one step and puts the volume back. The system volume view keeps the system bezel away. The
/// iPhone volume returns to its old level when the view goes.
struct CargoVolumeButtons: UIViewRepresentable {
    /// +1 for volume up, -1 for volume down.
    let onStep: @MainActor (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.clipsToBounds = true
        context.coordinator.onStep = onStep
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        context.coordinator.onStep = onStep
    }

    static func dismantleUIView(_ view: MPVolumeView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var onStep: @MainActor (Int) -> Void = { _ in }
        private weak var view: MPVolumeView?
        private var observation: NSKeyValueObservation?
        private var original: Float = 0.5
        /// The level that the observer goes back to. It leaves room for both buttons.
        private var anchor: Float = 0.5
        private var startTask: Task<Void, Never>?

        func start(_ view: MPVolumeView) {
            self.view = view
            let session = AVAudioSession.sharedInstance()
            // Ambient and mixing: the remote never stops the music of another app.
            try? session.setCategory(.ambient, options: .mixWithOthers)
            try? session.setActive(true)
            original = session.outputVolume
            anchor = min(max(original, 0.1), 0.9)
            startTask = Task { [weak self] in
                // The slider of the volume view exists only after layout.
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                self.set(self.anchor)
                self.observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
                    guard let value = change.newValue else { return }
                    Task { @MainActor in self?.volumeChanged(to: value) }
                }
            }
        }

        func stop() {
            startTask?.cancel()
            observation?.invalidate()
            observation = nil
            set(original)
        }

        private func volumeChanged(to value: Float) {
            // Putting the volume back reports a change too.
            guard observation != nil, abs(value - anchor) > 0.01 else { return }
            onStep(value > anchor ? 1 : -1)
            set(anchor)
        }

        private func set(_ value: Float) {
            let slider = view?.subviews.compactMap { $0 as? UISlider }.first
            if let slider, abs(slider.value - value) > 0.001 { slider.value = value }
        }
    }
}
