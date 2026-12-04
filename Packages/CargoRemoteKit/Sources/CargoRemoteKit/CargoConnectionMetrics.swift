import Foundation

public struct CargoConnectionMetrics: Codable, Equatable, Sendable {
    public let sampledAt: Date
    public let cpuPercent: Double?
    public let uploadBitsPerSecond: Double?

    public init(sampledAt: Date, cpuPercent: Double?, uploadBitsPerSecond: Double?) {
        self.sampledAt = sampledAt
        self.cpuPercent = cpuPercent
        self.uploadBitsPerSecond = uploadBitsPerSecond
    }
}
