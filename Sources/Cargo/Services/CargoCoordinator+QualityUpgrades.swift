import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// The Library movies whose probed file is below the profile (cargo#103). It runs no probe.
    func qualityUpgradeCandidates() -> [CargoQualityUpgradeCandidate] {
        let profile = state.settings.hardwareQualityProfile
        let ideal = CargoQualityScorer.idealScore(for: profile)
        let targetHeight = CargoQualityScorer.targetHeight(for: profile.preferredResolution)
        let now = Date()
        let heldItemIDs = Set(
            state.theaterShares
                .filter { $0.revokedAt == nil && ($0.expiresAt == nil || $0.expiresAt! > now) }
                .compactMap(\.libraryItemID)
        )
        let root = libraryRootURL()
        return state.libraryItems.compactMap { item -> CargoQualityUpgradeCandidate? in
            guard item.kind == .movie, let root,
                  let format = mediaFormat(of: root.appendingPathComponent(item.relativePath), root: root)
            else { return nil }
            let signal = CargoReleaseQualitySignal(format: format, sizeBytes: item.sizeBytes)
            let held = heldItemIDs.contains(item.id)
            guard CargoQualityScorer.isBelowCutoff(signal, profile: profile, hasActiveTheaterShare: held) else {
                return nil
            }
            return CargoQualityUpgradeCandidate(
                id: item.id,
                title: item.title,
                year: item.year,
                currentScore: CargoQualityScorer.score(signal, profile: profile),
                idealScore: ideal,
                currentHeight: signal.resolutionHeight,
                targetHeight: targetHeight,
                currentDynamicRange: format.dynamicRange?.rawValue
            )
        }
        .sorted { $0.currentScore != $1.currentScore ? $0.currentScore < $1.currentScore : $0.title < $1.title }
    }

    /// The IDs the Library filter "Better Version" shows. A Mac that connects to a resident shows the resident's list.
    var dashboardQualityUpgradeIDs: Set<String> {
        if isRemoteClientMode { return Set(remoteClientSession.snapshot?.qualityUpgradeIDs ?? []) }
        return Set(qualityUpgradeCandidates().map(\.id))
    }
}
