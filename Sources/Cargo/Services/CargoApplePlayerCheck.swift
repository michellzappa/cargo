import AVFoundation
import CargoRemoteKit
import CoreAudio
import os

/// Plays a stream in Apple's own player, muted and with no window (cargo#196).
/// ffmpeg reads streams that AVPlayer rejects, so only AVPlayer can say that a
/// screen would play one. It passes when pictures arrive at the start and again
/// after a seek to the middle.
///
/// Nothing here runs on the main actor. AVPlayer calls such as `currentTime()`
/// can wait on work that does not finish, so a timer answers for a player that
/// stops answering.
enum CargoApplePlayerCheck {
    private typealias Verdict = CargoPlaybackSoak.PlayerCheck

    static func run(url: URL, timeout: Double = 30) async -> CargoPlaybackSoak.PlayerCheck {
        let whole = await watched(url: url, timeout: timeout)
        guard !whole.passed, !AVPlayer.eligibleForHDRPlayback,
              let variant = await hdrVariant(of: url) else { return whole }
        var media = await watched(url: variant, timeout: timeout)
        media.note = "media playlist only: this Mac cannot show HDR"
        return media
    }

    private static func hdrVariant(of url: URL) async -> URL? {
        // A direct file has no playlist, and its bytes must not be read here.
        guard url.path.hasSuffix(".m3u8"), let (data, _) = try? await URLSession.shared.data(from: url),
              let text = String(data: data.prefix(65_536), encoding: .utf8),
              let path = CargoPlaybackSoak.hdrVariant(master: text) else { return nil }
        return URL(string: path, relativeTo: url)?.absoluteURL
    }

    /// One play, with a timer that answers for a player that stops answering.
    private static func watched(url: URL, timeout: Double) async -> CargoPlaybackSoak.PlayerCheck {
        await withCheckedContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Verdict, Never>?>(initialState: continuation)
            let answer: @Sendable (Verdict) -> Void = { verdict in
                let first = waiting.withLock { value in
                    defer { value = nil }
                    return value
                }
                first?.resume(returning: verdict)
            }
            // Longer than the two waits below, so it fires only for a stuck call.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout * 2 + 10) {
                answer(.init(passed: false, reason: "the player did not answer", startSeconds: nil))
            }
            Task.detached { answer(await play(url: url, timeout: timeout)) }
        }
    }

    private static func play(url: URL, timeout: Double) async -> Verdict {
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        // The speaker first, the item second: an item on a new player opens the
        // default output at once.
        let player = AVPlayer()
        player.isMuted = true
        player.audioOutputDeviceUniqueID = builtInSpeaker()
        player.replaceCurrentItem(with: item)
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        let started = Date()
        player.play()
        if let reason = await waitForPictures(player, item: item, output: output, past: 1, timeout: timeout) {
            return .init(passed: false, reason: reason, startSeconds: nil)
        }
        let startSeconds = Date().timeIntervalSince(started)
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 20 else {
            return .init(passed: true, reason: nil, startSeconds: startSeconds)
        }
        let middle = duration / 2
        _ = await player.seek(to: CMTime(seconds: middle, preferredTimescale: 600))
        player.play()
        if let reason = await waitForPictures(player, item: item, output: output, past: middle + 1, timeout: timeout) {
            return .init(passed: false, reason: "after a seek: \(reason)", startSeconds: startSeconds)
        }
        return .init(passed: true, reason: nil, startSeconds: startSeconds)
    }

    /// Nil once the player is past `past` seconds and has handed out a picture.
    private static func waitForPictures(
        _ player: AVPlayer, item: AVPlayerItem, output: AVPlayerItemVideoOutput, past: Double, timeout: Double
    ) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        var sawPicture = false
        while Date() < deadline {
            if item.status == .failed { return describe(item.error) }
            let time = player.currentTime()
            if output.hasNewPixelBuffer(forItemTime: time),
               output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                sawPicture = true
            }
            if sawPicture, time.seconds >= past { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "\(sawPicture ? "playback did not advance" : "no picture") in \(Int(timeout)) s"
    }

    private static func describe(_ error: Error?) -> String {
        guard let error = error as NSError? else { return "the player failed" }
        let under = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", under it \($0.domain) \($0.code)" }
        return "\(error.domain) \(error.code): \(error.localizedDescription)" + (under ?? "")
    }

    /// The default output of a Mac can stop answering (a USB microphone with a
    /// headphone socket, for one), and AVPlayer then never starts. The check is
    /// muted, so it takes the built-in speaker when the Mac has one.
    private static func builtInSpeaker() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let name = "BuiltInSpeakerDevice"
        var uid = name as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &uid) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? name : nil
    }
}
