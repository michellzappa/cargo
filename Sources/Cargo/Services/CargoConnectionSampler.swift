import struct CargoRemoteKit.CargoConnectionMetrics
import Darwin
import Foundation

/// Reads cumulative host counters. Sampling is shared by all clients.
@MainActor
final class CargoConnectionSampler {
    private struct Counters {
        let time: ContinuousClock.Instant
        let cpu: host_cpu_load_info?
        let uploads: [String: UInt32]
    }

    private let clock = ContinuousClock()
    private var previous: Counters?
    private var latest: CargoConnectionMetrics?

    func sample() -> CargoConnectionMetrics {
        let now = clock.now
        let interval = previous.map { $0.time.duration(to: now) }
        if let latest, let interval, interval < .seconds(1) { return latest }

        let current = Counters(time: now, cpu: Self.cpuCounters(), uploads: Self.uploadCounters())
        defer { previous = current }
        var cpuPercent: Double?
        var uploadBitsPerSecond: Double?
        if let previous, let interval, interval <= .seconds(15) {
            if let before = previous.cpu?.cpu_ticks, let after = current.cpu?.cpu_ticks {
                let active = Double(after.0 &- before.0) + Double(after.1 &- before.1) + Double(after.3 &- before.3)
                let total = active + Double(after.2 &- before.2)
                if total > 0 { cpuPercent = active / total * 100 }
            }
            if !current.uploads.isEmpty, Set(current.uploads.keys) == Set(previous.uploads.keys) {
                let elapsed = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
                let sent = current.uploads.reduce(0.0) { total, counter in
                    total + Double(counter.value &- previous.uploads[counter.key, default: counter.value])
                }
                uploadBitsPerSecond = sent * 8 / elapsed
            }
        }
        let metrics = CargoConnectionMetrics(
            sampledAt: Date(), cpuPercent: cpuPercent, uploadBitsPerSecond: uploadBitsPerSecond,
            loadAverage: Self.loadAverage(), cores: ProcessInfo.processInfo.activeProcessorCount
        )
        latest = metrics
        return metrics
    }

    /// The one-minute load average, from `getloadavg`.
    static func loadAverage() -> Double? {
        var loads = [Double](repeating: 0, count: 1)
        return getloadavg(&loads, 1) == 1 ? loads[0] : nil
    }

    private static func cpuCounters() -> host_cpu_load_info? {
        var counters = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &counters) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? counters : nil
    }

    private static func uploadCounters() -> [String: UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return [:] }
        defer { freeifaddrs(list) }
        var uploads: [String: UInt32] = [:]
        for entry in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard interface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  interface.ifa_flags & UInt32(IFF_UP) != 0,
                  let data = interface.ifa_data else { continue }
            let name = String(cString: interface.ifa_name)
            // Count the Mac's Ethernet and Wi-Fi egress once, including tunnel traffic.
            guard name.hasPrefix("en") else { continue }
            uploads[name] = data.assumingMemoryBound(to: if_data.self).pointee.ifi_obytes
        }
        return uploads
    }
}
