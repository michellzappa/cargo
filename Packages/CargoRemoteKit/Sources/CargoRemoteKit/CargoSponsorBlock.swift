import CryptoKit
import Foundation

/// One stretch of a video that a player skips (SponsorBlock, #308). Times are seconds.
public struct CargoSkipSegment: Codable, Equatable, Hashable, Sendable {
    public let start: Double
    public let end: Double
    /// A SponsorBlock category, or an intro marker kind (`intro`, `recap`, `credits`, `preview`).
    public let category: String
    /// Where an intro marker came from: `theintrodb`, `introdb` or `chapters`. Nil for SponsorBlock.
    public let source: String?

    public init(start: Double, end: Double, category: String, source: String? = nil) {
        self.start = start
        self.end = end
        self.category = category
        self.source = source
    }

    /// True for an intro, recap, credits or preview marker. A player shows these by the person's mode.
    public var isMarker: Bool { CargoIntroMarkers.kinds.contains(category) }

    /// The words of the toast: "Skipped sponsor".
    public var toastMessage: String {
        switch category {
        case "sponsor": "Skipped sponsor"
        case "selfpromo": "Skipped self-promotion"
        case "interaction": "Skipped reminder"
        case "intro": "Skipped intro"
        case "recap": "Skipped recap"
        case "credits": "Skipped credits"
        case "preview": "Skipped preview"
        default: "Skipped segment"
        }
    }
}

/// The SponsorBlock rules that need no network: the request and the answer. The resident asks the
/// hash-prefix endpoint, so the service sees 4 hex characters and not the video ID.
public enum CargoSponsorBlock {
    public static let categories = ["sponsor", "selfpromo", "interaction"]
    public static let host = "https://sponsor.ajay.app"

    /// The first 4 hex characters of the SHA-256 of the video ID.
    public static func hashPrefix(videoID: String) -> String {
        SHA256.hash(data: Data(videoID.utf8)).prefix(2).map { String(format: "%02x", $0) }.joined()
    }

    public static func requestURL(videoID: String) -> URL? {
        var components = URLComponents(string: host + "/api/skipSegments/" + hashPrefix(videoID: videoID))
        let list = "[" + categories.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        components?.queryItems = [
            URLQueryItem(name: "categories", value: list),
            URLQueryItem(name: "actionTypes", value: "[\"skip\"]")
        ]
        return components?.url
    }

    /// The segments of one video from the hash-prefix answer. The answer holds every video that shares the
    /// prefix, so this picks the one video. Bad rows are dropped. Overlaps merge.
    public static func segments(from data: Data, videoID: String) -> [CargoSkipSegment] {
        guard let videos = try? JSONDecoder().decode([Video].self, from: data) else { return [] }
        let rows = videos.filter { $0.videoID == videoID }.flatMap(\.segments)
            .filter { categories.contains($0.category) && ($0.actionType ?? "skip") == "skip" }
            .compactMap { row -> CargoSkipSegment? in
                guard row.segment.count == 2, row.segment[0].isFinite, row.segment[1].isFinite,
                      row.segment[0] >= 0, row.segment[1] - row.segment[0] >= 1 else { return nil }
                return CargoSkipSegment(start: row.segment[0], end: row.segment[1], category: row.category)
            }
        return merged(rows)
    }

    /// Sorted by start. A segment that starts inside the one before joins it.
    public static func merged(_ segments: [CargoSkipSegment]) -> [CargoSkipSegment] {
        var result: [CargoSkipSegment] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, segment.start <= last.end, last.isMarker == segment.isMarker,
               !last.isMarker || last.category == segment.category {
                result[result.count - 1] = CargoSkipSegment(
                    start: last.start, end: max(last.end, segment.end), category: last.category, source: last.source
                )
            } else {
                result.append(segment)
            }
        }
        return result
    }

    private struct Video: Decodable {
        let videoID: String
        let segments: [Row]
    }

    private struct Row: Decodable {
        let category: String
        let actionType: String?
        let segment: [Double]
    }
}

/// The skip rule of a player. A player feeds it the playback position. When the position enters a segment,
/// the skipper says where to seek. Back returns to the start of the last skipped segment and stops skipping
/// that segment, so the person can watch it.
public struct CargoSponsorSkipper: Equatable, Sendable {
    public struct Skip: Equatable, Sendable {
        public let segment: CargoSkipSegment
        public var target: Double { segment.end }
    }

    private let segments: [CargoSkipSegment]
    private var declined: Set<CargoSkipSegment> = []
    private var skipped: Set<CargoSkipSegment> = []
    private var previous: Double?
    private var last: CargoSkipSegment?

    public init(segments: [CargoSkipSegment]) {
        self.segments = CargoSponsorBlock.merged(segments)
    }

    public var isEmpty: Bool { segments.isEmpty }

    /// A skip to run at this position, or nil. A segment that ends within half a second is not worth a seek.
    /// A backward jump into a segment that was skipped already is the person's own seek. The segment stays
    /// unskipped from then on, so the person can rewind and watch it.
    public mutating func skip(at position: Double) -> Skip? {
        defer { if position.isFinite { previous = position } }
        guard position.isFinite,
              let segment = segments.first(where: { position >= $0.start && position < $0.end - 0.5 }),
              !declined.contains(segment) else { return nil }
        if skipped.contains(segment), let previous, position < previous - 1 {
            declined.insert(segment)
            return nil
        }
        skipped.insert(segment)
        last = segment
        return Skip(segment: segment)
    }

    /// The position to seek to for Back. The segment stays unskipped from now on.
    public mutating func back() -> Double? {
        guard let last else { return nil }
        declined.insert(last)
        self.last = nil
        return last.start
    }
}

extension CargoToast {
    /// The same toast with no button and a hint. Apple TV shows it over the player, which has no focus for a button.
    public var withoutAction: CargoToast {
        CargoToast(
            id: id, kind: kind, symbol: symbol, message: message, detail: "Rewind to watch it", actionLabel: nil,
            dismissal: dismissal, tint: tint, showsProgress: showsProgress
        )
    }

    /// "Skipped sponsor" with a Back button.
    public static func skipped(_ segment: CargoSkipSegment) -> CargoToast {
        CargoToast(
            id: "skip.segment", kind: .info, symbol: "forward.end.fill", message: segment.toastMessage,
            actionLabel: "Back", dismissal: .after(6)
        )
    }
}
