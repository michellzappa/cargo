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
    /// Who watches. Nil on an idle screen and on a screen that sends no audience (Me).
    public let audience: CargoAudienceID?
    public let updatedAt: Date

    public var id: UUID { screenID }

    /// The screen's sleep timer, if one runs.
    public var sleepTimer: CargoSleepTimer? {
        sleepTimerEndsAt != nil || sleepAtEndOfItem
            ? CargoSleepTimer(endsAt: sleepTimerEndsAt, atEndOfItem: sleepAtEndOfItem) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case screenID, screenName, platform, status, libraryItemID, title, season, episode
        case positionSeconds, durationSeconds, subtitleTrackID, audioTrackID
        case subtitleTracks, audioTracks, errorMessage, sleepTimerEndsAt, sleepAtEndOfItem, audience, updatedAt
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
        audience: CargoAudienceID? = nil,
        updatedAt: Date
    ) {
        self.audience = audience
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
        audience = try c.decodeIfPresent(CargoAudienceID.self, forKey: .audience)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

public enum CargoRemotePlayerAction: Codable, Equatable, Sendable {
    /// `audience` nil means the title's default audience on the screen.
    case play(libraryItemID: String, season: Int?, episode: Int?, startAt: Double?, audience: CargoAudienceID? = nil)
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
    /// Moves the current playback to another audience at the same position.
    case setAudience(CargoAudienceID)

    private enum Kind: String, Codable {
        case play, pause, resume, seek, skip, setSubtitle, setAudio, nextEpisode, stop, sleepTimer, setAudience
    }

    private enum CodingKeys: String, CodingKey {
        case type, libraryItemID, season, episode, startAt, seconds, trackID, timer, audience
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .play:
            self = .play(
                libraryItemID: try c.decode(String.self, forKey: .libraryItemID),
                season: try c.decodeIfPresent(Int.self, forKey: .season),
                episode: try c.decodeIfPresent(Int.self, forKey: .episode),
                startAt: try c.decodeIfPresent(Double.self, forKey: .startAt),
                audience: try c.decodeIfPresent(CargoAudienceID.self, forKey: .audience)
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
        case .setAudience: self = .setAudience(try c.decode(CargoAudienceID.self, forKey: .audience))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .play(let libraryItemID, let season, let episode, let startAt, let audience):
            try c.encode(Kind.play, forKey: .type)
            try c.encodeIfPresent(audience, forKey: .audience)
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
        case .setAudience(let audience):
            try c.encode(Kind.setAudience, forKey: .type)
            try c.encode(audience, forKey: .audience)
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
