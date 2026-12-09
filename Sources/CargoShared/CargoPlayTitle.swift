import CargoRemoteKit
import Foundation

/// The one rule for "play this title": find the Library item, then pick the episode and the
/// resume point with `CargoNextUp`. `cargoctl player <screen> play` and the iPhone App Intents
/// both use it.
enum CargoPlayTitle {
    struct Failure: Error {
        let message: String
    }

    /// The Library title that a play request names.
    enum Lookup: Equatable {
        case item(CargoRemoteLibraryItem)
        case candidates([CargoRemoteLibraryItem])
        case notFound
    }

    /// Finds the title for `play`: a Library ID, then an IMDb ID or typed TMDB key,
    /// then a name. An exact name wins over a partial one (the `library find` rule).
    /// More than one match returns the candidates. Cargo never guesses.
    static func lookUp(_ text: String, in library: [CargoRemoteLibraryItem]) -> Lookup {
        func result(_ matches: [CargoRemoteLibraryItem]) -> Lookup? {
            switch matches.count {
            case 0: return nil
            case 1: return .item(matches[0])
            default: return .candidates(matches)
            }
        }
        if let item = library.first(where: { $0.id == text }) { return .item(item) }
        if let key = CargoIMDbLiteKey.normalized(text) {
            return result(library.filter { $0.personalTitle?.keys.contains(key) == true }) ?? .notFound
        }
        let name = CargoTitleMatch.normalize(text)
        guard !name.isEmpty else { return .notFound }
        let exact = library.filter { CargoTitleMatch.normalize($0.title) == name }
        let partial = library.filter { CargoTitleMatch.normalize($0.title).contains(name) }
        return result(exact) ?? result(partial) ?? .notFound
    }

    /// The play command for one title. Given S E, it plays that episode. Otherwise a series
    /// plays its next episode and a title its saved position (`CargoNextUp`, the same rule as
    /// Continue Watching). An explicit start time wins.
    static func action(
        for item: CargoRemoteLibraryItem, season: Int?, episode: Int?, startAt: Double?,
        playbackProgress: [CargoRemotePlaybackProgress], personalCatalog: CargoPersonalCatalog
    ) throws -> CargoRemotePlayerAction {
        if season != nil || episode != nil {
            return .play(libraryItemID: item.id, season: season, episode: episode, startAt: startAt)
        }
        let next = CargoRemoteSnapshot.nextUp(
            for: item, playbackProgress: playbackProgress, personalCatalog: personalCatalog
        )
        guard item.kind == .show else {
            return .play(libraryItemID: item.id, season: nil, episode: nil, startAt: startAt ?? next.resumePosition)
        }
        guard let key = next.episode else {
            throw Failure(message: "\(item.title) has no episode on the SSD.")
        }
        let resume = next.progress.flatMap { progress in
            progress.season == key.season && progress.episode == key.episode ? progress.positionSeconds : nil
        }
        return .play(libraryItemID: item.id, season: key.season, episode: key.episode, startAt: startAt ?? resume)
    }
}
