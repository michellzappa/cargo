import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// The film lists this Mac shows: the resident's own, or the ones in the snapshot in client mode.
    var filmLists: [CargoFilmListData] {
        if isRemoteClientMode { return remoteClientSession.snapshot?.filmLists ?? [] }
        return filmListService.lists
    }

    func makeFilmListService() -> CargoFilmListService {
        let service = CargoFilmListService()
        service.onChange = { [weak self] in self?.scheduleChangeNotification() }
        return service
    }

    /// Starts the weekly fetch without making the background cycle wait for it. `force` fetches every list now.
    func startFilmListRefresh(force: Bool = false) {
        guard !isRemoteClientMode, filmListTask == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let key = keychain.readTMDBKey() ?? ""
        filmListTask = Task { @MainActor [weak self] in
            await self?.filmListService.refresh(tmdb: key.isEmpty ? nil : TMDBClient(apiKey: key), force: force)
            self?.filmListTask = nil
        }
    }

    // MARK: Matching on this Mac

    func filmListMemberships(of ref: CargoTitleRef?) -> [CargoFilmListMembership] {
        CargoFilmListIndex.memberships(of: ref, in: filmLists)
    }

    func filmListProgress(_ list: CargoFilmList) -> CargoFilmListProgress? {
        filmLists.first { $0.list == list }.map { data in
            CargoFilmListIndex.progress(of: data) { titleState(for: $0) }
        }
    }

    func filmListRankByItemID(_ list: CargoFilmList) -> [String: Int] {
        guard let data = filmLists.first(where: { $0.list == list }) else { return [:] }
        return CargoFilmListIndex.rankByLibraryItemID(data) { titleState(for: $0) }
    }

    func unwatchedFilmItemIDs(_ list: CargoFilmList) -> [String] {
        guard let data = filmLists.first(where: { $0.list == list }) else { return [] }
        return CargoFilmListIndex.unwatchedLibraryItemIDs(data) { titleState(for: $0) }
    }
}
