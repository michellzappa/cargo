import Foundation

/// "Find Better Release" of a Library movie: the release list narrowed to releases that beat the file on
/// disk. The rule is `CargoQualityScorer.isMeasuredUpgrade`: more resolution, or Dolby Vision or HDR10 over
/// SDR, under the hardware quality profile. The apps only pass this value to their release list and render
/// `headline`. Cargo sends nothing and removes nothing on its own: Get sends one release, and the old file
/// stays until the person trashes it.
public struct CargoBetterRelease: Hashable, Sendable {
    public let height: Int
    public let dynamicRange: CargoDynamicRange?
    /// The resolution class and the range of the file, such as "4K Dolby Vision" or "1080p".
    private let fileLabel: String

    public init(height: Int, dynamicRange: CargoDynamicRange?) {
        self.height = height
        self.dynamicRange = dynamicRange
        let resolution = CargoMediaFormat.resolutionLabel(width: nil, height: height) ?? "\(height)p"
        self.fileLabel = [resolution, CargoMediaFormat.rangeName(dynamicRange)].compactMap { $0 }.joined(separator: " ")
    }

    /// The measured movie file of a Library title. Nil for a series or a video, and for a file the format
    /// cache has not read yet: the page then offers no Find Better Release.
    public init?(files: CargoLibraryFiles?) {
        guard let format = files?.files.first(where: { $0.season == nil })?.format else { return nil }
        let signal = CargoReleaseQualitySignal(format: format)
        guard signal.resolutionHeight > 0 else { return nil }
        self.init(height: signal.resolutionHeight, dynamicRange: format.dynamicRange)
    }

    /// The signal of the file on disk.
    public var current: CargoReleaseQualitySignal {
        CargoReleaseQualitySignal(
            resolutionHeight: height, isDolbyVision: dynamicRange == .dolbyVision, isHDR10: dynamicRange == .hdr10
        )
    }

    /// The line above the list: "Better than your 1080p file".
    public var headline: String { "Better than your \(fileLabel) file" }

    /// The line of an Inbox row that replaces the file: "Replaces your 1080p file".
    public var replacesLine: String { "Replaces your \(fileLabel) file" }

    /// True when a release with this name and size beats the file.
    public func accepts(title: String, size: Int64?, profile: CargoHardwareQualityProfile) -> Bool {
        CargoQualityScorer.isMeasuredUpgrade(
            candidate: CargoReleaseQualitySignal.parse(title: title, sizeBytes: size), over: current, profile: profile
        )
    }

    /// The releases that beat the file, in their order.
    public func filter(
        _ results: [CargoRemoteSearchResult], profile: CargoHardwareQualityProfile?
    ) -> [CargoRemoteSearchResult] {
        let profile = profile ?? .appleTV4K
        return results.filter { accepts(title: $0.title, size: $0.size, profile: profile) }
    }
}
