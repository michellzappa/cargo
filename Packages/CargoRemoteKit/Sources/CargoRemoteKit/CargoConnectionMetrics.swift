import Foundation

public struct CargoConnectionMetrics: Codable, Equatable, Sendable {
    public let sampledAt: Date
    public let cpuPercent: Double?
    public let uploadBitsPerSecond: Double?
    /// The Mac's one-minute load average: the processes that run or wait for
    /// a core. CPU percent stops at 100; load above the core count means work waits.
    public let loadAverage: Double?
    public let cores: Int?

    public init(
        sampledAt: Date, cpuPercent: Double?, uploadBitsPerSecond: Double?,
        loadAverage: Double? = nil, cores: Int? = nil
    ) {
        self.sampledAt = sampledAt
        self.cpuPercent = cpuPercent
        self.uploadBitsPerSecond = uploadBitsPerSecond
        self.loadAverage = loadAverage
        self.cores = cores
    }
}
