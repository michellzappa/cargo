import Foundation

// MARK: - Player channel
//
// A screen (Apple TV, iPhone) posts its player state to the resident. A
// controller posts a command for one screen. The screen long-polls for its
// commands. See REMOTE_PLAYER_PLAN.md, "Command path".

public enum CargoRemotePlayerStatus: String, Codable, Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case ended
    case failed
}

public struct CargoRemotePlayerAudioTrack: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let language: String

    public init(id: String, label: String, language: String) {
        self.id = id
        self.label = label
        self.language = language
    }
}

/// What one screen plays right now. The resident keeps it in memory only and
/// drops it when the screen's presence lease expires.
public struct CargoRemotePlayerState: Codable, Equatable, Identifiable, Sendable {
    /// The screen's client ID. The resident sets it from the authenticated
    /// client header, so a screen cannot post state for another screen.
    public let screenID: UUID
    public let screenName: String
    public let platform: String
    public let status: CargoRemotePlayerStatus
    public let libraryItemID: String?
    public let title: String?
    public let season: Int?
    public let episode: Int?
    public let positionSeconds: Double
    public let durationSeconds: Double?
    /// Nil means subtitles are off.
    public let subtitleTrackID: String?
    public let audioTrackID: String?
    public let subtitleTracks: [CargoRemotePlaybackSubtitleTrack]
    public let audioTracks: [CargoRemotePlayerAudioTrack]
    public let errorMessage: String?
    /// When a timed sleep timer on this screen fires. Nil without a timer.
    public let sleepTimerEndsAt: Date?
    /// True while a sleep timer waits for the end of the item.
    public let sleepAtEndOfItem: Bool
    /// True while the screen's app runs in front. The Apple TV app reports false
    /// when it leaves the foreground. Older screens omit it and count as in front.
    public let inFront: Bool
    /// True while a controller muted the screen's player. Nil when it is not muted.
    public let muted: Bool?
    public let updatedAt: Date

    public var id: UUID { screenID }
    public var isMuted: Bool { muted == true }

    /// The screen's sleep timer, if one runs.
    public var sleepTimer: CargoSleepTimer? {
        sleepTimerEndsAt != nil || sleepAtEndOfItem
            ? CargoSleepTimer(endsAt: sleepTimerEndsAt, atEndOfItem: sleepAtEndOfItem) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case screenID, screenName, platform, status, libraryItemID, title, season, episode
        case positionSeconds, durationSeconds, subtitleTrackID, audioTrackID
        case subtitleTracks, audioTracks, errorMessage, sleepTimerEndsAt, sleepAtEndOfItem, inFront, muted, updatedAt
    }

    public init(
        screenID: UUID,
        screenName: String,
        platform: String,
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
        errorMessage: String? = nil,
        sleepTimerEndsAt: Date? = nil,
        sleepAtEndOfItem: Bool = false,
        inFront: Bool = true,
        muted: Bool = false,
        updatedAt: Date
    ) {
        self.screenID = screenID
        self.screenName = screenName
        self.platform = platform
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
        self.errorMessage = errorMessage
        self.sleepTimerEndsAt = sleepTimerEndsAt
        self.sleepAtEndOfItem = sleepAtEndOfItem
        self.inFront = inFront
        self.muted = muted ? true : nil
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screenID = try c.decode(UUID.self, forKey: .screenID)
        screenName = try c.decode(String.self, forKey: .screenName)
        platform = try c.decode(String.self, forKey: .platform)
        status = try c.decode(CargoRemotePlayerStatus.self, forKey: .status)
        libraryItemID = try c.decodeIfPresent(String.self, forKey: .libraryItemID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        season = try c.decodeIfPresent(Int.self, forKey: .season)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode)
        positionSeconds = try c.decodeIfPresent(Double.self, forKey: .positionSeconds) ?? 0
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        subtitleTrackID = try c.decodeIfPresent(String.self, forKey: .subtitleTrackID)
        audioTrackID = try c.decodeIfPresent(String.self, forKey: .audioTrackID)
        subtitleTracks = try c.decodeIfPresent([CargoRemotePlaybackSubtitleTrack].self, forKey: .subtitleTracks) ?? []
        audioTracks = try c.decodeIfPresent([CargoRemotePlayerAudioTrack].self, forKey: .audioTracks) ?? []
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        sleepTimerEndsAt = try c.decodeIfPresent(Date.self, forKey: .sleepTimerEndsAt)
        sleepAtEndOfItem = try c.decodeIfPresent(Bool.self, forKey: .sleepAtEndOfItem) ?? false
        inFront = try c.decodeIfPresent(Bool.self, forKey: .inFront) ?? true
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

public enum CargoRemotePlayerAction: Codable, Equatable, Sendable {
    case play(libraryItemID: String, season: Int?, episode: Int?, startAt: Double?)
    case pause
    case resume
    case seek(seconds: Double)
    case skip(seconds: Double)
    /// A nil track ID turns subtitles off.
    case setSubtitle(trackID: String?)
    case setAudio(trackID: String)
    case nextEpisode
    case stop
    /// Sets, replaces or clears the screen's sleep timer.
    case sleepTimer(CargoSleepTimerSetting)
    /// Saves an OpenSubtitles language code as the screen's subtitle choice,
    /// then opens a new session for the same item at the current position.
    case useSubtitle(language: String)
    /// One step up (1) or down (-1). For an Apple TV the resident presses the TV's
    /// own volume button over Companion; the screen never gets the command. An
    /// iPhone screen changes its player level.
    case volume(step: Int)
    /// Mutes or unmutes the screen's player.
    case mute(Bool)

    private enum Kind: String, Codable {
        case play, pause, resume, seek, skip, setSubtitle, setAudio, nextEpisode, stop, sleepTimer, useSubtitle
        case volume, mute
    }

    private enum CodingKeys: String, CodingKey {
        case type, libraryItemID, season, episode, startAt, seconds, trackID, timer, language, step, muted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .play:
            self = .play(
                libraryItemID: try c.decode(String.self, forKey: .libraryItemID),
                season: try c.decodeIfPresent(Int.self, forKey: .season),
                episode: try c.decodeIfPresent(Int.self, forKey: .episode),
                startAt: try c.decodeIfPresent(Double.self, forKey: .startAt)
            )
        case .pause: self = .pause
        case .resume: self = .resume
        case .seek: self = .seek(seconds: try c.decode(Double.self, forKey: .seconds))
        case .skip: self = .skip(seconds: try c.decode(Double.self, forKey: .seconds))
        case .setSubtitle: self = .setSubtitle(trackID: try c.decodeIfPresent(String.self, forKey: .trackID))
        case .setAudio: self = .setAudio(trackID: try c.decode(String.self, forKey: .trackID))
        case .nextEpisode: self = .nextEpisode
        case .stop: self = .stop
        case .sleepTimer: self = .sleepTimer(try c.decode(CargoSleepTimerSetting.self, forKey: .timer))
        case .useSubtitle: self = .useSubtitle(language: try c.decode(String.self, forKey: .language))
        case .volume: self = .volume(step: try c.decode(Int.self, forKey: .step))
        case .mute: self = .mute(try c.decode(Bool.self, forKey: .muted))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .play(let libraryItemID, let season, let episode, let startAt):
            try c.encode(Kind.play, forKey: .type)
            try c.encode(libraryItemID, forKey: .libraryItemID)
            try c.encodeIfPresent(season, forKey: .season)
            try c.encodeIfPresent(episode, forKey: .episode)
            try c.encodeIfPresent(startAt, forKey: .startAt)
        case .pause: try c.encode(Kind.pause, forKey: .type)
        case .resume: try c.encode(Kind.resume, forKey: .type)
        case .seek(let seconds):
            try c.encode(Kind.seek, forKey: .type)
            try c.encode(seconds, forKey: .seconds)
        case .skip(let seconds):
            try c.encode(Kind.skip, forKey: .type)
            try c.encode(seconds, forKey: .seconds)
        case .setSubtitle(let trackID):
            try c.encode(Kind.setSubtitle, forKey: .type)
            try c.encodeIfPresent(trackID, forKey: .trackID)
        case .setAudio(let trackID):
            try c.encode(Kind.setAudio, forKey: .type)
            try c.encode(trackID, forKey: .trackID)
        case .nextEpisode: try c.encode(Kind.nextEpisode, forKey: .type)
        case .stop: try c.encode(Kind.stop, forKey: .type)
        case .sleepTimer(let setting):
            try c.encode(Kind.sleepTimer, forKey: .type)
            try c.encode(setting, forKey: .timer)
        case .useSubtitle(let language):
            try c.encode(Kind.useSubtitle, forKey: .type)
            try c.encode(language, forKey: .language)
        case .volume(let step):
            try c.encode(Kind.volume, forKey: .type)
            try c.encode(step, forKey: .step)
        case .mute(let muted):
            try c.encode(Kind.mute, forKey: .type)
            try c.encode(muted, forKey: .muted)
        }
    }
}

/// One command for one screen. The resident drops it when it is not delivered
/// before `expiresAt` (60 s after `issuedAt`).
public struct CargoRemotePlayerCommand: Codable, Equatable, Identifiable, Sendable {
    public static let lifetime: TimeInterval = 60

    public let id: UUID
    public let targetScreenID: UUID
    /// Nil when the issuer sent no client ID, for example `cargoctl`.
    public let issuedByClientID: UUID?
    public let issuedByName: String
    public let issuedAt: Date
    public let expiresAt: Date
    public let action: CargoRemotePlayerAction

    private enum CodingKeys: String, CodingKey {
        case id, targetScreenID, issuedByClientID, issuedByName, issuedAt, expiresAt, action
    }

    public init(
        id: UUID = UUID(),
        targetScreenID: UUID,
        issuedByClientID: UUID? = nil,
        issuedByName: String,
        issuedAt: Date,
        expiresAt: Date? = nil,
        action: CargoRemotePlayerAction
    ) {
        self.id = id
        self.targetScreenID = targetScreenID
        self.issuedByClientID = issuedByClientID
        self.issuedByName = issuedByName
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt ?? issuedAt.addingTimeInterval(Self.lifetime)
        self.action = action
    }
}

/// Body of `POST /v1/players/commands`. The resident fills in the issuer.
public struct CargoRemotePlayerCommandRequest: Codable, Equatable, Sendable {
    public let target: UUID
    public let action: CargoRemotePlayerAction
    public let issuedByName: String?

    public init(target: UUID, action: CargoRemotePlayerAction, issuedByName: String? = nil) {
        self.target = target
        self.action = action
        self.issuedByName = issuedByName
    }
}

/// Reply of `GET /v1/players/commands/next`. `command` is nil when the wait
/// ended with nothing queued.
public struct CargoRemotePlayerNextCommand: Codable, Equatable, Sendable {
    public let command: CargoRemotePlayerCommand?

    public init(command: CargoRemotePlayerCommand?) {
        self.command = command
    }
}

/// Body and reply of `POST /v1/players/state/withdraw`. The resident takes the
/// screen from the client header. `removed` is true when it held a state.
public struct CargoRemotePlayerWithdrawal: Codable, Equatable, Sendable {
    public let removed: Bool

    public init(removed: Bool = false) {
        self.removed = removed
    }
}

/// The words of the sound controls, the same on every surface.
public enum CargoSoundText {
    public static let volumeUp = "Volume Up"
    public static let volumeDown = "Volume Down"
    public static let mute = "Mute"
    public static let unmute = "Unmute"
    /// The label over the video while a controller muted the screen.
    public static let muted = "Muted"
}

/// Where Now Playing opens when the person wants to read about what plays.
public enum CargoNowPlayingDestination: Equatable, Hashable, Sendable {
    case title(libraryItemID: String)
    case youtubeVideo(videoID: String)

    /// The menu item that opens the page, on Mac and iPhone.
    public var openTitle: String {
        switch self {
        case .title: "Open Title Page"
        case .youtubeVideo: "Open Video Page"
        }
    }
}

extension CargoRemotePlayerState {
    /// The title or video page for what plays on this screen, or nil when nothing
    /// playable with a page is active (idle/ended, missing item, or a local non-YouTube video).
    public func pageDestination(
        libraryLookup: (String) -> (isVideo: Bool, videoID: String?)?
    ) -> CargoNowPlayingDestination? {
        guard [.playing, .paused, .loading].contains(status), let id = libraryItemID else { return nil }
        if let videoID = CargoYouTubePlayID.videoID(from: id) {
            return .youtubeVideo(videoID: videoID)
        }
        guard let item = libraryLookup(id) else { return nil }
        if item.isVideo {
            return item.videoID.map { .youtubeVideo(videoID: $0) }
        }
        return .title(libraryItemID: id)
    }

    /// Resolves the destination against the wire library list.
    public func pageDestination(in library: [CargoRemoteLibraryItem]) -> CargoNowPlayingDestination? {
        pageDestination { id in
            guard let item = library.first(where: { $0.id == id }) else { return nil }
            return (item.kind == .video, item.videoID)
        }
    }
}
