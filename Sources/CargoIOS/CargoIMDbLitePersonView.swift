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
    @State private var creditType: CreditType = .all
    @State private var sort: CreditSort = .newest
    @State private var releaseSearchQuery: String?

    private enum CreditType: String, CaseIterable, Identifiable {
        case all
        case acting
        case crew

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .acting: "Acting"
            case .crew: "Crew"
            }
        }
    }

    private enum CreditSort: String, CaseIterable, Identifiable {
        case newest
        case oldest
        case title

        var id: Self { self }

        var title: String {
            switch self {
            case .newest: "Newest"
            case .oldest: "Oldest"
            case .title: "Title A–Z"
            }
        }
    }

    private var visibleCredits: [CargoIMDbLitePersonCredit] {
        let query = searchWithin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = (person?.credits ?? []).filter { credit in
            let mediaMatches = mediaType == .all || credit.title.mediaType == mediaType
            let roleMatches: Bool
            switch creditType {
            case .all: roleMatches = credit.isActing || credit.isCrew
            case .acting: roleMatches = credit.isActing
            case .crew: roleMatches = credit.isCrew
            }
            let searchValues = [credit.title.title] + credit.actingRoles + credit.crewJobs
            let searchMatches = query.isEmpty || searchValues.contains { $0.localizedLowercase.contains(query) }
            return mediaMatches && roleMatches && searchMatches
        }

        return filtered.sorted { lhs, rhs in
            switch sort {
            case .newest:
                let leftYear = lhs.title.year ?? Int.min
                let rightYear = rhs.title.year ?? Int.min
                if leftYear != rightYear { return leftYear > rightYear }
            case .oldest:
                let leftYear = lhs.title.year ?? Int.max
                let rightYear = rhs.title.year ?? Int.max
                if leftYear != rightYear { return leftYear < rightYear }
            case .title:
                let comparison = lhs.title.title.localizedStandardCompare(rhs.title.title)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            }
            return lhs.title.title.localizedStandardCompare(rhs.title.title) == .orderedAscending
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
        .navigationTitle(releaseSearchQuery == nil ? (person?.name ?? name) : "Find Releases")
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
                    Label("Couldn’t load person", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") { Task { await loadPerson() } }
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CargoIMDbLiteProfileImage(urlString: person.profileURL ?? profileURL, width: 112)
                VStack(alignment: .leading, spacing: 8) {
                    Text(person.name)
                        .font(.title2.weight(.bold))
                    Text("\(person.credits.count) credits")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Button("Browse titles", systemImage: "square.grid.2x2") {
                model.requestedDiscoverSource = .person(id: id, name: person.name)
                dismiss()
            }
            .buttonStyle(.bordered)
            .disabled(!model.isConnected)
            if let biography = person.biography?.trimmingCharacters(in: .whitespacesAndNewlines), !biography.isEmpty {
                Text(biography)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var filmographyControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Filmography")
                .font(.title3.weight(.semibold))
            TextField("Search within filmography", text: $searchWithin)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("Media type", selection: $mediaType) {
                ForEach([CargoIMDbLiteMediaType.all, .movie, .tv]) { type in
                    Text(type.title).tag(type)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 10) {
                Picker("Credit type", selection: $creditType) {
                    ForEach(CreditType.allCases) { type in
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
            ContentUnavailableView("No filmography available", systemImage: "film.stack")
                .frame(maxWidth: .infinity, minHeight: 150)
        } else if visibleCredits.isEmpty {
            ContentUnavailableView("No matching credits", systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity, minHeight: 150)
        } else {
            Text("\(visibleCredits.count) titles")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(visibleCredits) { credit in
                VStack(alignment: .leading, spacing: 8) {
                    NavigationLink {
                        CargoTitleDetailView(
                            detail: detail(for: credit.title),
                            embedsNavigationStack: false
                        ) { action in
                            handleTitleAction(action)
                        }
                    } label: {
                        CargoMediaLine(
                            title: credit.title.title,
                            subtitle: titleSubtitle(credit.title),
                            posterURL: credit.title.posterURL,
                            badge: badge(for: credit.title)
                        )
                    }
                    .buttonStyle(.plain)
                    if let roles = roleDescription(for: credit), !roles.isEmpty {
                        Text(roles)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 68)
                    }
                    if let libraryItem = libraryItem(for: credit.title) {
                        Button {
                            model.requestedLibraryItem = libraryItem
                        } label: {
                            Label("Open in Library", systemImage: "film.stack")
                                .font(.caption2.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 6)
                .contextMenu { creditMenu(credit.title) }
                Divider()
            }
        }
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
        let releaseQuery = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
        let subtitle = [hit.year.map { String($0) }, hit.mediaType == .movie ? "Movie" : "TV"]
            .compactMap { $0 }
            .joined(separator: " · ")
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

    private func badge(for hit: CargoIMDbLiteSearchHit) -> String? {
        CargoDiscoverRowPresentation.status(for: hit, isSaved: model.isIMDbLiteBookmarked(hit))?.label
    }

    @ViewBuilder
    private func creditMenu(_ hit: CargoIMDbLiteSearchHit) -> some View {
        Button("Find Releases", systemImage: "magnifyingglass") {
            releaseSearchQuery = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
        }
        .disabled(!model.isConnected)

        let isSaved = model.isIMDbLiteBookmarked(hit)
        Button(isSaved ? "Remove from Watchlist" : "Save to Watchlist", systemImage: isSaved ? "bookmark.slash" : "bookmark") {
            Task { await model.setIMDbLiteBookmark(hit, isSaved: !isSaved) }
        }
        .disabled(!model.isConnected)

        if let libraryItem = libraryItem(for: hit) {
            Button("Open in Library", systemImage: "film.stack") {
                model.requestedLibraryItem = libraryItem
            }
        }
    }

    private func titleSubtitle(_ hit: CargoIMDbLiteSearchHit) -> String {
        [
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.year.map { String($0) },
            hit.tmdbRating.map { "TMDB \($0.formatted(.number.precision(.fractionLength(1))))" }
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func roleDescription(for credit: CargoIMDbLitePersonCredit) -> String? {
        var values: [String] = []
        if creditType != .crew && credit.isActing {
            let roles = credit.actingRoles.isEmpty ? "Acting" : "Acting · \(credit.actingRoles.joined(separator: ", "))"
            values.append(roles)
        }
        if creditType != .acting && credit.isCrew {
            let jobs = credit.crewJobs.isEmpty ? "Crew" : "Crew · \(credit.crewJobs.joined(separator: ", "))"
            values.append(jobs)
        }
        return values.isEmpty ? nil : values.joined(separator: "  /  ")
    }

    private func libraryItem(for hit: CargoIMDbLiteSearchHit) -> CargoRemoteLibraryItem? {
        guard let id = hit.libraryItemID else { return nil }
        return model.snapshot?.library.first { $0.id == id }
    }

    private func handleTitleAction(_ action: CargoTitleDetailAction) {
        switch action {
        case .searchReleases(let query):
            releaseSearchQuery = query
        case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
            Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
        case .playLibraryItem(let id):
            Task { await model.execute(.playLibraryItem(id: id)) }
        case .playLibraryEpisode(let id, let season, let episode):
            Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
        }
    }
}

struct CargoIMDbLiteChillSearchResultsView: View {
    @Environment(CargoClientModel.self) private var model

    let query: String
    var returnTitle: String? = "Back to Filmography"
    let onReturn: () -> Void

    @State private var results: CargoRemoteSearchState?
    @State private var error: String?
    @State private var confirmation: CargoRowConfirmation?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
                Text("Releases for \(query)")
                    .font(.title3.weight(.semibold))
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t search Chill", systemImage: "magnifyingglass")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { await load() } }
                    }
                } else if let results {
                    if results.results.isEmpty {
                        ContentUnavailableView("No releases found", systemImage: "magnifyingglass", description: Text(query))
                    } else {
                        Text(results.status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        ForEach(results.results) { result in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(result.title)
                                    .font(.headline)
                                if let release = result.releaseInfo {
                                    Text([release.resolution, release.quality, release.source].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Button("Send to Put.io") { confirmSend(result) }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!canSend(result.link))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                } else {
                    ProgressView("Searching Chill…")
                        .frame(maxWidth: .infinity, minHeight: 180)
                }
        }
        .padding()
        .navigationTitle("Find Releases")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let returnTitle {
                ToolbarItem(placement: .topBarLeading) {
                    Button(returnTitle, action: onReturn)
                }
            }
        }
        .task(id: query) { await load() }
        .cargoConfirm($confirmation)
    }

    private func load() async {
        results = nil
        error = nil
        do {
            let loaded = try await model.releaseSearch(query: query)
            guard !Task.isCancelled else { return }
            results = loaded
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func confirmSend(_ result: CargoRemoteSearchResult) {
        confirmation = CargoRowConfirmation(
            title: "Send “\(result.title)” to Put.io?",
            detail: "Cargo will use its normal Put.io and library workflow.",
            button: "Send",
            destructive: false
        ) {
            Task { await model.execute(.sendChillRelease(url: result.link, title: result.title)) }
        }
    }

    private func canSend(_ link: String) -> Bool {
        model.isConnected
            && model.snapshot?.chill.connected == true
            && model.snapshot?.putIO.connected == true
            && !link.isEmpty
    }
}

struct CargoIMDbLiteProfileImage: View {
    let urlString: String?
    var width: CGFloat = 88

    @State private var image: UIImage?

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

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: urlString) {
            image = nil
            guard let url = safeURL,
                  let data = await CargoPosterImageCache.shared.data(for: url),
                  !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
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

    var body: some View {
        if !members.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title)
                        .font(.headline)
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
