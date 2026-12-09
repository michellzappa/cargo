import CargoRemoteKit
import Foundation

/// The paired API client for an App Intent. An intent runs in the app process and may run with
/// the app closed, so it reads the address, the client ID and the Keychain token that
/// `CargoClientModel` saved at pairing. It never opens the UI.
struct CargoIntentSession {
    /// A failure with the text Siri says.
    struct Failure: Error, CustomLocalizedStringResourceConvertible {
        let message: String
        var localizedStringResource: LocalizedStringResource { "\(message)" }
    }

    let api: CargoRemoteAPIClient
    let residentName: String?
    let clientName = "Cargo iPhone"

    static func open() throws -> CargoIntentSession {
        let defaults = UserDefaults.standard
        guard let address = defaults.string(forKey: "residentAddress"), let baseURL = URL(string: address) else {
            throw Failure(message: CargoErrorCopy.noPairedMac)
        }
        guard let token = CargoIOSCredentials().readToken(), !token.isEmpty else {
            throw Failure(message: CargoErrorCopy.pairingLocked)
        }
        let clientID = defaults.string(forKey: "clientID").flatMap(UUID.init)
        return CargoIntentSession(
            api: CargoRemoteAPIClient(baseURL: baseURL, token: token, clientID: clientID),
            residentName: defaults.string(forKey: "residentName")
        )
    }

    /// Runs one call and turns a failure into the shared error copy.
    func run<Value: Sendable>(_ work: @Sendable (CargoRemoteAPIClient) async throws -> Value) async throws -> Value {
        do {
            return try await work(api)
        } catch let failure as Failure {
            throw failure
        } catch CargoRemoteAPIClient.ClientError.api(let error) {
            throw Failure(message: error.message)
        } catch {
            throw Failure(message: CargoErrorCopy.cantReachWithHint(residentName))
        }
    }

    func snapshot() async throws -> CargoRemoteSnapshot {
        try await run { try await $0.snapshot() }
    }

    func screens() async throws -> [CargoRemotePlayerState] {
        try await run { try await $0.players() }
    }
}
