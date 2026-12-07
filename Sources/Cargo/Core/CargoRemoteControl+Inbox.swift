import CargoRemoteKit
import Foundation

/// Resident-only Inbox operations that the HTTP API adds beyond `CargoRemoteControlling`.
/// `POST /v1/inbox/scan` is how a companion that writes finished files into `_Inbox`
/// asks the resident to look at them now (ADR 0004, "_Inbox handoff contract").
@MainActor
protocol CargoRemoteInboxProviding: AnyObject {
    func scanInbox() async -> CargoInboxScanResult
}

extension CargoRemoteController: CargoRemoteInboxProviding {
    func scanInbox() async -> CargoInboxScanResult {
        await coordinator.scanInboxNow()
    }
}
