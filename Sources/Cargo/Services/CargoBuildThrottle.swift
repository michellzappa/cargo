import Darwin
import Foundation
import os

/// One process, as the throttle sees it.
struct CargoProcessEntry: Equatable, Sendable {
    var pid: pid_t
    var parent: pid_t
    var uid: uid_t
    var name: String
    var path: String
}

/// Puts build processes in the background band (`PRIO_DARWIN_BG`: low CPU,
/// disk and network priority) while a stream plays, and gives them their
/// normal priority back when no stream plays. The builds still run, slower.
///
/// mz-mini is a CI runner and a build host. A full run queue starved Cargo's
/// sends to the Apple TV and the player stalled (michellzappa/cargo#196).
/// Child processes inherit the band, so a build that starts later is caught
/// by its parent, and the next scan catches a new job.
@MainActor
final class CargoBuildThrottle {
    static let defaultsKey = "throttleBuildsDuringPlayback"
    /// Builds stay slow this long after the last stream ends, so a pause or
    /// the next episode does not flip them back and forth.
    static let releaseDelay: TimeInterval = 30

    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "build-throttle")
    private let defaults: UserDefaults
    private let home: String
    private var touched: Set<pid_t> = []
    private var lastStream: Date?

    /// The processes in the background band now.
    private(set) var throttledCount = 0

    init(defaults: UserDefaults = .standard, home: String = NSHomeDirectory()) {
        self.defaults = defaults
        self.home = home
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.defaultsKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Self.defaultsKey)
            if !newValue { release() }
        }
    }

    var isActive: Bool { !touched.isEmpty }

    /// Call every few seconds with whether a stream plays.
    func update(streaming: Bool, now: Date = .now) {
        if streaming { lastStream = now }
        let wanted = isEnabled && lastStream.map { now.timeIntervalSince($0) < Self.releaseDelay } == true
        guard wanted else {
            if isActive { release() }
            return
        }
        let targets = Self.targets(in: Self.listProcesses(), home: home, ownPID: getpid(), uid: getuid())
        let added = targets.subtracting(touched)
        for pid in added { Self.setBackground(pid, true) }
        if !added.isEmpty, touched.isEmpty {
            logger.info("stream playing: \(targets.count, privacy: .public) build processes moved to background priority")
        }
        touched.formUnion(added)
        touched = touched.intersection(targets)
        throttledCount = touched.count
    }

    /// Gives every build process its normal priority back. Also runs at
    /// launch, so a crash during a stream does not leave builds slow.
    func release() {
        let targets = Self.targets(in: Self.listProcesses(), home: home, ownPID: getpid(), uid: getuid())
        let all = targets.union(touched)
        for pid in all { Self.setBackground(pid, false) }
        if !touched.isEmpty {
            logger.info("no stream: \(all.count, privacy: .public) build processes back to normal priority")
        }
        touched = []
        throttledCount = 0
        lastStream = nil
    }

    /// The build processes and all their descendants, of this user only.
    /// A root is a CI job (`Runner.Worker` under `~/actions-runners`), an
    /// `xcodebuild` or `swift-build`, or a JDK java under `~/opt` (Gradle).
    nonisolated static func targets(
        in processes: [CargoProcessEntry], home: String, ownPID: pid_t, uid: uid_t
    ) -> Set<pid_t> {
        let mine = processes.filter { $0.uid == uid && $0.pid != ownPID && $0.pid > 1 }
        let runners = home + "/actions-runners/"
        let jdk = home + "/opt/jdk"
        var result = Set(mine.filter { process in
            (process.name == "Runner.Worker" && process.path.hasPrefix(runners))
                || process.name == "xcodebuild" || process.name == "swift-build"
                || (process.name == "java" && process.path.hasPrefix(jdk))
        }.map(\.pid))
        var children: [pid_t: [pid_t]] = [:]
        for process in mine { children[process.parent, default: []].append(process.pid) }
        var queue = Array(result)
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where result.insert(child).inserted {
                queue.append(child)
            }
        }
        result.remove(ownPID)
        return result
    }

    private nonisolated static func setBackground(_ pid: pid_t, _ background: Bool) {
        _ = setpriority(PRIO_DARWIN_PROCESS, id_t(pid), background ? PRIO_DARWIN_BG : 0)
    }

    private nonisolated static func listProcesses() -> [CargoProcessEntry] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        var result: [CargoProcessEntry] = []
        result.reserveCapacity(Int(filled))
        for pid in pids.prefix(Int(filled)) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let path = pathLength > 0
                ? String(decoding: pathBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            let name = path.isEmpty
                ? withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                : (path as NSString).lastPathComponent
            result.append(CargoProcessEntry(
                pid: pid, parent: pid_t(info.pbi_ppid), uid: info.pbi_uid, name: name, path: path
            ))
        }
        return result
    }
}
