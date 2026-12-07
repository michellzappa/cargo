import CargoRemoteKit
import SwiftUI

// The generic extension screens (ADR 0004, #398): the option picker of a title action and the Activity
// list of extension jobs. Mac hosts them in AppKit, iPhone and Apple TV show them as SwiftUI. Each
// platform passes its own transport, so the screens are the same everywhere. The words come from
// `CargoExtensionPresentation.swift` in CargoRemoteKit.

/// What the extension screens need from the resident. Mac calls its own registry or the paired resident.
/// iPhone and Apple TV call the resident routes.
struct CargoExtensionActionService {
    var options: @MainActor (_ extensionID: String, _ actionID: String, _ title: CargoExtensionTitleRef) async throws
        -> CargoExtensionOptionsResponse
    var run: @MainActor (_ extensionID: String, _ actionID: String, _ request: CargoExtensionRunRequest) async throws
        -> CargoExtensionRunResponse
}

/// One extension title action to run, for a sheet: the action and the title it runs on.
struct CargoExtensionActionRequest: Identifiable {
    let action: CargoTitleExtensionAction
    let title: CargoExtensionTitleRef
    /// The title name for the sheet heading.
    let titleName: String

    var id: String { "\(action.id)|\(title.tmdbID ?? 0)|\(title.imdbID ?? "")" }

    init(action: CargoTitleExtensionAction, ref: CargoTitleRef, titleName: String, year: Int?) {
        self.action = action
        self.title = CargoExtensionTitleRef(ref: ref, title: titleName, year: year)
        self.titleName = titleName
    }
}

extension CargoExternalJobTone {
    /// The colour of a tone. The one map from tone to colour for the extension screens.
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .info: .blue
        case .success: .green
        case .warning: .orange
        case .failure: .red
        }
    }
}

/// Runs one extension title action. A picker action lists the extension's options first, recommended
/// first, and runs the one the person picks. An immediate action runs at once. The extension's message
/// shows at the end.
struct CargoExtensionActionView: View {
    private enum Phase {
        case loading
        case options(CargoExtensionOptionsResponse)
        case running
        case done(CargoExtensionRunResponse)
        case failed(String)
    }

    let request: CargoExtensionActionRequest
    let service: CargoExtensionActionService
    let onClose: () -> Void

    @State private var phase: Phase = .loading
    @State private var task: Task<Void, Never>?
    /// One request ID per sheet, so a retry of the same choice never runs twice (the extension's idempotency key).
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(request.action.title)
                    .font(.title2.weight(.semibold))
                Text("\(request.titleName) · \(request.action.extensionName)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            content
            HStack {
                Spacer()
                Button(isFinished ? "Done" : "Cancel", action: close)
                    #if !os(tvOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 360, idealHeight: 460)
        #endif
        .onAppear(perform: start)
        .onDisappear { task?.cancel() }
    }

    private var isFinished: Bool {
        if case .done = phase { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView(request.action.needsOptions ? "Asking \(request.action.extensionName)" : "Running")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .running:
            ProgressView("Running")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .options(let response):
            if response.options.isEmpty {
                Text(emptyMessage(response))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sortedOptions(response)) { option in
                    Button { run(optionID: option.id) } label: { optionRow(option) }
                        .buttonStyle(.plain)
                }
            }
        case .done(let response):
            VStack(alignment: .leading, spacing: 12) {
                Label(
                    response.displayMessage,
                    systemImage: response.outcome.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.headline)
                .foregroundStyle(response.outcome.isSuccess ? Color.primary : Color.orange)
                #if !os(tvOS)
                if let link = response.openURL.flatMap(URL.init(string:)) {
                    Link("Open", destination: link)
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Try Again", action: start)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func optionRow(_ option: CargoExtensionActionOption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(option.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if option.recommended {
                    Text("Recommended")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            if let subtitle = option.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !option.badges.isEmpty {
                Text(option.badges.joined(separator: " · "))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Recommended options first, then the extension's order.
    private func sortedOptions(_ response: CargoExtensionOptionsResponse) -> [CargoExtensionActionOption] {
        response.options.filter(\.recommended) + response.options.filter { !$0.recommended }
    }

    private func emptyMessage(_ response: CargoExtensionOptionsResponse) -> String {
        let text = response.emptyMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "\(request.action.extensionName) found nothing for this title." : text
    }

    private func start() {
        if request.action.needsOptions {
            loadOptions()
        } else {
            run(optionID: nil)
        }
    }

    private func loadOptions() {
        task?.cancel()
        phase = .loading
        let action = request.action
        let title = request.title
        task = Task {
            do {
                let response = try await service.options(action.extensionID, action.action.id, title)
                guard !Task.isCancelled else { return }
                phase = .options(response)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func run(optionID: String?) {
        task?.cancel()
        phase = .running
        let action = request.action
        let runRequest = CargoExtensionRunRequest(requestID: requestID, title: request.title, optionID: optionID)
        task = Task {
            do {
                let response = try await service.run(action.extensionID, action.action.id, runRequest)
                guard !Task.isCancelled else { return }
                phase = .done(response)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func close() {
        task?.cancel()
        onClose()
    }
}

/// The Activity list: every job the extensions report, active first, with the actions each job offers.
/// It shows only while `snapshot.showsActivity` (the zero-extension rule).
struct CargoExtensionActivityList: View {
    let jobs: [CargoRemoteExternalJob]
    let canAct: Bool
    let perform: (CargoRemoteExternalJob, CargoExtensionJobAction) -> Void

    var body: some View {
        if jobs.isEmpty {
            ContentUnavailableView(
                "No Activity", systemImage: "puzzlepiece.extension",
                description: Text("Jobs of your extensions show here.")
            )
        } else {
            List(jobs) { job in
                row(job)
            }
        }
    }

    @ViewBuilder
    private func row(_ job: CargoRemoteExternalJob) -> some View {
        let content = VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(job.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Label(job.state.label, systemImage: job.state.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(job.state.tone.color)
            }
            if let subtitle = job.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if job.state == .running, let progress = job.progress {
                ProgressView(value: min(max(progress, 0), 1))
            }
            Text("\(job.stageText) · \(job.extensionName)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let message = job.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if job.actions.isEmpty || !canAct {
            content
        } else {
            // The job actions sit in the context menu: a long press on iPhone and Apple TV, a right click on Mac.
            #if os(tvOS)
            Button(action: {}) { content }
                .contextMenu { actionButtons(job) }
            #else
            content
                .contentShape(Rectangle())
                .contextMenu { actionButtons(job) }
            #endif
        }
    }

    @ViewBuilder
    private func actionButtons(_ job: CargoRemoteExternalJob) -> some View {
        ForEach(job.actions, id: \.self) { action in
            Button(
                action.label, systemImage: action.symbolName,
                role: action.isDestructive ? .destructive : nil
            ) { perform(job, action) }
        }
    }
}
