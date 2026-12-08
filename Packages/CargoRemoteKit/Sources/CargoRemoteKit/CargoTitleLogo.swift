import Foundation

/// The clear logo of a title (transparent title art), as Infuse and Plex show it (cargo#499).
///
/// The resident picks one logo from TMDB images and sends its URL as `CargoIMDbLiteTitle.logoURL`.
/// A title page on Mac, iPhone and Apple TV shows the logo in place of the title text when the
/// logo is legible on the page background, and the text otherwise. VoiceOver reads the title.
public enum CargoTitleLogo {
    /// One logo from TMDB `images.logos`.
    public struct Candidate: Equatable, Sendable {
        public let filePath: String
        /// ISO 639-1 code. Nil or empty means the logo has no text language.
        public let language: String?
        public let voteAverage: Double?
        public let width: Int?

        public init(filePath: String, language: String?, voteAverage: Double? = nil, width: Int? = nil) {
            self.filePath = filePath
            self.language = language
            self.voteAverage = voteAverage
            self.width = width
        }
    }

    /// The TMDB image size of a logo. A title page shows it at most about 500 points wide.
    public static let imageSize = "w500"

    /// The language list for TMDB `include_image_language`.
    public static func imageLanguages(preferred: String = "en") -> String {
        preferred == "en" ? "en,null" : "\(preferred),en,null"
    }

    /// The logo URL to show, or nil.
    ///
    /// Rules: only PNG files (ImageIO does not decode the SVG logos TMDB also has). The preferred
    /// language first, then English, then a logo with no language. Other languages never show,
    /// because their text does not match the title on the page. In one group the highest vote wins,
    /// then the widest file, then the first in TMDB's order.
    public static func pick(_ candidates: [Candidate], preferredLanguage: String = "en") -> String? {
        let order = [preferredLanguage.lowercased(), "en", ""]
        func rank(_ candidate: Candidate) -> Int? {
            let language = (candidate.language ?? "").lowercased()
            return order.firstIndex(of: language)
        }
        let usable = candidates.enumerated().compactMap { index, candidate -> (Int, Int, Candidate)? in
            let path = candidate.filePath.trimmingCharacters(in: .whitespaces)
            guard path.hasPrefix("/"), path.lowercased().hasSuffix(".png"), let rank = rank(candidate) else { return nil }
            return (rank, index, candidate)
        }
        let best = usable.min { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            let lhsVote = lhs.2.voteAverage ?? 0, rhsVote = rhs.2.voteAverage ?? 0
            if lhsVote != rhsVote { return lhsVote > rhsVote }
            let lhsWidth = lhs.2.width ?? 0, rhsWidth = rhs.2.width ?? 0
            if lhsWidth != rhsWidth { return lhsWidth > rhsWidth }
            return lhs.1 < rhs.1
        }
        return best.map { "https://image.tmdb.org/t/p/\(imageSize)\($0.2.filePath)" }
    }

    /// The least mean luminance (0...1, weighted by alpha) a logo needs on a dark background.
    public static let minimumLuminanceOnDark = 0.35
    /// The most mean luminance a logo may have on a light background.
    public static let maximumLuminanceOnLight = 0.65
    /// The least share of opaque pixels. A logo that is almost all transparent is a broken file.
    public static let minimumCoverage = 0.02

    /// True when a logo with this mean luminance and coverage reads on the page background.
    /// Many TMDB logos are white or black only, so a dark logo on a dark page shows the text instead.
    public static func isLegible(luminance: Double, coverage: Double, onDarkBackground: Bool) -> Bool {
        guard luminance.isFinite, coverage.isFinite, coverage >= minimumCoverage else { return false }
        return onDarkBackground ? luminance >= minimumLuminanceOnDark : luminance <= maximumLuminanceOnLight
    }
}
