import AVFoundation
import CargoRemoteKit
import Foundation

/// Reads the streams of one video file for the file health checks (#104).
///
/// ffprobe reads every container, MKV included. Theater already uses it, so Cargo adds no dependency. When
/// ffprobe is missing, AVFoundation reads mp4, m4v and mov. Any other file then has no probe, and the
/// health list leaves it out. The probe is a pure read.
enum CargoFileProber {
    /// A probe that runs longer than this is a broken file.
    private static let timeout: TimeInterval = 60

    private static let avFoundationExtensions: Set<String> = ["mp4", "m4v", "mov"]

    /// The probe of the file, or nil when no tool here can read this kind of file.
    static func probe(_ url: URL) async -> CargoFileProbe? {
        if let ffprobe = TheaterMediaEngine.ffprobePath() {
            return await Task.detached(priority: .utility) { runFFProbe(executable: ffprobe, fileURL: url) }.value
        }
        guard avFoundationExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return await probeWithAVFoundation(url)
    }

    private static func probeWithAVFoundation(_ url: URL) async -> CargoFileProbe {
        let asset = AVURLAsset(url: url)
        do {
            let (duration, tracks) = try await asset.load(.duration, .tracks)
            var audio: [String] = []
            var subtitles: [String] = []
            var video = 0
            for track in tracks {
                let language = (try? await track.load(.extendedLanguageTag)) ?? "und"
                switch track.mediaType {
                case .video: video += 1
                case .audio: audio.append(language)
                case .subtitle, .closedCaption: subtitles.append(language)
                default: break
                }
            }
            let seconds = duration.isNumeric ? duration.seconds : nil
            return CargoFileProbe(
                readable: true, durationSeconds: seconds, videoStreams: video, audioLanguages: audio, subtitleLanguages: subtitles
            )
        } catch {
            return .unreadable
        }
    }

    /// Runs ffprobe with a time limit. Exit status 0 with JSON is a readable file. Anything else is not.
    private static func runFFProbe(executable: String, fileURL: URL) -> CargoFileProbe {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", fileURL.path]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unreadable }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0 else { return .unreadable }
        return parse(ffprobeJSON: data)
    }

    /// Turns the ffprobe JSON into a probe. It is separate from the process so it stays easy to check.
    static func parse(ffprobeJSON data: Data) -> CargoFileProbe {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unreadable }
        let format = root["format"] as? [String: Any]
        let streams = root["streams"] as? [[String: Any]] ?? []
        var duration = (format?["duration"] as? String).flatMap(Double.init)
        var video = 0
        var audio: [String] = []
        var subtitles: [String] = []
        var videoStream: [String: Any]?
        var firstAudio: [String: Any]?
        var defaultAudio: [String: Any]?
        for stream in streams {
            let tags = stream["tags"] as? [String: Any]
            let language = (tags?["language"] as? String) ?? (tags?["LANGUAGE"] as? String) ?? "und"
            let disposition = stream["disposition"] as? [String: Any]
            switch stream["codec_type"] as? String {
            case "video":
                // A cover picture is not a video track.
                if (disposition?["attached_pic"] as? Int) == 1 { continue }
                video += 1
                if videoStream == nil { videoStream = stream }
                if duration == nil { duration = (stream["duration"] as? String).flatMap(Double.init) }
            case "audio":
                audio.append(language)
                if firstAudio == nil { firstAudio = stream }
                if defaultAudio == nil, (disposition?["default"] as? Int) == 1 { defaultAudio = stream }
            case "subtitle": subtitles.append(language)
            default: break
            }
        }
        return CargoFileProbe(
            readable: true, durationSeconds: duration, videoStreams: video, audioLanguages: audio, subtitleLanguages: subtitles,
            format: mediaFormat(video: videoStream, audio: defaultAudio ?? firstAudio)
        )
    }

    /// The format of the first video stream and the default audio stream (#531). The range and Dolby Vision rules
    /// are the ones `TheaterMediaEngine` uses. Nil when the file has neither stream.
    static func mediaFormat(video: [String: Any]?, audio: [String: Any]?) -> CargoMediaFormat? {
        guard video != nil || audio != nil else { return nil }
        var format = CargoMediaFormat()
        if let video {
            format.width = (video["width"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            format.height = (video["height"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            format.videoCodec = (video["codec_name"] as? String)?.lowercased()
            format.bitDepth = TheaterMediaEngine.bitDepth(
                pixelFormat: video["pix_fmt"] as? String,
                profile: video["profile"] as? String,
                bitsPerRawSample: video["bits_per_raw_sample"] as? String
            )
            let sideData = video["side_data_list"] as? [[String: Any]] ?? []
            let record = sideData.first { $0["dv_profile"] is Int }
            format.dolbyVisionProfile = record?["dv_profile"] as? Int
            format.dynamicRange = CargoDynamicRange.from(
                colorTransfer: video["color_transfer"] as? String, hasDolbyVision: record != nil
            )
        }
        if let audio {
            format.audioCodec = (audio["codec_name"] as? String)?.lowercased()
            format.audioChannels = (audio["channels"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        }
        return format
    }
}
