import CargoRemoteKit
import EasySubsKit
import Foundation

/// The result of one test of a keyed service. A line holds no key and no URL.
struct CargoServiceCheck: Equatable {
    enum Outcome: Equatable { case running, passed, failed }
    var outcome: Outcome
    var line: String

    var passed: Bool { outcome == .passed }
    var failed: Bool { outcome == .failed }
}

// The Test step of the service cards in Settings (cargo#206): one real call per service.
// A key never leaves the Keychain and never appears in a result line.
extension CargoCoordinator {
    /// A video that stays on YouTube. `videos.list` costs 1 quota unit.
    private static let youtubeTestVideoID = "jNQXAC9IVRw"
    /// A title that stays on IMDb.
    private static let omdbTestIMDbID = "tt0111161"

    func checkService(_ id: String) async {
        if serviceChecks[id]?.outcome == .running { return }
        serviceChecks[id] = CargoServiceCheck(outcome: .running, line: "Testing\u{2026}")
        do {
            let line = try await runServiceCheck(id)
            serviceChecks[id] = CargoServiceCheck(outcome: .passed, line: line)
        } catch {
            serviceChecks[id] = CargoServiceCheck(outcome: .failed, line: error.localizedDescription)
        }
    }

    /// Runs the test once per launch for a service that has a credential and no result yet.
    func checkServiceOnce(_ id: String) {
        guard serviceChecks[id] == nil, hasServiceCredential(id) else { return }
        Task { await checkService(id) }
    }

    func hasServiceCredential(_ id: String) -> Bool {
        switch id {
        case CargoServiceSetup.tmdb.id: hasTMDBKey
        case CargoServiceSetup.omdb.id: hasOMDBKey
        case CargoServiceSetup.youtube.id: youtubeKeySet
        case CargoServiceSetup.openSubtitles.id: openSubtitlesCredentials.isComplete
        default: false
        }
    }

    private func runServiceCheck(_ id: String) async throws -> String {
        switch id {
        case CargoServiceSetup.tmdb.id:
            guard let key = keychain.readTMDBKey(), !key.isEmpty else { throw TMDBClient.ClientError.missingKey }
            _ = try await TMDBClient(apiKey: key).imdbLiteGenres()
            return "The key works."
        case CargoServiceSetup.omdb.id:
            guard let key = keychain.readOMDBKey(), !key.isEmpty else { throw OMDBClient.ClientError.missingKey }
            _ = try await OMDBClient(apiKey: key).ratings(imdbID: Self.omdbTestIMDbID)
            return "The key works."
        case CargoServiceSetup.youtube.id:
            _ = try await youtubeClient.call("videos", ["part": "id", "id": Self.youtubeTestVideoID])
            return "The key works."
        case CargoServiceSetup.openSubtitles.id:
            let credentials = openSubtitlesCredentials
            guard credentials.isComplete else { throw ServiceCheckError.incomplete }
            try await OpenSubtitlesClient().verify(credentials)
            return "Signed in as \(credentials.username)."
        default:
            throw ServiceCheckError.unknown
        }
    }

    enum ServiceCheckError: LocalizedError {
        case incomplete
        case unknown

        var errorDescription: String? {
            switch self {
            case .incomplete: "Add the key, the username and the password first."
            case .unknown: "This service has no test."
            }
        }
    }
}
