import AppKit
import SwiftUI

/// Hosts the shared Import from Link view in a sheet.
@MainActor
enum CargoListImportSheet {
    static func present(from parent: NSWindow?, coordinator: CargoCoordinator) {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 620), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let service = CargoListImportService(
            extract: { try await coordinator.listImportExtract($0) },
            confirm: { try await coordinator.listImportConfirm($0) },
            progress: { try await coordinator.listImportProgress(id: $0) },
            cancel: { try await coordinator.listImportCancel(id: $0) },
            follow: { try CargoRemoteController(coordinator: coordinator).followListSource($0) }
        )
        let close: () -> Void = { [weak sheet, weak parent] in
            guard let sheet else { return }
            if let parent, parent.sheets.contains(sheet) { parent.endSheet(sheet) } else { sheet.close() }
        }
        sheet.contentViewController = NSHostingController(rootView: CargoListImportView(service: service, onClose: close))
        sheet.title = "Import from Link"
        if let parent {
            parent.beginSheet(sheet)
        } else {
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }
}
