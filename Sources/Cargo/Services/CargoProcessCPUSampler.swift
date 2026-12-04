import Darwin
import Foundation

/// Cargo's share of the Mac's CPU, on the same scale as the whole-Mac CPU
/// number: CPU time used / (wall time x core count).
struct CargoCPUShare: Codable, Equatable, Sendable {
    /// The Cargo process plus its child processes.
    var cargoPercent: Double
    /// The child processes only: ffmpeg and ffprobe.
    var childPercent: Double

    static func percent(cpuSeconds: Double, wallSeconds: Double, cores: Int) -> Double {
        guard wallSeconds > 0, cores > 0 else { return 0 }
        return max(0, cpuSeconds) / (wallSeconds * Double(cores)) * 100
    }

    static func between(
        _ before: CargoProcessCPUCounters, _ after: CargoProcessCPUCounters, wallSeconds: Double, cores: Int
    ) -> CargoCPUShare {
        let own = max(0, after.selfSeconds - before.selfSeconds)
        let children = max(0, after.childSeconds - before.childSeconds)
        return CargoCPUShare(
            cargoPercent: percent(cpuSeconds: own + children, wallSeconds: wallSeconds, cores: cores),
            childPercent: percent(cpuSeconds: children, wallSeconds: wallSeconds, cores: cores)
        )
    }
}

/// Cumulative CPU seconds (user + system) from the kernel's own accounting.
struct CargoProcessCPUCounters: Equatable, Sendable {
    var selfSeconds: Double
    var childSeconds: Double

    /// Own time: `getrusage(RUSAGE_SELF)`. Child time: `RUSAGE_CHILDREN`
    /// (children that already exited and were waited for) plus the live
    /// children, read with `proc_pid_rusage`. A child moves from the second
    /// part to the first when it exits, so the sum never drops.
    static func read() -> CargoProcessCPUCounters {
        var own = rusage()
        getrusage(RUSAGE_SELF, &own)
        var exited = rusage()
        getrusage(RUSAGE_CHILDREN, &exited)
        return CargoProcessCPUCounters(
            selfSeconds: seconds(own),
            childSeconds: seconds(exited) + liveChildSeconds()
        )
    }

    private static func seconds(_ usage: rusage) -> Double {
        func value(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return value(usage.ru_utime) + value(usage.ru_stime)
    }

    private static func liveChildSeconds() -> Double {
        let capacity = 256
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = proc_listchildpids(getpid(), &pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return 0 }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        var total = 0.0
        for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size) where pid > 0 {
            var info = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard result == 0 else { continue }
            let ticks = Double(info.ri_user_time &+ info.ri_system_time)
            total += ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9
        }
        return total
    }
}

/// Samples Cargo's CPU use. Shared by the settings page and the API.
@MainActor
final class CargoProcessCPUSampler {
    private let clock = ContinuousClock()
    private let cores = ProcessInfo.processInfo.activeProcessorCount
    private var previous: (time: ContinuousClock.Instant, counters: CargoProcessCPUCounters)?
    private var latest: CargoCPUShare?

    func sample() -> CargoCPUShare? {
        let now = clock.now
        if let previous, let latest, previous.time.duration(to: now) < .seconds(1) { return latest }
        let counters = CargoProcessCPUCounters.read()
        defer { previous = (now, counters) }
        guard let previous else { return nil }
        let interval = previous.time.duration(to: now)
        guard interval <= .seconds(15) else { return nil }
        let wall = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
        let share = CargoCPUShare.between(previous.counters, counters, wallSeconds: wall, cores: cores)
        latest = share
        return share
    }
}
