import CargoRemoteKit
import SwiftUI
import UIKit

struct CargoIMDbLitePersonView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let id: Int
    let name: String
    let profileURL: String?

    @State private var person: CargoIMDbLitePerson?
    @State private var loadError: String?
    @State private var searchWithin = ""
    @State private var mediaType: CargoIMDbLiteMediaType = .all
    @State private var creditType: CargoPersonCreditRoleFilter = .all
    @State private var sort: CreditSort = .newest
    @State private var biographyExpanded = false
    @State private var releaseSearchQuery: String?
    @State private var openingPlayback: CargoPlaybackRequest?

    private enum CreditSort: String, CaseIterable, Identifiable {
        case newest
        case oldest
        case rating
        case title

        var id: Self { self }

        var title: String {
            switch self {
            case .newest: "Newest"
            case .oldest: "Oldest"
            case .rating: "Highest Rated"
            case .title: "Title A–Z"
            }
        }
    }

    private var visibleRows: [CargoPersonCreditRow] {
        let filtered = CargoPersonCreditRow.filter(
            person?.credits ?? [],
            mediaType: mediaType,
            roleFilter: creditType,
            query: searchWithin
        )
        let rows = filtered.map { CargoPersonCreditRow(credit: $0, roleFilter: creditType) }
        switch sort {
        case .newest:
            return CargoPersonCreditRow.sort(rows, by: .year, ascending: false)
        case .oldest:
            return CargoPersonCreditRow.sort(rows, by: .year, ascending: true)
        case .rating:
            return CargoPersonCreditRow.sort(rows, by: .rating, ascending: false)
        case .title:
            return CargoPersonCreditRow.sort(rows, by: .title, ascending: true)
        }
    }

    var body: some View {
        ScrollView {
            if let releaseSearchQuery {
                CargoIMDbLiteChillSearchResultsView(query: releaseSearchQuery) {
                    self.releaseSearchQuery = nil
                }
            } else {
                personContent
            }
        }
        .cargoReleaseSendFailureHost()
        .searchable(
            text: $searchWithin, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search within filmography"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .cargoPlayback($openingPlayback)
        .navigationTitle(releaseSearchQuery == nil ? (person?.name ?? name) : CargoTitleMenu.findReleases.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(id)|\(model.isConnected)") {
            if person == nil { await loadPerson() }
        }
    }

    @ViewBuilder
    private var personContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let loadError {
                ContentUnavailableView {
                    Label(CargoErrorCopy.couldntLoad("person"), systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button(CargoErrorCopy.retry) { Task { await loadPerson() } }
                        .disabled(!model.isConnected)
                }
            } else if let person {
                personHeader(person)
                filmographyControls
                filmography(person.credits)
            } else {
                ProgressView("Loading filmography…")
                    .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .padding()
    }

    private func personHeader(_ person: CargoIMDbLitePerson) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                CargoIMDbLiteProfileImage(urlString: person.profileURL ?? profileURL, width: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text(person.name)
                        .font(.title2.weight(.bold))
                    Text("\(person.credits.count) credits")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Browse titles", systemImage: "square.grid.2x2") {
                        model.requestedDiscoverSource = .person(id: id, name: person.name)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isConnected)
                }
                Spacer(minLength: 0)
            }
            if let biography = person.biography?.trimmingCharacters(in: .whitespacesAndNewlines), !biography.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(biography)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(biographyExpanded ? nil : 4)
                        .textSelection(.enabled)
                    if biography.count > 220 {
                        Button(biographyExpanded ? "Show less" : "Show more") {
                            biographyExpanded.toggle()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.cargoAccent)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var filmographyControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Filmography")
                    .font(.title3.weight(.semibold))
                Spacer()
                if !(person?.credits.isEmpty ?? true) {
                    Text("\(visibleRows.count) titles")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Picker("Media type", selection: $mediaType) {
                ForEach([CargoIMDbLiteMediaType.all, .movie, .tv]) { type in
                    Text(type.title).tag(type)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 10) {
                Picker("Credit type", selection: $creditType) {
                    ForEach(CargoPersonCreditRoleFilter.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(CreditSort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .frame(width: 38, height: 38)
                }
                .accessibilityLabel("Sort credits")
                .accessibilityValue(sort.title)
            }
        }
    }

    @ViewBuilder
    private func filmography(_ credits: [CargoIMDbLitePersonCredit]) -> some View {
        if credits.isEmpty {
            CargoEmptyStateView(.credits)
                .frame(maxWidth: .infinity, minHeight: 150)
        } else if visibleRows.isEmpty {
            CargoEmptyStateView(.credits, CargoEmptyContext(isFiltered: true))
                .frame(maxWidth: .infinity, minHeight: 150)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                let lastID = visibleRows.last?.id
                ForEach(visibleRows) { row in
                    creditRow(row)
                    if row.id != lastID {
                        Divider().padding(.leading, 42)
                    }
                }
            }
        }
    }

    private func creditRow(_ row: CargoPersonCreditRow) -> some View {
        let credit = row.credit
        let marks = model.titleMarks(for: credit.title.personalTitle, inLibrary: isInVisibleLibrary(credit.title))
        return NavigationLink {
            CargoTitleDetailView(
                detail: detail(for: credit.title),
                embedsNavigationStack: false
            ) { action in
                handleTitleAction(action)
            }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                CargoPosterImage(
                    urlString: credit.title.posterURL,
                    cornerRadius: 5,
                    aspect: 2.0 / 3.0,
                    placeholderSize: 14
                )
                .frame(width: 32, height: 48)
                .clipped()
                .accessibilityValue(marks.map(\.label).joined(separator: ", "))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(credit.title.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        HStack(spacing: 6) {
                            if let rating = credit.title.tmdbRating, rating > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.yellow)
                                    Text(row.ratingText)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(row.yearText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 32, alignment: .trailing)
                        }
                        .monospacedDigit()
                        .layoutPriority(1)
                    }

                    HStack(spacing: 6) {
                        Text(row.typeLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        if !row.roleText.isEmpty {
                            Text(row.roleText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { creditMenu(credit.title) }
    }

    private func loadPerson() async {
        guard id > 0 else {
            loadError = "This person has an invalid TMDB ID."
            return
        }
        guard model.isConnected else {
            loadError = "Connect to the Cargo resident to load this filmography."
            return
        }
        person = nil
        loadError = nil
        biographyExpanded = false
        do {
            let loaded = try await model.imdbLitePerson(id: id)
            guard !Task.isCancelled else { return }
            person = loaded
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    private func detail(for hit: CargoIMDbLiteSearchHit) -> CargoTitleDetail {
        let releaseQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year)
        let subtitle = CargoTitleLine.metadata(noun: hit.mediaType.noun, year: hit.year)
        return CargoTitleDetail(
            id: hit.id,
            title: hit.title,
            subtitle: subtitle,
            posterURL: hit.posterURL,
            rating: hit.tmdbRating,
            ratingSource: hit.tmdbRating == nil ? nil : "TMDB",
            overview: hit.overview,
            metadataLine: nil,
            action: .searchReleases(query: releaseQuery),
            subscribeSeries: hit.mediaType == .tv
                ? model.seriesSubscribeAction(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
                : nil,
            episodes: [],
            imdbLiteKey: hit.id,
            bookmarkHit: hit
        )
    }

    @ViewBuilder
    private func creditMenu(_ hit: CargoIMDbLiteSearchHit) -> some View {
        if let item = libraryItem(for: hit) {
            Button("Open in Library", systemImage: "film.stack") {
                model.requestedLibraryItem = item
            }
        }
        CargoTitleMenuView(
            title: hit.personalTitle, hit: hit,
            handlers: [
                .get: { releaseSearchQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year) }
            ],
            custom: libraryItem(for: hit).map { item in
                [.play: AnyView(CargoPlayMenuItem(item: item, busy: openingPlayback != nil) { openingPlayback = $0 })]
            } ?? [:]
        )
    }

    private func isInVisibleLibrary(_ hit: CargoIMDbLiteSearchHit) -> Bool {
        libraryItem(for: hit) != nil || (model.snapshot == nil && hit.libraryItemID != nil)
    }

    private func libraryItem(for hit: CargoIMDbLiteSearchHit) -> CargoRemoteLibraryItem? {
        guard let id = hit.libraryItemID else { return nil }
        return model.snapshot?.visibleLibrary.first { $0.id == id }
    }

    private func handleTitleAction(_ action: CargoTitleDetailAction) {
        switch action {
        case .searchReleases(let query):
            releaseSearchQuery = query
        case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
            Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
        }
    }
}

struct CargoIMDbLiteChillSearchResultsView: View {
    @Environment(CargoClientModel.self) private var model

    let query: String
    var returnTitle: String? = "Back to Filmography"
    /// Find Better Release: only releases that beat the movie file on disk.
    var betterThan: CargoBetterRelease? = nil
    let onReturn: () -> Void
    /// Runs after a release goes to Put.io, for example to go back to the title page.
    var onSent: (() -> Void)? = nil

    @State private var results: CargoRemoteSearchState?
    @State private var error: String?
    @State private var sendingID: String?
    @State private var sentID: String?
    @State private var releaseFilter = CargoReleaseFilter.all
    @State private var releaseSort = CargoReleaseSort.best

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(betterThan?.headline ?? "Releases for \(query)")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    if let results, !results.results.isEmpty {
                        CargoReleaseListMenu(
                            available: CargoReleaseListMenu.filters(for: results.results),
                            filter: $releaseFilter, sort: $releaseSort
                        )
                    }
                }
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t search Chill", systemImage: "magnifyingglass")
                    } description: {
                        Text(error)
                    } actions: {
                        Button(CargoErrorCopy.retry) { Task { await load() } }
                    }
                } else if let results {
                    if results.results.isEmpty {
                        ContentUnavailableView(CargoEmptyState.make(.releases).title, systemImage: CargoEmptyState.make(.releases).symbol, description: Text(betterThan == nil ? query : "Nothing beats your file"))
                    } else {
                        ForEach(CargoReleaseListMenu.shown(results.results, filter: releaseFilter, sort: releaseSort)) { result in
                            CargoReleaseRowView(release: result, state: sendState(result)) { send(result) }
                                .padding(.vertical, 2)
                            Divider()
                        }
                    }
                } else {
                    ProgressView("Searching Chill…")
                        .frame(maxWidth: .infinity, minHeight: 180)
                }
        }
        .padding()
        .navigationTitle(betterThan == nil ? CargoTitleMenu.findReleases.title : CargoTitleMenu.findBetter.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let returnTitle {
                ToolbarItem(placement: .topBarLeading) {
                    Button(returnTitle, action: onReturn)
                }
            }
        }
        .task(id: query) { await load() }
    }

    private func load() async {
        results = nil
        error = nil
        do {
            let loaded = try await model.releaseSearch(query: query)
            guard !Task.isCancelled else { return }
            if let betterThan {
                // The same state with only the releases that beat the file.
                results = CargoRemoteSearchState(
                    query: loaded.query, status: loaded.status,
                    results: betterThan.filter(loaded.results, profile: model.snapshot?.hardwareQualityProfile)
                )
            } else {
                results = loaded
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// Get sends at once, with no dialog. The button shows Getting… and then Sent.
    private func send(_ result: CargoRemoteSearchResult) {
        guard sendState(result).canSend else { return }
        sendingID = result.id
        model.showReleaseSendFailure(nil)
        Task {
            defer { sendingID = nil }
            do {
                try await model.sendChillRelease(result)
                sentID = result.id
                onSent?()
            } catch {
                model.showReleaseSendFailure(error)
            }
        }
    }

    /// Get, Getting…, Sent: the shared send state (`CargoReleaseSendState`), as on Apple TV.
    private func sendState(_ result: CargoRemoteSearchResult) -> CargoReleaseSendState {
        CargoReleaseSendState.state(
            releaseID: result.id, link: result.link, sendingID: sendingID, sentID: sentID,
            canSend: model.isConnected
                && model.snapshot?.chill.connected == true
                && model.snapshot?.putIO.connected == true
        )
    }
}

struct CargoIMDbLiteProfileImage: View {
    let urlString: String?
    var width: CGFloat = 88


    private var safeURL: URL? {
        guard let urlString,
              let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary)

            CargoArtworkImage(url: safeURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct CargoIMDbLitePersonPortrait: View {
    let name: String
    let profileURL: String?
    var role: String? = nil
    var width: CGFloat = 88

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CargoIMDbLiteProfileImage(urlString: profileURL, width: width)
            Text(name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            if let role, !role.isEmpty {
                Text(role)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct CargoPersonStrip: View {
    let title: String
    let members: [CargoIMDbLiteCastMember]
    var previewLimit: Int = 12
    var seeAllTitle: String? = nil
    var allSections: [CargoTitleCreditSection]? = nil
    /// False inside a foldout, which already shows the name.
    var showsTitle = true

    var body: some View {
        if !members.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    if showsTitle {
                        Text(title)
                            .font(.headline)
                    }
                    Spacer()
                    if members.count > previewLimit {
                        NavigationLink("See All") {
                            if let allSections {
                                CargoIMDbLiteCreditsListView(title: seeAllTitle ?? title, sections: allSections)
                            } else {
                                CargoIMDbLiteCastListView(title: seeAllTitle ?? title, members: members)
                            }
                        }
                        .font(.subheadline)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Array(members.prefix(max(0, previewLimit)))) { member in
                            portraitCard(for: member)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func portraitCard(for member: CargoIMDbLiteCastMember) -> some View {
        if member.id > 0 {
            NavigationLink {
                CargoIMDbLitePersonView(id: member.id, name: member.name, profileURL: member.profileURL)
            } label: {
                CargoIMDbLitePersonPortrait(name: member.name, profileURL: member.profileURL, role: member.role, width: 88)
            }
            .buttonStyle(.plain)
        } else {
            CargoIMDbLitePersonPortrait(name: member.name, profileURL: member.profileURL, role: member.role, width: 88)
        }
    }
}

private struct CargoIMDbLiteCreditRow: View {
    let member: CargoIMDbLiteCastMember

    var body: some View {
        if member.id > 0 {
            NavigationLink {
                CargoIMDbLitePersonView(id: member.id, name: member.name, profileURL: member.profileURL)
            } label: {
                rowContent
            }
        } else {
            rowContent
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            CargoIMDbLiteProfileImage(urlString: member.profileURL, width: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(member.name)
                    .font(.subheadline.weight(.medium))
                if let role = member.role, !role.isEmpty {
                    Text(role)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct CargoIMDbLiteCastListView: View {
    let title: String
    let members: [CargoIMDbLiteCastMember]

    var body: some View {
        List(members) { member in
            CargoIMDbLiteCreditRow(member: member)
        }
        .navigationTitle("Cast · \(title)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CargoIMDbLiteCreditsListView: View {
    let title: String
    let sections: [CargoTitleCreditSection]

    var body: some View {
        List {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.members) { member in
                        CargoIMDbLiteCreditRow(member: member)
                    }
                }
            }
        }
        .navigationTitle("Cast & Crew · \(title)")
        .navigationBarTitleDisplayMode(.inline)
    }
}
