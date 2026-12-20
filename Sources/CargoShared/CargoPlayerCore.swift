import AVFoundation
import CargoRemoteKit
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// The logic of one playback session on iPhone and Apple TV: the AVPlayer, the subtitle and
/// audio tracks, the start seek, the position checkpoints, stall checks and recovery, and the
/// screen report. Each app draws its own player screen over it and only adds what its screen needs.
@MainActor
@Observable
final class CargoPlayerCore {
    let session: CargoRemotePlaybackSession
    /// The Library item, when known. Nil for a title the client cannot map.
    let itemID: String?
    /// "iOS" or "tvOS", for the resident's reports.
    let platform: String
    var player: AVPlayer?
    /// Skips sponsor segments (#308). The player screen draws its toast and button.
    let skipPlayback = CargoSkipPlayback()
    var subtitleGroup: AVMediaSelectionGroup?
    var audioGroup: AVMediaSelectionGroup?
    /// The names of the subtitle group, in its order.
    var subtitleNames: [String] = []
    /// True while a controller muted this screen.
    var isMuted = false
    /// Counts track picks. `AVPlayerItem` is not observable, so the menus read this.
    private var trackPicks = 0
    /// True when the item can play. The start seek runs then.
    var itemReady = false
    /// True after the start seek, when the video plays.
    var isReady = false
    var completed = false
    var failure: String?
    /// The saved position does not buffer yet: the screen offers to try again or start over.
    var resumeFailed = false
    var startOver = false
    /// Counts the start attempts. A new value runs the start seek again.
    var resumeAttempt = 0
    /// True while the player checks a lost stream or opens a new session
    /// after the resident restarted. The player shows "Reconnecting".
    var isReconnecting = false
    /// New sessions this player opened after the resident lost one.
    var recoveries = 0
    /// Set while a new session opens for a downloaded subtitle (cargo#481) or another
    /// audio track. The player then says this instead of "Reconnecting".
    var reloadMessage: String?
    var bannerText: String?
    /// The sleep timer of this screen. A new player starts with none,
    /// unless the app carries a timed one over from the last episode.
    var sleepTimer: CargoSleepTimer?

    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    @ObservationIgnored private var healthMonitor: CargoPlaybackHealthMonitor?
    @ObservationIgnored private var stallStartedAt: Date?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var lastSavedPosition: Double?
    /// Sends a player failure to the resident log.
    @ObservationIgnored var onFailure: ((CargoPlaybackErrorReport) -> Void)?
    /// Sends the player's buffer, rate and stalls to the resident.
    @ObservationIgnored var onHealth: ((CargoPlaybackHealthReport) -> Void)?
    /// Saves the position. True when the resident took it.
    @ObservationIgnored var onCheckpoint: ((Double, Bool) async -> Bool)?
    /// Opens a new session for the same item at a position. False: refused.
    @ObservationIgnored var onRecover: ((Double) async -> Bool)?
    /// Runs a remote `useSubtitle` command: the screen saves the language and
    /// opens a new session at the current position.
    @ObservationIgnored var onUseSubtitle: ((String) -> Void)?
    /// Streams another listed audio track: the screen opens a new session.
    @ObservationIgnored var onUseAudio: ((Int) -> Void)?

    init(session: CargoRemotePlaybackSession, itemID: String?, platform: String) {
        self.session = session
        self.itemID = itemID
        self.platform = platform
    }

    // MARK: Start

    /// Makes the player and selects the subtitle before playback begins. `prepareItem`
    /// lets a screen style the item first.
    func preparePlayer(nextEpisode: (() -> Void)?, prepareItem: (AVPlayerItem) -> Void = { _ in }) async {
        guard player == nil else { return }
        guard let url = URL(string: session.playbackURL), url.host != nil else {
            fail("The resident returned an invalid playback address.", item: nil)
            return
        }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        prepareItem(item)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.allowsExternalPlayback = false
        newPlayer.isMuted = isMuted
        // With automatic criteria on, AVPlayer applied them again about 1 s after play and cleared the
        // subtitle that `configureSubtitles` picked (traced on the Apple TV, 2026-12-20).
        newPlayer.appliesMediaSelectionCriteriaAutomatically = false
        await loadSubtitles(from: asset, for: item)
        guard !Task.isCancelled else { return }
        player = newPlayer
        monitorHealth()
        skipPlayback.attach(to: newPlayer, segments: session.skipSegments, onNextEpisode: nextEpisode)
    }

    /// Reads the audio tracks of the current item.
    func loadAudio() async {
        guard let item = player?.currentItem, let asset = item.asset as? AVURLAsset else { return }
        let group = try? await asset.loadMediaSelectionGroup(for: .audible)
        guard !Task.isCancelled, player?.currentItem === item else { return }
        audioGroup = group
    }

    private func loadSubtitles(from asset: AVURLAsset, for item: AVPlayerItem) async {
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
        let names = await CargoScreenTracks.names(of: group)
        guard !Task.isCancelled else { return }
        configureSubtitles(group, names: names, for: item)
    }

    /// Seeks to the start position, then plays. A seek that fails offers Try Again and Start Over.
    func seekAndPlay(from startPosition: Double?) async {
        guard let player, let item = player.currentItem, !Task.isCancelled else { return }
        if let position = startOver ? 0 : startPosition, startOver || position != 0 {
            let didSeek = await CargoPlaybackStart.seek(player: player, item: item, position: position, mode: session.mode)
            guard !Task.isCancelled, player.currentItem === item, failure == nil else { return }
            guard didSeek else {
                if startOver {
                    fail("The stream could not seek to its beginning.", item: item)
                } else {
                    resumeFailed = true
                }
                return
            }
        }
        isReady = true
        isReconnecting = false
        reloadMessage = nil
        player.play()
    }

    /// Try Resume Again, or Start from Beginning with `fromStart`.
    func retryStart(fromStart: Bool) {
        resumeFailed = false
        if fromStart { startOver = true }
        resumeAttempt += 1
    }

    // MARK: Health and failure

    private func monitorHealth() {
        guard let player else { return }
        let monitor = healthMonitor ?? CargoPlaybackHealthMonitor(sessionID: session.id, platform: platform) { [weak self] report in
            self?.onHealth?(report)
        }
        monitor.attach(player)
        healthMonitor = monitor
    }

    /// Stops the reports and the stream when the screen closes. Returns the last position to save.
    func close() -> (position: Double, completed: Bool)? {
        recoveryTask?.cancel()
        let report = checkpointPosition().map { ($0, completed) }
        healthMonitor?.stop()
        skipPlayback.detach()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        return report
    }

    /// Shows the failure and sends it to the resident with its error code.
    func fail(_ message: String, item: AVPlayerItem?) {
        player?.pause()
        guard failure == nil else { return }
        failure = message
        onFailure?(CargoPlaybackErrorReport.make(
            session: session, libraryItemID: itemID, platform: platform, item: item ?? player?.currentItem, message: message
        ))
    }

    private func showFailure(for item: AVPlayerItem?) {
        if session.expiresAt <= Date() {
            fail("Playback expired. Close the player and open the title again.", item: item)
        } else {
            fail(item?.error?.localizedDescription
                ?? "Check the connection to your Cargo Mac, then open the title again.", item: item)
        }
    }

    /// A long stall can mean the resident restarted. Check the stream then. The screen calls this every second.
    func watchForStall(now: Date, residentName: String) {
        guard isReady, failure == nil, !completed, let player,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
            stallStartedAt = nil
            return
        }
        let since = stallStartedAt ?? now
        stallStartedAt = since
        if now.timeIntervalSince(since) >= CargoPlaybackRecovery.stallSeconds {
            handleTrouble(.stalled, startPosition: nil, residentName: residentName)
        }
    }

    /// Checks the stream after a failure, a 410 or a long stall (#195). A gone
    /// session gets a new one at the current position, with no tap. A resident
    /// that does not answer gets `giveUpSeconds`, then the failure names it.
    func handleTrouble(_ trigger: CargoPlaybackRecovery.Trigger, startPosition: Double?, residentName: String) {
        guard recoveryTask == nil, failure == nil, !completed else { return }
        let item = player?.currentItem
        guard let url = URL(string: session.playbackURL) else {
            showFailure(for: item)
            return
        }
        let position = isReady ? positionSeconds : (startPosition ?? 0)
        let recoveries = recoveries
        recoveryTask = Task {
            var sawOutage = false
            let action = await CargoPlaybackRecovery.decide(
                trigger: trigger,
                recoveries: recoveries,
                check: { await CargoPlaybackRecovery.check(url) },
                onWaiting: { [weak self] in
                    sawOutage = true
                    self?.isReconnecting = true
                }
            )
            guard !Task.isCancelled else { return }
            switch action {
            case .recreate:
                isReconnecting = true
                player?.pause()
                // On success the app swaps in a new player for the new session.
                if await onRecover?(position) == true { return }
                isReconnecting = false
                fail("Cargo could not restart this stream. Open the title again.", item: item)
            case .keepPlaying:
                isReconnecting = false
                stallStartedAt = nil
                // The item can fail during the check. That failure fired while the check ran.
                if item?.status == .failed {
                    recoveryTask = nil
                    showFailure(for: item)
                    return
                }
            case .fail, .wait:
                isReconnecting = false
                if sawOutage {
                    fail(CargoErrorCopy.cantReachWithHint(residentName), item: item)
                } else {
                    showFailure(for: item)
                }
            }
            recoveryTask = nil
        }
    }

    // MARK: Checkpoints

    /// The position to save now, or nil when it did not move or the title only just opened.
    func checkpointPosition() -> Double? {
        if completed { return 0 }
        guard isReady, let position = player?.currentTime().seconds,
              position.isFinite, position >= 0 else { return nil }
        if let lastSavedPosition {
            guard abs(position - lastSavedPosition) >= 1 else { return nil }
        } else if position < 3 {
            // Opening a title and backing out leaves its earlier position intact.
            return nil
        }
        return position
    }

    func checkpoint() {
        guard let position = checkpointPosition(), let onCheckpoint else { return }
        let didComplete = completed
        Task {
            if await onCheckpoint(position, didComplete) { lastSavedPosition = position }
        }
    }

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

    // MARK: Subtitles

    var choiceKey: String {
        CargoSubtitleChoiceMemory.key(itemID: itemID ?? session.title, season: session.season, episode: session.episode)
    }

    var savedSubtitlePreference: CargoPlaybackSubtitlePreference {
        CargoPlaybackSubtitlePreference(
            storageValue: UserDefaults.standard.string(forKey: CargoPlaybackSubtitlePreference.storageKey)
        )
    }

    private static var closedCaptionsOn: Bool {
        #if canImport(UIKit)
        UIAccessibility.isClosedCaptioningEnabled
        #else
        false
        #endif
    }

    private var subtitleTracks: [CargoSubtitlePick.Track] {
        guard let group = subtitleGroup else { return [] }
        return group.options.enumerated().map { index, option in
            CargoSubtitlePick.Track(
                languageTag: option.extendedLanguageTag,
                isForcedOnly: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                name: subtitleNames.indices.contains(index) ? subtitleNames[index] : option.displayName
            )
        }
    }

    func configureSubtitles(_ group: AVMediaSelectionGroup, names: [String], for item: AVPlayerItem) {
        subtitleNames = names
        subtitleGroup = group
        applySubtitlePick(to: item)
    }

    /// Selects the track `CargoSubtitlePick` names. Also after the caption setting changes.
    func applySubtitlePick(to item: AVPlayerItem? = nil) {
        guard let item = item ?? player?.currentItem, let group = subtitleGroup else { return }
        let pick = CargoSubtitlePick.choose(
            tracks: subtitleTracks,
            preference: savedSubtitlePreference,
            exactName: CargoSubtitleChoiceMemory.name(for: choiceKey),
            allowsOff: group.allowsEmptySelection,
            closedCaptionsOn: Self.closedCaptionsOn
        )
        switch pick {
        case .automatic: item.selectMediaOptionAutomatically(in: group)
        case .off: item.select(nil, in: group)
        case let .track(index): item.select(group.options[index], in: group)
        }
        trackPicks += 1
    }

    /// A pick from a menu or a remote. Nil turns subtitles off. The track and its language hold.
    func selectSubtitle(trackID: String?) {
        guard let item = player?.currentItem, let group = subtitleGroup else { return }
        guard let trackID else {
            choose(.off)
            return
        }
        guard let option = CargoScreenTracks.subtitleOption(trackID, in: group) else { return }
        item.select(option, in: group)
        rememberSubtitleSelection(option)
    }

    /// The system menu of a player reports a pick.
    func userSelectedMediaOption(_ selected: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        guard group == subtitleGroup else { return }
        rememberSubtitleSelection(selected)
    }

    /// System default or Off from a menu: saves it, forgets the pick of this title and applies it.
    func choose(_ preference: CargoPlaybackSubtitlePreference) {
        UserDefaults.standard.set(preference.storageValue, forKey: CargoPlaybackSubtitlePreference.storageKey)
        CargoSubtitleChoiceMemory.remember(nil, for: choiceKey)
        applySubtitlePick()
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
        trackPicks += 1
        let index = selected.flatMap { subtitleGroup?.options.firstIndex(of: $0) }
        let track = index.map { subtitleTracks[$0] }
        CargoSubtitleChoiceMemory.remember(track?.name, for: choiceKey)
        UserDefaults.standard.set(
            CargoSubtitlePick.preference(afterPicking: track).storageValue, forKey: CargoPlaybackSubtitlePreference.storageKey
        )
    }

    var subtitleTrackList: [CargoRemotePlaybackSubtitleTrack] {
        CargoScreenTracks.subtitleTracks(in: subtitleGroup, names: subtitleNames)
    }

    var selectedSubtitleID: String? {
        _ = trackPicks
        return CargoScreenTracks.selectedSubtitleID(in: subtitleGroup, item: player?.currentItem)
    }

    // MARK: Audio

    func selectAudio(trackID: String) {
        if session.audioTracks != nil {
            if let track = CargoSessionAudio.track(trackID, in: session), track != session.audioTrack {
                onUseAudio?(track)
            }
            return
        }
        guard let item = player?.currentItem, let group = audioGroup,
              let option = CargoScreenTracks.audioOption(trackID, in: group) else { return }
        item.select(option, in: group)
        trackPicks += 1
    }

    var audioTracks: [CargoRemotePlayerAudioTrack] {
        CargoSessionAudio.playerTracks(of: session) ?? CargoScreenTracks.audioTracks(in: audioGroup)
    }

    var selectedAudioID: String? {
        _ = trackPicks
        return CargoSessionAudio.selectedID(of: session)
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

    /// Sets or clears the sleep timer and shows it.
    func setSleepTimer(_ setting: CargoSleepTimerSetting) {
        sleepTimer = CargoSleepTimer(setting, now: Date())
        showBanner(sleepTimer.map { "Sleep timer: \($0.label(at: Date()))" } ?? "Sleep timer off")
    }

    func showBanner(_ text: String, seconds: Double = 3) {
        bannerTask?.cancel()
        bannerText = text
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.bannerText = nil
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        player?.isMuted = muted
    }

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
            subtitleTracks: subtitleTrackList,
            audioTracks: audioTracks,
            failure: failure,
            sleepTimer: sleepTimer,
            isMuted: isMuted
        )
    }
}
