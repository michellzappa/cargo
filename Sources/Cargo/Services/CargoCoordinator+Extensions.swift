import CargoRemoteKit
import Foundation

/// The resident side of cargo.ext.v1 (ADR 0004): the registry and the hook events.
extension CargoCoordinator {
    func makeExtensionRegistry(
        client: CargoExtensionClient = CargoExtensionClient(), tokenStore: CargoExtensionTokenStore? = nil
    ) -> CargoExtensionRegistry {
        let registry = CargoExtensionRegistry(
            client: client,
            tokenStore: tokenStore ?? keychain,
            readRegistered: { [weak self] in self?.state.registeredExtensions ?? [] },
            saveRegistered: { [weak self] extensions in
                guard let self else { return }
                state.registeredExtensions = extensions
                try persist()
            }
        )
        registry.onChange = { [weak self] in self?.scheduleChangeNotification() }
        return registry
    }

    /// Sends one hook event to the extensions that declare it. A remote client sends nothing:
    /// its resident sends the event.
    func emitExtensionHook(
        _ event: CargoExtensionHookEvent, title: CargoExtensionTitleRef? = nil,
        episode: CargoExtensionHookEpisode? = nil, libraryItemID: String? = nil
    ) {
        guard !isRemoteClientMode, !state.registeredExtensions.isEmpty else { return }
        extensionRegistry.dispatchHook(event: event, title: title, episode: episode, libraryItemID: libraryItemID)
    }

    /// `library.imported` for each title and episode that a library scan found new.
    func emitLibraryImportedHooks(previous: [LibraryItem], current: [LibraryItem]) {
        guard !isRemoteClientMode, !state.registeredExtensions.isEmpty else { return }
        for event in Self.libraryImportEvents(previous: previous, current: current) {
            let meta = state.metadata[event.item.id]
            emitExtensionHook(
                .libraryImported,
                title: CargoExtensionTitleRef(
                    mediaType: event.item.kind == .show ? .tv : .movie,
                    tmdbID: meta?.tmdbID, imdbID: meta?.imdbID,
                    title: event.item.title, year: event.item.year,
                    season: event.episode?.season, episode: event.episode?.episode
                ),
                episode: event.episode,
                libraryItemID: event.item.id
            )
        }
    }

    /// The most `library.imported` events one scan sends. More new files at once (a new library
    /// folder, a volume that comes back) are not imports, so the scan sends none.
    nonisolated static let libraryImportEventLimit = 20

    /// The titles and episodes in `current` that `previous` does not have. A new movie or series is
    /// one event with no episode. A new episode of a series that was there is one event each.
    /// Videos have no movie or TV identity, so they send nothing. An empty `previous` (first scan)
    /// sends nothing.
    nonisolated static func libraryImportEvents(
        previous: [LibraryItem], current: [LibraryItem]
    ) -> [(item: LibraryItem, episode: CargoExtensionHookEpisode?)] {
        guard !previous.isEmpty else { return [] }
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var events: [(item: LibraryItem, episode: CargoExtensionHookEpisode?)] = []
        for item in current where item.kind != .video {
            guard let old = before[item.id] else {
                events.append((item, nil))
                continue
            }
            guard item.kind == .show else { continue }
            for season in item.episodes.keys.sorted() {
                let known = Set(old.episodes[season] ?? [])
                for episode in (item.episodes[season] ?? []).sorted() where !known.contains(episode) {
                    events.append((item, CargoExtensionHookEpisode(season: season, episode: episode)))
                }
            }
        }
        return events.count > libraryImportEventLimit ? [] : events
    }
}
