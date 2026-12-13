import Foundation

// File health checks (#104). The resident probes each library video file and caches the result. This file holds
// the pure rules: language matching, thresholds, the findings and the report the clients show.

/// Language codes in one form. ISO 639-2 codes, English names and TMDB codes all map to the two-letter code.
public enum CargoLanguage {
    private static let aliases: [String: String] = [
        "eng": "en", "english": "en", "por": "pt", "portuguese": "pt", "spa": "es", "spanish": "es",
        "fre": "fr", "fra": "fr", "french": "fr", "ger": "de", "deu": "de", "german": "de",
        "ita": "it", "italian": "it", "jpn": "ja", "japanese": "ja", "kor": "ko", "korean": "ko",
        "chi": "zh", "zho": "zh", "cmn": "zh", "yue": "zh", "cn": "zh", "chinese": "zh", "mandarin": "zh", "cantonese": "zh",
        "dut": "nl", "nld": "nl", "dutch": "nl", "swe": "sv", "swedish": "sv", "rus": "ru", "russian": "ru",
        "nor": "no", "nob": "no", "nno": "no", "nb": "no", "nn": "no", "norwegian": "no",
        "dan": "da", "danish": "da", "fin": "fi", "finnish": "fi", "pol": "pl", "polish": "pl",
        "tur": "tr", "turkish": "tr", "ara": "ar", "arabic": "ar", "heb": "he", "hebrew": "he", "iw": "he",
        "hin": "hi", "hindi": "hi", "tha": "th", "thai": "th", "ind": "id", "indonesian": "id", "in": "id",
        "ces": "cs", "cze": "cs", "czech": "cs", "ell": "el", "gre": "el", "greek": "el", "hun": "hu", "hungarian": "hu",
        "ron": "ro", "rum": "ro", "romanian": "ro", "ukr": "uk", "ukrainian": "uk", "vie": "vi", "vietnamese": "vi",
        "cat": "ca", "catalan": "ca", "fas": "fa", "per": "fa", "persian": "fa", "tgl": "tl", "fil": "tl",
        "ptbr": "pt", "pob": "pt"
    ]
    /// Tags that mean no language is known.
    private static let unknown: Set<String> = ["", "und", "undefined", "unknown", "zxx", "mis", "mul", "qaa", "xx", "no linguistic content"]

    /// The two-letter code of a tag, or nil when the tag names no language. A region suffix is dropped.
    public static func code(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if unknown.contains(lower) { return nil }
        if let direct = aliases[lower] { return direct }
        let first = lower.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." || $0 == " " }).first.map(String.init) ?? lower
        if unknown.contains(first) { return nil }
        return aliases[first] ?? first
    }

    /// True when both tags name the same known language.
    public static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let a = code(lhs), let b = code(rhs) else { return false }
        return a == b
    }

    /// The English name of a language, for messages.
    public static func displayName(_ raw: String) -> String {
        let code = code(raw) ?? raw
        return Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized ?? raw.uppercased()
    }
}

/// What the probe read from one file.
public struct CargoFileProbe: Codable, Equatable, Sendable {
    /// False when the probe could not open the container.
    public var readable: Bool
    public var durationSeconds: Double?
    public var videoStreams: Int
    /// One tag per audio stream, as the file writes it. "und" when the stream has no tag.
    public var audioLanguages: [String]
    /// One tag per embedded subtitle stream.
    public var subtitleLanguages: [String]
    /// Resolution, codecs and range (#531). Nil for a probe that predates it or came from AVFoundation.
    public var format: CargoMediaFormat?

    public init(
        readable: Bool, durationSeconds: Double? = nil, videoStreams: Int = 0,
        audioLanguages: [String] = [], subtitleLanguages: [String] = [], format: CargoMediaFormat? = nil
    ) {
        self.readable = readable
        self.durationSeconds = durationSeconds
        self.videoStreams = videoStreams
        self.audioLanguages = audioLanguages
        self.subtitleLanguages = subtitleLanguages
        self.format = format
    }

    public static let unreadable = CargoFileProbe(readable: false)
}

/// One cached probe. It is valid while the file keeps its size and modification time.
public struct CargoFileHealthEntry: Codable, Equatable, Sendable {
    public var sizeBytes: Int64
    public var modifiedAt: Date
    public var probedAt: Date
    public var probe: CargoFileProbe
    /// Languages of the sidecar subtitle files beside the video ("und" for `Name.srt`). A sidecar changes
    /// without the video changing, so each library pass refreshes this field.
    public var sidecarLanguages: [String]

    public init(sizeBytes: Int64, modifiedAt: Date, probedAt: Date, probe: CargoFileProbe, sidecarLanguages: [String] = []) {
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.probedAt = probedAt
        self.probe = probe
        self.sidecarLanguages = sidecarLanguages
    }

    public func matches(sizeBytes: Int64, modifiedAt: Date) -> Bool {
        self.sizeBytes == sizeBytes && abs(self.modifiedAt.timeIntervalSince(modifiedAt)) < 0.5
    }
}

/// What TMDB says about a library title. It lives with the resident's state.
public struct CargoFileHealthReference: Codable, Equatable, Sendable {
    /// How long the copy stays valid.
    public static let maxAgeDays = 30

    public var originalLanguage: String?
    public var movieRuntimeMinutes: Int?
    /// Episode runtime in minutes by `CargoFileHealth.episodeKey`.
    public var episodeRuntimes: [String: Int]
    public var seasonsFetched: [Int]
    public var fetchedAt: Date

    public init(
        originalLanguage: String?, movieRuntimeMinutes: Int? = nil, episodeRuntimes: [String: Int] = [:],
        seasonsFetched: [Int] = [], fetchedAt: Date
    ) {
        self.originalLanguage = originalLanguage
        self.movieRuntimeMinutes = movieRuntimeMinutes
        self.episodeRuntimes = episodeRuntimes
        self.seasonsFetched = seasonsFetched
        self.fetchedAt = fetchedAt
    }

    /// True when the copy is old, or the library holds a season the copy does not cover.
    public func needsRefresh(seasons: Set<Int>, now: Date) -> Bool {
        now.timeIntervalSince(fetchedAt) > Double(Self.maxAgeDays) * 86_400 || !seasons.isSubset(of: Set(seasonsFetched))
    }
}

public enum CargoHealthKind: String, Codable, CaseIterable, Sendable {
    case unreadable, cutShort, wrongEpisode, dubbedOnly, noSubtitles

    public var label: String {
        switch self {
        case .unreadable: "Unreadable"
        case .cutShort: "Cut short"
        case .wrongEpisode: "Wrong episode"
        case .dubbedOnly: "Dubbed only"
        case .noSubtitles: "No subtitles"
        }
    }
}

public enum CargoHealthAction: String, Codable, Sendable {
    case getAnotherRelease, fetchSubtitles

    public var label: String {
        switch self {
        case .getAnotherRelease: "Get another release"
        case .fetchSubtitles: "Fetch subtitles"
        }
    }
}

public struct CargoHealthFinding: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(libraryItemID)|\(path)|\(kind.rawValue)" }
    public let libraryItemID: String
    public let title: String
    /// The file, relative to the library root.
    public let path: String
    /// "S01E02" for an episode. Nil for a movie.
    public let episode: String?
    public let kind: CargoHealthKind
    public let message: String
    public let action: CargoHealthAction

    public init(
        libraryItemID: String, title: String, path: String, episode: String?, kind: CargoHealthKind,
        message: String, action: CargoHealthAction
    ) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.path = path
        self.episode = episode
        self.kind = kind
        self.message = message
        self.action = action
    }

    /// The message with the episode in front, for a list that shows one title.
    public var line: String { episode.map { "\($0): \(message)" } ?? message }
}

/// What the rules need to judge one file.
public struct CargoHealthFileInput: Equatable, Sendable {
    public let libraryItemID: String
    public let title: String
    public let path: String
    public let season: Int?
    public let episode: Int?
    public let entry: CargoFileHealthEntry

    public init(libraryItemID: String, title: String, path: String, season: Int? = nil, episode: Int? = nil, entry: CargoFileHealthEntry) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.path = path
        self.season = season
        self.episode = episode
        self.entry = entry
    }
}

/// The person's expectations. They come from the EasySubs settings.
public struct CargoHealthExpectations: Codable, Equatable, Sendable {
    /// Subtitle languages the person wants. Empty turns the subtitle check off.
    public var subtitleLanguages: [String]

    public init(subtitleLanguages: [String] = []) {
        self.subtitleLanguages = subtitleLanguages
    }
}

public enum CargoFileHealth {
    /// A movie is cut short when it runs under this share of the TMDB runtime.
    public static let cutShortRatio = 0.7
    /// An episode is the wrong one when its length differs from the TMDB runtime by more than this share.
    public static let episodeTolerance = 0.4
    /// The cut-short rule needs a TMDB runtime of at least this many minutes.
    public static let minimumRuntimeMinutes = 10

    public static func episodeKey(season: Int, episode: Int) -> String {
        "S\(String(format: "%02d", season))E\(String(format: "%02d", episode))"
    }

    /// True for a file name that holds more than one episode, such as `S01E01E02` or `S01E01-E02`.
    public static func isMultiEpisode(_ fileName: String) -> Bool {
        fileName.range(of: #"(?i)s\d{1,2}e\d{1,3}[-_ ]?(e|-)\d{1,3}"#, options: .regularExpression) != nil
    }

    /// Every finding of one file. An unreadable file gets that finding only.
    public static func findings(
        for file: CargoHealthFileInput, reference: CargoFileHealthReference?, expectations: CargoHealthExpectations
    ) -> [CargoHealthFinding] {
        let probe = file.entry.probe
        let label = file.season.flatMap { season in file.episode.map { episodeKey(season: season, episode: $0) } }
        func make(_ kind: CargoHealthKind, _ message: String, _ action: CargoHealthAction) -> CargoHealthFinding {
            CargoHealthFinding(
                libraryItemID: file.libraryItemID, title: file.title, path: file.path, episode: label,
                kind: kind, message: message, action: action
            )
        }

        if !probe.readable { return [make(.unreadable, "Cargo cannot read this file.", .getAnotherRelease)] }
        if probe.videoStreams == 0 { return [make(.unreadable, "The file has no video track.", .getAnotherRelease)] }
        if probe.audioLanguages.isEmpty { return [make(.unreadable, "The file has no audio track.", .getAnotherRelease)] }
        guard let duration = probe.durationSeconds, duration > 0 else {
            return [make(.unreadable, "The file has no length.", .getAnotherRelease)]
        }

        var result: [CargoHealthFinding] = []
        let minutes = Int((duration / 60).rounded())

        if let season = file.season, let episode = file.episode {
            if let expected = reference?.episodeRuntimes[episodeKey(season: season, episode: episode)], expected > 0,
               !isMultiEpisode((file.path as NSString).lastPathComponent),
               abs(duration / 60 - Double(expected)) / Double(expected) > episodeTolerance {
                result.append(make(.wrongEpisode, "Runs \(minutes) min. TMDB says \(expected) min.", .getAnotherRelease))
            }
        } else if let expected = reference?.movieRuntimeMinutes, expected >= minimumRuntimeMinutes,
                  duration / 60 < Double(expected) * cutShortRatio {
            result.append(make(.cutShort, "Runs \(minutes) min. TMDB says \(expected) min.", .getAnotherRelease))
        }

        // Dubbed only: every audio track has a known language and none is the original. A track with no tag
        // could be the original, so it never flags.
        if let original = CargoLanguage.code(reference?.originalLanguage) {
            let codes = probe.audioLanguages.map { CargoLanguage.code($0) }
            if !codes.contains(where: { $0 == nil || $0 == original }) {
                let heard = Array(Set(codes.compactMap { $0 })).sorted().map(CargoLanguage.displayName).joined(separator: ", ")
                result.append(make(
                    .dubbedOnly, "Audio is \(heard) only. The original is \(CargoLanguage.displayName(original)).", .getAnotherRelease
                ))
            }
        }

        // No subtitles: for each wanted language, the file needs an embedded or sidecar subtitle, or audio in
        // that language. A subtitle with no tag counts, because the file does not say.
        let heardCodes = Set(probe.audioLanguages.compactMap { CargoLanguage.code($0) })
        let haveSubtitles = (probe.subtitleLanguages + file.entry.sidecarLanguages)
        let missing = expectations.subtitleLanguages.filter { wanted in
            guard let code = CargoLanguage.code(wanted) else { return false }
            if heardCodes.contains(code) { return false }
            return !haveSubtitles.contains { CargoLanguage.code($0) == nil || CargoLanguage.code($0) == code }
        }
        if !missing.isEmpty {
            let names = missing.map(CargoLanguage.displayName).joined(separator: ", ")
            result.append(make(.noSubtitles, "No \(names) subtitles.", .fetchSubtitles))
        }
        return result
    }

    /// The report of the whole library. `files` holds one input per probed file.
    public static func report(
        files: [CargoHealthFileInput], references: [String: CargoFileHealthReference],
        expectations: CargoHealthExpectations, waiting: Int, now: Date
    ) -> CargoFileHealthReport {
        // `Self.` and the types: the local `findings` shadows the static function, which the Xcode 26 compiler
        // in the release workflow cannot resolve.
        let findings: [CargoHealthFinding] = files.flatMap { Self.findings(for: $0, reference: references[$0.libraryItemID], expectations: expectations) }
            .sorted { (lhs: CargoHealthFinding, rhs: CargoHealthFinding) in
                if lhs.title != rhs.title { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }
        return CargoFileHealthReport(generatedAt: now, filesChecked: files.count, filesWaiting: waiting, findings: findings)
    }
}

/// One title with findings, for the Health list.
public struct CargoHealthTitle: Equatable, Identifiable, Sendable {
    public var id: String { libraryItemID }
    public let libraryItemID: String
    public let title: String
    public let findings: [CargoHealthFinding]

    /// The action of the first finding. It is the one the list offers first.
    public var primaryAction: CargoHealthAction { findings.first?.action ?? .getAnotherRelease }
}

/// The result of the probe pass. The snapshot serves it to the clients.
public struct CargoFileHealthReport: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var filesChecked: Int
    /// Files that have no probe yet.
    public var filesWaiting: Int
    public var findings: [CargoHealthFinding]

    public init(generatedAt: Date, filesChecked: Int, filesWaiting: Int, findings: [CargoHealthFinding]) {
        self.generatedAt = generatedAt
        self.filesChecked = filesChecked
        self.filesWaiting = filesWaiting
        self.findings = findings
    }

    private enum CodingKeys: String, CodingKey { case generatedAt, filesChecked, filesWaiting, findings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        filesChecked = try c.decodeIfPresent(Int.self, forKey: .filesChecked) ?? 0
        filesWaiting = try c.decodeIfPresent(Int.self, forKey: .filesWaiting) ?? 0
        findings = try c.decodeIfPresent([CargoHealthFinding].self, forKey: .findings) ?? []
    }

    public func findings(forLibraryItem id: String) -> [CargoHealthFinding] {
        findings.filter { $0.libraryItemID == id }
    }

    /// Every title with at least one finding, in title order.
    public var titles: [CargoHealthTitle] {
        var order: [String] = []
        var grouped: [String: [CargoHealthFinding]] = [:]
        for finding in findings {
            if grouped[finding.libraryItemID] == nil { order.append(finding.libraryItemID) }
            grouped[finding.libraryItemID, default: []].append(finding)
        }
        return order.map { CargoHealthTitle(libraryItemID: $0, title: grouped[$0]![0].title, findings: grouped[$0]!) }
    }

    /// The badge of a library row. Nil when the title has no finding.
    public func badge(forLibraryItem id: String, excluding kind: CargoHealthKind? = nil) -> String? {
        let own = findings(forLibraryItem: id).filter { $0.kind != kind }
        guard let first = own.first else { return nil }
        return own.count == 1 ? first.kind.label : "\(own.count) file issues"
    }

    /// One line for each finding of a title page.
    public func pageLines(forLibraryItem id: String) -> [String] {
        findings(forLibraryItem: id).map { "\($0.line) \($0.action.label)." }
    }

    /// The warning of the Apple TV title page. It covers unreadable files only.
    public func unreadableLine(forLibraryItem id: String) -> String? {
        let own = findings(forLibraryItem: id).filter { $0.kind == .unreadable }
        guard let first = own.first else { return nil }
        return own.count == 1 ? "\(first.line)" : "\(own.count) files cannot be played."
    }

    /// The summary of the Health list header.
    public var summaryLine: String {
        let count = titles.count
        let waiting = filesWaiting > 0 ? " \(filesWaiting) files wait for a check." : ""
        if count == 0 { return "No file problems found in \(filesChecked) files.\(waiting)" }
        return "\(count) title\(count == 1 ? "" : "s") with file problems.\(waiting)"
    }
}
