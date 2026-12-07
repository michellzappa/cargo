import CargoRemoteKit
import XCTest

/// The generic extension UI rules (ADR 0004, #398): menu entries, Discover catalogs, Activity and the stage.
final class CargoExtensionPresentationTests: XCTestCase {
    private let importAction = CargoExtensionTitleAction(
        id: "import", label: "Sources", symbol: "square.and.arrow.down", kinds: [.movie], mode: .picker
    )

    private func summary(
        online: Bool = true, enabled: Bool = true, supportsJobs: Bool = true
    ) -> CargoRemoteExtensionSummary {
        CargoRemoteExtensionSummary(
            id: "org.example.folder", name: "Watch Folder", enabled: enabled, online: online,
            catalogs: [CargoExtensionCatalog(id: "folder", name: "Folder", kinds: [.movie])],
            titleActions: [importAction], supportsJobs: supportsJobs
        )
    }

    private func movieState() throws -> CargoTitleState {
        CargoTitleState(ref: try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 329865, imdbID: "tt2543164")))
    }

    // MARK: Zero-extension rule

    func testNoExtensionShowsNothing() throws {
        let state = try movieState()
        XCTAssertTrue(CargoTitleExtensionAction.matching([], mediaType: .movie).isEmpty)
        XCTAssertTrue(CargoRemoteSnapshot.extensionCatalogSources([], kind: .movie).isEmpty)
        XCTAssertFalse(CargoRemoteSnapshot.showsActivity(extensions: [], jobs: []))
        XCTAssertFalse(CargoTitleMenu.sections(for: state).contains { $0.kind == .extensions })
    }

    func testOfflineOrOffExtensionOffersNoActionsOrCatalogs() {
        for item in [summary(online: false), summary(enabled: false)] {
            XCTAssertTrue(CargoTitleExtensionAction.matching([item], mediaType: .movie).isEmpty)
            XCTAssertTrue(CargoRemoteSnapshot.extensionCatalogSources([item], kind: .movie).isEmpty)
        }
    }

    func testActivityShowsForJobsOrDeclaredJobs() {
        XCTAssertTrue(CargoRemoteSnapshot.showsActivity(extensions: [summary()], jobs: []))
        XCTAssertFalse(CargoRemoteSnapshot.showsActivity(extensions: [summary(supportsJobs: false)], jobs: []))
        let job = CargoRemoteExternalJob(
            extensionID: "org.example.folder", extensionName: "Watch Folder", jobID: "job_1", title: "Arrival",
            state: .completed
        )
        XCTAssertTrue(CargoRemoteSnapshot.showsActivity(extensions: [], jobs: [job]))
    }

    // MARK: Title menu

    func testMenuListsExtensionActionsForKindOutsideTheLibrary() throws {
        let state = try movieState()
        let actions = CargoTitleExtensionAction.matching([summary()], mediaType: .movie)
        let section = try XCTUnwrap(
            CargoTitleMenu.sections(for: state, extensionActions: actions).first { $0.kind == .extensions }
        )
        XCTAssertEqual(section.items.map(\.title), ["Sources"])
        XCTAssertEqual(section.items.first?.action, .extensionAction)
        XCTAssertEqual(section.items.first?.id, "ext:org.example.folder:import")
        XCTAssertEqual(section.items.first?.extensionAction?.needsOptions, true)
        // The action declares movies only.
        XCTAssertTrue(CargoTitleExtensionAction.matching([summary()], mediaType: .tv).isEmpty)
    }

    func testMenuHidesExtensionActionsInLibraryWhileWorkingOrUnsupported() throws {
        let actions = CargoTitleExtensionAction.matching([summary()], mediaType: .movie)
        var owned = try movieState()
        owned.libraryItemIDs = ["movie:Arrival-2016"]
        var working = try movieState()
        working.stage = .externalJob(label: "Importing 50%", progress: 0.5, state: .running)
        for state in [owned, working] {
            XCTAssertFalse(
                CargoTitleMenu.sections(for: state, extensionActions: actions).contains { $0.kind == .extensions }
            )
        }
        let unsupported = Set(CargoTitleAction.allCases).subtracting([.extensionAction])
        XCTAssertFalse(
            CargoTitleMenu.sections(for: try movieState(), supported: unsupported, extensionActions: actions)
                .contains { $0.kind == .extensions }
        )
    }

    func testPageRowPutsExtensionActionsInMore() throws {
        let actions = CargoTitleExtensionAction.matching([summary()], mediaType: .movie)
        let row = CargoTitleMenu.pageRow(
            for: try movieState(), supported: Set(CargoTitleAction.allCases), extensionActions: actions
        )
        XCTAssertEqual(row.primary?.action, .get)
        XCTAssertTrue(row.more.flatMap(\.items).contains { $0.action == .extensionAction })
    }

    // MARK: Discover

    func testCatalogSourceRoundTripsAndValidates() throws {
        let source = CargoDiscoverQuerySource.extensionCatalog(
            extensionID: "org.example.folder", catalogID: "folder", name: "Folder"
        )
        let data = try JSONEncoder().encode(source)
        XCTAssertEqual(try JSONDecoder().decode(CargoDiscoverQuerySource.self, from: data), source)
        XCTAssertNotNil(CargoDiscoverQuery(kind: .movie, source: source).validated())
        let bad = CargoDiscoverQuerySource.extensionCatalog(extensionID: "../x", catalogID: "folder", name: "")
        XCTAssertNil(CargoDiscoverQuery(kind: .movie, source: bad).validated())
        XCTAssertEqual(CargoRemoteSnapshot.extensionCatalogSources([summary()], kind: .movie), [source])
        XCTAssertTrue(CargoRemoteSnapshot.extensionCatalogSources([summary()], kind: .tv).isEmpty)
    }

    // MARK: Stage and words

    func testStageFindsJobByIDThenByName() {
        let running = CargoRemoteExternalJob(
            extensionID: "org.example.folder", extensionName: "Watch Folder", jobID: "job_42", title: "Arrival (2016)",
            state: .running, progress: 0.5, stageLabel: "Importing 50%",
            titleRef: CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865, title: "Arrival", year: 2016)
        )
        let byID = CargoRemoteSnapshot.stage(
            title: "Something else", year: nil, imdbID: nil, mediaType: .movie,
            library: [], syncJobs: [], transfers: [], watchlist: [], externalJobs: [running], tmdbID: 329865
        )
        XCTAssertEqual(byID, .externalJob(label: "Importing 50%", progress: 0.5, state: .running))
        XCTAssertTrue(byID.isInProgress)
        XCTAssertEqual(byID.badge?.text, "Importing 50%")

        let byName = CargoRemoteSnapshot.stage(
            title: "Arrival", year: 2016, imdbID: nil, mediaType: .movie,
            library: [], syncJobs: [], transfers: [], watchlist: [], externalJobs: [running]
        )
        XCTAssertEqual(byName, .externalJob(label: "Importing 50%", progress: 0.5, state: .running))

        let otherYear = CargoRemoteSnapshot.stage(
            title: "Arrival", year: 1996, imdbID: nil, mediaType: .movie,
            library: [], syncJobs: [], transfers: [], watchlist: [], externalJobs: [running]
        )
        XCTAssertEqual(otherYear, .none)
    }

    func testCompletedJobLeavesTheStage() {
        let done = CargoRemoteExternalJob(
            extensionID: "x", extensionName: "X", jobID: "j", title: "Arrival", state: .completed,
            titleRef: CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865)
        )
        XCTAssertEqual(
            CargoRemoteSnapshot.stage(
                title: "Arrival", year: nil, imdbID: nil, mediaType: .movie,
                library: [], syncJobs: [], transfers: [], watchlist: [], externalJobs: [done], tmdbID: 329865
            ),
            .none
        )
    }

    func testJobWords() {
        let job = CargoRemoteExternalJob(
            extensionID: "x", extensionName: "X", jobID: "j", title: "Arrival", state: .running, progress: 0.25
        )
        XCTAssertEqual(job.stageText, "Running 25%")
        XCTAssertEqual(CargoExtensionJobState.attention.label, "Needs Attention")
        XCTAssertEqual(CargoExtensionJobState.failed.tone, .failure)
        XCTAssertEqual(CargoExtensionJobAction.cancel.label, "Cancel")
        XCTAssertFalse(CargoExtensionJobAction.retry.isDestructive)
        XCTAssertEqual(
            CargoExtensionRunResponse(outcome: .accepted, message: nil, jobID: "j", openURL: nil).displayMessage,
            CargoExtensionRunOutcome.accepted.defaultMessage
        )
    }
}
