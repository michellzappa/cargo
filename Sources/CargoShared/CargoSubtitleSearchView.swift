#if os(iOS) || os(tvOS)
import CargoRemoteKit
import SwiftUI

// The subtitle search of the players (cargo#481). iPhone opens it from the
// player's Subtitles menu, Apple TV from the transport bar. The resident
// searches OpenSubtitles and saves the pick next to the media file. The words
// come from `CargoSubtitleSearch` in CargoRemoteKit.

/// What the sheet needs from the resident. Each player passes its own client.
struct CargoSubtitleSearchService {
    var search: @MainActor (_ language: String?) async throws -> CargoSubtitleSearchResult
    var get: @MainActor (_ fileID: Int, _ language: String) async throws -> CargoSubtitleGetResult
    /// Searches and gets the best result in one call (cargo#525). The players call it
    /// from Get Best Subtitle, with no list. Nil language: the resident's subtitle setting.
    var best: @MainActor (_ language: String?) async throws -> CargoSubtitleBestResult
}

/// The language list, then the results. A tap gets one result. `onSaved` gets the
/// saved sidecar and the language name; the player then opens the stream again.
struct CargoSubtitleSearchView: View {
    let service: CargoSubtitleSearchService
    let onSaved: (CargoSubtitleGetResult, String?) -> Void
    let onCancel: () -> Void

    /// The language the person picked. Nil: the resident's subtitle setting.
    @State private var requested: String?
    @State private var languages: [CargoSubtitleLanguage] = []
    @State private var result: CargoSubtitleSearchResult?
    @State private var failure: String?
    @State private var isLoading = true
    @State private var saving: Int?
    /// A get that failed. The results stay, so the person can pick another.
    @State private var getFailure: String?

    var body: some View {
        NavigationStack {
            List {
                if !languages.isEmpty {
                    Section {
                        Picker(CargoSubtitleSearch.languageTitle, selection: Binding(
                            get: { requested ?? result?.language ?? languages.first?.code ?? "" },
                            set: { requested = $0 }
                        )) {
                            ForEach(languages) { language in
                                Text(language.name).tag(language.code)
                            }
                        }
                        .disabled(saving != nil)
                    }
                }
                Section {
                    content
                }
            }
            .navigationTitle(CargoSubtitleSearch.sheetTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(CargoSubtitleSearch.cancel, action: onCancel)
                }
            }
        }
        .task(id: requested) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            HStack(spacing: 12) {
                ProgressView()
                Text(CargoSubtitleSearch.searching).foregroundStyle(.secondary)
            }
        } else if let failure {
            CargoEmptyStateView(.subtitleResults, CargoEmptyContext(failure: failure))
        } else if let result, result.results.isEmpty {
            CargoEmptyStateView(.subtitleResults, CargoEmptyContext(failure: result.reason))
        } else if let result {
            if let getFailure {
                Label(getFailure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ForEach(result.results) { candidate in
                Button {
                    get(candidate, language: result.language)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(candidate.releaseName)
                                .lineLimit(2)
                            Text(CargoSubtitleSearch.detailLine(candidate))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if saving == candidate.fileID { ProgressView() }
                    }
                }
                .disabled(saving != nil)
                .accessibilityHint(saving == candidate.fileID ? CargoSubtitleSearch.saving : "")
            }
        }
    }

    private func load() async {
        isLoading = true
        failure = nil
        getFailure = nil
        do {
            let answer = try await service.search(requested)
            guard !Task.isCancelled else { return }
            result = answer
            if !answer.languages.isEmpty { languages = answer.languages }
        } catch {
            guard !Task.isCancelled else { return }
            result = nil
            failure = Self.message(for: error)
        }
        isLoading = false
    }

    private func get(_ candidate: CargoSubtitleCandidate, language: String) {
        guard saving == nil else { return }
        saving = candidate.fileID
        getFailure = nil
        Task {
            do {
                let saved = try await service.get(candidate.fileID, language)
                let name = languages.first { $0.code == saved.language }?.name
                saving = nil
                onSaved(saved, name)
            } catch {
                saving = nil
                getFailure = Self.message(for: error)
            }
        }
    }

    /// The resident's own message for an API error, else the error text.
    static func message(for error: Error) -> String {
        if case CargoRemoteAPIClient.ClientError.api(let apiError) = error { return apiError.message }
        return error.localizedDescription
    }
}
#endif
