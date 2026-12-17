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
    /// The names of the subtitle group, in its order.
    var subtitleNames: [String] = []
    /// True while a controller muted this screen.
    var isMuted = false
    /// Counts the subtitle picks. `AVPlayerItem` is not observable, so the menu reads this.
    private var subtitlePicks = 0
    var isReady = false
    var completed = false
    var failure: String?
    /// True while the player checks a lost stream or opens a new session
    /// after the resident restarted. The player shows "Reconnecting".
    var isReconnecting = false
    /// New sessions this player opened after the resident lost one.
    var recoveries = 0
    /// Set while a new session opens for a downloaded subtitle (cargo#481) or another
    /// audio track. The player then says this instead of "Reconnecting".
    var reloadMessage: String?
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
    /// Runs a remote `useSubtitle` command: the player view saves the language and
    /// opens a new session at the current position. The player view sets it.
    @ObservationIgnored var onUseSubtitle: ((String) -> Void)?
    /// Streams another listed audio track: the player view opens a new session. The player view sets it.
    @ObservationIgnored var onUseAudio: ((Int) -> Void)?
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
        _ = await player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: CargoPlaybackStart.seekTolerance,
            toleranceAfter: CargoPlaybackStart.seekTolerance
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
        guard let option = CargoScreenTracks.subtitleOption(trackID, in: group) else { return }
        item.select(option, in: group)
        rememberSubtitleSelection(option)
    }

    func configureSubtitles(_ group: AVMediaSelectionGroup, names: [String], for item: AVPlayerItem) {
        subtitleNames = names
        subtitleGroup = group
        let preference = CargoPlaybackSubtitlePreference(
            storageValue: UserDefaults.standard.string(forKey: CargoPlaybackSubtitlePreference.storageKey)
        )
        if preference == .off, group.allowsEmptySelection {
            item.select(nil, in: group)
        } else if preference != .off,
                  let name = CargoSubtitleChoiceMemory.name(for: choiceKey),
                  let index = names.firstIndex(of: name), group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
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

    /// Saves a language as the subtitle choice, so the next player selects its track.
    func preferSubtitleLanguage(_ tag: String) {
        guard let code = CargoPlaybackSubtitlePreference.languageCode(from: tag) else { return }
        // A new download comes first in its language. An earlier pick must not win over it.
        CargoSubtitleChoiceMemory.remember(nil, for: choiceKey)
        UserDefaults.standard.set(
            CargoPlaybackSubtitlePreference.language(code).storageValue, forKey: CargoPlaybackSubtitlePreference.storageKey
        )
    }

    private func rememberSubtitleSelection(_ selected: AVMediaSelectionOption?) {
        subtitlePicks += 1
        let preference: CargoPlaybackSubtitlePreference
        if let selected {
            preference = CargoPlaybackSubtitlePreference.languageCode(from: selected.extendedLanguageTag)
                .map(CargoPlaybackSubtitlePreference.language) ?? .system
        } else {
            preference = .off
        }
        let index = selected.flatMap { subtitleGroup?.options.firstIndex(of: $0) }
        CargoSubtitleChoiceMemory.remember(
            index.flatMap { subtitleNames.indices.contains($0) ? subtitleNames[$0] : nil }, for: choiceKey
        )
        UserDefaults.standard.set(preference.storageValue, forKey: CargoPlaybackSubtitlePreference.storageKey)
    }

    func selectAudio(trackID: String) {
        if session.audioTracks != nil {
            if let track = CargoSessionAudio.track(trackID, in: session), track != session.audioTrack {
                onUseAudio?(track)
            }
            return
        }
        guard let item = player?.currentItem, let group = audioGroup else { return }
        guard let option = CargoScreenTracks.audioOption(trackID, in: group) else { return }
        item.select(option, in: group)
    }

    var subtitleTracks: [CargoRemotePlaybackSubtitleTrack] {
        CargoScreenTracks.subtitleTracks(in: subtitleGroup, names: subtitleNames)
    }

    var choiceKey: String {
        CargoSubtitleChoiceMemory.key(itemID: itemID, season: session.season, episode: session.episode)
    }

    var audioTracks: [CargoRemotePlayerAudioTrack] {
        CargoSessionAudio.playerTracks(of: session) ?? CargoScreenTracks.audioTracks(in: audioGroup)
    }

    var selectedSubtitleID: String? {
        _ = subtitlePicks
        return CargoScreenTracks.selectedSubtitleID(in: subtitleGroup, item: player?.currentItem)
    }

    var selectedAudioID: String? {
        CargoSessionAudio.selectedID(of: session)
            ?? CargoScreenTracks.selectedAudioID(in: audioGroup, item: player?.currentItem)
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

}

extension CargoTVOSPlayerController: CargoScreenPlayer {
    var screenReport: CargoScreenPlayerReport {
        CargoScreenPlayerReport(
            status: status,
            libraryItemID: itemID,
            title: session.title,
            season: session.season,
            episode: session.episode,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            subtitleTrackID: selectedSubtitleID,
            audioTrackID: selectedAudioID,
            subtitleTracks: subtitleTracks,
            audioTracks: audioTracks,
            failure: failure,
            sleepTimer: sleepTimer,
            isMuted: isMuted
        )
    }

    /// The resident presses the TV's own volume button, so no step reaches this screen.
    func stepVolume(_ step: Int) {}

    func setMuted(_ muted: Bool) {
        isMuted = muted
        player?.isMuted = muted
    }

    func useSubtitle(language: String) {
        onUseSubtitle?(language)
    }
}
