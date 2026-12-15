import XCTest
@testable import CargoRemoteKit

/// The cargo.ext.v1 protocol types (ADR 0004): what the resident accepts from an extension and
/// what it serves clients.
final class CargoExtensionTests: XCTestCase {
    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Manifest

    /// The manifest example of ADR 0004, as an extension sends it.
    func testADRManifestExampleDecodesAndValidates() throws {
        let json = #"""
        {
          "protocolVersion": 1,
          "id": "org.example.archive",
          "name": "Internet Archive",
          "version": "1.0.0",
          "description": "Browse public-domain films and import them into Inbox.",
          "capabilities": {
            "catalogs": [{ "id": "classic-scifi", "name": "Classic Sci-Fi", "kinds": ["movie"] }],
            "titleActions": [{
              "id": "import", "label": "Sources", "symbol": "square.and.arrow.down", "kinds": ["movie", "tv"],
              "mode": "picker", "supportsSeasonScope": true, "supportsEpisodeScope": false
            }],
            "jobs": { "enabled": true, "pollIntervalSeconds": 10 },
            "hooks": ["library.imported", "playback.started", "playback.paused", "playback.stopped",
                      "playback.completed", "watchlist.added", "watchlist.removed"]
          }
        }
        """#
        let manifest = try XCTUnwrap(try decoder.decode(CargoExtensionManifest.self, from: Data(json.utf8)).validated())
        XCTAssertEqual(manifest.id, "org.example.archive")
        XCTAssertEqual(manifest.capabilities.catalogs, [CargoExtensionCatalog(id: "classic-scifi", name: "Classic Sci-Fi", kinds: [.movie])])
        XCTAssertEqual(manifest.capabilities.titleActions.first?.mode, .picker)
        XCTAssertEqual(manifest.capabilities.titleActions.first?.supportsSeasonScope, true)
        XCTAssertEqual(manifest.capabilities.jobs, CargoExtensionJobsCapability(enabled: true, pollIntervalSeconds: 10))
        XCTAssertEqual(manifest.capabilities.hooks, CargoExtensionHookEvent.allCases)
    }

    func testManifestValidationTrimsAndCapsWhatAnExtensionSends() throws {
        let manifest = CargoExtensionManifest(
            id: "org.example.archive",
            name: "  Internet Archive  ",
            version: " 1.0.0 ",
            description: String(repeating: "a", count: 400),
            capabilities: CargoExtensionCapabilities(
                catalogs: (0..<30).map { CargoExtensionCatalog(id: "cat-\($0)", name: "Catalog \($0)", kinds: [.movie, .movie, .tv]) },
                titleActions: (0..<20).map { CargoExtensionTitleAction(id: "act-\($0)", label: "Action \($0)", kinds: [.movie], mode: .picker) },
                jobs: CargoExtensionJobsCapability(enabled: true, pollIntervalSeconds: 1),
                hooks: [.playbackCompleted, .playbackCompleted, .libraryImported]
            )
        )
        let validated = try XCTUnwrap(manifest.validated())
        XCTAssertEqual(validated.name, "Internet Archive")
        XCTAssertEqual(validated.version, "1.0.0")
        XCTAssertEqual(validated.description?.count, 300)
        XCTAssertEqual(validated.capabilities.catalogs.count, CargoExtensionProtocol.maxCatalogs)
        XCTAssertEqual(validated.capabilities.catalogs.first?.kinds, [.movie, .tv])
        XCTAssertEqual(validated.capabilities.titleActions.count, CargoExtensionProtocol.maxTitleActions)
        XCTAssertEqual(validated.capabilities.jobs?.pollIntervalSeconds, CargoExtensionProtocol.minPollIntervalSeconds)
        XCTAssertEqual(CargoExtensionJobsCapability(enabled: true, pollIntervalSeconds: 9_999).pollIntervalSeconds, CargoExtensionProtocol.maxPollIntervalSeconds)
        XCTAssertEqual(validated.capabilities.hooks, [.playbackCompleted, .libraryImported])
    }

    func testManifestValidationRefusesAnotherProtocolBadIDsAndBlankNames() {
        XCTAssertNil(CargoExtensionManifest(protocolVersion: 2, id: "org.example.ok", name: "OK", version: "1").validated())
        for badID in ["", ".", "..", "../escape", "a/b", "has space", "bad:id", "a%2Fb", String(repeating: "a", count: 129)] {
            XCTAssertNil(CargoExtensionManifest(id: badID, name: "OK", version: "1").validated(), badID)
        }
        XCTAssertNil(CargoExtensionManifest(id: "org.example.ok", name: "   ", version: "1").validated())
        XCTAssertNil(CargoExtensionManifest(id: "org.example.ok", name: "OK", version: "").validated())
    }

    func testManifestValidationDropsDuplicateAndKindlessCapabilities() throws {
        let manifest = CargoExtensionManifest(
            id: "org.example.ok", name: "OK", version: "1",
            capabilities: CargoExtensionCapabilities(
                catalogs: [
                    CargoExtensionCatalog(id: "a", name: "A", kinds: [.movie]),
                    CargoExtensionCatalog(id: "a", name: "A again", kinds: [.tv]),
                    CargoExtensionCatalog(id: "b", name: "No kinds", kinds: [.all]),
                    CargoExtensionCatalog(id: "../c", name: "Bad", kinds: [.movie])
                ],
                titleActions: [
                    CargoExtensionTitleAction(id: "run", label: "Run", kinds: [.movie], mode: .immediate),
                    CargoExtensionTitleAction(id: "run", label: "Run twice", kinds: [.movie], mode: .immediate),
                    CargoExtensionTitleAction(id: "blank", label: "  ", kinds: [.movie], mode: .immediate)
                ]
            )
        )
        let validated = try XCTUnwrap(manifest.validated())
        XCTAssertEqual(validated.capabilities.catalogs.map(\.id), ["a"])
        XCTAssertEqual(validated.capabilities.titleActions.map(\.label), ["Run"])
    }

    /// A newer extension can declare things this resident does not know. They drop out one by one.
    func testUnknownHooksKindsActionsAndBrokenEntriesDropOut() throws {
        let json = #"""
        {
          "protocolVersion": 1, "id": "org.example.future", "name": "Future", "version": "2.0",
          "capabilities": {
            "catalogs": [
              { "id": "picks", "name": "Picks", "kinds": ["movie", "podcast", "tv"] },
              { "id": "broken" }
            ],
            "titleActions": [
              { "id": "go", "label": "Go", "kinds": ["movie"], "mode": "immediate" },
              { "id": "later", "label": "Later", "kinds": ["movie"], "mode": "scheduled" }
            ],
            "hooks": ["library.imported", "future.hook", "playback.completed"]
          }
        }
        """#
        let validated = try XCTUnwrap(try decoder.decode(CargoExtensionManifest.self, from: Data(json.utf8)).validated())
        XCTAssertEqual(validated.capabilities.catalogs.map(\.id), ["picks"])
        XCTAssertEqual(validated.capabilities.catalogs.first?.kinds, [.movie, .tv])
        XCTAssertEqual(validated.capabilities.titleActions.map(\.id), ["go"])
        XCTAssertNil(validated.capabilities.jobs)
        XCTAssertEqual(validated.capabilities.hooks, [.libraryImported, .playbackCompleted])
    }

    // MARK: Jobs, options, catalogs

    func testJobsResponseKeepsGoodJobsAndClampsThem() throws {
        let json = #"""
        {
          "jobs": [
            { "id": "job_1", "title": "  Sample Movie (2025)  ", "state": "running", "progress": 1.8,
              "actions": ["cancel", "pause_future", "retry", "cancel"], "updatedAt": "not a date",
              "titleRef": { "mediaType": "podcast" } },
            { "id": "job_2", "title": "Unknown state", "state": "sleeping" },
            { "id": "../job_3", "title": "Bad ID", "state": "queued" },
            { "id": "job_1", "title": "Duplicate", "state": "queued" },
            { "id": "job_4", "title": "Done", "state": "completed", "progress": -2,
              "updatedAt": "2026-12-03T13:30:00Z", "errorMessage": "  " }
          ]
        }
        """#
        let jobs = try decoder.decode(CargoExtensionJobsResponse.self, from: Data(json.utf8)).sanitized().jobs
        XCTAssertEqual(jobs.map(\.id), ["job_1", "job_4"])
        XCTAssertEqual(jobs[0].title, "Sample Movie (2025)")
        XCTAssertEqual(jobs[0].progress, 1.0)
        XCTAssertEqual(jobs[0].actions, [.cancel, .retry])
        XCTAssertNil(jobs[0].titleRef)
        XCTAssertNil(jobs[0].updatedAt)
        XCTAssertEqual(jobs[1].progress, 0)
        XCTAssertNil(jobs[1].errorMessage)
        XCTAssertEqual(jobs[1].updatedAt, Date(timeIntervalSince1970: 1_796_304_600))
        XCTAssertTrue(CargoExtensionJobState.waiting.isActive)
        XCTAssertFalse(CargoExtensionJobState.failed.isActive)
    }

    func testOptionsResponseCapsDisplayStrings() throws {
        let json = #"""
        {
          "options": [
            { "id": "opt_1", "title": "Arrival (2016) - Master Copy", "subtitle": "2160p - MKV - 8.4 GB",
              "badges": ["2160p", "HDR", " ", "a", "b", "c", "d", "e"], "recommended": true },
            { "id": "opt_1", "title": "Duplicate" },
            { "id": "opt_2", "title": "   " },
            { "title": "No ID" }
          ],
          "emptyMessage": "No sources found."
        }
        """#
        let response = try decoder.decode(CargoExtensionOptionsResponse.self, from: Data(json.utf8)).sanitized()
        XCTAssertEqual(response.options.map(\.id), ["opt_1"])
        XCTAssertEqual(response.options[0].badges, ["2160p", "HDR", "a", "b", "c", "d"])
        XCTAssertTrue(response.options[0].recommended)
        XCTAssertEqual(response.emptyMessage, "No sources found.")
        let long = CargoExtensionActionOption(id: "x", title: String(repeating: "t", count: 500)).sanitized()
        XCTAssertEqual(long?.title.count, 200)
    }

    func testCatalogResponseDropsBadItemsAndClampsCache() throws {
        let json = #"""
        {
          "items": [
            { "mediaType": "movie", "tmdbID": 329865, "imdbID": "TT2543164", "title": "Arrival", "year": 2016,
              "subtitle": "Public domain restoration" },
            { "mediaType": "all", "title": "Not a title" },
            { "mediaType": "tv", "tmdbID": -4, "title": "Show", "year": 1200 }
          ],
          "hasMore": true,
          "cacheSeconds": 999999
        }
        """#
        let response = try decoder.decode(CargoExtensionCatalogResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.items.count, 2)
        XCTAssertEqual(response.items[0].imdbID, "tt2543164")
        XCTAssertEqual(response.items[0].titleRef, CargoTitleRef(mediaType: .movie, tmdbID: 329865, imdbID: "tt2543164"))
        XCTAssertNil(response.items[1].tmdbID)
        XCTAssertNil(response.items[1].year)
        XCTAssertTrue(response.hasMore)
        XCTAssertEqual(response.cacheSeconds, 86_400)
        XCTAssertEqual(CargoExtensionCatalogRequest(kind: .all, page: 0, limit: 500), CargoExtensionCatalogRequest(kind: .movie, page: 1, limit: 100))
    }

    // MARK: Title references, run results, hooks, errors

    func testTitleRefBridgesToCargoTitleRef() throws {
        let ref = try XCTUnwrap(CargoTitleRef(mediaType: .tv, tmdbID: 125935, imdbID: "TT14218830", season: 1, episode: 2))
        let extRef = CargoExtensionTitleRef(ref: ref, title: "  Abbott Elementary  ", year: 2021)
        XCTAssertEqual(extRef.imdbID, "tt14218830")
        XCTAssertEqual(extRef.title, "Abbott Elementary")
        XCTAssertEqual(extRef.titleRef, ref)
        XCTAssertNil(CargoExtensionTitleRef(mediaType: .movie, tmdbID: 0, imdbID: "nope").titleRef)

        let json = #"{"mediaType":"movie","tmdbID":329865,"imdbID":"tt2543164","title":"Arrival","year":2016,"season":null,"episode":null}"#
        let decoded = try decoder.decode(CargoExtensionTitleRef.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865, imdbID: "tt2543164", title: "Arrival", year: 2016))
        XCTAssertThrowsError(try decoder.decode(CargoExtensionTitleRef.self, from: Data(#"{"mediaType":"all"}"#.utf8)))
    }

    func testRunResponseRefusesUnsafeOpenURLsAndJobIDs() {
        let bad = CargoExtensionRunResponse(
            outcome: .completed, message: "  Opened link  ", jobID: "../escape", openURL: "javascript:alert(1)"
        ).sanitized()
        XCTAssertEqual(bad.message, "Opened link")
        XCTAssertNil(bad.jobID)
        XCTAssertNil(bad.openURL)

        let good = CargoExtensionRunResponse(
            outcome: .accepted, message: "Queued", jobID: "job_42", openURL: "https://example.org/items/1"
        ).sanitized()
        XCTAssertEqual(good.jobID, "job_42")
        XCTAssertEqual(good.openURL, "https://example.org/items/1")
        XCTAssertEqual(CargoExtensionProtocol.sanitizeOpenURL("cargo-ext://open/42"), "cargo-ext://open/42")
        for unsafe in ["file:///etc/passwd", "data:text/html,<script>", "https://user:pass@example.com/", "https:///nohost", "vbscript:x"] {
            XCTAssertNil(CargoExtensionProtocol.sanitizeOpenURL(unsafe), unsafe)
        }
    }

    func testRunRequestCarriesTheRequestIDAsTheIdempotencyKey() throws {
        let id = try XCTUnwrap(UUID(uuidString: "8D4D8C1E-9B7A-4F65-9C64-4A86F5B12C33"))
        let request = CargoExtensionRunRequest(
            requestID: id, title: CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865), optionID: " opt_1 "
        )
        let text = String(decoding: try encoder.encode(request), as: UTF8.self)
        XCTAssertEqual(text, #"{"optionID":"opt_1","requestID":"8D4D8C1E-9B7A-4F65-9C64-4A86F5B12C33","title":{"mediaType":"movie","tmdbID":329865}}"#)
    }

    func testHookPayloadMatchesTheProtocol() throws {
        let payload = CargoExtensionHookPayload(
            eventID: try XCTUnwrap(UUID(uuidString: "2F41B3E0-0E8D-43F4-A7D5-0C14A82C2E11")),
            event: .playbackCompleted,
            occurredAt: Date(timeIntervalSince1970: 1_796_304_600),
            title: CargoExtensionTitleRef(mediaType: .tv, tmdbID: 1396, title: "Breaking Bad", season: 1, episode: 2),
            episode: CargoExtensionHookEpisode(season: 1, episode: 2),
            libraryItemID: "show:Breaking Bad (2008)"
        )
        let text = String(decoding: try encoder.encode(payload), as: UTF8.self)
        XCTAssertEqual(
            text,
            #"{"episode":{"episode":2,"season":1},"event":"playback.completed","eventID":"2F41B3E0-0E8D-43F4-A7D5-0C14A82C2E11","libraryItemID":"show:Breaking Bad (2008)","occurredAt":"2026-12-03T13:30:00Z","title":{"episode":2,"mediaType":"tv","season":1,"title":"Breaking Bad","tmdbID":1396}}"#
        )
    }

    func testErrorEnvelopeReadsTheProtocolShapeAndAFlatOne() throws {
        let nested = #"{"error":{"code":"unavailable","message":"Upstream service did not respond.","retryable":true}}"#
        let envelope = try decoder.decode(CargoExtensionErrorEnvelope.self, from: Data(nested.utf8))
        XCTAssertEqual(envelope.error, CargoExtensionErrorDetail(code: "unavailable", message: "Upstream service did not respond.", retryable: true))
        let flat = try decoder.decode(CargoExtensionErrorEnvelope.self, from: Data(#"{"message":"Nope"}"#.utf8))
        XCTAssertEqual(flat.error.code, "extension_error")
        XCTAssertEqual(flat.error.message, "Nope")
    }

    func testIdentifierRule() {
        for good in ["org.example.archive", "job_42", "A-b.c_9"] {
            XCTAssertTrue(CargoExtensionProtocol.isValidIdentifier(good), good)
        }
        for bad in ["", ".", "..", "a..b", "a/b", "a b", "é", "a:b"] {
            XCTAssertFalse(CargoExtensionProtocol.isValidIdentifier(bad), bad)
        }
    }

    // MARK: Resident wire

    private struct ExtensionWire: Codable, Equatable {
        var extensions: [CargoRemoteExtensionSummary]
        var externalJobs: [CargoRemoteExternalJob]
        var inboxItems: [CargoRemoteInboxItem]
    }

    /// The three snapshot fields the clients read. A phone or an Apple TV reads this JSON.
    func testSnapshotExtensionFieldsKeepTheirWireFormat() throws {
        let expected = try fixture("ExtensionsWire")
        let at = Date(timeIntervalSince1970: 1_796_304_600)
        let wire = ExtensionWire(
            extensions: [CargoRemoteExtensionSummary(
                id: "org.example.archive", name: "Internet Archive", version: "1.0.0",
                description: "Browse public-domain films.", enabled: true, online: true, lastCheckedAt: at,
                catalogs: [CargoExtensionCatalog(id: "classic-scifi", name: "Classic Sci-Fi", kinds: [.movie])],
                titleActions: [CargoExtensionTitleAction(
                    id: "import", label: "Sources", symbol: "square.and.arrow.down", kinds: [.movie, .tv],
                    mode: .picker, supportsSeasonScope: true
                )],
                supportsJobs: true, hooks: [.libraryImported, .playbackCompleted]
            )],
            externalJobs: [CargoRemoteExternalJob(
                extensionID: "org.example.archive", extensionName: "Internet Archive",
                job: CargoExtensionJob(
                    id: "job_42", title: "Arrival (2016)", subtitle: "Importing to Inbox", state: .running,
                    progress: 0.5, stageLabel: "Importing 50%",
                    titleRef: CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865, imdbID: "tt2543164", title: "Arrival", year: 2016),
                    actions: [.cancel], updatedAt: at
                )
            )],
            inboxItems: [CargoRemoteInboxItem(
                id: "Arrival.2016.1080p.mkv", name: "Arrival.2016.1080p.mkv", title: "Arrival 2016",
                jobID: UUID(uuidString: "11111111-1111-1111-1111-111111111111"), canOrganize: true
            )]
        )
        XCTAssertEqual(String(decoding: try encoder.encode(wire), as: UTF8.self), expected)
        XCTAssertEqual(try decoder.decode(ExtensionWire.self, from: Data(expected.utf8)), wire)
        XCTAssertEqual(wire.externalJobs.first?.id, "org.example.archive:job_42")
        XCTAssertFalse(expected.contains("http"))
        XCTAssertFalse(expected.contains("token"))
    }

    func testOlderResidentSnapshotHasNoExtensionFieldsAndANewOneRoundTrips() throws {
        let input = try fixture("RemoteWireSnapshotInput")
        var snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(input.utf8))
        XCTAssertNil(snapshot.extensions)
        XCTAssertNil(snapshot.externalJobs)
        XCTAssertNil(snapshot.inboxItems)

        let wire = try decoder.decode(ExtensionWire.self, from: Data(try fixture("ExtensionsWire").utf8))
        snapshot.extensions = wire.extensions
        snapshot.externalJobs = wire.externalJobs
        snapshot.inboxItems = wire.inboxItems
        let text = String(decoding: try encoder.encode(snapshot), as: UTF8.self)
        let again = try decoder.decode(CargoRemoteSnapshot.self, from: Data(text.utf8))
        XCTAssertEqual(again.extensions, wire.extensions)
        XCTAssertEqual(again.externalJobs, wire.externalJobs)
        XCTAssertEqual(again.inboxItems, wire.inboxItems)
    }
    // MARK: Reference extension

    /// The answers of the Python reference extension (Extensions/watch-folder), as its HTTP
    /// server sent them. `python3 Extensions/watch-folder/selftest.py --write-fixture <this file>`
    /// writes the fixture again. Each part decodes with the decoder of `CargoExtensionClient`.
    func testWatchFolderReferenceExtensionAnswersDecode() throws {
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(try fixture("WatchFolderExtensionWire").utf8)) as? [String: Any]
        )
        func part<T: Decodable>(_ key: String, as type: T.Type) throws -> T {
            let value = try XCTUnwrap(object[key], "the fixture has no \(key)")
            return try decoder.decode(T.self, from: try JSONSerialization.data(withJSONObject: value))
        }

        let manifest = try XCTUnwrap(try part("manifest", as: CargoExtensionManifest.self).validated())
        XCTAssertEqual(manifest.id, "app.cargo.watch-folder")
        XCTAssertEqual(manifest.capabilities.catalogs.map(\.id), ["folder"])
        XCTAssertEqual(manifest.capabilities.titleActions.first?.mode, .picker)
        XCTAssertEqual(manifest.capabilities.titleActions.first?.kinds, [.movie])
        XCTAssertEqual(manifest.capabilities.jobs, CargoExtensionJobsCapability(enabled: true, pollIntervalSeconds: 5))
        XCTAssertEqual(manifest.capabilities.hooks, CargoExtensionHookEvent.allCases)

        let catalog = try part("catalog", as: CargoExtensionCatalogResponse.self)
        XCTAssertEqual(catalog.items.map(\.title), ["Night of the Living Dead", "Plan 9 from Outer Space"])
        XCTAssertEqual(catalog.items.first?.imdbID, "tt0063350")
        XCTAssertEqual(catalog.items.first?.year, 1968)
        XCTAssertFalse(catalog.hasMore)

        let options = try part("options", as: CargoExtensionOptionsResponse.self).sanitized()
        XCTAssertEqual(options.options.count, 1)
        XCTAssertEqual(options.options.first?.badges, ["MKV", "Subtitles"])
        XCTAssertEqual(options.options.first?.recommended, true)

        let run = try part("run", as: CargoExtensionRunResponse.self).sanitized()
        XCTAssertEqual(run.outcome, .accepted)
        XCTAssertEqual(run.jobID, "job_1")

        let jobs = try part("jobs", as: CargoExtensionJobsResponse.self).sanitized().jobs
        let job = try XCTUnwrap(jobs.first)
        XCTAssertEqual(job.state, .completed)
        XCTAssertEqual(job.progress, 1)
        XCTAssertEqual(job.actions, [.remove])
        XCTAssertNotNil(job.updatedAt, "a date with fractional seconds does not decode with .iso8601")
        XCTAssertEqual(job.titleRef?.imdbID, "tt0063350")

        XCTAssertEqual(try part("jobAction", as: CargoExtensionJobActionResponse.self).ok, true)

        let hooks = try part("hooks", as: [CargoExtensionHookPayload].self)
        XCTAssertEqual(hooks.count, 5)
        XCTAssertEqual(hooks.map(\.event), [
            .playbackStarted, .playbackPaused, .playbackStopped, .playbackCompleted, .playbackStarted
        ])
        XCTAssertNil(hooks[0].episode)
        XCTAssertEqual(hooks[4].episode, CargoExtensionHookEpisode(season: 1, episode: 2))
        XCTAssertEqual(hooks[4].title?.mediaType, .tv)
        XCTAssertEqual(hooks[4].libraryItemID, "show:Night-Show-1968")
    }

    func testInboxItemIDAcceptsARelativePathInsideTheInbox() {
        XCTAssertTrue(CargoInboxItemID.isWellFormed("Show.S01E02.mkv"))
        XCTAssertTrue(CargoInboxItemID.isWellFormed("Show/Show.S01E02.mkv"))
        XCTAssertTrue(CargoInboxItemID.isWellFormed("Show/Season 1/a..b.mkv"))
    }

    func testInboxItemIDRefusesAPathThatCouldLeaveTheInbox() {
        for id in ["", "/etc/hosts", "~/x.mkv", "../x.mkv", "a/../x.mkv", "a/./x.mkv", "a//x.mkv", "a/", ".", "..", "a\u{0}b.mkv"] {
            XCTAssertFalse(CargoInboxItemID.isWellFormed(id), id)
        }
    }
}
