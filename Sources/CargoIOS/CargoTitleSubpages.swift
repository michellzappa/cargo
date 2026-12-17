import CargoRemoteKit
import SwiftUI

/// The Trivia, Connections and Production Companies rows of the iPhone title page (cargo#485). Each
/// row shows its name and count (`CargoTitleSubpage.rowTitle`) and opens its own page. The rows load
/// trivia and connections for their counts, after the page opens, and never block the page. A row
/// with no items does not show: no IMDb ID, a failed read, or a title without items.
struct CargoTitleSubpageRows<TitlePage: View>: View {
    @Environment(CargoClientModel.self) private var model
    let imdbID: String?
    let companies: [CargoIMDbLiteCompany]
    /// Opens the Discover list of a company. Nil shows the companies as plain names.
    let onCompanySelected: ((CargoIMDbLiteCompany) -> Void)?
    /// The title page of a connected title.
    @ViewBuilder let titlePage: (CargoIMDbLiteSearchHit) -> TitlePage

    @State private var trivia: CargoTitleTrivia?
    @State private var connections: CargoTitleConnections?

    private struct Load: Equatable {
        let imdbID: String?
        let isConnected: Bool
    }

    private func count(_ page: CargoTitleSubpage) -> Int {
        switch page {
        case .trivia: trivia?.imdbID == imdbID ? trivia?.items.count ?? 0 : 0
        case .connections: connections?.imdbID == imdbID ? connections?.itemCount ?? 0 : 0
        case .companies: companies.count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(CargoTitleSubpage.allCases) { page in
                let count = count(page)
                if let title = page.rowTitle(count: count) {
                    NavigationLink {
                        destination(page)
                    } label: {
                        HStack(spacing: 12) {
                            Label(title, systemImage: page.symbol)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.accessibilityLabel(count: count))
                }
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if trivia?.imdbID == imdbID, trivia?.items.isEmpty == false { return }
            if let loaded = try? await model.titleTrivia(imdbID: imdbID), !Task.isCancelled {
                trivia = loaded
            }
        }
        .task(id: Load(imdbID: imdbID, isConnected: model.isConnected)) {
            guard let imdbID, model.isConnected else { return }
            if connections?.imdbID == imdbID, connections?.isEmpty == false { return }
            if let loaded = try? await model.titleConnections(imdbID: imdbID), !Task.isCancelled {
                connections = loaded
            }
        }
    }

    @ViewBuilder
    private func destination(_ page: CargoTitleSubpage) -> some View {
        switch page {
        case .trivia:
            if let trivia { CargoTitleTriviaPage(trivia: trivia) }
        case .connections:
            if let connections { CargoTitleConnectionsPage(connections: connections, titlePage: titlePage) }
        case .companies:
            CargoTitleCompaniesPage(companies: companies, onSelect: onCompanySelected)
        }
    }
}

/// The Trivia page: one section per IMDb category, then the spoilers, hidden until the person taps them.
struct CargoTitleTriviaPage: View {
    let trivia: CargoTitleTrivia
    @State private var spoilers = CargoSpoilerReveal()

    var body: some View {
        List {
            ForEach(trivia.sections) { section in
                Section(section.name) {
                    ForEach(section.items) { item in
                        CargoTriviaRow(item: item, spoilers: $spoilers)
                    }
                }
            }
            if let source = CargoTitleSubpage.trivia.sourceLine {
                Text(source).font(.caption2).foregroundStyle(.tertiary).listRowBackground(Color.clear)
            }
        }
        .navigationTitle(CargoTitleSubpage.trivia.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if trivia.items.contains(where: \.isSpoiler) {
                Button(spoilers.toggleTitle) {
                    withAnimation { spoilers.toggleAll() }
                }
            }
        }
    }
}

/// One trivia item, or its Show Spoiler button.
struct CargoTriviaRow: View {
    let item: CargoTriviaItem
    @Binding var spoilers: CargoSpoilerReveal

    var body: some View {
        if spoilers.isHidden(item) {
            Button {
                withAnimation { spoilers.show(item) }
            } label: {
                Label(CargoTitleSubpage.showSpoiler, systemImage: "eye.slash")
                    .font(.subheadline)
            }
            .accessibilityHint("The trivia item reveals part of the story.")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let line = item.interestLine {
                    Text(line).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// The Connections page: one section per IMDb category (Follows, Followed by, References, and so on).
/// A tap on a connected title opens its title page.
struct CargoTitleConnectionsPage<TitlePage: View>: View {
    let connections: CargoTitleConnections
    @ViewBuilder let titlePage: (CargoIMDbLiteSearchHit) -> TitlePage

    @State private var openingID: String?

    var body: some View {
        List {
            ForEach(connections.groups) { group in
                Section(group.name) {
                    ForEach(group.items) { item in
                        CargoConnectionRow(item: item, openingID: $openingID)
                    }
                }
            }
            if let source = CargoTitleSubpage.connections.sourceLine {
                Text(source).font(.caption2).foregroundStyle(.tertiary).listRowBackground(Color.clear)
            }
        }
        .navigationTitle(CargoTitleSubpage.connections.title)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CargoConnectionOpener(openingID: $openingID, titlePage: titlePage))
    }
}

/// One connected title. A tap sets `openingID`, and `CargoConnectionOpener` opens it.
struct CargoConnectionRow: View {
    let item: CargoConnectionItem
    @Binding var openingID: String?

    var body: some View {
        Button {
            openingID = item.imdbID
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.line).font(.subheadline).foregroundStyle(.primary)
                    if let note = item.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if openingID == item.imdbID {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(openingID != nil)
        .accessibilityHint("Opens the title page.")
    }
}

/// Resolves the connected title in `openingID` to a Discover hit and opens its page.
/// A title that is not a movie or a show stays closed.
struct CargoConnectionOpener<TitlePage: View>: ViewModifier {
    @Environment(CargoClientModel.self) private var model
    @Binding var openingID: String?
    @ViewBuilder let titlePage: (CargoIMDbLiteSearchHit) -> TitlePage

    @State private var openedHit: CargoIMDbLiteSearchHit?

    func body(content: Content) -> some View {
        content
            .task(id: openingID) {
                guard let id = openingID else { return }
                let hit = try? await model.imdbLiteTitle(key: id).searchHit
                guard !Task.isCancelled else { return }
                openingID = nil
                openedHit = hit
            }
            .navigationDestination(isPresented: Binding(
                get: { openedHit != nil },
                set: { if !$0 { openedHit = nil } }
            )) {
                if let openedHit { titlePage(openedHit) }
            }
    }
}

/// The Production Companies page. A tap on a company opens its Discover list, when the page can.
struct CargoTitleCompaniesPage: View {
    let companies: [CargoIMDbLiteCompany]
    let onSelect: ((CargoIMDbLiteCompany) -> Void)?

    var body: some View {
        List(companies) { company in
            if let onSelect {
                Button {
                    onSelect(company)
                } label: {
                    HStack(spacing: 12) {
                        Label(company.name, systemImage: CargoTitleSubpage.companies.symbol)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Label(company.name, systemImage: CargoTitleSubpage.companies.symbol)
            }
        }
        .navigationTitle(CargoTitleSubpage.companies.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
