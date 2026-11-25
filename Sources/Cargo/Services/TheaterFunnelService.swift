import Foundation

/// Manages Tailscale Funnel exposure for Cargo's isolated Theater HTTP server
/// and resolves the best public URL for Theater links.
enum TheaterFunnelService {
    struct CommandResult: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    static let watchPathPrefix = "/watch"

    static func executablePath() -> String? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Computes the canonical base URL and exposure mode for Theater links.
    static func exposureStatus(settings: CargoSettings) async -> TheaterExposureStatus {
        let trimmedCustom = normalizedBaseURL(settings.theaterPublicBaseURL)
        if !trimmedCustom.isEmpty {
            return TheaterExposureStatus(
                mode: .customDomain,
                baseURL: trimmedCustom,
                funnelActive: false,
                tailscaleDNSName: await CargoTailscaleDiscovery.selfDNSName(),
                detail: "Using custom public URL \(trimmedCustom)"
            )
        }

        let dnsName = await CargoTailscaleDiscovery.selfDNSName()
        if settings.theaterUseTailscaleFunnel, let dnsName {
            let funnelOn = await isFunnelActive(port: settings.theaterPort)
            if funnelOn {
                return TheaterExposureStatus(
                    mode: .tailscaleFunnel,
                    baseURL: "https://\(dnsName)",
                    funnelActive: true,
                    tailscaleDNSName: dnsName,
                    detail: "Public HTTPS via Tailscale Funnel (https://\(dnsName)\(watchPathPrefix)/…)"
                )
            }
            return TheaterExposureStatus(
                mode: .localOnly,
                baseURL: "http://\(dnsName):\(settings.theaterPort)",
                funnelActive: false,
                tailscaleDNSName: dnsName,
                detail: "Tailscale is running, but Funnel is not enabled for port \(settings.theaterPort) yet."
            )
        }

        let host = dnsName ?? (settings.theaterBindAllInterfaces ? ProcessInfo.processInfo.hostName : "127.0.0.1")
        return TheaterExposureStatus(
            mode: .localOnly,
            baseURL: "http://\(host):\(settings.theaterPort)",
            funnelActive: false,
            tailscaleDNSName: dnsName,
            detail: settings.theaterBindAllInterfaces
                ? "Local network only on port \(settings.theaterPort)"
                : "This Mac only on 127.0.0.1:\(settings.theaterPort)"
        )
    }

    /// Synchronous best-effort URL for UI display and copying.
    static func shareURLString(
        token: String,
        settings: CargoSettings,
        cachedExposure: TheaterExposureStatus?
    ) -> String {
        let base: String
        let custom = normalizedBaseURL(settings.theaterPublicBaseURL)
        if !custom.isEmpty {
            base = custom
        } else if let cachedExposure {
            base = cachedExposure.baseURL
        } else {
            let host = settings.theaterBindAllInterfaces ? ProcessInfo.processInfo.hostName : "127.0.0.1"
            base = "http://\(host):\(settings.theaterPort)"
        }
        return "\(base)\(watchPathPrefix)/\(token)"
    }

    static func normalizedBaseURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    static func isFunnelActive(port: Int) async -> Bool {
        guard let result = await runTailscale(["funnel", "status", "--json"]),
              result.status == 0,
              let data = result.stdout.data(using: .utf8) else {
            return false
        }
        return parseFunnelActive(json: data, port: port)
    }

    nonisolated static func parseFunnelActive(json data: Data, port: Int) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let targetPort = ":\(port)"
        return text.contains(targetPort) && text.contains("AllowFunnel")
    }

    /// Enables Tailscale Funnel strictly for `/watch` -> `http://127.0.0.1:<port>/watch`.
    /// The Cargo Control API on port 39817 is never exposed.
    static func enableFunnel(port: Int) async throws -> String {
        guard let _ = executablePath() else {
            throw TheaterError.funnelUnavailable("Tailscale is not installed on this Mac.")
        }
        let target = "http://127.0.0.1:\(port)\(watchPathPrefix)"
        guard let result = await runTailscale([
            "funnel", "--bg", "--https=443", "--set-path=\(watchPathPrefix)", target
        ]) else {
            throw TheaterError.funnelUnavailable("Could not launch the Tailscale CLI.")
        }
        guard result.status == 0 else {
            let detail = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Exit code \(result.status)"
            throw TheaterError.funnelUnavailable(detail)
        }
        if let dnsName = await CargoTailscaleDiscovery.selfDNSName() {
            return "https://\(dnsName)"
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes only Cargo's `/watch` Funnel route.
    static func disableFunnel() async throws {
        guard let _ = executablePath() else {
            throw TheaterError.funnelUnavailable("Tailscale is not installed on this Mac.")
        }
        guard let result = await runTailscale([
            "funnel", "--https=443", "--set-path=\(watchPathPrefix)", "off"
        ]) else {
            throw TheaterError.funnelUnavailable("Could not launch the Tailscale CLI.")
        }
        guard result.status == 0 else {
            let detail = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Exit code \(result.status)"
            throw TheaterError.funnelUnavailable(detail)
        }
    }

    private static func runTailscale(_ arguments: [String]) async -> CommandResult? {
        guard let executable = executablePath() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            // App Store Tailscale needs SHLVL to act as a CLI instead of launching the GUI.
            if environment["SHLVL"] == nil { environment["SHLVL"] = "1" }
            process.environment = environment
            process.standardOutput = stdout
            process.standardError = stderr
            do {
                try process.run()
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                let errData = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return CommandResult(
                    status: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self)
                )
            } catch {
                return nil
            }
        }.value
    }
}
