import AVFoundation
import CargoRemoteKit
import Foundation

extension CargoPlaybackErrorReport {
    /// A report of one failed player item. It keeps the error code (for
    /// example CoreMediaErrorDomain -12971) that the screen text hides.
    @MainActor
    static func make(
        session: CargoRemotePlaybackSession,
        libraryItemID: String?,
        platform: String,
        item: AVPlayerItem?,
        message: String
    ) -> CargoPlaybackErrorReport {
        let error = item?.error as NSError?
        var underlying: [String] = []
        var next = error?.userInfo[NSUnderlyingErrorKey] as? NSError
        while let current = next, underlying.count < 5 {
            underlying.append("\(current.domain) \(current.code): \(current.localizedDescription)")
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let events = item?.errorLog()?.events ?? []
        let errorLog = events.suffix(8).map { event in
            [
                "\(event.errorDomain) \(event.errorStatusCode)",
                event.errorComment ?? "",
                event.uri.map { Self.redacted($0) } ?? ""
            ].filter { !$0.isEmpty }.joined(separator: " | ")
        }
        let position = item?.currentTime().seconds
        return CargoPlaybackErrorReport(
            playbackSessionID: session.id,
            libraryItemID: libraryItemID,
            title: session.title,
            season: session.season,
            episode: session.episode,
            platform: platform,
            positionSeconds: position.flatMap { $0.isFinite ? $0 : nil },
            message: String(message.prefix(500)),
            errorDomain: error?.domain,
            errorCode: error?.code,
            underlying: underlying.map { String($0.prefix(500)) },
            errorLog: errorLog.map { String($0.prefix(500)) }
        )
    }

    /// The URI without its query: the query carries the playback capability.
    private static func redacted(_ uri: String) -> String {
        guard var components = URLComponents(string: uri) else { return "" }
        components.query = nil
        return components.path
    }
}
