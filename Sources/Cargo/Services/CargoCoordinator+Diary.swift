import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// The year in review (#106, #405). Runtime and genres come from the SSD copy, which only the resident
    /// holds, so a paired Mac asks the resident.
    func yearInReview(year: Int) async throws -> CargoYearInReview {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.yearInReview(year: year)
        }
        return CargoRemoteController(coordinator: self).yearInReview(year: year)
    }
}
