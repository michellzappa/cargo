import AVFoundation
import CargoRemoteKit
import Foundation
import Observation

/// Owns the AVPlayer of one playback session. The player view draws it. The
/// client model reaches it to run remote player commands and to report state.
@MainActor
@Observable
final class CargoTVOSPlayerController {
    let session: CargoRemotePlaybackSession
    let itemID: String
    var player: AVPlayer?
    /// Skips sponsor segments (#308). The toast host of the player draws its toast.
    let skipPlayback = CargoSkipPlayback()
    var subtitleGroup: AVMediaSelectionGroup?
    var audioGroup: AVMediaSelectionGroup?
    var isReady = false
    var completed = false
    var failure: String?
    /// True while the player checks a lost stream or opens a new session
    /// after the resident restarted. The player shows "Reconnecting".
    var isReconnecting = false
    /// New sessions this player opened after the resident lost one.
    var recoveries = 0
    var bannerText: String?
    /// The sleep timer of this screen. A new controller starts with none,
    /// unless the model carries a timed one over from the last episode.
    var sleepTimer: CargoSleepTimer?

    /// Sets or clears the sleep timer and shows it. One rule for the remote
    /// command and the transport bar menu.
    func setSleepTimer(_ setting: CargoSleepTimerSetting) {
        sleepTimer = CargoSleepTimer(setting, now: Date())
        showBanner(sleepTimer.map { "Sleep timer: \($0.label(at: Date()))" } ?? "Sleep timer off")
    }

    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    /// Sends a player failure to the resident log. The model sets it.
    @ObservationIgnored var onFailure: ((CargoPlaybackErrorReport) -> Void)?
    /// Sends the player's buffer, rate and stalls to the resident. The model sets it.
    @ObservationIgnored var onHealth: ((CargoPlaybackHealthReport) -> Void)?
    @ObservationIgnored private var healthMonitor: CargoPlaybackHealthMonitor?

    /// Starts the health reports for the current player and sets its read-ahead.
    func monitorHealth() {
        guard let player else { return }
        let monitor = healthMonitor ?? CargoPlaybackHealthMonitor(sessionID: session.id, platform: "tvOS") { [weak self] report in
            self?.onHealth?(report)
        }
        monitor.attach(player)
        healthMonitor = monitor
    }

    func stopHealthMonitor() {
        healthMonitor?.stop()
    }

    /// Shows the failure and sends it to the resident with its error code.
    func fail(_ message: String, item: AVPlayerItem?) {
        player?.pause()
        guard failure == nil else { return }
        failure = message
        onFailure?(CargoPlaybackErrorReport.make(
            session: session, libraryItemID: itemID, platform: "tvOS", item: item, message: message
        ))
    }

    init(session: CargoRemotePlaybackSession, itemID: String) {
        self.session = session
        self.itemID = itemID
    }

    var subtitleOptions: [AVMediaSelectionOption] { subtitleGroup?.options ?? [] }
    var audioOptions: [AVMediaSelectionOption] { audioGroup?.options ?? [] }

    // MARK: Transport

    func pause() { player?.pause() }

    func resume() {
        guard isReady, failure == nil else { return }
        player?.play()
    }

    func seek(to seconds: Double) async {
        guard let player, isReady, seconds.isFinite else { return }
        var target = max(0, seconds)
        if let duration = durationSeconds, duration > 0 { target = min(target, max(0, duration - 1)) }
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        _ = await player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
    }

    func skip(by seconds: Double) async {
        await seek(to: positionSeconds + seconds)
    }

    // MARK: Tracks

    func selectSubtitle(trackID: String?) {
        guard let item = player?.currentItem, let group = subtitleGroup else { return }
        guard let trackID else {
            if group.allowsEmptySelection {
                item.select(nil, in: group)
                rememberSubtitleSelection(nil)
            }
            return
        }
        guard let index = Self.index(of: trackID, prefix: Self.subtitlePrefix), index < group.options.count else { return }
        item.select(group.options[index], in: group)
        rememberSubtitleSelection(group.options[index])
    }

    func configureSubtitles(_ group: AVMediaSelectionGroup, for item: AVPlayerItem) {
        subtitleGroup = group
        let preference = CargoPlaybackSubtitlePreference(
            storageValue: UserDefaults.standard.string(forKey: CargoPlaybackSubtitlePreference.storageKey)
        )
        if preference == .off, group.allowsEmptySelection {
            item.select(nil, in: group)
        } else if preference != .off {
            let preferredLanguage: String? = if case let .language(code) = preference { code } else { nil }
            let languages = [preferredLanguage].compactMap { $0 }
                + Locale.preferredLanguages.compactMap { CargoPlaybackSubtitlePreference.languageCode(from: $0) }
            let fullTracks = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
            let tracks = fullTracks.isEmpty ? group.options : fullTracks
            let track = languages.lazy.compactMap { language in
                tracks.first { CargoPlaybackSubtitlePreference.languageCode(from: $0.extendedLanguageTag) == language }
            }.first ?? group.defaultOption.flatMap { tracks.contains($0) ? $0 : nil } ?? tracks.first
            if let track { item.select(track, in: group) }
        }
    }

    func userSelectedMediaOption(_ selected: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        guard group == subtitleGroup else { return }
        rememberSubtitleSelection(selected)
    }

    private func rememberSubtitleSelection(_ selected: AVMediaSelectionOption?) {
        let preference: CargoPlaybackSubtitlePreference
        if let selected {
            preference = CargoPlaybackSubtitlePreference.languageCode(from: selected.extendedLanguageTag)
                .map(CargoPlaybackSubtitlePreference.language) ?? .system
        } else {
            preference = .off
        }
        UserDefaults.standard.set(preference.storageValue, forKey: CargoPlaybackSubtitlePreference.storageKey)
    }

    func selectAudio(trackID: String) {
        guard let item = player?.currentItem, let group = audioGroup else { return }
        guard let index = Self.index(of: trackID, prefix: Self.audioPrefix), index < group.options.count else { return }
        item.select(group.options[index], in: group)
    }

    var subtitleTracks: [CargoRemotePlaybackSubtitleTrack] {
        subtitleOptions.enumerated().map { index, option in
            CargoRemotePlaybackSubtitleTrack(
                id: "\(Self.subtitlePrefix)\(index)",
                label: option.displayName,
                language: Self.language(of: option),
                source: .embedded
            )
        }
    }

    var audioTracks: [CargoRemotePlayerAudioTrack] {
        audioOptions.enumerated().map { index, option in
            CargoRemotePlayerAudioTrack(
                id: "\(Self.audioPrefix)\(index)",
                label: option.displayName,
                language: Self.language(of: option)
            )
        }
    }

    var selectedSubtitleID: String? {
        selectedID(in: subtitleGroup, options: subtitleOptions, prefix: Self.subtitlePrefix)
    }

    var selectedAudioID: String? {
        selectedID(in: audioGroup, options: audioOptions, prefix: Self.audioPrefix)
    }

    // MARK: State

    var positionSeconds: Double {
        guard let seconds = player?.currentTime().seconds, seconds.isFinite, seconds >= 0 else { return 0 }
        return seconds
    }

    var durationSeconds: Double? {
        if let seconds = player?.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 { return seconds }
        return session.durationSeconds
    }

    var status: CargoRemotePlayerStatus {
        if failure != nil { return .failed }
        if completed { return .ended }
        if !isReady || isReconnecting { return .loading }
        return player?.timeControlStatus == .paused ? .paused : .playing
    }

    // MARK: Banner

    func showBanner(_ text: String, seconds: Double = 3) {
        bannerTask?.cancel()
        bannerText = text
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.bannerText = nil
        }
    }

    // MARK: Helpers

    private static let subtitlePrefix = "sub-"
    private static let audioPrefix = "aud-"

    private static func index(of trackID: String, prefix: String) -> Int? {
        guard trackID.hasPrefix(prefix) else { return nil }
        return Int(trackID.dropFirst(prefix.count))
    }

    private static func language(of option: AVMediaSelectionOption) -> String {
        option.extendedLanguageTag ?? option.locale?.identifier ?? ""
    }

    private func selectedID(in group: AVMediaSelectionGroup?, options: [AVMediaSelectionOption], prefix: String) -> String? {
        guard let group, let selection = player?.currentItem?.currentMediaSelection,
              let selected = selection.selectedMediaOption(in: group),
              let index = options.firstIndex(of: selected) else { return nil }
        return "\(prefix)\(index)"
    }
}
