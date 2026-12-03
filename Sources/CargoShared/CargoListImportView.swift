#if !os(tvOS)
import CargoRemoteKit
import SwiftUI

/// What the Import from Link sheet needs from the resident. Mac and iPhone pass
/// their own transport, so the view is the same on both.
struct CargoListImportService {
    var extract: (String) async throws -> CargoListImportReview
    var confirm: (CargoListImportConfirmRequest) async throws -> CargoListImportResult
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
    let onClose: () -> Void

    @State private var address = ""
    @State private var phase: Phase = .idle
    @State private var selection: Set<String> = []
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?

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
        .onDisappear { task?.cancel() }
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
            Button("Try Again", action: read)
            Spacer(minLength: 0)
        case .idle:
            Text("Cargo reads the page on your Mac and finds the movies and TV shows it lists. You review them before anything is added.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        case .reading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the page. This can take a minute.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        case .review(let review), .adding(let review):
            reviewList(review)
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.headline)
            Spacer(minLength: 0)
        }
    }

    private func reviewList(_ review: CargoListImportReview) -> some View {
        List {
            Section {
                ForEach(review.matches) { match in
                    row(match)
                }
            } header: {
                Text(summary(review))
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
            if case .review(let review) = phase {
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
        var text = "\(review.matches.count) found on \(review.sourceName)"
        if review.truncated { text += ". The page was long, so the list may be partial" }
        return text
    }

    private func detail(_ match: CargoListImportMatch) -> String {
        var parts = [match.hit.mediaType == .tv ? "TV" : "Movie", "\(Int((match.confidence * 100).rounded()))% match"]
        if let flag = match.flagText { parts.append(flag) }
        return parts.joined(separator: " · ")
    }

    private func read() {
        guard !isBusy else { return }
        errorMessage = nil
        phase = .reading
        let link = address
        task = Task {
            do {
                let review = try await service.extract(link)
                guard !Task.isCancelled else { return }
                selection = Set(review.matches.filter(\.isSelectedByDefault).map(\.id))
                phase = .review(review)
                if review.matches.isEmpty && review.unmatched.isEmpty {
                    errorMessage = "Cargo found no movies or TV shows on that page."
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .idle
            }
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
