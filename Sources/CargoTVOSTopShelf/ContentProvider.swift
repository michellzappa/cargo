import CargoRemoteKit
import Foundation
import TVServices

/// Builds the Apple TV Top Shelf from the resident's snapshot. Returns nil on
/// any failure, so tvOS shows the static Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping @Sendable ((any TVTopShelfContent)?) -> Void) {
        guard let credentials = CargoSharedCredentialStore().read(),
              let api = CargoRemoteAPIClient.topShelf(credentials: credentials, timeout: 5) else {
            completionHandler(nil)
            return
        }
        Task {
            guard let snapshot = try? await api.snapshot() else {
                completionHandler(nil)
                return
            }
            let sections = CargoTopShelfContent.sections(from: snapshot).map { section in
                let collection = TVTopShelfItemCollection(items: section.entries.map(Self.item))
                collection.title = section.title
                return collection
            }
            completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
        }
    }

    private static func item(_ entry: CargoTopShelfEntry) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: entry.id)
        item.title = entry.title
        item.imageShape = .poster
        if let url = entry.posterURL {
            item.setImageURL(url, for: [.screenScale1x, .screenScale2x])
        }
        if let progress = entry.progress { item.playbackProgress = progress }
        item.displayAction = TVTopShelfAction(url: entry.display.url)
        item.playAction = TVTopShelfAction(url: entry.play.url)
        return item
    }
}
