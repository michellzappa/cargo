import Foundation
import enum CargoRemoteKit.CargoBonjour

/// Advertises the resident as `_cargo._tcp` so an unpaired Apple TV can find
/// it. The TXT record holds the instance ID, the name and the API version.
/// It holds no secret. NetService publishes on the main run loop and never
/// blocks the NIO event loop.
@MainActor
final class CargoBonjourAdvertiser {
    private var service: NetService?
    private var published: (id: UUID, name: String, port: Int)?

    var isAdvertising: Bool { service != nil }

    /// Publishes when `enabled`, stops otherwise. Calls with the same values do nothing.
    func update(enabled: Bool, id: UUID, name: String, port: Int) {
        guard enabled else {
            stop()
            return
        }
        if let published, published == (id, name, port), service != nil { return }
        stop()
        let service = NetService(domain: "", type: "\(CargoBonjour.serviceType).", name: name, port: Int32(port))
        service.setTXTRecord(NetService.data(fromTXTRecord: Self.txtRecord(id: id, name: name)))
        service.publish()
        self.service = service
        published = (id, name, port)
    }

    func stop() {
        service?.stop()
        service = nil
        published = nil
    }

    nonisolated static func txtRecord(id: UUID, name: String) -> [String: Data] {
        [
            CargoBonjour.idKey: Data(id.uuidString.lowercased().utf8),
            CargoBonjour.nameKey: Data(name.utf8),
            CargoBonjour.apiKey: Data("v1".utf8)
        ]
    }
}
