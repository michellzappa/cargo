#if os(iOS) || os(tvOS)
import CargoRemoteKit
import SwiftUI

// The one subtitle list of the players (cargo#481): every subtitle of the title by
// name, then the OpenSubtitles downloads. iPhone opens it from the player's
// Subtitles menu, Apple TV from the transport bar. The resident searches
// OpenSubtitles and saves the pick next to the media file. The words come from
// `CargoSubtitleSearch` in CargoRemoteKit.

/// What the sheet needs from the resident. Each player passes its own client.
struct CargoSubtitleSearchService {
    var search: @MainActor (_ language: String?) async throws -> CargoSubtitleSearchResult
    var get: @MainActor (_ fileID: Int, _ language: String) async throws -> CargoSubtitleGetResult
}

/// One subtitle of the stream in the list: "English SDH" with the file under it.
struct CargoSubtitleChoice: Identifiable, Equatable {
    /// `sub-<index>`, the ID of `CargoScreenTracks`.
    let id: String
    let title: String
    let detail: String?
    let isSelected: Bool

    static func make(names: [String], selectedID: String?) -> [CargoSubtitleChoice] {
        names.enumerated().map { index, name in
            let id = "\(CargoScreenTracks.subtitlePrefix)\(index)"
            let parts = name.components(separatedBy: CargoSubtitleFiles.nameSeparator)
            return CargoSubtitleChoice(
                id: id,
                title: parts[0],
                detail: parts.count > 1 ? parts.dropFirst().joined(separator: CargoSubtitleFiles.nameSeparator) : nil,
                isSelected: id == selectedID
            )
        }
    }
}

/// The subtitles of the title, then the language list and the results. A tap on a
/// subtitle selects it (`onChoose`, nil is Off). A tap on a result gets it: `onSaved`
/// gets the saved file and the language name, and the player opens the stream again.
/// A nil service has nothing to download, and the iPhone remote passes no choices.
struct CargoSubtitleSearchView: View {
    var choices: [CargoSubtitleChoice] = []
    var onChoose: ((String?) -> Void)?
    let service: CargoSubtitleSearchService?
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
                if let onChoose, !choices.isEmpty {
                    Section(CargoSubtitleSearch.availableTitle) {
                        choiceRow(CargoSubtitleSearch.offTitle, detail: nil, isSelected: !choices.contains(where: \.isSelected)) {
                            onChoose(nil)
                        }
                        ForEach(choices) { choice in
                            choiceRow(choice.title, detail: choice.detail, isSelected: choice.isSelected) {
                                onChoose(choice.id)
                            }
                        }
                    }
                }
                if service != nil {
                    Section(CargoSubtitleSearch.downloadTitle) {
                        if !languages.isEmpty {
                            Picker(CargoSubtitleSearch.languageTitle, selection: Binding(
                                get: { requested ?? result?.language ?? languages.first?.code ?? "" },
                                set: { requested = $0 }
                            )) {
                                ForEach(languages) { language in
                                    Text(language.name).tag(language.code)
                                }
                            }
                            // Apple TV draws the default style as one segment per language.
                            #if os(tvOS)
                            .pickerStyle(.navigationLink)
                            #endif
                            .disabled(saving != nil)
                        }
                        content
                    }
                }
            }
            // Apple TV closes the sheet with Back. A title and a Cancel button there float over the rows.
            #if os(iOS)
            .navigationTitle(CargoSubtitleSearch.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(CargoSubtitleSearch.cancel, action: onCancel)
                }
            }
            #endif
        }
        .task(id: requested) { await load() }
    }

    private func choiceRow(
        _ title: String, detail: String?, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if isSelected { Image(systemName: "checkmark") }
            }
        }
        .disabled(saving != nil)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
        guard let service else { return }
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
        guard saving == nil, let service else { return }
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
