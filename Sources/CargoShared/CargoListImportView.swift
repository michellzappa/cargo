#if !os(tvOS)
import CargoRemoteKit
import SwiftUI

/// What the Import from Link sheet needs from the resident. Mac and iPhone pass
/// their own transport, so the view is the same on both.
struct CargoListImportService {
    var extract: (CargoListImportExtractRequest) async throws -> CargoListImportReview
    var confirm: (CargoListImportConfirmRequest) async throws -> CargoListImportResult
    /// Asks how far the resident is with a read. Nil when the transport cannot ask.
    var progress: ((String) async throws -> CargoListImportProgress?)? = nil
    /// Stops a read on the resident.
    var cancel: ((String) async throws -> Void)? = nil
    /// Follows the list URL on a schedule so new titles surface automatically (cargo#114).
    var follow: ((CargoFollowedListFollowRequest) async throws -> CargoFollowedListSource)? = nil
}

/// Paste a link, read the page, review the titles, add the ones you pick.
/// Nothing is added until you confirm.
struct CargoListImportView: View {
    private enum Phase {
        case idle
        case reading
        case review(CargoListImportReview)
        case adding(CargoListImportReview)
        case done(String)
    }

    let service: CargoListImportService
    /// A link to read as soon as the view appears, for the Share extension. The
    /// address field stays hidden and the view closes itself after it adds titles.
    var initialLink: String?
    /// The page Safari captured for the Share extension. The resident reads it
    /// in place of loading the link, so a signed-in list works.
    var initialPageHTML: String?
    let onClose: () -> Void

    @State private var address = ""
    @State private var phase: Phase = .idle
    @State private var selection: Set<String> = []
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?
    /// The last milestone the resident reported for the read in progress.
    @State private var progress: CargoListImportProgress?
    @State private var progressID: String?
    @State private var followWeekly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Link")
                .font(.title2.weight(.semibold))
            if let initialLink {
                Text(initialLink)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } else {
                addressRow
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            footer
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 600, minHeight: 520, idealHeight: 620)
        #endif
        .onAppear {
            guard let initialLink, address.isEmpty else { return }
            address = initialLink
            read()
        }
        .onDisappear { stopReading() }
    }

    private var addressRow: some View {
        HStack {
            TextField("Paste a link to a list", text: $address)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
                .onSubmit(read)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                #endif
            Button("Read Page", action: read)
                .disabled(isBusy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .idle where initialLink != nil:
            Button(CargoErrorCopy.retry, action: read)
            Spacer(minLength: 0)
        case .idle:
            Text("Cargo reads the page on your Mac and finds the movies and TV shows it lists. You review them before anything is added.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        case .reading:
            readingProgress
            Spacer(minLength: 0)
        case .review(let review), .adding(let review):
            reviewList(review)
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.headline)
            Spacer(minLength: 0)
        }
    }

    /// The read in progress: each milestone the app can see, then the resident's count.
    private var readingProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            if initialPageHTML != nil {
                Label("Captured the page from Safari.", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let fraction = progress?.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(progressText)
                .foregroundStyle(.secondary)
            Text("Still reading. A long page can take a few minutes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progressText: String {
        if let progress { return progress.text }
        return initialPageHTML != nil ? "Sending the page to Cargo." : "Sending the link to Cargo."
    }

    private func reviewList(_ review: CargoListImportReview) -> some View {
        List {
            if review.notice != nil || review.isPartial {
                Section {
                    if let notice = review.notice {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    if let partial = review.partialText {
                        Label(partial, systemImage: "list.bullet.rectangle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                ForEach(review.matches) { match in
                    row(match)
                }
            } header: {
                Text(summary(review))
            }
            if service.follow != nil {
                Section {
                    Toggle("Follow this list weekly for new titles", isOn: $followWeekly)
                }
            }
            if !review.unmatched.isEmpty {
                Section("Not found (\(review.unmatched.count))") {
                    ForEach(review.unmatched) { line in
                        Text(line.year.map { "\(line.title) (\($0))" } ?? line.title)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(minHeight: 200)
    }

    private func row(_ match: CargoListImportMatch) -> some View {
        let isOn = selection.contains(match.id)
        return Button {
            if isOn { selection.remove(match.id) } else { selection.insert(match.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
                    .imageScale(.large)
                AsyncImage(url: match.hit.posterURL.flatMap(URL.init(string:))) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                .frame(width: 40, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 3) {
                    Text(match.hit.year.map { "\(match.hit.title) (\($0))" } ?? match.hit.title)
                        .font(.body.weight(.medium))
                    Text(detail(match))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let blurb = match.blurb, !blurb.isEmpty {
                        Text(blurb)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!match.canAdd || isBusy)
        .opacity(match.canAdd ? 1 : 0.5)
    }

    private var footer: some View {
        HStack {
            Button("Close", action: onClose)
                .keyboardShortcut(.cancelAction)
            Spacer()
            if case .reading = phase {
                Button("Stop", action: stop)
            } else if case .review(let review) = phase {
                Button(selection.isEmpty ? "Add Titles" : "Add \(selection.count) \(selection.count == 1 ? "Title" : "Titles")") {
                    add(review)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selection.isEmpty)
                .keyboardShortcut(.defaultAction)
            } else if case .adding = phase {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var isBusy: Bool {
        switch phase {
        case .reading, .adding: true
        default: false
        }
    }

    private func summary(_ review: CargoListImportReview) -> String {
        let finished = review.isPartial ? "Read finished, partial list" : "Read finished"
        return "\(finished): \(review.matches.count) found on \(review.sourceName)"
    }

    private func detail(_ match: CargoListImportMatch) -> String {
        var parts = [match.hit.mediaType.noun, "\(Int((match.confidence * 100).rounded()))% match"]
        if let flag = match.flagText { parts.append(flag) }
        return parts.joined(separator: " · ")
    }

    private func read() {
        guard !isBusy else { return }
        errorMessage = nil
        progress = nil
        phase = .reading
        let link = address
        let id = UUID().uuidString
        progressID = id
        // The captured page belongs to the shared link only.
        let pageHTML = link == initialLink ? initialPageHTML : nil
        let request = CargoListImportExtractRequest(url: link, pageHTML: pageHTML, progressID: id)
        task = Task {
            let poll = Task { await pollProgress(id: id) }
            defer { poll.cancel() }
            do {
                let review = try await service.extract(request)
                guard !Task.isCancelled else { return }
                progressID = nil
                selection = review.defaultSelection
                phase = .review(review)
                if review.matches.isEmpty && review.unmatched.isEmpty && review.notice == nil {
                    errorMessage = "Cargo found no movies or TV shows on that page."
                }
            } catch {
                guard !Task.isCancelled else { return }
                progressID = nil
                errorMessage = error.localizedDescription
                phase = .idle
            }
        }
    }

    /// Asks the resident for the milestone of the read every second until the read ends.
    private func pollProgress(id: String) async {
        guard let ask = service.progress else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, progressID == id else { return }
            if let current = try? await ask(id), progressID == id {
                progress = current
            }
        }
    }

    /// Stops the read in progress and goes back to the start.
    private func stop() {
        stopReading()
        progress = nil
        errorMessage = "Stopped. Nothing was added."
        phase = .idle
    }

    /// Cancels the local task and asks the resident to stop the read.
    private func stopReading() {
        task?.cancel()
        guard let id = progressID else { return }
        progressID = nil
        if let cancel = service.cancel {
            Task { try? await cancel(id) }
        }
    }

    private func add(_ review: CargoListImportReview) {
        errorMessage = nil
        phase = .adding(review)
        let keys = review.matches.map(\.id).filter(selection.contains)
        task = Task {
            do {
                let result = try await service.confirm(CargoListImportConfirmRequest(sourceURL: review.sourceURL, keys: keys))
                var parts = ["Added \(result.added) \(result.added == 1 ? "title" : "titles")."]
                if result.alreadySaved > 0 { parts.append("\(result.alreadySaved) already saved.") }
                if result.skippedWatched > 0 { parts.append("\(result.skippedWatched) skipped as watched.") }
                if followWeekly, let follow = service.follow {
                    _ = try? await follow(CargoFollowedListFollowRequest(url: review.sourceURL, name: review.sourceName, interval: .weekly))
                    parts.append("Following weekly.")
                }
                phase = .done(parts.joined(separator: " "))
                if initialLink != nil {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    onClose()
                }
            } catch {
                errorMessage = error.localizedDescription
                phase = .review(review)
            }
        }
    }
}
#endif
