import CargoRemoteKit
import Foundation

/// The last snapshot from the resident, saved in the app's Caches folder. A launch
/// opens Home from it at once and the resident replaces it when it answers.
/// tvOS can purge Caches. Without a file, the launch shows the reconnect screen.
struct CargoTVOSSavedSnapshot: Sendable {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("saved-snapshot.json")
    }

    func read() -> CargoRemoteSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let snapshot = try? Self.decoder.decode(CargoRemoteSnapshot.self, from: data) else {
            // A file from an older wire format: drop it and fall back to the reconnect screen.
            clear()
            return nil
        }
        return snapshot
    }

    func write(_ snapshot: CargoRemoteSnapshot) {
        guard let data = try? Self.encoder.encode(snapshot),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // Theater links are shareable secrets. The saved copy never keeps them.
        object["theaterShares"] = []
        object.removeValue(forKey: "createdTheaterLink")
        guard let trimmed = try? JSONSerialization.data(withJSONObject: object) else { return }
        try? trimmed.write(to: fileURL, options: .atomic)
    }

    /// The resident API sends ISO 8601 dates. The saved copy uses the same format.
    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
