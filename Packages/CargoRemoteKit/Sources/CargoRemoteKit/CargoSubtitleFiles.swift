import Foundation

/// Which subtitle files belong to a video, and what to call each one. The resident
/// uses these rules for the tracks of a stream. All of them are pure.
public enum CargoSubtitleFiles {
    public static let extensions: Set<String> = ["srt", "vtt"]
    /// Subfolders beside a video that hold its subtitles, lower case.
    public static let folderNames: Set<String> = ["subs", "subtitles"]
    /// Splits the two parts of a track name: "English SDH · Movie.en.srt".
    public static let nameSeparator = " · "

    public struct Description: Equatable, Sendable {
        /// "en", "pt-BR", or "und" when the name does not say.
        public let language: String
        public let isHearingImpaired: Bool
        public let isForced: Bool

        public init(language: String, isHearingImpaired: Bool = false, isForced: Bool = false) {
            self.language = language
            self.isHearingImpaired = isHearingImpaired
            self.isForced = isForced
        }
    }

    /// True when a subtitle file belongs to a video. Both names are without extension.
    /// `otherVideos` are the other videos of the folder: a file that names one of them
    /// more closely is not ours.
    /// - The video name, or the video name and then `.`, `_`, `-`, `(`, `[` or a space.
    /// - The same episode code as the video.
    /// - Any file, when the folder holds this video only.
    public static func belongs(subtitle: String, toVideo video: String, otherVideos: [String]) -> Bool {
        let name = subtitle.lowercased()
        let stem = video.lowercased()
        let others = otherVideos.map { $0.lowercased() }
        if starts(name, with: stem) {
            return !others.contains { $0.count > stem.count && starts(name, with: $0) }
        }
        if others.contains(where: { starts(name, with: $0) }) { return false }
        let videoEpisode = episodeCode(stem)
        let subtitleEpisode = episodeCode(name)
        if let subtitleEpisode { return subtitleEpisode == videoEpisode }
        return others.isEmpty
    }

    /// The language and the flags a subtitle file name carries. A name with nothing
    /// after the video name is English, as Fetch Subtitles writes it.
    public static func describe(subtitle: String, video: String) -> Description {
        let name = subtitle.lowercased()
        let stem = video.lowercased()
        let suffix = starts(name, with: stem) ? String(name.dropFirst(stem.count)) : name
        let tokens = suffix.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !tokens.isEmpty else { return Description(language: "en") }

        // A two-letter word inside a release name ("it", "no") is not a language, so
        // short codes count at the start and at the end only.
        var index: Int?
        if codes[tokens[0]] != nil {
            index = 0
        } else if codes[tokens[tokens.count - 1]] != nil {
            index = tokens.count - 1
        } else {
            index = tokens.firstIndex { $0.count > 2 && codes[$0] != nil }
        }
        var language = index.flatMap { codes[tokens[$0]] } ?? "und"
        if let index, language == "pt", tokens.indices.contains(index + 1) {
            if tokens[index + 1] == "br" { language = "pt-BR" }
            if tokens[index + 1] == "pt" { language = "pt-PT" }
        }
        // "hi" and "cc" mean hearing impaired after a language only: "hi" alone is Hindi.
        let next = index.flatMap { tokens.indices.contains($0 + 1) ? tokens[$0 + 1] : nil }
        let onlyFlag = tokens == ["cc"]
        return Description(
            language: onlyFlag ? "en" : language,
            isHearingImpaired: tokens.contains("sdh") || next == "hi" || next == "cc" || onlyFlag,
            isForced: tokens.contains("forced")
        )
    }

    /// "English", "English SDH", "Portuguese (Brazil) Forced", "Unknown language".
    public static func languageLabel(_ description: Description) -> String {
        let locale = Locale(identifier: "en_US")
        var label = description.language == "und"
            ? "Unknown language"
            : locale.localizedString(forIdentifier: description.language) ?? description.language.uppercased()
        if description.isHearingImpaired { label += " SDH" }
        if description.isForced { label += " Forced" }
        return label
    }

    /// The same names in the same order, each one once: a repeat gets " (2)", " (3)".
    /// HLS needs a different NAME for each rendition of a group, and no quote in it.
    public static func uniqueNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { name in
            let base = name.replacingOccurrences(of: "\"", with: "'")
                .components(separatedBy: .newlines).joined(separator: " ")
            var candidate = base
            var number = 2
            while !used.insert(candidate).inserted {
                candidate = "\(base) (\(number))"
                number += 1
            }
            return candidate
        }
    }

    /// The name of a downloaded subtitle: `<video>.<language>[.sdh].<release>.srt`, so each
    /// release keeps its own file and the list can tell them apart. Without a release name
    /// the OpenSubtitles file ID stands in. Nil for a language code that is not a plain code.
    public static func downloadName(
        forMediaFile mediaFileName: String, language: String, releaseName: String?,
        hearingImpaired: Bool, fileID: Int
    ) -> String? {
        guard let plain = CargoSubtitleSearch.sidecarName(forMediaFile: mediaFileName, language: language) else {
            return nil
        }
        let base = String(plain.dropLast(".srt".count)) + (hearingImpaired ? ".sdh" : "")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-_()[]"))
        var release = String(String.UnicodeScalarView(
            (releaseName ?? "").unicodeScalars.map { allowed.contains($0) ? $0 : " " }
        )).split(separator: " ").joined(separator: " ")
        release = String(release.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if release.lowercased().hasSuffix(".srt") { release = String(release.dropLast(4)) }
        if release.isEmpty { release = String(fileID) }
        // A file name holds 255 bytes. Cut the release, never the video name.
        while !release.isEmpty, "\(base).\(release).srt".utf8.count > 250 { release.removeLast() }
        return release.isEmpty ? "\(base).srt" : "\(base).\(release).srt"
    }

    private static func starts(_ name: String, with stem: String) -> Bool {
        guard name.hasPrefix(stem) else { return false }
        guard let next = name.dropFirst(stem.count).first else { return true }
        return ". _-([".contains(next)
    }

    /// "s1e2" for S01E02, s1.e2 and s01 e02. Nil with no code.
    private static func episodeCode(_ name: String) -> String? {
        guard let match = name.range(of: "s[0-9]{1,2}[ ._-]?e[0-9]{1,3}", options: .regularExpression) else {
            return nil
        }
        let numbers = name[match].split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count == 2 else { return nil }
        return "s\(numbers[0])e\(numbers[1])"
    }

    private static let codes: [String: String] = {
        let rows: [(String, [String])] = [
            ("en", ["en", "eng", "english"]), ("pt", ["pt", "por", "portuguese", "pob", "ptbr"]),
            ("es", ["es", "spa", "spanish"]), ("fr", ["fr", "fre", "fra", "french"]),
            ("de", ["de", "ger", "deu", "german"]), ("it", ["it", "ita", "italian"]),
            ("nl", ["nl", "dut", "nld", "dutch"]), ("sv", ["sv", "swe", "swedish"]),
            ("da", ["da", "dan", "danish"]), ("no", ["no", "nor", "nob", "norwegian"]),
            ("fi", ["fi", "fin", "finnish"]), ("pl", ["pl", "pol", "polish"]),
            ("ru", ["ru", "rus", "russian"]), ("uk", ["uk", "ukr", "ukrainian"]),
            ("tr", ["tr", "tur", "turkish"]), ("ja", ["ja", "jpn", "japanese"]),
            ("ko", ["ko", "kor", "korean"]), ("zh", ["zh", "chi", "zho", "chinese"]),
            ("cs", ["cs", "cze", "ces", "czech"]), ("el", ["el", "gre", "ell", "greek"]),
            ("he", ["he", "heb", "hebrew"]), ("ar", ["ar", "ara", "arabic"]),
            ("hu", ["hu", "hun", "hungarian"]), ("ro", ["ro", "rum", "ron", "romanian"]),
            ("hi", ["hi", "hin", "hindi"])
        ]
        var map: [String: String] = [:]
        for (code, words) in rows {
            for word in words { map[word] = code }
        }
        return map
    }()
}
