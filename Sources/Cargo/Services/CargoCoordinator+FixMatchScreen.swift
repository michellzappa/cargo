import AppKit
import CargoRemoteKit
import SwiftUI

// The Mac Fix Match sheet (#496): the shared `CargoFixMatchView` in a sheet on the key window. The Mac runs
// the pick on its own resident, or through the paired resident like every other command.
extension CargoCoordinator {
    /// The Library item as the sheet reads it: from the paired resident in remote mode, else from this Mac.
    func fixMatchItem(libraryItemID: String) -> CargoRemoteLibraryItem? {
        if isRemoteClientMode {
            return remoteClientSession.snapshot?.library.first { $0.id == libraryItemID }
        }
        guard let item = state.libraryItems.first(where: { $0.id == libraryItemID }) else { return nil }
        return CargoRemoteLibraryItem(
            item, metadata: state.metadata[item.id], manualMatch: state.metadataOverrides[item.id] != nil
        )
    }

    func presentFixMatch(libraryItemID: String) {
        guard let item = fixMatchItem(libraryItemID: libraryItemID), CargoFixMatch.applies(to: item) else { return }
        let matchedTitle = dashboardState.metadata[item.id]?.title
        let service = CargoFixMatchService(
            search: { [weak self] request in
                guard let self else { throw CancellationError() }
                return try await self.imdbLiteSearch(request)
            },
            apply: { [weak self] itemID, hit in
                guard let self else { throw CancellationError() }
                try await self.setLibraryMatch(itemID: itemID, tmdbID: hit.tmdbID, mediaType: hit.mediaType)
            },
            reset: { [weak self] itemID in
                guard let self else { throw CancellationError() }
                try await self.clearLibraryMatch(itemID: itemID)
            }
        )
        let parent = NSApp.keyWindow
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 520), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        let close: () -> Void = { [weak sheet, weak parent] in
            guard let sheet else { return }
            if let parent, parent.sheets.contains(sheet) { parent.endSheet(sheet) } else { sheet.close() }
        }
        sheet.contentViewController = NSHostingController(
            rootView: CargoFixMatchView(
                request: CargoFixMatchRequest(item: item, matchedTitle: matchedTitle), service: service, onClose: close
            )
        )
        sheet.title = CargoFixMatch.title
        if let parent {
            parent.beginSheet(sheet)
        } else {
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }
}
