import Foundation

/// The one rule for "Can't reach": a client reports the link down only after
/// the resident fails a health check, not after one failed data request.
public enum CargoLinkProbe {
    /// True when the error proves the resident answered. An HTTP answer with
    /// an API error is not an outage.
    public static func residentAnswered(_ error: Error) -> Bool {
        if case CargoRemoteAPIClient.ClientError.api = error { return true }
        return false
    }

    /// Runs `probe` until one run succeeds. Returns true when the first run
    /// and every retry fail. `probe` returns true when the resident answers.
    public static func confirmUnreachable(
        retries: Int = 2,
        delay: Duration = .seconds(2),
        probe: @Sendable () async -> Bool
    ) async -> Bool {
        var attempt = 0
        while true {
            if Task.isCancelled { return false }
            if await probe() { return false }
            if attempt >= retries { return true }
            attempt += 1
            do { try await Task.sleep(for: delay) } catch { return false }
        }
    }

    /// True when a failed data request is a real outage. False for an API
    /// error from the resident, for cancellation, and when a health check
    /// answers. The health check runs once, then `retries` more times.
    public static func confirmOutage(
        after error: Error,
        retries: Int = 2,
        delay: Duration = .seconds(2),
        probe: @Sendable () async -> Bool
    ) async -> Bool {
        if residentAnswered(error) || error is CancellationError { return false }
        if let url = error as? URLError, url.code == .cancelled { return false }
        return await confirmUnreachable(retries: retries, delay: delay, probe: probe)
    }
}

extension CargoRemoteAPIClient {
    /// True when `/v1/health` fails on the first run and on every retry.
    public func confirmUnreachable(retries: Int = 2, delay: Duration = .seconds(2)) async -> Bool {
        await CargoLinkProbe.confirmUnreachable(retries: retries, delay: delay, probe: healthProbe)
    }

    /// True when a failed data request means the resident is unreachable.
    public func confirmOutage(after error: Error, retries: Int = 2, delay: Duration = .seconds(2)) async -> Bool {
        await CargoLinkProbe.confirmOutage(after: error, retries: retries, delay: delay, probe: healthProbe)
    }

    private var healthProbe: @Sendable () async -> Bool {
        { [self] in
            do {
                _ = try await health()
                return true
            } catch {
                return CargoLinkProbe.residentAnswered(error)
            }
        }
    }
}
