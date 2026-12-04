import CargoRemoteKit
import Charts
import SwiftUI

struct CargoConnectionDiagnosticsView: View {
    private struct Sample: Identifiable {
        let id = Date()
        let latency: Double
        let metrics: CargoConnectionMetrics
        let interval: Int
    }

    private struct Point {
        let date: Date
        let value: Double
        let interval: Int
    }

    @Environment(CargoClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var samples: [Sample] = []
    @State private var notice: String?
    @State private var missedProbes: [Date] = []
    @State private var interval = 0

    var body: some View {
        Form {
            Section("Connection") {
                Label(model.connectionState.label, systemImage: model.isConnected ? "network" : "network.slash")
                if let notice {
                    Text(notice).foregroundStyle(.secondary)
                } else if let last = samples.last {
                    LabeledContent("Last sample", value: last.id.formatted(date: .omitted, time: .standard))
                }
                LabeledContent("Missed probes in the last minute", value: missedProbes.count.formatted())
            }
            Section {
                metric("Response time", unit: "ms", value: \.latency)
                metric("Mac CPU", unit: "%", range: 0...100) { $0.metrics.cpuPercent }
                metric("Mac upload", unit: "Mbps") { $0.metrics.uploadBitsPerSecond.map { $0 / 1_000_000 } }
            } header: {
                Text("Live measurements")
            } footer: {
                Text("Response time measures a Cargo request from this device. Mac upload includes streaming and other wired and Wi-Fi traffic.")
            }
        }
        .navigationTitle("Connection Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await sample()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func metric(
        _ title: String, unit: String, range: ClosedRange<Double>? = nil, value: (Sample) -> Double?
    ) -> some View {
        let points = samples.compactMap { sample in
            value(sample).map { Point(date: sample.id, value: $0, interval: sample.interval) }
        }
        let latest = samples.last.flatMap(value)
        let maximum = max(1, points.map(\.value).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                if notice == nil, let latest {
                    Text("\(latest.formatted(.number.precision(.fractionLength(0...1)))) \(unit)").monospacedDigit()
                } else {
                    Text("Unavailable")
                }
            } label: {
                Text(title)
            }
            if points.count > 1 {
                Chart(points, id: \.date) { point in
                    LineMark(x: .value("Time", point.date), y: .value(title, point.value), series: .value("Connection", point.interval))
                        .foregroundStyle(Color.cargoAccent)
                }
                .chartYScale(domain: range ?? 0...maximum)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 52)
            }
        }
    }

    private func sample() async {
        defer {
            let cutoff = Date.now.addingTimeInterval(-60)
            samples.removeAll { $0.id < cutoff }
            missedProbes.removeAll { $0 < cutoff }
        }
        let startedAt = ContinuousClock.now
        do {
            let metrics = try await model.connectionMetrics()
            guard !Task.isCancelled else { return }
            let elapsed = startedAt.duration(to: .now).components
            let latency = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            if notice != nil { interval += 1 }
            samples.append(Sample(latency: latency, metrics: metrics, interval: interval))
            notice = nil
        } catch CargoRemoteAPIClient.ClientError.api(let error) where error.code == "not_found" {
            guard !Task.isCancelled else { return }
            notice = "Update Cargo on your Mac to see live measurements."
        } catch {
            guard !Task.isCancelled else { return }
            if !model.userDisconnected { missedProbes.append(.now) }
            notice = "Waiting for a response from your Mac."
        }
    }
}
