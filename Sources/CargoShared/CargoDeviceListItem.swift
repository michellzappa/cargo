import CargoRemoteKit
import Foundation

/// One row of the Devices list on Mac, iPhone, Apple TV and `cargoctl`.
/// UI-agnostic: it holds facts and text, never colors or views.
struct CargoDeviceListItem: Equatable, Identifiable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case mac, iPhone, iPad, appleTV, other

        init(platform: String, name: String) {
            switch platform.lowercased() {
            case "macos": self = .mac
            case "tvos": self = .appleTV
            case "ipados": self = .iPad
            case "ios": self = name.localizedCaseInsensitiveContains("ipad") ? .iPad : .iPhone
            default: self = .other
            }
        }

        var title: String {
            switch self {
            case .mac: "Mac"
            case .iPhone: "iPhone"
            case .iPad: "iPad"
            case .appleTV: "Apple TV"
            case .other: "Device"
            }
        }
    }

    enum Role: String, Equatable, Sendable {
        case resident, controller, screen

        var title: String {
            switch self {
            case .resident: "Resident"
            case .controller: "Controller"
            case .screen: "Screen"
            }
        }
    }

    enum Status: String, Equatable, Sendable {
        case online, offline
    }

    enum Playback: String, Equatable, Sendable {
        case playing, paused

        var title: String {
            switch self {
            case .playing: "Playing"
            case .paused: "Paused"
            }
        }
    }

    let id: String
    let name: String
    let kind: Kind
    let role: Role
    let isThisDevice: Bool
    let isResident: Bool
    let status: Status
    /// Short labels for the capsule next to the name, such as "This Mac" and "Resident".
    let tags: [String]
    let symbolName: String
    let connectedAt: Date?
    let lastSeenAt: Date?
    /// "The Bear S02E03" or a movie title. Nil when the screen plays nothing.
    let nowPlaying: String?
    let playback: Playback?
    /// 0...1. Nil when the duration is unknown.
    let progress: Double?

    var isOnline: Bool { status == .online }

    /// "Controller · iPhone · Connected 2 hr. ago" or "Screen · Apple TV · Last seen yesterday".
    func detailText(now: Date = Date()) -> String {
        var parts = [role.title, kind.title]
        if role == .resident { parts.removeFirst() }
        if isOnline {
            if let connectedAt { parts.append("Connected \(Self.relative(connectedAt, now: now))") } else { parts.append("Online") }
        } else if let lastSeenAt {
            parts.append("Last seen \(Self.relative(lastSeenAt, now: now))")
        } else {
            parts.append("Offline")
        }
        return parts.joined(separator: " · ")
    }

    /// "Playing The Bear S02E03", or nil.
    var nowPlayingText: String? {
        guard let nowPlaying, let playback else { return nil }
        return "\(playback.title) \(nowPlaying)"
    }

    static func relative(_ date: Date, now: Date) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "The Bear S02E03" for an episode, the plain title otherwise.
    static func playingTitle(title: String, season: Int?, episode: Int?) -> String {
        guard let season, let episode else { return title }
        return "\(title) S\(String(format: "%02d", season))E\(String(format: "%02d", episode))"
    }
}

extension CargoDeviceListItem {
    static func symbolName(kind: Kind, name: String) -> String {
        switch kind {
        case .mac: name.localizedCaseInsensitiveContains("macbook") ? "laptopcomputer" : "desktopcomputer"
        case .iPhone: "iphone"
        case .iPad: "ipad"
        case .appleTV: "appletv"
        case .other: "questionmark.circle"
        }
    }

    /// Builds the sorted list.
    /// - `thisDeviceID`: the client ID of the device that shows the list. Nil
    ///   means the resident Mac shows it, so the resident row is "this device".
    /// - `thisDeviceTag`: the tag for that device, "This Mac" on a Mac.
    static func build(
        residentName: String,
        peers: [CargoRemotePeer],
        knownScreens: [CargoRemoteKnownScreen],
        players: [CargoRemotePlayerState],
        thisDeviceID: UUID?,
        thisDeviceTag: String = "This device"
    ) -> [CargoDeviceListItem] {
        let playersByID = Dictionary(players.map { ($0.screenID, $0) }, uniquingKeysWith: { _, new in new })
        let screenIDs = Set(knownScreens.map(\.id))

        func nowPlaying(_ id: UUID) -> (title: String, playback: Playback, progress: Double?)? {
            guard let player = playersByID[id], let title = player.title, !title.isEmpty else { return nil }
            let playback: Playback
            switch player.status {
            case .playing, .loading: playback = .playing
            case .paused: playback = .paused
            default: return nil
            }
            var progress: Double?
            if let duration = player.durationSeconds, duration > 0 {
                progress = min(max(player.positionSeconds / duration, 0), 1)
            }
            return (playingTitle(title: title, season: player.season, episode: player.episode), playback, progress)
        }

        func item(
            id: UUID, name: String, platform: String, connectedAt: Date?, lastSeenAt: Date?, online: Bool
        ) -> CargoDeviceListItem {
            let kind = Kind(platform: platform, name: name)
            let isScreen = kind == .appleTV || screenIDs.contains(id)
            let isThis = id == thisDeviceID
            let playing = online ? nowPlaying(id) : nil
            return CargoDeviceListItem(
                id: id.uuidString,
                name: name,
                kind: kind,
                role: isScreen ? .screen : .controller,
                isThisDevice: isThis,
                isResident: false,
                status: online ? .online : .offline,
                tags: isThis ? [thisDeviceTag] : [],
                symbolName: symbolName(kind: kind, name: name),
                connectedAt: connectedAt,
                lastSeenAt: lastSeenAt,
                nowPlaying: playing?.title,
                playback: playing?.playback,
                progress: playing?.progress
            )
        }

        var items = peers.map {
            item(id: $0.id, name: $0.name, platform: $0.platform, connectedAt: $0.connectedAt, lastSeenAt: $0.lastSeenAt, online: true)
        }
        let online = Set(peers.map(\.id))
        for screen in knownScreens where !online.contains(screen.id) {
            items.append(item(id: screen.id, name: screen.name, platform: "tvOS", connectedAt: nil, lastSeenAt: screen.lastSeenAt, online: false))
        }

        items.sort { a, b in
            if a.isThisDevice != b.isThisDevice { return a.isThisDevice }
            if a.isOnline != b.isOnline { return a.isOnline }
            if a.isOnline {
                return (a.name.lowercased(), a.id) < (b.name.lowercased(), b.id)
            }
            return (a.lastSeenAt ?? .distantPast, a.id) > (b.lastSeenAt ?? .distantPast, b.id)
        }

        let resident = CargoDeviceListItem(
            id: "resident",
            name: residentName,
            kind: .mac,
            role: .resident,
            isThisDevice: thisDeviceID == nil,
            isResident: true,
            status: .online,
            tags: thisDeviceID == nil ? [thisDeviceTag, "Resident"] : ["Resident"],
            symbolName: symbolName(kind: .mac, name: residentName),
            connectedAt: nil,
            lastSeenAt: nil,
            nowPlaying: nil,
            playback: nil,
            progress: nil
        )
        return [resident] + items
    }

    /// Builds the list from a presence response, as the iPhone and Apple TV
    /// read it from the resident.
    static func build(
        presence: CargoRemotePresence,
        players: [CargoRemotePlayerState],
        thisDeviceID: UUID?,
        thisDeviceTag: String = "This device"
    ) -> [CargoDeviceListItem] {
        build(
            residentName: presence.residentName,
            peers: presence.clients,
            knownScreens: presence.knownScreens,
            players: players,
            thisDeviceID: thisDeviceID,
            thisDeviceTag: thisDeviceTag
        )
    }
}
