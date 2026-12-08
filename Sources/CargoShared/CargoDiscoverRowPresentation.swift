import CargoRemoteKit
import Foundation

enum CargoDiscoverRowStatus: Equatable, Sendable {
    case inLibrary
    case savedInCargo
    case imdbWatchlist

    /// The words come from the status registry in CargoRemoteKit.
    var badge: CargoStatusLabel {
        switch self {
        case .inLibrary: CargoPipelineStep.inLibrary.label
        case .savedInCargo, .imdbWatchlist: .onWatchlist
        }
    }

    var label: String { badge.text }
}

/// Shared copy and metadata for the compact Discover list on Mac and iPhone.
struct CargoDiscoverRowPresentation: Equatable, Sendable {
    let metadata: String
    let synopsis: String?
    let status: CargoDiscoverRowStatus?

    /// The metadata line is `CargoTitleLine.hit`: kind, year, rating, episode label, new season, then "Watched <date>"
    /// when `state` says the title is watched.
    init(hit: CargoIMDbLiteSearchHit, isSaved: Bool, state: CargoTitleState? = nil) {
        metadata = CargoTitleLine.hit(hit, state: state)
        synopsis = Self.shortSynopsis(hit.overview)

        status = Self.status(for: hit, isSaved: isSaved)
    }

    static func status(for hit: CargoIMDbLiteSearchHit, isSaved: Bool) -> CargoDiscoverRowStatus? {
        if hit.libraryItemID != nil { return .inLibrary }
        if isSaved { return .savedInCargo }
        if hit.isWatchlisted { return .imdbWatchlist }
        return nil
    }

    static func shortSynopsis(_ overview: String?, maximumLength: Int = 180) -> String? {
        guard maximumLength > 0 else { return nil }
        let words = overview?.split(whereSeparator: \.isWhitespace)
        guard let words, !words.isEmpty else { return nil }
        let synopsis = words.joined(separator: " ")
        guard synopsis.count > maximumLength else { return synopsis }
        guard maximumLength > 1 else { return String(synopsis.prefix(maximumLength)) + "…" }

        let prefix = String(synopsis.prefix(maximumLength))
        let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
        let shortened = String(prefix[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return shortened.isEmpty ? prefix + "…" : shortened + "…"
    }
}
