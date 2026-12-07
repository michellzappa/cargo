import AppKit
import CargoRemoteKit
import SwiftUI

// What the Mac screens need of the cargo.ext.v1 extensions (ADR 0004, #398): the extension list, the jobs,
// the title actions and the job actions. The Mac runs them on its own registry, or through the paired
// resident like every other command. With no extension every list is empty and no extension UI shows.
extension CargoCoordinator {
    var dashboardExtensions: [CargoRemoteExtensionSummary] {
        if isRemoteClientMode { return remoteClientSession.snapshot?.extensions ?? [] }
        return extensionRegistry.summaries()
    }

    var dashboardExternalJobs: [CargoRemoteExternalJob] {
        if isRemoteClientMode { return remoteClientSession.snapshot?.externalJobs ?? [] }
        return extensionRegistry.externalJobs()
    }

    /// The Activity page shows only while an extension declares jobs or a job exists.
    var dashboardShowsActivity: Bool {
        CargoRemoteSnapshot.showsActivity(extensions: dashboardExtensions, jobs: dashboardExternalJobs)
    }

    /// The extension actions the title menu lists for a title.
    func titleExtensionActions(for state: CargoTitleState) -> [CargoTitleExtensionAction] {
        CargoTitleExtensionAction.matching(dashboardExtensions, mediaType: state.ref.mediaType)
    }

    func extensionActionOptions(
        extensionID: String, actionID: String, title: CargoExtensionTitleRef
    ) async throws -> CargoExtensionOptionsResponse {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.extensionActionOptions(extensionID: extensionID, actionID: actionID, title: title)
        }
        return try await extensionRegistry.fetchActionOptions(extensionID: extensionID, actionID: actionID, title: title)
    }

    func runExtensionAction(
        extensionID: String, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.runExtensionAction(extensionID: extensionID, actionID: actionID, request: request)
        }
        return try await extensionRegistry.runAction(extensionID: extensionID, actionID: actionID, request: request)
    }

    /// Retry, Cancel or Remove on one extension job. A failure shows an alert.
    func performExternalJobAction(_ job: CargoRemoteExternalJob, _ action: CargoExtensionJobAction) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if isRemoteClientMode {
                    guard let client = remoteClientSession.client else {
                        throw CargoRemoteAPIClient.ClientError.invalidResponse
                    }
                    _ = try await client.performExtensionJobAction(
                        extensionID: job.extensionID, jobID: job.jobID, action: action
                    )
                } else {
                    _ = try await extensionRegistry.performJobAction(
                        extensionID: job.extensionID, jobID: job.jobID, action: action
                    )
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// Opens the shared action sheet for one extension title action: the options of a picker, or the run of
    /// an immediate action, then the extension's message.
    func presentExtensionAction(_ action: CargoTitleExtensionAction, title: CargoPersonalTitle) {
        guard let ref = title.ref else { return }
        let request = CargoExtensionActionRequest(action: action, ref: ref, titleName: title.title, year: title.year)
        let service = CargoExtensionActionService(
            options: { [weak self] extensionID, actionID, title in
                guard let self else { throw CancellationError() }
                return try await self.extensionActionOptions(extensionID: extensionID, actionID: actionID, title: title)
            },
            run: { [weak self] extensionID, actionID, request in
                guard let self else { throw CancellationError() }
                return try await self.runExtensionAction(extensionID: extensionID, actionID: actionID, request: request)
            }
        )
        let parent = NSApp.keyWindow
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 460), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        let close: () -> Void = { [weak sheet, weak parent] in
            guard let sheet else { return }
            if let parent, parent.sheets.contains(sheet) { parent.endSheet(sheet) } else { sheet.close() }
        }
        sheet.contentViewController = NSHostingController(
            rootView: CargoExtensionActionView(request: request, service: service, onClose: close)
        )
        sheet.title = action.title
        if let parent {
            parent.beginSheet(sheet)
        } else {
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }
}
