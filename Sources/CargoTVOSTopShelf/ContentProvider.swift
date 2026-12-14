import CargoRemoteKit
import Foundation
import TVServices

/// Shows two rows from the cache the app writes into the App Group:
/// Continue Watching (with the playing title first) and Recently Added. It
/// makes no network call. An empty section does not show. With an empty cache
/// it returns nil, so tvOS shows the static Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping @Sendable ((any TVTopShelfContent)?) -> Void) {
        guard let cache = CargoTopShelfCacheStore().read() else {
            completionHandler(nil)
            return
        }
        let sections: [(CargoTopShelfSection, String)] = [
            (.continueWatching, "Continue Watching"),
            (.recentlyAdded, "Recently Added")
        ]
        let collections = sections.compactMap { section, title -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? in
            let items = cache.items(in: section)
            guard !items.isEmpty else { return nil }
            let collection = TVTopShelfItemCollection(items: items.map(Self.item))
            collection.title = title
            return collection
        }
        completionHandler(collections.isEmpty ? nil : TVTopShelfSectionedContent(sections: collections))
    }

    /// A video uses its thumbnail in the 16:9 shape, in both rows. A Continue Watching title
    /// with a backdrop uses the 16:9 shape too. Any other title uses the poster shape.
    private static func item(_ entry: CargoTopShelfItem) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: entry.id)
        item.title = entry.displayTitle
        if entry.isVideo {
            item.imageShape = .hdtv
            item.setImageURL(entry.posterURL, for: [.screenScale1x, .screenScale2x])
        } else if entry.section == .continueWatching, let backdrop = entry.backdropURL {
            item.imageShape = .hdtv
            item.setImageURL(backdrop, for: [.screenScale1x, .screenScale2x])
        } else {
            item.imageShape = .poster
            item.setImageURL(entry.posterURL, for: [.screenScale1x, .screenScale2x])
        }
        if let progress = entry.progress { item.playbackProgress = progress }
        item.displayAction = TVTopShelfAction(url: entry.display.url)
        item.playAction = TVTopShelfAction(url: entry.play.url)
        return item
    }
}
