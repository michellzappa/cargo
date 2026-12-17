import Foundation

// MARK: - Screen role
//
// A screen (Apple TV, iPhone) posts its player state to the resident and
// long-polls for player commands. This file holds the one copy of that loop
// and of the command rules. The Apple TV and the iPhone only supply their
// player. See REMOTE_PLAYER_PLAN.md, "Command path".

/// What the open player of a screen shows now. The screen builds it from its player.
public struct CargoScreenPlayerReport: Equatable, Sendable {
    public var status: CargoRemotePlayerStatus
    public var libraryItemID: String?
    public var title: String?
    public var season: Int?
    public var episode: Int?
    public var positionSeconds: Double
    public var durationSeconds: Double?
    /// Nil means subtitles are off.
    public var subtitleTrackID: String?
    public var audioTrackID: String?
    public var subtitleTracks: [CargoRemotePlaybackSubtitleTrack]
    public var audioTracks: [CargoRemotePlayerAudioTrack]
    /// The failure the player shows, if any.
    public var failure: String?
    public var sleepTimer: CargoSleepTimer?
    public var isMuted: Bool

    public init(
        status: CargoRemotePlayerStatus,
        libraryItemID: String? = nil,
        title: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        positionSeconds: Double = 0,
        durationSeconds: Double? = nil,
        subtitleTrackID: String? = nil,
        audioTrackID: String? = nil,
        subtitleTracks: [CargoRemotePlaybackSubtitleTrack] = [],
        audioTracks: [CargoRemotePlayerAudioTrack] = [],
        failure: String? = nil,
        sleepTimer: CargoSleepTimer? = nil,
        isMuted: Bool = false
    ) {
        self.status = status
        self.libraryItemID = libraryItemID
        self.title = title
        self.season = season
        self.episode = episode
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.subtitleTrackID = subtitleTrackID
        self.audioTrackID = audioTrackID
        self.subtitleTracks = subtitleTracks
        self.audioTracks = audioTracks
        self.failure = failure
        self.sleepTimer = sleepTimer
        self.isMuted = isMuted
    }
}

/// The open player of a screen. `CargoScreenChannel` runs remote commands on it.
@MainActor
public protocol CargoScreenPlayer: AnyObject {
    var screenReport: CargoScreenPlayerReport { get }
    func pause()
    func resume()
    func seek(to seconds: Double) async
    func skip(by seconds: Double) async
    /// A nil track ID turns subtitles off.
    func selectSubtitle(trackID: String?)
    func selectAudio(trackID: String)
    func setSleepTimer(_ setting: CargoSleepTimerSetting)
    /// Saves an OpenSubtitles language code as the subtitle choice, then opens
    /// a new session for the same item at the current position.
    func useSubtitle(language: String)
    /// Changes the player level one step. An Apple TV screen never gets this command.
    func stepVolume(_ step: Int)
    func setMuted(_ muted: Bool)
}

/// The app that owns a screen: the Apple TV model or the iPhone model.
@MainActor
public protocol CargoScreenHost: AnyObject {
    /// The open player. Nil when nothing plays.
    var screenPlayer: (any CargoScreenPlayer)? { get }
    /// The name controllers show for this screen.
    var screenName: String { get }
    /// True while the app runs in front.
    var screenIsInFront: Bool { get }
    /// The Library, for the next episode.
    var snapshot: CargoRemoteSnapshot? { get }
    /// Opens a title in the player. `startAt` nil resumes at the saved position.
    /// The host reports the state after it, with `pending` when the title failed to open.
    func screenPlay(itemID: String, season: Int?, episode: Int?, startAt: Double?, issuedBy: String) async
    /// Closes the player. The player saves its position when it closes.
    func screenStop()
    /// Any answer from the resident proves the link.
    func screenResidentAnswered(_ api: CargoRemoteAPIClient)
    /// Registers presence again after the resident forgot it. True on success.
    func screenReregister(_ api: CargoRemoteAPIClient) async -> Bool
    /// Runs once a second while the channel runs, for example a sleep timer.
    func screenTick()
}

/// Which players count as screens in a "Play on" or "Send to" list.
public enum CargoScreenList {
    /// An Apple TV counts while it is connected. Any other screen (an iPhone)
    /// counts only while its player is open and its app runs in front.
    public static func isPlayTarget(_ player: CargoRemotePlayerState) -> Bool {
        if player.platform == "tvOS" { return true }
        return player.inFront && player.status != .idle
    }

    /// The screens a device can play on: Apple TVs first, then the other
    /// screens, each in the given order. `excluding` is the asking device.
    public static func targets(_ players: [CargoRemotePlayerState], excluding id: UUID? = nil) -> [CargoRemotePlayerState] {
        let listed = players.filter { $0.screenID != id && isPlayTarget($0) }
        return listed.filter { $0.platform == "tvOS" } + listed.filter { $0.platform != "tvOS" }
    }

    /// The screen that holds the title now, for its title page: the first of `targets` that plays,
    /// pauses or loads one of its Library files with its app in front. `excluding` is the asking device.
    public static func playingScreen(
        for state: CargoTitleState, among players: [CargoRemotePlayerState], excluding screenID: UUID?
    ) -> CargoRemotePlayerState? {
        targets(players, excluding: screenID).first { player in
            guard player.inFront, [.playing, .paused, .loading].contains(player.status),
                  let itemID = player.libraryItemID else { return false }
            return state.libraryItemIDs.contains(itemID)
        }
    }
}

extension CargoRemoteSnapshot {
    /// The episode after `season` and `episode` that is on the SSD.
    public func nextLibraryEpisode(itemID: String, season: Int?, episode: Int?) -> CargoEpisodeKey? {
        guard let season, let episode, let item = library.first(where: { $0.id == itemID }) else { return nil }
        let current = CargoEpisodeKey(season: season, episode: episode)
        return libraryEpisodes(of: item).first { $0 > current }
    }
}

/// The screen role of one device: the command long-poll, the state reports
/// and the command rules. The host starts it while it acts as a screen.
@MainActor
public final class CargoScreenChannel {
    public static let noPlayerForSleepTimer = "Nothing is playing. Start a title to set a sleep timer."
    public static let noNextEpisode = "No next episode."
    public static let noPlayerForSubtitle = "Nothing is playing. Start a title to add subtitles."
    /// A command failure shows in the player state this long.
    public static let errorSeconds: TimeInterval = 6
    /// A playing screen posts its state at least this often.
    public static let heartbeatSeconds: TimeInterval = 5

    public let clientID: UUID
    public let platform: String
    public weak var host: (any CargoScreenHost)?

    private let defaults: UserDefaults
    private let commandKey = "lastPlayerCommandID"
    private var api: CargoRemoteAPIClient?
    private var lastCommandID: UUID?
    private var commandTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var postChain: Task<Void, Never>?
    private var lastSignature: String?
    private var lastPostedAt = Date.distantPast
    private var lastTickPosition: Double?
    private var lastTickAt = Date()
    private var commandError: (message: String, until: Date)?
    /// True after a withdraw, until the next start. No state goes out then.
    private var withdrawn = false

    public init(clientID: UUID, platform: String, defaults: UserDefaults = .standard) {
        self.clientID = clientID
        self.platform = platform
        self.defaults = defaults
        lastCommandID = defaults.string(forKey: commandKey).flatMap(UUID.init)
    }

    /// True while the command long-poll runs.
    public var isRunning: Bool { commandTask != nil }

    /// The command failure the state shows now, if any.
    public var currentError: String? {
        guard let commandError, commandError.until >= Date() else { return nil }
        return commandError.message
    }

    /// Starts the command long-poll and the 1 s state tick against `api`.
    public func start(api: CargoRemoteAPIClient) {
        stop()
        self.api = api
        withdrawn = false
        commandTask = Task { @MainActor [weak self] in
            var failures = 0
            let backoff: [Double] = [1, 2, 5, 10]
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let command = try await api.nextPlayerCommand(after: self.lastCommandID, wait: 25)
                    failures = 0
                    self.host?.screenResidentAnswered(api)
                    if let command {
                        self.lastCommandID = command.id
                        self.defaults.set(command.id.uuidString, forKey: self.commandKey)
                        if command.expiresAt > Date() { await self.run(command) }
                    }
                } catch {
                    if Task.isCancelled { return }
                    if Self.isPeerMissing(error), let host = self.host, await host.screenReregister(api) {
                        failures = 0
                        continue
                    }
                    try? await Task.sleep(for: .seconds(backoff[min(failures, backoff.count - 1)]))
                    failures += 1
                }
            }
        }
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.host?.screenTick()
                self?.report(force: false)
            }
        }
        report(force: true)
    }

    /// Stops the long-poll and the tick. The last API stays for a final report.
    public func stop() {
        commandTask?.cancel()
        commandTask = nil
        tickTask?.cancel()
        tickTask = nil
    }

    /// Stops and forgets the resident, for example after Forget.
    public func disconnect() {
        stop()
        api = nil
        lastSignature = nil
        lastTickPosition = nil
    }

    /// Tells the resident that this device is no longer a screen. A resident
    /// without the withdraw route gets an idle state that is not in front,
    /// which `CargoScreenList` leaves out too.
    public func withdraw() async {
        stop()
        withdrawn = true
        lastSignature = nil
        lastTickPosition = nil
        guard let api else { return }
        let name = host?.screenName ?? ""
        await postChain?.value
        guard withdrawn else { return }
        do {
            try await api.withdrawPlayerState()
        } catch {
            let idle = CargoRemotePlayerState(
                screenID: clientID, screenName: name, platform: platform,
                status: .idle, inFront: false, updatedAt: Date()
            )
            _ = try? await api.postPlayerState(idle)
        }
    }

    /// Shows a command failure in the player state for `errorSeconds`.
    public func reportError(_ message: String) {
        commandError = (message, Date().addingTimeInterval(Self.errorSeconds))
    }

    // MARK: Commands

    /// Runs one command. The one copy of the command rules for every screen.
    public func run(_ command: CargoRemotePlayerCommand) async {
        guard let host else { return }
        let player = host.screenPlayer
        switch command.action {
        case let .play(itemID, season, episode, startAt):
            // The host reports the new state, or the title that failed to open.
            await host.screenPlay(itemID: itemID, season: season, episode: episode, startAt: startAt, issuedBy: command.issuedByName)
            return
        case .pause:
            player?.pause()
        case .resume:
            player?.resume()
        case let .seek(seconds):
            await player?.seek(to: seconds)
        case let .skip(seconds):
            await player?.skip(by: seconds)
        case let .setSubtitle(trackID):
            player?.selectSubtitle(trackID: trackID)
        case let .setAudio(trackID):
            player?.selectAudio(trackID: trackID)
        case .nextEpisode:
            await playNextEpisode(issuedBy: command.issuedByName)
            return
        case .stop:
            host.screenStop()
        case let .sleepTimer(setting):
            if let player {
                player.setSleepTimer(setting)
            } else {
                reportError(Self.noPlayerForSleepTimer)
            }
        case let .useSubtitle(language):
            if let player {
                player.useSubtitle(language: language)
            } else {
                reportError(Self.noPlayerForSubtitle)
            }
        case let .volume(step):
            player?.stepVolume(step)
        case let .mute(muted):
            player?.setMuted(muted)
        }
        report(force: true)
    }

    /// Plays the episode after the one the player shows. Without one, the
    /// state reports "No next episode."
    public func playNextEpisode(issuedBy: String = "") async {
        guard let host, let report = host.screenPlayer?.screenReport, let itemID = report.libraryItemID,
              let next = host.snapshot?.nextLibraryEpisode(itemID: itemID, season: report.season, episode: report.episode) else {
            reportError(Self.noNextEpisode)
            self.report(force: true)
            return
        }
        await host.screenPlay(itemID: itemID, season: next.season, episode: next.episode, startAt: 0, issuedBy: issuedBy)
    }

    // MARK: State

    /// Posts the state when it changed, when `force` is set, or every 5 s
    /// while the player plays. `pending` names a title that failed to open.
    public func report(force: Bool, pending: (itemID: String, season: Int?, episode: Int?)? = nil) {
        guard let api, let host, !withdrawn else { return }
        let now = Date()
        if let commandError, commandError.until < now { self.commandError = nil }
        let errorMessage = commandError?.message
        let state: CargoRemotePlayerState
        if let player = host.screenPlayer {
            let report = player.screenReport
            if let last = lastTickPosition {
                // A jump in position (a seek) posts at once.
                let expected = report.status == .playing ? now.timeIntervalSince(lastTickAt) : 0
                if abs(report.positionSeconds - last - expected) > 2.5 { lastSignature = nil }
            }
            lastTickPosition = report.positionSeconds
            lastTickAt = now
            state = CargoRemotePlayerState(
                screenID: clientID,
                screenName: host.screenName,
                platform: platform,
                status: report.status,
                libraryItemID: report.libraryItemID,
                title: report.title,
                season: report.season,
                episode: report.episode,
                positionSeconds: report.positionSeconds,
                durationSeconds: report.durationSeconds,
                subtitleTrackID: report.subtitleTrackID,
                audioTrackID: report.audioTrackID,
                subtitleTracks: report.subtitleTracks,
                audioTracks: report.audioTracks,
                errorMessage: errorMessage ?? report.failure,
                sleepTimerEndsAt: report.sleepTimer?.endsAt,
                sleepAtEndOfItem: report.sleepTimer?.atEndOfItem ?? false,
                inFront: host.screenIsInFront,
                muted: report.isMuted,
                updatedAt: now
            )
        } else {
            lastTickPosition = nil
            state = CargoRemotePlayerState(
                screenID: clientID,
                screenName: host.screenName,
                platform: platform,
                status: errorMessage == nil ? .idle : .failed,
                libraryItemID: pending?.itemID,
                season: pending?.season,
                episode: pending?.episode,
                errorMessage: errorMessage,
                inFront: host.screenIsInFront,
                updatedAt: now
            )
        }
        let signature = Self.signature(of: state)
        let heartbeat = state.status == .playing && now.timeIntervalSince(lastPostedAt) >= Self.heartbeatSeconds
        guard force || signature != lastSignature || heartbeat else { return }
        lastSignature = signature
        lastPostedAt = now
        let previous = postChain
        postChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !self.withdrawn else { return }
            do {
                _ = try await api.postPlayerState(state)
                self.host?.screenResidentAnswered(api)
            } catch where Self.isPeerMissing(error) {
                if let host = self.host { _ = await host.screenReregister(api) }
            } catch {}
        }
    }

    /// The fields whose change posts the state at once. Position is not one:
    /// the heartbeat and the jump check cover it.
    public static func signature(of state: CargoRemotePlayerState) -> String {
        [
            state.status.rawValue, state.libraryItemID ?? "", "\(state.season ?? -1)", "\(state.episode ?? -1)",
            state.subtitleTrackID ?? "-", state.audioTrackID ?? "-", "\(state.subtitleTracks.count)",
            "\(state.audioTracks.count)", state.errorMessage ?? "",
            "\(state.sleepTimerEndsAt?.timeIntervalSince1970 ?? 0)", "\(state.sleepAtEndOfItem)", "\(state.inFront)",
            "\(state.isMuted)",
            state.screenName
        ].joined(separator: "|")
    }

    /// The resident answers 404 `presence_peer_not_found` after a restart. It
    /// answered, so this is not an outage.
    public static func isPeerMissing(_ error: Error) -> Bool {
        if case CargoRemoteAPIClient.ClientError.api(let apiError) = error {
            return apiError.code == "presence_peer_not_found"
        }
        return false
    }
}
