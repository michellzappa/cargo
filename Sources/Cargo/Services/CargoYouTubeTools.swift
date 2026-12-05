import CargoRemoteKit
import Foundation

/// Finds the tools that the YouTube source runs (yt-dlp, deno, ffmpeg) and reads
/// the yt-dlp version. It finds them the way `TheaterMediaEngine.ffmpegPath()` does.
enum CargoYouTubeTools {
    /// The install path of a tool, or nil. The path stays on the resident: it never goes on the wire.
    nonisolated static func path(of tool: String) -> String? {
        TheaterMediaEngine.executablePath(named: tool)
    }

    /// Which tools exist. It reads no version, so it is cheap enough for every snapshot.
    nonisolated static func quickStatus(keySet: Bool) -> CargoYouTubeStatus {
        CargoYouTubeStatus(
            keySet: keySet,
            tools: CargoYouTubeStatus.toolNames.map { CargoYouTubeTool(name: $0, found: path(of: $0) != nil) }
        )
    }

    /// Which tools exist, with the yt-dlp version. It runs yt-dlp off the main actor.
    nonisolated static func fullStatus(keySet: Bool) async -> CargoYouTubeStatus {
        let version: String?
        if let ytDlp = path(of: "yt-dlp") {
            version = await ytDlpVersion(at: ytDlp)
        } else {
            version = nil
        }
        return CargoYouTubeStatus(
            keySet: keySet,
            tools: CargoYouTubeStatus.toolNames.map { name in
                CargoYouTubeTool(name: name, found: path(of: name) != nil, version: name == "yt-dlp" ? version : nil)
            }
        )
    }

    /// Runs `yt-dlp --version` and stops it after the timeout. Nil when it fails or hangs.
    nonisolated static func ytDlpVersion(at executable: String, timeout: TimeInterval = 5) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["--version"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let deadline = Date().addingTimeInterval(timeout)
            var timedOut = false
            // Poll for exit. Reading the pipe first could block for ever on a hung tool.
            while process.isRunning {
                if Date() >= deadline {
                    process.terminate()
                    timedOut = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !timedOut else { return nil }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }.value
    }
}
