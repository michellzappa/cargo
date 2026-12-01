import Foundation
import enum CargoRemoteKit.CargoBonjour

/// Advertises the resident as `_cargo._tcp` so an unpaired Apple TV can find
/// it. The TXT record holds the instance ID, the name and the API version.
/// It holds no secret. NetService publishes on the main run loop and never
/// blocks the NIO event loop.
@MainActor
final class CargoBonjourAdvertiser {
    private var service: NetService?
    private let delegate = PublishLogger()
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
        service.delegate = delegate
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

/// Logs the publish result. macOS refuses to publish a service type that is
/// not in `NSBonjourServices`, and it reports that only through the delegate.
private final class PublishLogger: NSObject, NetServiceDelegate {
    func netServiceDidPublish(_ sender: NetService) {
        NSLog("Cargo Bonjour: published %@ on port %ld", sender.name, sender.port)
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        NSLog("Cargo Bonjour: could not publish %@: %@", sender.name, errorDict.description)
    }
}
