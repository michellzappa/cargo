import XCTest
@testable import CargoRemoteKit

final class CargoCopyRegistryTests: XCTestCase {
    // MARK: Episode code

    func testEpisodeCodeHasNoPadding() {
        XCTAssertEqual(CargoEpisodeCode.text(season: 2, episode: 4), "S2 E4")
        XCTAssertEqual(CargoEpisodeCode.text(season: 12, episode: 103), "S12 E103")
        XCTAssertEqual(CargoEpisodeCode.text(season: 0, episode: 1), "S0 E1")
        XCTAssertEqual(CargoEpisodeCode.season(3), "S3")
        XCTAssertEqual(CargoEpisodeCode.episode(7), "E7")
        XCTAssertEqual(CargoEpisodeCode.title("The Bear", season: 2, episode: 3), "The Bear · S2 E3")
        XCTAssertEqual(CargoEpisodeCode.title("Heat", season: nil, episode: nil), "Heat")
    }

    func testEveryEpisodeLabelUsesTheCode() {
        XCTAssertEqual(CargoPersonalEpisode(season: 1, episode: 2, name: "Half Loop").label, "S1 E2 · Half Loop")
        XCTAssertEqual(CargoNextUp(episode: CargoEpisodeKey(season: 2, episode: 4), progress: nil, date: nil)
            .playTitle(isSeries: true), "Play S2 E4")
    }

    // MARK: Runtime

    func testRuntime() {
        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 48), "48 min")
        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 120), "2 hr")
        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 112), "1 hr 52 min")
    }

    // MARK: Kind nouns and the metadata line

    func testKindNouns() {
        XCTAssertEqual(CargoIMDbLiteMediaType.movie.noun, "Movie")
        XCTAssertEqual(CargoIMDbLiteMediaType.tv.noun, "TV Show")
        XCTAssertEqual(CargoRemoteLibraryKind.show.noun, "TV Show")
        XCTAssertEqual(CargoRemoteLibraryKind.video.noun, "Video")
        // The pill keeps the short plural.
        XCTAssertEqual(CargoIMDbLiteMediaType.tv.title, "TV")
        XCTAssertEqual(CargoDiscoverKind.tv.title, "TV")
    }

    func testMetadataLineOrderIsKindThenYear() {
        XCTAssertEqual(CargoTitleLine.metadata(noun: "Movie", year: 2020), "Movie · 2020")
        XCTAssertEqual(CargoTitleLine.metadata(noun: "TV Show", year: nil, extras: [nil, "", "New season 2"]), "TV Show · New season 2")
        XCTAssertEqual(CargoTitleLine.rating(7.44), "TMDB 7.4")
        XCTAssertNil(CargoTitleLine.rating(0))
        XCTAssertEqual(CargoTitleLine.watched(at: nil), "Watched")
        XCTAssertTrue(CargoTitleLine.watched(at: Date(timeIntervalSince1970: 0)).hasPrefix("Watched "))
        let episodeHit = CargoIMDbLiteSearchHit(
            tmdbID: 1,
            imdbID: nil,
            mediaType: .tv,
            title: "NOVA",
            year: 2024,
            overview: nil,
            posterURL: nil,
            tmdbRating: 8.2,
            libraryItemID: nil,
            isWatchlisted: false,
            episodeTitle: "Decoding the Universe",
            season: 51,
            episode: 4
        )
        XCTAssertEqual(
            CargoTitleLine.hit(episodeHit),
            "TV Show · 2024 · TMDB 8.2 · S51E4 · Decoding the Universe"
        )
    }

    // MARK: Empty states

    func testEveryListHasAnEmptyStateInSentenceCase() {
        let contexts = [
            CargoEmptyContext(),
            CargoEmptyContext(isFiltered: true),
            CargoEmptyContext(isRemote: true, residentName: "Studio"),
            CargoEmptyContext(hasLibraryRoot: false),
            CargoEmptyContext(inboxFolder: "_Inbox", query: "dune", activeOnly: true, canShareFiles: true),
        ]
        // Names of features and products keep their capital letter.
        let names: Set<String> = [
            "Library", "Watchlist", "Inbox", "Theater", "Cargo", "Movies", "TV", "Shows", "Not", "Interested",
            "Discover", "Studio", "Settings", "Add", "Share", "File", "Folder", "Mac", "Upcoming", "Mark",
            "Choose", "Follow", "Organized", "Active", "Connect", "Downloads", "Synced", "Titles", "Transfers",
            "Jobs", "Undo", "Search", "No", "Nothing",
        ]
        for list in CargoEmptyList.allCases {
            for context in contexts {
                let state = CargoEmptyState.make(list, context)
                XCTAssertFalse(state.title.isEmpty, "\(list)")
                XCTAssertFalse(state.symbol.isEmpty, "\(list)")
                XCTAssertFalse(state.title.contains("\u{2014}"), "\(list) has an em dash")
                let words = state.title.split(separator: " ").dropFirst()
                for word in words where word.first?.isUppercase == true {
                    XCTAssertTrue(names.contains(String(word)), "\(list): \"\(state.title)\" is not sentence case")
                }
            }
        }
    }

    func testWatchlistNeverNamesTheImport() {
        for filtered in [false, true] {
            let state = CargoEmptyState.make(.watchlist, CargoEmptyContext(isFiltered: filtered))
            XCTAssertFalse(state.title.contains("IMDb"))
            XCTAssertFalse(state.detail?.contains("IMDb") ?? false)
        }
    }

    func testRemoteAndLocalAreParameters() {
        let local = CargoEmptyState.make(.library)
        let remote = CargoEmptyState.make(.library, CargoEmptyContext(isRemote: true, residentName: "Studio"))
        let noRoot = CargoEmptyState.make(.library, CargoEmptyContext(hasLibraryRoot: false))
        XCTAssertEqual(local.title, remote.title)
        XCTAssertTrue(remote.detail?.contains("Studio") ?? false)
        XCTAssertNotEqual(noRoot.title, local.title)
        XCTAssertEqual(CargoEmptyState.make(.search, CargoEmptyContext(query: "dune")).title, "No results for \u{201C}dune\u{201D}")
    }

    // MARK: Errors

    func testErrorCopy() {
        XCTAssertEqual(CargoErrorCopy.cantReach("Studio"), "Can\u{2019}t reach Studio")
        XCTAssertEqual(CargoErrorCopy.cantReach(nil), "Can\u{2019}t reach your Mac")
        XCTAssertEqual(CargoErrorCopy.cantReach(""), "Can\u{2019}t reach your Mac")
        XCTAssertEqual(
            CargoErrorCopy.cantReachWithHint("Studio"),
            "Can\u{2019}t reach Studio. Check that the Mac is awake and Cargo is open."
        )
        XCTAssertEqual(CargoErrorCopy.couldntLoad("titles"), "Couldn\u{2019}t load titles")
        XCTAssertEqual(CargoErrorCopy.couldntFind("Dune"), "Couldn\u{2019}t find Dune")
        XCTAssertEqual(CargoErrorCopy.noPairedMac, "Cargo has no Mac yet. Open Cargo to pair one.")
        XCTAssertNotEqual(CargoErrorCopy.pairingLocked, CargoErrorCopy.noPairedMac)
        XCTAssertEqual(CargoErrorCopy.retry, "Try Again")
        XCTAssertFalse(CargoErrorCopy.cantReach("x").contains("'"), "UI text uses the curly apostrophe")
    }

    // MARK: Action names

    func testActionNamesComeFromTheMenu() {
        XCTAssertEqual(CargoTitleMenu.open.title, "Open")
        XCTAssertEqual(CargoTitleMenu.trash.title, "Trash")
        XCTAssertEqual(CargoTitleMenu.get.title, "Get")
        XCTAssertEqual(CargoTitleMenu.findReleases.title, "Find Releases")
        XCTAssertEqual(CargoTitleMenu.follow(isFollowed: false).title, "Follow")
        XCTAssertEqual(CargoTitleMenu.follow(isFollowed: true).title, "Unfollow")
        XCTAssertEqual(CargoLibraryTrashPlan(id: UUID(), title: "x", isSeries: false, protectingShares: 0).actionTitle, "Trash")
    }

    // MARK: Title page rows

    func testTitlePageRows() {
        XCTAssertEqual(CargoTitleSubpage.allCases, [.trivia, .connections, .companies])
        XCTAssertEqual(CargoTitleSubpage.trivia.rowTitle(count: 42), "Trivia \u{00B7} 42")
        XCTAssertEqual(CargoTitleSubpage.connections.rowTitle(count: 1), "Connections \u{00B7} 1")
        XCTAssertEqual(CargoTitleSubpage.companies.rowTitle(count: 3), "Production Companies \u{00B7} 3")
        XCTAssertNil(CargoTitleSubpage.trivia.rowTitle(count: 0), "A row with no items does not show")
        XCTAssertEqual(CargoTitleSubpage.trivia.accessibilityLabel(count: 1), "Trivia, 1 item")
        XCTAssertEqual(CargoTitleSubpage.companies.accessibilityLabel(count: 2), "Production Companies, 2 items")
        XCTAssertEqual(CargoTitleSubpage.trivia.sourceLine, "From IMDb")
        XCTAssertNil(CargoTitleSubpage.companies.sourceLine)
        XCTAssertEqual(CargoTitleSubpage.showSpoiler, "Show Spoiler")
        XCTAssertEqual(CargoTitleSubpage.showAllSpoilers, "Show All Spoilers")
        XCTAssertEqual(CargoTitleSubpage.hideSpoilers, "Hide Spoilers")
        for page in CargoTitleSubpage.allCases {
            XCTAssertFalse(page.title.isEmpty)
            XCTAssertFalse(page.symbol.isEmpty)
            XCTAssertFalse(page.title.contains("\u{2014}"))
        }
    }

    // MARK: Disk lines

    func testDiskLines() {
        let usage = CargoRemoteDiskUsage(availableBytes: 400_000_000_000, usedBytes: 1_600_000_000_000, totalBytes: 2_000_000_000_000)
        XCTAssertTrue(usage.freeLine.hasSuffix(" free of " + CargoDiskText.bytes(2_000_000_000_000)))
        XCTAssertTrue(usage.usedLine.hasSuffix(" used of " + CargoDiskText.bytes(2_000_000_000_000)))
        XCTAssertEqual(usage.freeShort, "400 GB free")
        XCTAssertEqual(CargoDiskText.shortBytes(1_400_000_000_000), "1.4 TB")
        XCTAssertEqual(CargoDiskText.shortBytes(104_000_000_000), "104 GB")
    }
}
