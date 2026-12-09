import AppIntents
import CargoRemoteKit
import Foundation

/// A Library title that Shortcuts can pick. The ID is the Library ID.
struct CargoTitleEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Title")
    static let defaultQuery = CargoTitleQuery()

    let id: String
    let name: String
    let year: Int?
    let kindName: String

    init(_ item: CargoRemoteLibraryItem) {
        id = item.id
        name = item.title
        year = item.year
        kindName = item.kind.noun
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: year.map { "\(kindName), \($0)" } ?? "\(kindName)"
        )
    }
}

struct CargoTitleQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CargoTitleEntity] {
        let library = try await CargoIntentSession.open().snapshot().visibleLibrary
        return identifiers.compactMap { id in library.first { $0.id == id }.map(CargoTitleEntity.init) }
    }

    func entities(matching string: String) async throws -> [CargoTitleEntity] {
        let library = try await CargoIntentSession.open().snapshot().visibleLibrary
        switch CargoPlayTitle.lookUp(string, in: library) {
        case .item(let item): return [CargoTitleEntity(item)]
        case .candidates(let items): return items.map(CargoTitleEntity.init)
        case .notFound: return []
        }
    }

    func suggestedEntities() async throws -> [CargoTitleEntity] {
        let library = try await CargoIntentSession.open().snapshot().visibleLibrary
        return library.sorted { $0.addedAt > $1.addedAt }.prefix(20).map(CargoTitleEntity.init)
    }
}

/// A screen that Shortcuts can pick. The ID is the screen's client ID.
struct CargoScreenEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Screen")
    static let defaultQuery = CargoScreenQuery()

    let id: String
    let name: String

    init(_ player: CargoRemotePlayerState) {
        id = player.screenID.uuidString
        name = player.screenName
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct CargoScreenQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CargoScreenEntity] {
        let screens = try await CargoIntentSession.open().screens()
        return identifiers.compactMap { id in screens.first { $0.screenID.uuidString == id }.map(CargoScreenEntity.init) }
    }

    func entities(matching string: String) async throws -> [CargoScreenEntity] {
        let name = CargoTitleMatch.normalize(string)
        let screens = try await CargoIntentSession.open().screens()
        return screens.filter { CargoTitleMatch.normalize($0.screenName).contains(name) }.map(CargoScreenEntity.init)
    }

    func suggestedEntities() async throws -> [CargoScreenEntity] {
        try await CargoIntentSession.open().screens().map(CargoScreenEntity.init)
    }
}
