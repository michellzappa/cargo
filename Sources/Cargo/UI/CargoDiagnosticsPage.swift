import AppKit
import CargoRemoteKit
import Charts
import HouseKit
import SwiftUI

@MainActor
final class CargoDiagnosticsPage: SettingsForm {
    private let sampler: CargoConnectionSampler
    private let cpuSampler: CargoProcessCPUSampler
    private let streamMetrics: CargoStreamMetrics
    private let buildThrottle: CargoBuildThrottle
    private let playerRegistry: CargoRemotePlayerRegistry
    private let listenerStatus: () -> String
    private let listener = SettingsForm.label("")
    private let cpu = SettingsForm.label("")
    private let upload = SettingsForm.label("")
    private let transfers = SettingsForm.label("")
    private let problems = SettingsForm.label("")
    private let delivery = SettingsForm.label("")
    private let ytDlp = SettingsForm.label("")
    private let players = SettingsForm.label("", wraps: true)
    private let streams = SettingsForm.label("", wraps: true)
    private let builds = SettingsForm.label("")
    private let chart = NSHostingView(rootView: CargoDiagnosticsChart(samples: []))
    private var samples: [CargoConnectionMetrics] = []
    private var samplingTask: Task<Void, Never>?

    init(
        sampler: CargoConnectionSampler,
        cpuSampler: CargoProcessCPUSampler,
        streamMetrics: CargoStreamMetrics,
        buildThrottle: CargoBuildThrottle,
        playerRegistry: CargoRemotePlayerRegistry,
        listenerStatus: @escaping () -> String
    ) {
        self.sampler = sampler
        self.cpuSampler = cpuSampler
        self.streamMetrics = streamMetrics
        self.buildThrottle = buildThrottle
        self.playerRegistry = playerRegistry
        self.listenerStatus = listenerStatus
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        section("Resident")
        row("API listener", listener)
        row("Mac CPU", cpu)
        row("Mac upload", upload)
        row("Last minute", chart)
        note("Cargo counts everything Cargo does, such as sync and metadata, not only streaming. ffmpeg is its child processes (ffmpeg and ffprobe), and its time is part of the Cargo number. Load counts the processes that run or wait for a core. CPU tops out at 100%, so it can look fine while a load far above the core count means the Mac is swamped. Mac upload includes Cargo and other Ethernet and Wi-Fi traffic.")

        section("Playback")
        row("Streams", streams)
        row("Screens", players)
        row("Media transfers", transfers)
        row("Last media delivery", delivery)
        row("Problems", problems)
        note("A seek or a player closing can interrupt a transfer. Counts are for this Cargo run. The player part of a stream line comes from the screen: the rate it gets, how many seconds it has loaded ahead, and how often it stalled. Cargo logs each stall with the Mac load and its own send rate at that moment.")
        row("Builds", builds)
        let throttleSwitch = NSButton(
            checkboxWithTitle: "Slow down builds while a stream plays", target: self, action: #selector(toggleBuildThrottle(_:))
        )
        throttleSwitch.state = buildThrottle.isEnabled ? .on : .off
        row("", throttleSwitch)
        note("While a screen plays, CI jobs, xcodebuild, swift-build and Gradle run at low priority. They go back to normal 30 seconds after the last stream ends. Builds still finish, just slower.")

        section("YouTube")
        row("yt-dlp", ytDlp)
        note("YouTube breaks old yt-dlp versions often. When a download fails with an extractor error, run brew upgrade yt-dlp.")
    }

    @objc private func toggleBuildThrottle(_ sender: NSButton) {
        buildThrottle.isEnabled = sender.state == .on
        update()
    }

    /// Reads `yt-dlp --version` off the main actor. It runs when the page opens, not every second.
    private func checkYtDlp() {
        guard let executable = CargoYouTubeTools.path(of: "yt-dlp") else {
            ytDlp.stringValue = "Not found · brew install yt-dlp"
            return
        }
        ytDlp.stringValue = "Checking…"
        Task { @MainActor [weak self] in
            let version = await CargoYouTubeTools.ytDlpVersion(at: executable)
            self?.ytDlp.stringValue = version.map { "Version \($0)" } ?? "Found · version unreadable"
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        checkYtDlp()
        update()
        samplingTask?.cancel()
        samplingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if let window = self.view.window, window.isVisible, !window.isMiniaturized {
                    self.update()
                }
            }
        }
    }

    override func viewDidDisappear() {
        samplingTask?.cancel()
        samplingTask = nil
        super.viewDidDisappear()
    }

    private func update() {
        let metrics = sampler.sample()
        if samples.last?.sampledAt != metrics.sampledAt {
            samples.append(metrics)
        }
        let cutoff = Date.now.addingTimeInterval(-60)
        samples.removeAll { $0.sampledAt < cutoff }
        chart.rootView = CargoDiagnosticsChart(samples: samples)
        listener.stringValue = listenerStatus()
        let share = cpuSampler.sample()
        cpu.stringValue = metrics.cpuPercent.map { total in
            var text = Self.percent(total)
            if let load = metrics.loadAverage, let cores = metrics.cores {
                text += " · load \(String(format: "%.1f", load)) on \(cores) cores"
            }
            if let share {
                text += " · Cargo \(Self.percent(share.cargoPercent)) (ffmpeg \(Self.percent(share.childPercent)))"
            }
            return text
        } ?? "Waiting for sample"
        upload.stringValue = metrics.uploadBitsPerSecond.map(Self.megabitsPerSecond) ?? "Waiting for sample"

        let streams = streamMetrics.snapshot()
        transfers.stringValue = "\(streams.activeTransfers.formatted()) active · \(streams.completedTransfers.formatted()) completed"
        let error = streams.lastFailureStatus.map { " · Last HTTP error \($0)" } ?? ""
        problems.stringValue = "\(streams.interruptedTransfers.formatted()) interrupted · \(streams.failedRequests.formatted()) failed\(error)"
        if let last = streams.lastDelivery {
            let time = last.finishedAt.formatted(date: .omitted, time: .standard)
            let size = ByteCountFormatter.string(fromByteCount: last.bytes, countStyle: .file)
            let seconds = last.duration / .seconds(1)
            let rate = seconds > 0 ? " · \(Self.megabitsPerSecond(Double(last.bytes) * 8 / seconds))" : ""
            delivery.stringValue = "\(time) · \(size)\(rate)"
        } else {
            delivery.stringValue = "No media delivered yet"
        }

        let active = streamMetrics.streams()
        self.streams.stringValue = active.isEmpty ? "No active streams" : active.map(\.summary).joined(separator: "\n")

        builds.stringValue = !buildThrottle.isEnabled ? "Off"
            : buildThrottle.isActive ? "\(buildThrottle.throttledCount) processes at low priority"
            : "Normal priority"

        let screens = playerRegistry.players().filter { $0.status != .idle && $0.status != .ended }
        players.stringValue = screens.isEmpty ? "No active screens" : screens.map { screen in
            [screen.screenName, screen.status.rawValue.capitalized, screen.title].compactMap { $0 }.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    private static func percent(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1))))%"
    }

    private static func megabitsPerSecond(_ bits: Double) -> String {
        "\((bits / 1_000_000).formatted(.number.precision(.fractionLength(1)))) Mbps"
    }
}

private struct CargoDiagnosticsChart: View {
    let samples: [CargoConnectionMetrics]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            chart("CPU (%)", values: samples.compactMap { sample in
                sample.cpuPercent.map { (sample.sampledAt, $0) }
            }, maximum: 100)
            chart("Upload (Mbps)", values: samples.compactMap { sample in
                sample.uploadBitsPerSecond.map { (sample.sampledAt, $0 / 1_000_000) }
            })
        }
        .frame(width: 200)
    }

    private func chart(_ title: String, values: [(Date, Double)], maximum: Double? = nil) -> some View {
        let end = samples.last?.sampledAt ?? .now
        let peak = values.map(\.1).max() ?? 0
        let scale = maximum ?? max(2, 2 * ceil(peak / 2))
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Chart(values, id: \.0) { sample in
                LineMark(
                    x: .value("Seconds from latest sample", sample.0.timeIntervalSince(end)),
                    y: .value(title, sample.1)
                )
                .foregroundStyle(Color(nsColor: .controlAccentColor))
            }
            .chartXScale(domain: -60.0...0.0)
            .chartYScale(domain: 0...scale)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, scale / 2, scale]) {
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel()
                }
            }
            .frame(height: 78)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let plotFrame = proxy.plotFrame {
                        let plot = geometry[plotFrame]
                        ZStack {
                            Text("60 s ago").frame(maxWidth: .infinity, alignment: .leading)
                            Text("30 s ago")
                            Text("Now").frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: plot.width)
                        .position(x: plot.midX, y: plot.maxY + 12)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .padding(.bottom, 20)
            .accessibilityLabel(title)
        }
    }
}
