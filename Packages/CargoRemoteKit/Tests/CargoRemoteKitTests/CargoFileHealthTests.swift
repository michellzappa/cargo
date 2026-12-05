import XCTest
@testable import CargoRemoteKit

final class CargoFileHealthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func probe(
        minutes: Double? = 120, video: Int = 1, audio: [String] = ["eng"], subs: [String] = [], readable: Bool = true
    ) -> CargoFileProbe {
        CargoFileProbe(
            readable: readable, durationSeconds: minutes.map { $0 * 60 }, videoStreams: video,
            audioLanguages: audio, subtitleLanguages: subs
        )
    }

    private func movie(_ probe: CargoFileProbe, sidecars: [String] = []) -> CargoHealthFileInput {
        CargoHealthFileInput(
            libraryItemID: "movie:Heat (1995)", title: "Heat (1995)", path: "Movies/Heat (1995).mkv",
            entry: CargoFileHealthEntry(sizeBytes: 1, modifiedAt: now, probedAt: now, probe: probe, sidecarLanguages: sidecars)
        )
    }

    private func episode(_ minutes: Double, path: String = "TV Shows/Show (2020)/Season 01/Show - S01E02.mkv") -> CargoHealthFileInput {
        CargoHealthFileInput(
            libraryItemID: "show:Show (2020)", title: "Show (2020)", path: path, season: 1, episode: 2,
            entry: CargoFileHealthEntry(sizeBytes: 1, modifiedAt: now, probedAt: now, probe: probe(minutes: minutes))
        )
    }

    private func reference(
        language: String? = "en", movie: Int? = 120, episodes: [String: Int] = ["S01E02": 45]
    ) -> CargoFileHealthReference {
        CargoFileHealthReference(
            originalLanguage: language, movieRuntimeMinutes: movie, episodeRuntimes: episodes, seasonsFetched: [1], fetchedAt: now
        )
    }

    private func kinds(_ file: CargoHealthFileInput, _ ref: CargoFileHealthReference?, subs: [String] = []) -> [CargoHealthKind] {
        CargoFileHealth.findings(for: file, reference: ref, expectations: .init(subtitleLanguages: subs)).map(\.kind)
    }

    // MARK: Languages

    func testLanguageCodesMatchAcrossForms() {
        XCTAssertEqual(CargoLanguage.code("eng"), "en")
        XCTAssertEqual(CargoLanguage.code("en-US"), "en")
        XCTAssertEqual(CargoLanguage.code("fre"), "fr")
        XCTAssertEqual(CargoLanguage.code("cn"), "zh")
        XCTAssertEqual(CargoLanguage.code("Japanese"), "ja")
        XCTAssertNil(CargoLanguage.code("und"))
        XCTAssertNil(CargoLanguage.code("xx"))
        XCTAssertNil(CargoLanguage.code(nil))
        XCTAssertTrue(CargoLanguage.matches("jpn", "ja"))
        XCTAssertFalse(CargoLanguage.matches("und", "und"))
    }

    // MARK: Unreadable

    func testUnreadableFileGetsOneFinding() {
        XCTAssertEqual(kinds(movie(.unreadable), reference()), [.unreadable])
        XCTAssertEqual(kinds(movie(probe(video: 0)), reference()), [.unreadable])
        XCTAssertEqual(kinds(movie(probe(audio: [])), reference()), [.unreadable])
        XCTAssertEqual(kinds(movie(probe(minutes: 0)), reference()), [.unreadable])
        XCTAssertEqual(kinds(movie(probe(minutes: nil)), reference()), [.unreadable])
    }

    func testHealthyFileHasNoFinding() {
        XCTAssertEqual(kinds(movie(probe()), reference()), [])
    }

    // MARK: Cut short

    func testMovieUnderSeventyPercentIsCutShort() {
        XCTAssertEqual(kinds(movie(probe(minutes: 83)), reference(movie: 120)), [.cutShort])
        XCTAssertEqual(kinds(movie(probe(minutes: 85)), reference(movie: 120)), [])
    }

    func testCutShortNeedsARuntime() {
        XCTAssertEqual(kinds(movie(probe(minutes: 5)), reference(movie: nil)), [])
        XCTAssertEqual(kinds(movie(probe(minutes: 3)), reference(movie: 6)), [])
        XCTAssertEqual(kinds(movie(probe(minutes: 5)), nil), [])
    }

    func testLongerMovieIsNotFlagged() {
        XCTAssertEqual(kinds(movie(probe(minutes: 170)), reference(movie: 120)), [])
    }

    // MARK: Wrong episode

    func testEpisodeWithinFortyPercentPasses() {
        XCTAssertEqual(kinds(episode(45), reference()), [])
        XCTAssertEqual(kinds(episode(27.5), reference()), [])
        XCTAssertEqual(kinds(episode(62), reference()), [])
    }

    func testEpisodeBeyondFortyPercentIsWrong() {
        XCTAssertEqual(kinds(episode(26), reference()), [.wrongEpisode])
        XCTAssertEqual(kinds(episode(64), reference()), [.wrongEpisode])
        XCTAssertEqual(kinds(episode(22), reference()), [.wrongEpisode])
    }

    func testEpisodeWithoutRuntimeIsNotChecked() {
        XCTAssertEqual(kinds(episode(5), reference(episodes: [:])), [])
        XCTAssertEqual(kinds(episode(5), reference(episodes: ["S01E02": 0])), [])
    }

    func testMultiEpisodeFileIsSkipped() {
        XCTAssertEqual(kinds(episode(90, path: "Show - S01E02E03.mkv"), reference()), [])
        XCTAssertEqual(kinds(episode(90, path: "Show - S01E02-E03.mkv"), reference()), [])
        XCTAssertTrue(CargoFileHealth.isMultiEpisode("Show S01E02-03.mkv"))
        XCTAssertFalse(CargoFileHealth.isMultiEpisode("Show S01E02.mkv"))
    }

    // MARK: Dubbed only

    func testDubbedOnlyFlagsWhenNoTrackIsOriginal() {
        let ref = reference(language: "ja")
        XCTAssertEqual(kinds(movie(probe(audio: ["eng"])), ref), [.dubbedOnly])
        XCTAssertEqual(kinds(movie(probe(audio: ["eng", "spa"])), ref), [.dubbedOnly])
        XCTAssertEqual(kinds(movie(probe(audio: ["eng", "jpn"])), ref), [])
    }

    func testUntaggedAudioNeverFlags() {
        XCTAssertEqual(kinds(movie(probe(audio: ["und"])), reference(language: "ja")), [])
        XCTAssertEqual(kinds(movie(probe(audio: ["eng", "und"])), reference(language: "ja")), [])
    }

    func testUnknownOriginalLanguageNeverFlags() {
        XCTAssertEqual(kinds(movie(probe(audio: ["eng"])), reference(language: nil)), [])
        XCTAssertEqual(kinds(movie(probe(audio: ["eng"])), reference(language: "xx")), [])
    }

    func testOriginalLanguageMatchesThreeLetterTags() {
        XCTAssertEqual(kinds(movie(probe(audio: ["fra"])), reference(language: "fr")), [])
        XCTAssertEqual(kinds(movie(probe(audio: ["zho"])), reference(language: "cn")), [])
    }

    // MARK: Subtitles

    func testNoSubtitlesFlagsWhenNeitherEmbeddedNorSidecar() {
        let file = movie(probe(audio: ["jpn"]))
        XCTAssertEqual(kinds(file, reference(language: "ja"), subs: ["en"]), [.noSubtitles])
        XCTAssertEqual(kinds(movie(probe(audio: ["jpn"], subs: ["eng"])), reference(language: "ja"), subs: ["en"]), [])
        XCTAssertEqual(kinds(movie(probe(audio: ["jpn"]), sidecars: ["en"]), reference(language: "ja"), subs: ["en"]), [])
        XCTAssertEqual(kinds(movie(probe(audio: ["jpn"]), sidecars: ["und"]), reference(language: "ja"), subs: ["en"]), [])
    }

    func testSubtitleInAnotherLanguageDoesNotCount() {
        let file = movie(probe(audio: ["jpn"], subs: ["spa"]))
        XCTAssertEqual(kinds(file, reference(language: "ja"), subs: ["en"]), [.noSubtitles])
    }

    func testAudioInTheWantedLanguageNeedsNoSubtitles() {
        XCTAssertEqual(kinds(movie(probe(audio: ["eng"])), reference(), subs: ["en"]), [])
    }

    func testNoWantedLanguageTurnsTheCheckOff() {
        XCTAssertEqual(kinds(movie(probe(audio: ["jpn"])), reference(language: "ja"), subs: []), [])
    }

    func testEveryWantedLanguageIsChecked() {
        let finding = CargoFileHealth.findings(
            for: movie(probe(audio: ["jpn"], subs: ["eng"])), reference: reference(language: "ja"),
            expectations: .init(subtitleLanguages: ["en", "nl"])
        )
        XCTAssertEqual(finding.map(\.kind), [.noSubtitles])
        XCTAssertEqual(finding.first?.message, "No Dutch subtitles.")
    }

    // MARK: Actions and messages

    func testEachKindHasTheRightAction() {
        let cut = CargoFileHealth.findings(for: movie(probe(minutes: 60)), reference: reference(), expectations: .init())
        XCTAssertEqual(cut.first?.action, .getAnotherRelease)
        XCTAssertEqual(cut.first?.message, "Runs 60 min. TMDB says 120 min.")
        let subs = CargoFileHealth.findings(
            for: movie(probe(audio: ["jpn"])), reference: reference(language: "ja"), expectations: .init(subtitleLanguages: ["en"])
        )
        XCTAssertEqual(subs.first?.action, .fetchSubtitles)
        let dub = CargoFileHealth.findings(for: movie(probe(audio: ["eng"])), reference: reference(language: "ja"), expectations: .init())
        XCTAssertEqual(dub.first?.message, "Audio is English only. The original is Japanese.")
    }

    // MARK: Cache and reference

    func testEntryMatchesSizeAndModifiedTime() {
        let entry = CargoFileHealthEntry(sizeBytes: 10, modifiedAt: now, probedAt: now, probe: probe())
        XCTAssertTrue(entry.matches(sizeBytes: 10, modifiedAt: now))
        XCTAssertFalse(entry.matches(sizeBytes: 11, modifiedAt: now))
        XCTAssertFalse(entry.matches(sizeBytes: 10, modifiedAt: now.addingTimeInterval(5)))
    }

    func testReferenceRefreshesWhenOldOrWhenASeasonIsNew() {
        let ref = reference()
        XCTAssertFalse(ref.needsRefresh(seasons: [1], now: now.addingTimeInterval(86_400)))
        XCTAssertTrue(ref.needsRefresh(seasons: [1, 2], now: now))
        XCTAssertTrue(ref.needsRefresh(seasons: [1], now: now.addingTimeInterval(31 * 86_400)))
    }

    func testEntryRoundTripsAsJSON() throws {
        let entry = CargoFileHealthEntry(sizeBytes: 10, modifiedAt: now, probedAt: now, probe: probe(subs: ["eng"]), sidecarLanguages: ["en"])
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(CargoFileHealthEntry.self, from: data), entry)
    }

    // MARK: Report

    func testReportGroupsFindingsByTitle() {
        let report = CargoFileHealth.report(
            files: [movie(probe(minutes: 60)), episode(10), episode(11, path: "TV Shows/Show (2020)/Season 01/Show - S01E02b.mkv")],
            references: ["movie:Heat (1995)": reference(), "show:Show (2020)": reference()],
            expectations: .init(), waiting: 2, now: now
        )
        XCTAssertEqual(report.filesChecked, 3)
        XCTAssertEqual(report.titles.map(\.libraryItemID), ["movie:Heat (1995)", "show:Show (2020)"])
        XCTAssertEqual(report.badge(forLibraryItem: "movie:Heat (1995)"), "Cut short")
        XCTAssertEqual(report.badge(forLibraryItem: "show:Show (2020)"), "2 file issues")
        XCTAssertNil(report.badge(forLibraryItem: "movie:Other (2000)"))
        XCTAssertTrue(report.summaryLine.contains("2 titles"))
        XCTAssertTrue(report.summaryLine.contains("2 files wait"))
    }

    func testReportLinesForPagesAndTheTVWarning() {
        let report = CargoFileHealth.report(
            files: [movie(.unreadable)], references: [:], expectations: .init(), waiting: 0, now: now
        )
        XCTAssertEqual(report.pageLines(forLibraryItem: "movie:Heat (1995)"), ["Cargo cannot read this file. Get another release."])
        XCTAssertEqual(report.unreadableLine(forLibraryItem: "movie:Heat (1995)"), "Cargo cannot read this file.")
        let cut = CargoFileHealth.report(
            files: [movie(probe(minutes: 30))], references: ["movie:Heat (1995)": reference()], expectations: .init(), waiting: 0, now: now
        )
        XCTAssertNil(cut.unreadableLine(forLibraryItem: "movie:Heat (1995)"))
    }

    func testBadgeCanOmitMissingSubtitlesWithoutHidingOtherProblems() {
        let subtitles = CargoHealthFinding(
            libraryItemID: "show", title: "Show", path: "episode-1.mkv", episode: "S01E01",
            kind: .noSubtitles, message: "No subtitles.", action: .fetchSubtitles
        )
        let broken = CargoHealthFinding(
            libraryItemID: "show", title: "Show", path: "episode-2.mkv", episode: "S01E02",
            kind: .unreadable, message: "Cargo cannot read this file.", action: .getAnotherRelease
        )
        var report = CargoFileHealthReport(generatedAt: now, filesChecked: 2, filesWaiting: 0, findings: [subtitles, broken])
        XCTAssertEqual(report.badge(forLibraryItem: "show"), "2 file issues")
        XCTAssertEqual(report.badge(forLibraryItem: "show", excluding: .noSubtitles), CargoHealthKind.unreadable.label)
        report.findings = [subtitles]
        XCTAssertNil(report.badge(forLibraryItem: "show", excluding: .noSubtitles))
    }

    func testEmptyReportSaysSo() {
        let report = CargoFileHealth.report(files: [movie(probe())], references: [:], expectations: .init(), waiting: 0, now: now)
        XCTAssertEqual(report.summaryLine, "No file problems found in 1 files.")
    }

    func testReportDecodesWithMissingFields() throws {
        let json = #"{"generatedAt": 0}"#.data(using: .utf8)!
        let decoder = JSONDecoder()
        let report = try decoder.decode(CargoFileHealthReport.self, from: json)
        XCTAssertTrue(report.findings.isEmpty)
    }
}
