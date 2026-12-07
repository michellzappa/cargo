import CargoRemoteKit
import SwiftUI

// The Streaming section of the sidebar: one tab for each of My services, all streaming
// services of the region, and TV networks by country. Every list opens the same poster grid
// as Discover (`CargoTVOSBrowseView`) through the resident's Discover query.

/// One of My services: a row of its movies and a row of its TV shows, each with See All.
struct CargoTVOSServiceView: View {
    let service: CargoMyService
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 64) {
                    Text(service.name).font(.cargoHero)
                    ForEach(CargoDiscoverKind.allCases) { kind in
                        CargoTVOSDiscoverRow(
                            title: kind.title, kind: kind,
                            source: .streamer(providerID: service.providerID, name: service.name),
                            seeAllTitle: "\(kind.title) on \(service.name)"
                        )
                        .id("\(service.providerID)|\(kind.rawValue)")
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoBackToHome(atRoot: path.isEmpty)
            .cargoTitleDestination()
        }
    }
}

/// Every streaming service TMDB lists for the resident's region. My services come first.
struct CargoTVOSServicesView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("servicesKind") private var kind: CargoDiscoverKind = .movie
    @State private var streamers: [CargoDiscoverKind: [CargoDiscoverStreamer]] = [:]
    @State private var error: String?
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 64) {
                    Text("Streaming Services").font(.cargoHero)
                    Picker("Show", selection: $kind) {
                        ForEach(CargoDiscoverKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 560)
                    .focusSection()

                    if let list = streamers[kind] {
                        let split = CargoServicesConfig.split(list, mine: model.myServices)
                        if list.isEmpty {
                            CargoEmptyStateView(.streamingServices)
                        }
                        if !split.mine.isEmpty {
                            grid(title: "My Services", split.mine)
                        }
                        if !split.others.isEmpty {
                            grid(title: split.mine.isEmpty ? "All Services" : "More Services", split.others)
                        }
                    } else if let error {
                        VStack(alignment: .leading, spacing: 28) {
                            Text(error).font(.cargoMetadata).foregroundStyle(.secondary)
                            Button(CargoErrorCopy.retry) { Task { await load() } }
                                .cargoSecondaryButtonStyle()
                        }
                        .focusSection()
                    } else {
                        CargoTVOSLoadingState(title: "Loading services…")
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoBackToHome(atRoot: path.isEmpty)
            .cargoTitleDestination()
            // Loads again when the TV connects: opened on the saved snapshot, the first load failed (#364).
            .task(id: "\(kind)-\(model.isConnected)") {
                guard model.isConnected else { return }
                if streamers[kind] == nil { await load() }
            }
        }
    }

    private func grid(title: String, _ list: [CargoDiscoverStreamer]) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(title).font(.cargoSection)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
                    count: CargoTVOSTheme.columns(.poster, for: typeSize)
                ),
                alignment: .leading,
                spacing: CargoTVOSTheme.rowSpacing
            ) {
                ForEach(list) { service in
                    CargoTVOSTile(
                        title: service.name,
                        logoURL: service.logoURL.flatMap { URL(string: $0) },
                        route: CargoTVOSBrowseRoute(
                            title: "\(kind.title) on \(service.name)", kind: kind,
                            source: .streamer(providerID: service.providerID, name: service.name)
                        )
                    )
                }
            }
        }
        .focusSection()
    }

    private func load() async {
        let requested = kind
        error = nil
        do {
            streamers[requested] = try await model.discoverStreamers(kind: requested)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

/// TV networks by country, from `CargoTVNetworks`. The resident's region and custom networks come first.
struct CargoTVOSNetworksView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 64) {
                    Text("TV Networks").font(.cargoHero)
                    ForEach(CargoTVNetworks.withCustom(model.customTVNetworks, region: model.servicesRegion)) { country in
                        CargoTVOSShelf(title: country.name) {
                            ForEach(country.networks) { network in
                                CargoTVOSTile(
                                    title: network.name,
                                    symbol: "tv",
                                    route: CargoTVOSBrowseRoute(
                                        title: network.name, kind: .tv, source: network.source
                                    )
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoBackToHome(atRoot: path.isEmpty)
            .cargoTitleDestination()
        }
    }
}
