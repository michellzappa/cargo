#if !os(tvOS)
import CargoRemoteKit
import SwiftUI

/// What the Fix Match sheet needs from the resident (#496). Mac calls its coordinator, iPhone the resident
/// routes, so the sheet is the same on both. Apple TV has no Fix Match (`PLAN.md`, Deliberate differences).
struct CargoFixMatchService {
    var search: @MainActor (CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage
    var apply: @MainActor (_ libraryItemID: String, _ hit: CargoIMDbLiteSearchHit) async throws -> Void
    var reset: @MainActor (_ libraryItemID: String) async throws -> Void
}

/// One Library title to fix.
struct CargoFixMatchRequest: Identifiable {
    let item: CargoRemoteLibraryItem
    /// The TMDB title of the current match, for the line under the heading.
    let matchedTitle: String?

    var id: String { item.id }
}

/// The Fix Match sheet: a search field with the file title, the TMDB titles of the item's kind, and
/// Use This Match. A pasted IMDb ID or link, or a TMDB link, finds that one title. A pick the person made
/// before has Reset Match. The words and the rules come from `CargoFixMatch`.
struct CargoFixMatchView: View {
    private enum Phase {
        case searching
        case results([CargoIMDbLiteSearchHit])
        case saving
        case failed(String)
    }

    let request: CargoFixMatchRequest
    let service: CargoFixMatchService
    let onClose: () -> Void

    @State private var query = ""
    @State private var phase: Phase = .searching
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(CargoFixMatch.title)
                    .font(.title2.weight(.semibold))
                Text(CargoFixMatch.currentLine(for: request.item, matchedTitle: request.matchedTitle))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if request.item.manualMatch == true {
                    Text(CargoFixMatch.manualNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            TextField(CargoFixMatch.prompt, text: $query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .onSubmit(search)
            content
            footer
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 420, idealHeight: 520)
        #endif
        .onAppear {
            query = CargoFixMatch.initialQuery(for: request.item)
            search()
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .searching, .saving:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .results(let hits) where hits.isEmpty:
            Text(CargoFixMatch.noResults)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .results(let hits):
            List(hits) { hit in
                row(hit)
            }
            .listStyle(.plain)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button(CargoErrorCopy.retry, action: search)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func row(_ hit: CargoIMDbLiteSearchHit) -> some View {
        let isCurrent = request.item.metadata?.tmdbID == hit.tmdbID
        return HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: hit.posterURL.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(hit.title)
                    .font(.body.weight(.medium))
                Text(CargoTitleLine.hit(hit))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let overview = hit.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "checkmark")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(CargoFixMatch.currentLine(for: request.item, matchedTitle: hit.title))
            } else {
                Button(CargoFixMatch.useTitle) { apply(hit) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private var footer: some View {
        HStack {
            if request.item.manualMatch == true {
                Button(CargoFixMatch.resetTitle, action: reset)
                    .disabled(isSaving)
            }
            Spacer()
            Button("Cancel", action: close)
                .keyboardShortcut(.cancelAction)
        }
    }

    private var isSaving: Bool {
        if case .saving = phase { return true }
        return false
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let mediaType = CargoFixMatch.mediaType(for: request.item.kind) else { return }
        task?.cancel()
        phase = .searching
        task = Task {
            do {
                let page = try await service.search(CargoIMDbLiteSearchRequest(query: text, mediaType: mediaType))
                guard !Task.isCancelled else { return }
                phase = .results(CargoFixMatch.candidates(page.results, for: request.item.kind))
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func apply(_ hit: CargoIMDbLiteSearchHit) {
        run { try await service.apply(request.item.id, hit) }
    }

    private func reset() {
        run { try await service.reset(request.item.id) }
    }

    /// Saves, then closes. A failure stays in the sheet.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        phase = .saving
        task = Task {
            do {
                try await work()
                close()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func close() {
        task?.cancel()
        onClose()
    }
}
#endif
