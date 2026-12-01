import CargoRemoteKit
import Foundation
import TVServices

/// Shows one row of vertical posters from the cache the app writes into the
/// App Group. It makes no network call. With an empty cache it returns nil,
/// so tvOS shows the static Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping @Sendable ((any TVTopShelfContent)?) -> Void) {
        guard let cache = CargoTopShelfCacheStore().read(), !cache.items.isEmpty else {
            completionHandler(nil)
            return
        }
        let collection = TVTopShelfItemCollection(items: cache.items.map(Self.item))
        collection.title = "Cargo"
        completionHandler(TVTopShelfSectionedContent(sections: [collection]))
    }

    private static func item(_ entry: CargoTopShelfItem) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: entry.id)
        item.title = entry.title
        item.imageShape = .poster
        item.setImageURL(entry.posterURL, for: [.screenScale1x, .screenScale2x])
        if let progress = entry.progress { item.playbackProgress = progress }
        item.displayAction = TVTopShelfAction(url: entry.display.url)
        item.playAction = TVTopShelfAction(url: entry.play.url)
        return item
    }
}
