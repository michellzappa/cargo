import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class YouTubeDownloadTests: XCTestCase {
    private let id = "dQw4w9WgXcQ"

    private func info(_ extra: String = "") throws -> YouTubeVideoInfo {
        let json = """
        {"id":"\(id)","title":"Never Gonna Give You Up","channel":"Rick Astley","channel_id":"UCuAXFkgsw1L7xaCfnd5JJOw",
         "upload_date":"20091025","duration":212.0,"description":"The official video.","live_status":"not_live",
         "availability":"public"\(extra)}
        """
        return try YouTubeVideoInfo.decode(Data(json.utf8))
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("YouTubeDownloadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    // MARK: Progress

    func testProgressReadsPercentLinesAcrossVideoAndAudio() {
        var progress = YouTubeProgress()
        XCTAssertFalse(progress.feed("[info] dQw4w9WgXcQ: Downloading 1 format(s): 137+140"))
        XCTAssertFalse(progress.feed("[download] Destination: /tmp/x.f137.mp4"))
        XCTAssertTrue(progress.feed("[download]  42.3% of   50.00MiB at    2.00MiB/s ETA 00:15"))
        XCTAssertEqual(progress.fraction, 0.2115, accuracy: 0.0001)
        XCTAssertTrue(progress.feed("[download] 100% of   50.00MiB in 00:00:25"))
        XCTAssertEqual(progress.fraction, 0.5, accuracy: 0.0001)
        XCTAssertFalse(progress.feed("[download] Destination: /tmp/x.f140.m4a"))
        XCTAssertTrue(progress.feed("[download]  50.0% of    3.00MiB at    1.00MiB/s ETA 00:01"))
        XCTAssertEqual(progress.fraction, 0.75, accuracy: 0.0001)
    }

    func testProgressNeverFallsAndNeverReachesOne() {
        var progress = YouTubeProgress()
        progress.feed("[info] x: Downloading 1 format(s): 18")
        progress.feed("[download] Destination: /tmp/x.mp4")
        progress.feed("[download]  60.0% of 10.00MiB")
        XCTAssertFalse(progress.feed("[download]  30.0% of 10.00MiB"))
        XCTAssertEqual(progress.fraction, 0.6, accuracy: 0.0001)
        progress.feed("[download] 100% of 10.00MiB")
        XCTAssertEqual(progress.fraction, 0.99, accuracy: 0.0001)
    }

    func testProgressIgnoresOtherLines() {
        var progress = YouTubeProgress()
        for line in ["[youtube] Extracting URL", "[Merger] Merging formats into \"x.mp4\"", "[download] Sleeping 1 seconds", ""] {
            XCTAssertFalse(progress.feed(line), line)
        }
        XCTAssertEqual(progress.fraction, 0)
    }

    // MARK: Refusals

    func testRefusesLiveAndUpcomingVideos() throws {
        for status in ["is_live", "is_upcoming"] {
            let video = try YouTubeVideoInfo.decode(Data(#"{"id":"dQw4w9WgXcQ","title":"T","live_status":"\#(status)"}"#.utf8))
            XCTAssertNotNil(YouTubeDownloadRules.refusal(for: video), status)
        }
    }

    func testRefusesMembersOnlyLoginOnlyAndPremiumVideos() throws {
        for availability in ["subscriber_only", "needs_auth", "premium_only"] {
            let video = try YouTubeVideoInfo.decode(Data(#"{"id":"dQw4w9WgXcQ","title":"T","availability":"\#(availability)"}"#.utf8))
            XCTAssertNotNil(YouTubeDownloadRules.refusal(for: video), availability)
        }
        let login = try YouTubeVideoInfo.decode(Data(#"{"id":"dQw4w9WgXcQ","title":"T","availability":"needs_auth"}"#.utf8))
        XCTAssertTrue(try XCTUnwrap(YouTubeDownloadRules.refusal(for: login)).contains("cookies"))
    }

    func testAcceptsAFinishedPublicVideo() throws {
        XCTAssertNil(YouTubeDownloadRules.refusal(for: try info()))
        let unlisted = try YouTubeVideoInfo.decode(Data(#"{"id":"dQw4w9WgXcQ","title":"T","availability":"unlisted","live_status":"was_live"}"#.utf8))
        XCTAssertNil(YouTubeDownloadRules.refusal(for: unlisted))
    }

    func testMetadataReadsAllFields() throws {
        let video = try info()
        XCTAssertEqual(video.channelName, "Rick Astley")
        XCTAssertEqual(video.durationSeconds, 212)
        XCTAssertEqual(video.sidecar, CargoVideoSidecar(
            videoID: id, title: "Never Gonna Give You Up", channel: "Rick Astley", channelID: "UCuAXFkgsw1L7xaCfnd5JJOw",
            uploadDate: "2009-10-25", durationSeconds: 212, description: "The official video."
        ))
        let noChannel = try YouTubeVideoInfo.decode(Data(#"{"id":"dQw4w9WgXcQ","title":"T","uploader":"Someone"}"#.utf8))
        XCTAssertEqual(noChannel.channelName, "Someone")
    }

    func testSidecarKeepsTheFirst2000CharactersOfTheDescription() {
        let sidecar = CargoVideoSidecar(videoID: id, title: "T", channel: "C", description: String(repeating: "a", count: 5_000))
        XCTAssertEqual(sidecar.description?.count, 2_000)
    }

    // MARK: Failures

    func testExtractorErrorsSayToUpgradeYtDlp() {
        let samples = [
            "ERROR: [youtube] dQw4w9WgXcQ: Sign in to confirm you're not a bot",
            "ERROR: Unable to extract uploader id; please report this issue",
            "WARNING: [youtube] nsig extraction failed\nERROR: unable to download video data: HTTP Error 403: Forbidden",
            "ERROR: [youtube] x: Signature extraction failed"
        ]
        for sample in samples {
            let failure = YouTubeDownloadRules.failure(errorOutput: sample)
            XCTAssertTrue(failure.needsUpgrade, sample)
            XCTAssertTrue(failure.message.contains("brew upgrade yt-dlp"), sample)
        }
    }

    func testOtherErrorsKeepTheirOwnMessage() {
        let failure = YouTubeDownloadRules.failure(errorOutput: "ERROR: [youtube] dQw4w9WgXcQ: Video unavailable")
        XCTAssertFalse(failure.needsUpgrade)
        XCTAssertEqual(failure.message, "yt-dlp failed: [youtube] dQw4w9WgXcQ: Video unavailable")
    }

    func testAgeCheckIsARefusalNotAnUpgrade() {
        let failure = YouTubeDownloadRules.failure(
            errorOutput: "ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate for some users."
        )
        XCTAssertFalse(failure.needsUpgrade)
        XCTAssertTrue(failure.message.contains("age-restricted"))
    }

    // MARK: Arguments and environment

    func testDownloadArgumentsUseTheFormatAndNeverPassCookies() {
        let directory = URL(fileURLWithPath: "/tmp/stage", isDirectory: true)
        let arguments = YouTubeDownloadRules.downloadArguments(videoID: id, directory: directory, ffmpegDirectory: "/opt/homebrew/bin")
        func value(after flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        XCTAssertEqual(value(after: "-f"), "bv*[vcodec^=avc1][height<=1080]+ba[ext=m4a]/b[ext=mp4]/b")
        XCTAssertEqual(value(after: "--merge-output-format"), "mp4")
        XCTAssertEqual(value(after: "--ffmpeg-location"), "/opt/homebrew/bin")
        XCTAssertEqual(value(after: "--convert-thumbnails"), "jpg")
        XCTAssertEqual(value(after: "-o"), "/tmp/stage/%(id)s.%(ext)s")
        for flag in ["--no-playlist", "--write-thumbnail", "--newline", "--progress"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        XCTAssertFalse(arguments.contains { $0.contains("cookies") })
        XCTAssertEqual(arguments.suffix(2), ["--", "https://www.youtube.com/watch?v=\(id)"])
        XCTAssertFalse(YouTubeDownloadRules.infoArguments(videoID: id).contains { $0.contains("cookies") })
        XCTAssertEqual(YouTubeDownloadRules.infoArguments(videoID: id).first, "-J")
    }

    func testCaptionArgumentsAskForManualThenAutoSRT() {
        let directory = URL(fileURLWithPath: "/tmp/stage", isDirectory: true)
        let plain = YouTubeDownloadRules.downloadArguments(videoID: id, directory: directory, ffmpegDirectory: "/x")
        XCTAssertFalse(plain.contains("--write-subs"))
        let arguments = YouTubeDownloadRules.downloadArguments(
            videoID: id, directory: directory, ffmpegDirectory: "/x", captionLanguages: ["en", "nl"]
        )
        func value(after flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        XCTAssertTrue(arguments.contains("--write-subs"))
        XCTAssertTrue(arguments.contains("--write-auto-subs"))
        XCTAssertEqual(value(after: "--sub-langs"), "en,nl")
        XCTAssertEqual(value(after: "--convert-subs"), "srt")
        XCTAssertEqual(arguments.suffix(2), ["--", "https://www.youtube.com/watch?v=\(id)"])
    }

    func testCaptionLanguagesComeFromTheSettingAndStaySafe() {
        XCTAssertEqual(YouTubeDownloadRules.captionLanguages(fromSetting: "en"), ["en"])
        XCTAssertEqual(YouTubeDownloadRules.captionLanguages(fromSetting: "EN, pt-BR;en"), ["en", "pt-br"])
        XCTAssertEqual(YouTubeDownloadRules.captionLanguages(fromSetting: "--exec x"), ["x"])
        XCTAssertEqual(YouTubeDownloadRules.captionLanguages(fromSetting: ""), [])
    }

    func testPlaceMovesCaptionsBesideTheVideo() throws {
        let root = try temporaryRoot()
        let staging = try stage(root)
        try Data("1".utf8).write(to: staging.appendingPathComponent("\(id).en.srt"))
        try Data("2".utf8).write(to: staging.appendingPathComponent("\(id).nl.srt"))
        let placed = try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube")
        let stem = placed.deletingPathExtension().lastPathComponent
        let names = try FileManager.default.contentsOfDirectory(atPath: placed.deletingLastPathComponent().path)
        XCTAssertTrue(names.contains("\(stem).en.srt"))
        XCTAssertTrue(names.contains("\(stem).nl.srt"))
        XCTAssertEqual(TheaterMediaEngine.discoverSidecarSubtitles(for: placed).map(\.language).sorted(), ["en", "nl"])
    }

    func testChildPathStartsWithDenoAndFfmpegDirectories() {
        let environment = YouTubeDownloadRules.environment(
            base: ["PATH": "/usr/bin:/bin:/opt/deno/bin", "HOME": "/Users/x"],
            denoDirectory: "/opt/deno/bin", ffmpegDirectory: "/opt/homebrew/bin"
        )
        XCTAssertEqual(environment["PATH"], "/opt/deno/bin:/opt/homebrew/bin:/usr/bin:/bin")
        XCTAssertEqual(environment["HOME"], "/Users/x")
    }

    // MARK: Naming

    func testOutputPathFollowsTheShelfLayout() {
        XCTAssertEqual(
            CargoVideoNaming.relativePath(folder: "YouTube", channel: "Rick Astley", title: "Never Gonna Give You Up", videoID: id),
            "YouTube/Rick Astley/Never Gonna Give You Up [dQw4w9WgXcQ].mp4"
        )
    }

    func testNamesAreCleanedLikeTheOrganizerDoes() {
        XCTAssertEqual(
            CargoVideoNaming.relativePath(folder: "YouTube", channel: "A/B: C", title: "What? 1/2: the \"end\"", videoID: id),
            "YouTube/A-B- C/What? 1-2- the \"end\" [dQw4w9WgXcQ].mp4"
        )
        XCTAssertEqual(CargoVideoNaming.cleanPart("..hidden", fallback: "x"), "hidden")
        XCTAssertEqual(CargoVideoNaming.cleanPart("   ", fallback: "Unknown channel"), "Unknown channel")
        XCTAssertEqual(CargoVideoNaming.cleanPart(String(repeating: "a", count: 300), fallback: "x").count, CargoVideoNaming.partLimit)
        XCTAssertEqual(CargoVideoNaming.cleanPart("Line\nbreak\u{7}", fallback: "x"), "Linebreak")
    }

    func testStemParsing() {
        XCTAssertEqual(CargoVideoNaming.videoID(inStem: "Title [dQw4w9WgXcQ]"), id)
        XCTAssertNil(CargoVideoNaming.videoID(inStem: "Title [not an id]"))
        XCTAssertNil(CargoVideoNaming.videoID(inStem: "Title"))
        XCTAssertEqual(CargoVideoNaming.title(inStem: "Title [dQw4w9WgXcQ]"), "Title")
        XCTAssertEqual(CargoVideoNaming.title(inStem: "Title [x]"), "Title [x]")
        XCTAssertEqual(CargoVideoNaming.isoDate(fromYtDlp: "20091025"), "2009-10-25")
        XCTAssertNil(CargoVideoNaming.isoDate(fromYtDlp: "2009-10-25"))
        XCTAssertNil(CargoVideoNaming.isoDate(fromYtDlp: nil))
    }

    // MARK: Moving into the shelf

    private func stage(_ root: URL, thumbnail: Bool = true) throws -> URL {
        let staging = root.appendingPathComponent("_Inbox/.cargo-youtube-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: staging.appendingPathComponent("\(id).mp4"))
        if thumbnail { try Data("image".utf8).write(to: staging.appendingPathComponent("\(id).jpg")) }
        return staging
    }

    func testPlaceWritesVideoThumbnailAndSidecar() throws {
        let root = try temporaryRoot()
        let staging = try stage(root)
        let placed = try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube")
        let folder = root.appendingPathComponent("YouTube/Rick Astley")
        XCTAssertEqual(placed.path, folder.appendingPathComponent("Never Gonna Give You Up [\(id)].mp4").path)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, [
            "Never Gonna Give You Up [\(id)].cargo-video.json", "Never Gonna Give You Up [\(id)].jpg",
            "Never Gonna Give You Up [\(id)].mp4"
        ])
        let sidecar = try XCTUnwrap(CargoVideoSidecar.read(at: CargoVideoSidecar.url(forVideoAt: placed)))
        XCTAssertEqual(sidecar.videoID, id)
        XCTAssertEqual(sidecar.channel, "Rick Astley")
    }

    func testPlaceWorksWithoutAThumbnail() throws {
        let root = try temporaryRoot()
        let staging = try stage(root, thumbnail: false)
        try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("YouTube/Rick Astley").path)
        XCTAssertEqual(names.count, 2)
    }

    func testPlaceNeverOverwritesAndKeepsTheShelfUntouched() throws {
        let root = try temporaryRoot()
        let existing = root.appendingPathComponent("YouTube/Rick Astley/Never Gonna Give You Up [\(id)].mp4")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: existing)
        let staging = try stage(root)
        XCTAssertThrowsError(try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube"))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: existing.deletingLastPathComponent().path).count, 1)
    }

    func testPlaceWithNoMP4LeavesNothingInTheShelf() throws {
        let root = try temporaryRoot()
        let staging = root.appendingPathComponent("_Inbox/.cargo-youtube-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        XCTAssertThrowsError(try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("YouTube").path))
    }

    // MARK: Library index

    func testLibraryIndexReadsTheSidecarOfAVideo() throws {
        let root = try temporaryRoot()
        let staging = try stage(root)
        try YouTubeShelfWriter.place(info: try info(), staging: staging, root: root, folder: "YouTube")
        // A movie with the same title in Movies stays a movie.
        let movie = root.appendingPathComponent("Movies/Never Gonna Give You Up (2009).mkv")
        try FileManager.default.createDirectory(at: movie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("m".utf8).write(to: movie)

        let items = LibraryIndex.scan(root: root, settings: CargoSettings())
        let video = try XCTUnwrap(items.first { $0.kind == .video })
        XCTAssertEqual(video.id, "video:\(id)")
        XCTAssertEqual(video.title, "Never Gonna Give You Up")
        XCTAssertEqual(video.channel, "Rick Astley")
        XCTAssertEqual(video.durationSeconds, 212)
        XCTAssertEqual(video.videoID, id)
        XCTAssertEqual(video.shelfID, CargoShelf.youtubeID)
        XCTAssertNil(video.year)
        XCTAssertEqual(video.relativePath, "YouTube/Rick Astley/Never Gonna Give You Up [\(id)].mp4")
        XCTAssertEqual(items.filter { $0.kind == .movie }.count, 1)
        // The thumbnail and the sidecar are not library items.
        XCTAssertEqual(items.count, 2)
        let wire = CargoRemoteLibraryItem(video)
        XCTAssertEqual(wire.kind, .video)
        XCTAssertEqual(wire.channel, "Rick Astley")
        XCTAssertEqual(wire.durationSeconds, 212)
        XCTAssertEqual(wire.thumbnailURL, "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(wire), as: UTF8.self).contains(root.path))
    }

    func testLibraryIndexReadsAVideoWithoutASidecarFromItsName() throws {
        let root = try temporaryRoot()
        let file = root.appendingPathComponent("YouTube/Some Channel/A talk [\(id)].mp4")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v".utf8).write(to: file)
        let video = try XCTUnwrap(LibraryIndex.scan(root: root, settings: CargoSettings()).first)
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.title, "A talk")
        XCTAssertEqual(video.channel, "Some Channel")
        XCTAssertEqual(video.videoID, id)
    }

    // MARK: Shelf

    func testYouTubeShelfDefaults() {
        let shelf = CargoShelf.youtube
        XCTAssertEqual([shelf.id, shelf.name, shelf.folderName], ["youtube", "YouTube", "YouTube"])
        XCTAssertTrue(shelf.genreIDs.isEmpty)
        XCTAssertTrue(CargoShelf.defaults.contains(shelf))
        XCTAssertTrue(shelf.media.accepts(.video))
        XCTAssertFalse(shelf.media.accepts(.movie))
        XCTAssertFalse(shelf.media.accepts(.show))
        XCTAssertFalse(CargoShelfMedia.both.accepts(.video))
        XCTAssertNil(CargoShelf.validationError(CargoShelf.defaults, reserved: ["_Inbox", "Movies", "TV Shows"]))
    }

    func testTMDBRoutingNeverPicksTheYouTubeShelf() {
        let shelves = CargoShelf.defaults
        for genres in [[CargoShelf.documentaryGenreID], [99, 18], [], [0], [35]] {
            for kind in [CargoRemoteLibraryKind.movie, .show, .video] {
                XCTAssertNotEqual(CargoShelf.route(kind: kind, genreIDs: genres, shelves: shelves)?.id, CargoShelf.youtubeID)
            }
        }
        // Even a youtube shelf that someone gave genre IDs does not take a movie or a show.
        var odd = CargoShelf.youtube
        odd.genreIDs = [99]
        XCTAssertNil(CargoShelf.route(kind: .movie, genreIDs: [99], shelves: [odd]))
        XCTAssertNil(CargoShelf.route(kind: .show, genreIDs: [99], shelves: [odd]))
    }

    func testMigrationAddsTheShelfOnceToAnOlderSettingsFile() throws {
        let old = #"{"moviesDirectoryName":"Movies","shelves":[{"id":"documentaries","name":"Documentaries","folderName":"Documentaries","media":"both","genreIDs":[99]}]}"#
        let migrated = try JSONDecoder().decode(CargoSettings.self, from: Data(old.utf8))
        XCTAssertEqual(migrated.shelves.map(\.id), ["documentaries", "youtube"])
        XCTAssertTrue(migrated.youtubeShelfMigrated)
        // The saved result remembers the migration, so a deleted shelf stays deleted.
        var deleted = migrated
        deleted.shelves.removeAll { $0.id == "youtube" }
        let again = try JSONDecoder().decode(CargoSettings.self, from: JSONEncoder().encode(deleted))
        XCTAssertEqual(again.shelves.map(\.id), ["documentaries"])
    }

    func testMigrationRespectsAFolderOrIDThatIsTaken() throws {
        let clash = #"{"shelves":[{"id":"mine","name":"Mine","folderName":"youtube","media":"both","genreIDs":[]}]}"#
        XCTAssertEqual(try JSONDecoder().decode(CargoSettings.self, from: Data(clash.utf8)).shelves.map(\.id), ["mine"])
        let present = #"{"shelves":[{"id":"youtube","name":"Clips","folderName":"Clips","media":"video","genreIDs":[]}]}"#
        let settings = try JSONDecoder().decode(CargoSettings.self, from: Data(present.utf8))
        XCTAssertEqual(settings.shelves.map(\.name), ["Clips"])
    }

    func testMigrationKeepsAnEmptySavedListEmptyAfterTheFirstRun() throws {
        var empty = CargoSettings()
        empty.shelves = []
        let saved = try JSONEncoder().encode(empty)
        XCTAssertEqual(try JSONDecoder().decode(CargoSettings.self, from: saved).shelves, [])
        // An old file with an empty list gets the shelf once.
        let old = try JSONDecoder().decode(CargoSettings.self, from: Data(#"{"shelves":[]}"#.utf8))
        XCTAssertEqual(old.shelves.map(\.id), ["youtube"])
    }

    // MARK: Title matching

    func testVideoItemsAreSkippedByTitleMatching() {
        var state = CargoState.empty
        state.libraryItems = [
            LibraryItem(
                id: "video:\(id)", kind: .video, title: "Free Solo", year: nil, relativePath: "YouTube/C/Free Solo [\(id)].mp4",
                sizeBytes: 1, addedAt: Date(), episodes: [:], shelfID: "youtube", videoID: id
            )
        ]
        let watch = IMDbWatchlistItem(id: "tt7775622", title: "Free Solo", year: nil, titleType: nil, addedAt: Date())
        XCTAssertNil(state.libraryItem(matching: watch))
        let typed = IMDbWatchlistItem(id: "tt7775622", title: "Free Solo", year: nil, titleType: "movie", addedAt: Date())
        XCTAssertNil(state.libraryItem(matching: typed))
        var index = KnownMediaIndex()
        index.insertLibraryItem(state.libraryItems[0])
        XCTAssertNil(index.holder(forFileName: "Free.Solo.2018.1080p.mkv", settings: CargoSettings()))
    }

    // MARK: Watched clean-up and Keep Forever

    @MainActor
    func testWatchedVideoIsDoneForCleanUpAndKeepForeverBlocksTheMove() throws {
        let item = LibraryItem(
            id: "video:\(id)", kind: .video, title: "Never Gonna Give You Up", year: nil,
            relativePath: "YouTube/Rick Astley/x [\(id)].mp4", sizeBytes: 1, addedAt: Date(), episodes: [:],
            shelfID: "youtube", videoID: id
        )
        let title = try XCTUnwrap(item.personalTitle(metadata: nil))
        XCTAssertEqual(title.key, "youtube:\(id)")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cleanup = CargoCleanupSettings(enabled: true, waitDays: 30, cleanupActiveSince: now.addingTimeInterval(-90 * 86_400))
        func report(_ state: CargoState, at date: Date) -> CargoCleanupReport {
            CargoLibraryCleanup.evaluate(
                items: [CargoCleanupLibraryItem(id: item.id, title: item.displayTitle, personalTitle: title, episodes: [:])],
                catalog: state.personalCatalog, settings: cleanup, now: date, libraryAvailable: true
            )
        }
        var state = CargoState.empty
        XCTAssertTrue(report(state, at: now).titles.isEmpty, "an unwatched video is never done")

        try CargoCoordinator.apply(
            .setWatched(title: title, episode: nil, watched: true, requestID: UUID()), source: .playback, to: &state,
            now: now.addingTimeInterval(-40 * 86_400)
        )
        XCTAssertEqual(report(state, at: now).due(at: now).map(\.id), [item.id])

        try CargoCoordinator.apply(.setKeepForever(title: title, keep: true), to: &state, now: now)
        let kept = report(state, at: now)
        XCTAssertTrue(try XCTUnwrap(kept.titles.first).isKept)
        XCTAssertTrue(kept.due(at: now).isEmpty)
        XCTAssertEqual(kept.pageLine(forLibraryItem: item.id, now: now), "Kept forever.")
    }

    func testAMovieAndAVideoWithTheSameNameStaySeparateInTheCatalog() {
        let movie = CargoPersonalTitle(mediaType: .movie, tmdbID: 1, imdbID: "tt0000001", title: "Same", year: 2000)
        let video = CargoPersonalTitle.video(id: id, title: "Same")
        XCTAssertFalse(movie.matches(video))
        XCTAssertFalse(video.matches(movie))
        XCTAssertTrue(video.matches(.video(id: id, title: "Renamed")))
        XCTAssertNotNil(video.validated())
        XCTAssertNil(CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: nil, title: "x", year: nil, youtubeID: "short").validated())
    }
}
