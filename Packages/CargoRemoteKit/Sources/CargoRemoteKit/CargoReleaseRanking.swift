import Foundation

/// Release search helpers for every client: the query text, the order of the
/// results and a one-line summary. iPhone and Apple TV use the same rules.
public enum CargoReleaseRanking {
    /// A release below this size is a sample or a fake.
    public static let minimumSaneBytes: Int64 = 300_000_000
    /// A release above this size is a remux or a full disc.
    public static let maximumSaneBytes: Int64 = 30_000_000_000

    /// The Chill query for a title: "Dune 2021", "Severance S02" or "Severance S02E05".
    public static func query(title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let season, season > 0 {
            var marker = String(format: "S%02d", season)
            if let episode, episode > 0 { marker += String(format: "E%02d", episode) }
            return "\(name) \(marker)"
        }
        return year.map { "\(name) \($0)" } ?? name
    }

    /// Best first. A 2160p or 1080p release of a sane size comes first, then a 2160p or 1080p
    /// release of any size, then the rest. Inside a tier, more seeders win, then the smaller file.
    /// A release with another title's IMDb ID is dropped when `imdbID` is given.
    public static func ranked(
        _ results: [CargoRemoteSearchResult],
        imdbID: String? = nil,
        hardwareProfile: CargoHardwareQualityProfile? = nil
    ) -> [CargoRemoteSearchResult] {
        let wanted = imdbID?.lowercased()
        let candidates = results.filter { result in
            if let wanted, !wanted.isEmpty, let other = result.imdbID?.lowercased(), !other.isEmpty, other != wanted {
                return false
            }
            if let hardwareProfile {
                let signal = CargoReleaseQualitySignal.parse(title: result.title, sizeBytes: result.size)
                guard CargoQualityScorer.isAllowed(signal, profile: hardwareProfile) else { return false }
            }
            return true
        }
        return candidates.enumerated().sorted { left, right in
            let a = key(left.element), b = key(right.element)
            if a.tier != b.tier { return a.tier < b.tier }
            if let hardwareProfile {
                let ls = CargoQualityScorer.score(
                    CargoReleaseQualitySignal.parse(title: left.element.title, sizeBytes: left.element.size),
                    profile: hardwareProfile
                )
                let rs = CargoQualityScorer.score(
                    CargoReleaseQualitySignal.parse(title: right.element.title, sizeBytes: right.element.size),
                    profile: hardwareProfile
                )
                if ls != rs { return ls > rs }
            }
            if a.seeders != b.seeders { return a.seeders > b.seeders }
            if a.size != b.size { return a.size < b.size }
            return left.offset < right.offset
        }.map(\.element)
    }

    /// True when the release is 2160p or 1080p.
    public static func isHighDefinition(_ result: CargoRemoteSearchResult) -> Bool {
        let text = [result.releaseInfo?.resolution, result.title].compactMap { $0 }.joined(separator: " ").lowercased()
        return ["2160p", "1080p", "4k", "uhd"].contains { text.contains($0) }
    }

    public static func isSaneSize(_ result: CargoRemoteSearchResult) -> Bool {
        (minimumSaneBytes...maximumSaneBytes).contains(result.size)
    }

    /// "1080p · WEB-DL · 2.1 GB · 340 seeders".
    public static func summary(_ result: CargoRemoteSearchResult) -> String {
        var parts: [String] = []
        if let info = result.releaseInfo {
            parts += [info.resolution, info.quality, info.source].filter { !$0.isEmpty }
        }
        if result.size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: result.size, countStyle: .file))
        }
        parts.append(result.seeders == 1 ? "1 seeder" : "\(result.seeders) seeders")
        return parts.joined(separator: " · ")
    }

    private static func key(_ result: CargoRemoteSearchResult) -> (tier: Int, seeders: Int64, size: Int64) {
        let hd = isHighDefinition(result)
        let sane = isSaneSize(result)
        let tier = hd && sane ? 0 : hd ? 1 : 2
        return (tier, result.seeders, result.size)
    }
}
