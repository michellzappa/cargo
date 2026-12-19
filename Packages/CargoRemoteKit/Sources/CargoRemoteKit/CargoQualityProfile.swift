import Foundation

// MARK: - Hardware-Matched Quality Profile & Upgrade Scoring (cargo#103)

/// Hardware-matched release preferences for scoring and quiet upgrades (cargo#103).
public struct CargoHardwareQualityProfile: Codable, Equatable, Sendable {
    public var preferredResolution: String
    public var preferDolbyVision: Bool
    public var preferHDR10: Bool
    public var preferAtmos: Bool
    public var preferOriginalAudio: Bool
    /// Optional size cap per minute of runtime (in MB/min). Nil disables the cap.
    public var maxMegabytesPerMinute: Double?
    /// Release group names (case-insensitive) to never pick or upgrade to.
    public var bannedReleaseGroups: [String]

    public init(
        preferredResolution: String = "2160p",
        preferDolbyVision: Bool = true,
        preferHDR10: Bool = true,
        preferAtmos: Bool = true,
        preferOriginalAudio: Bool = true,
        maxMegabytesPerMinute: Double? = nil,
        bannedReleaseGroups: [String] = []
    ) {
        self.preferredResolution = preferredResolution
        self.preferDolbyVision = preferDolbyVision
        self.preferHDR10 = preferHDR10
        self.preferAtmos = preferAtmos
        self.preferOriginalAudio = preferOriginalAudio
        self.maxMegabytesPerMinute = maxMegabytesPerMinute
        self.bannedReleaseGroups = bannedReleaseGroups
    }

    /// The resolutions a profile can name, best first. Every screen and the resident use this list.
    public static let resolutions = ["2160p", "1080p", "720p"]

    /// Banned release groups from one line of text: split on comma, trimmed, no empty name, no repeat.
    public static func groups(from text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Sensible default for an Apple TV 4K + Dolby Vision / Atmos setup.
    public static let appleTV4K = CargoHardwareQualityProfile(
        preferredResolution: "2160p",
        preferDolbyVision: true,
        preferHDR10: true,
        preferAtmos: true,
        preferOriginalAudio: true,
        maxMegabytesPerMinute: 180,
        bannedReleaseGroups: []
    )
}

/// Parsed quality signals of a release title or local file.
public struct CargoReleaseQualitySignal: Equatable, Sendable {
    public let resolutionHeight: Int
    public let isDolbyVision: Bool
    public let isHDR10: Bool
    public let isAtmos: Bool
    public let isDubbed: Bool
    public let releaseGroup: String?
    public let sizeBytes: Int64?
    public let runtimeMinutes: Int?

    public init(
        resolutionHeight: Int,
        isDolbyVision: Bool = false,
        isHDR10: Bool = false,
        isAtmos: Bool = false,
        isDubbed: Bool = false,
        releaseGroup: String? = nil,
        sizeBytes: Int64? = nil,
        runtimeMinutes: Int? = nil
    ) {
        self.resolutionHeight = resolutionHeight
        self.isDolbyVision = isDolbyVision
        self.isHDR10 = isHDR10
        self.isAtmos = isAtmos
        self.isDubbed = isDubbed
        self.releaseGroup = releaseGroup
        self.sizeBytes = sizeBytes
        self.runtimeMinutes = runtimeMinutes
    }

    /// The signal of a measured file: height and dynamic range from its probed format. Atmos and dubbing
    /// are not measured, so both stay false.
    public init(format: CargoMediaFormat, sizeBytes: Int64? = nil, runtimeMinutes: Int? = nil) {
        self.init(
            resolutionHeight: Self.height(of: format),
            isDolbyVision: format.dynamicRange == .dolbyVision,
            isHDR10: format.dynamicRange == .hdr10,
            sizeBytes: sizeBytes,
            runtimeMinutes: runtimeMinutes
        )
    }

    /// A wide 4K frame can be 2160 px tall only when it is not cropped, so a width of 3200 or more counts as 2160.
    /// The same holds for 1920 and 1080, and 1280 and 720.
    static func height(of format: CargoMediaFormat) -> Int {
        let height = format.height ?? 0
        let width = format.width ?? 0
        if width >= 3200 { return max(height, 2160) }
        if width >= 1900 { return max(height, 1080) }
        if width >= 1260 { return max(height, 720) }
        return height
    }

    public var megabytesPerMinute: Double? {
        guard let sizeBytes, sizeBytes > 0, let runtimeMinutes, runtimeMinutes > 0 else { return nil }
        return (Double(sizeBytes) / 1_000_000.0) / Double(runtimeMinutes)
    }

    /// Parses resolution, HDR/DV, Atmos, dubbed markers, and trailing release group from a release name.
    public static func parse(
        title: String,
        sizeBytes: Int64? = nil,
        runtimeMinutes: Int? = nil
    ) -> CargoReleaseQualitySignal {
        let lower = title.lowercased()
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let tokenSet = Set(tokens)

        let height: Int
        if tokenSet.contains("2160p") || tokenSet.contains("4k") || tokenSet.contains("uhd") {
            height = 2160
        } else if tokenSet.contains("1080p") {
            height = 1080
        } else if tokenSet.contains("720p") {
            height = 720
        } else if tokenSet.contains("480p") {
            height = 480
        } else {
            height = 0
        }

        let isDV = tokenSet.contains("dv") || tokenSet.contains("dovi") || lower.contains("dolby vision") || lower.contains("dolby.vision")
        let isHDR10 = tokenSet.contains("hdr10") || tokenSet.contains("hdr10plus") || tokenSet.contains("hdr")
        let isAtmos = tokenSet.contains("atmos")
        let isDubbed = tokenSet.contains("dubbed") || tokenSet.contains("dub")

        let group = parseReleaseGroup(from: title)
        return CargoReleaseQualitySignal(
            resolutionHeight: height,
            isDolbyVision: isDV,
            isHDR10: isHDR10,
            isAtmos: isAtmos,
            isDubbed: isDubbed,
            releaseGroup: group,
            sizeBytes: sizeBytes,
            runtimeMinutes: runtimeMinutes
        )
    }

    private static func parseReleaseGroup(from title: String) -> String? {
        var trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".mkv", ".mp4", ".avi", ".mov"] where trimmed.lowercased().hasSuffix(ext) {
            trimmed = String(trimmed.dropLast(ext.count))
        }
        guard let dash = trimmed.lastIndex(of: "-") else { return nil }
        let candidate = trimmed[trimmed.index(after: dash)...]
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard !candidate.isEmpty, candidate.count <= 24 else { return nil }
        return candidate
    }
}

/// Pure scoring and upgrade rules for hardware-matched quality profiles (cargo#103).
public enum CargoQualityScorer {
    public static func targetHeight(for resolution: String) -> Int {
        switch resolution.lowercased() {
        case "2160p", "4k": 2160
        case "1080p": 1080
        case "720p": 720
        default: 1080
        }
    }

    public static func isAllowed(
        _ candidate: CargoReleaseQualitySignal,
        profile: CargoHardwareQualityProfile
    ) -> Bool {
        if let group = candidate.releaseGroup?.lowercased(), !group.isEmpty {
            let banned = Set(profile.bannedReleaseGroups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            if banned.contains(group) { return false }
        }
        if let cap = profile.maxMegabytesPerMinute, cap > 0,
           let mbPerMin = candidate.megabytesPerMinute,
           mbPerMin > cap {
            return false
        }
        return true
    }

    /// Higher is better. Matches hardware preferences without rewarding formats the user didn't ask for.
    public static func score(
        _ candidate: CargoReleaseQualitySignal,
        profile: CargoHardwareQualityProfile
    ) -> Int {
        var total = 0
        let target = targetHeight(for: profile.preferredResolution)
        if candidate.resolutionHeight == target {
            total += 40
        } else if candidate.resolutionHeight > 0 && candidate.resolutionHeight < target {
            total += candidate.resolutionHeight == 1080 ? 25 : 10
        } else if candidate.resolutionHeight > target {
            // Higher than preferred hardware resolution gets less than exact match.
            total += 20
        }
        if profile.preferDolbyVision && candidate.isDolbyVision { total += 20 }
        if profile.preferHDR10 && candidate.isHDR10 { total += 10 }
        if profile.preferAtmos && candidate.isAtmos { total += 15 }
        if profile.preferOriginalAudio {
            total += candidate.isDubbed ? -30 : 10
        }
        return total
    }

    /// True when `candidate` is allowed, strictly beats `current` under `profile`, and no active Theater share holds the file.
    public static func isUpgrade(
        candidate: CargoReleaseQualitySignal,
        over current: CargoReleaseQualitySignal,
        profile: CargoHardwareQualityProfile,
        hasActiveTheaterShare: Bool = false
    ) -> Bool {
        guard !hasActiveTheaterShare else { return false }
        guard isAllowed(candidate, profile: profile) else { return false }
        return score(candidate, profile: profile) > score(current, profile: profile)
    }

    /// Picks the highest-scoring allowed upgrade from `candidates`, or nil when none beats `current`
    /// or an active Theater share holds the title.
    public static func bestUpgrade<Candidate>(
        over current: CargoReleaseQualitySignal,
        from candidates: [(item: Candidate, signal: CargoReleaseQualitySignal)],
        profile: CargoHardwareQualityProfile,
        hasActiveTheaterShare: Bool = false
    ) -> Candidate? {
        guard !hasActiveTheaterShare else { return nil }
        let baseline = score(current, profile: profile)
        var best: (item: Candidate, score: Int)?
        for entry in candidates {
            guard isAllowed(entry.signal, profile: profile) else { continue }
            let s = score(entry.signal, profile: profile)
            guard s > baseline else { continue }
            if best == nil || s > best!.score {
                best = (entry.item, s)
            }
        }
        return best?.item
    }

    /// The maximum score a release can achieve for `profile` (exact resolution + all enabled preferences).
    public static func idealScore(for profile: CargoHardwareQualityProfile) -> Int {
        var total = 40
        if profile.preferDolbyVision { total += 20 }
        if profile.preferHDR10 { total += 10 }
        if profile.preferAtmos { total += 15 }
        if profile.preferOriginalAudio { total += 10 }
        return total
    }

    /// True when the measured `current` file is below the profile's target resolution, or is SDR while the
    /// profile asks for Dolby Vision or HDR10, and no active Theater share holds it. A file with no
    /// measured height is never below: a file name says nothing about the picture, and the format cache
    /// has not read the file yet. Atmos is not measured, so it never puts a file below the cutoff.
    public static func isBelowCutoff(
        _ current: CargoReleaseQualitySignal,
        profile: CargoHardwareQualityProfile,
        hasActiveTheaterShare: Bool = false
    ) -> Bool {
        guard !hasActiveTheaterShare, current.resolutionHeight > 0 else { return false }
        if current.resolutionHeight < targetHeight(for: profile.preferredResolution) { return true }
        return (profile.preferDolbyVision || profile.preferHDR10) && !current.isDolbyVision && !current.isHDR10
    }

    /// True when `candidate` is an allowed release that beats the measured `current` file on resolution or
    /// on dynamic range (Dolby Vision or HDR10 over SDR), and also scores higher. A release that only adds
    /// a sound format is not an upgrade, because the format cache cannot tell whether the file has it.
    public static func isMeasuredUpgrade(
        candidate: CargoReleaseQualitySignal,
        over current: CargoReleaseQualitySignal,
        profile: CargoHardwareQualityProfile
    ) -> Bool {
        guard isUpgrade(candidate: candidate, over: current, profile: profile) else { return false }
        if candidate.resolutionHeight > current.resolutionHeight { return true }
        let currentHDR = current.isDolbyVision || current.isHDR10
        return !currentHDR && (candidate.isDolbyVision || candidate.isHDR10)
    }
}

/// One library item that falls below the current `CargoHardwareQualityProfile` cutoff.
public struct CargoQualityUpgradeCandidate: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let year: Int?
    public let currentScore: Int
    public let idealScore: Int
    public let currentHeight: Int
    public let targetHeight: Int
    /// `sdr`, `hdr10`, `hlg` or `dolbyVision`, from the probed format.
    public let currentDynamicRange: String?

    public init(
        id: String, title: String, year: Int?, currentScore: Int, idealScore: Int, currentHeight: Int, targetHeight: Int,
        currentDynamicRange: String? = nil
    ) {
        self.currentDynamicRange = currentDynamicRange
        self.id = id
        self.title = title
        self.year = year
        self.currentScore = currentScore
        self.idealScore = idealScore
        self.currentHeight = currentHeight
        self.targetHeight = targetHeight
    }
}
