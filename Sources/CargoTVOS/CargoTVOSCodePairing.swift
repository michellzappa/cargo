import CargoRemoteKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import Observation
import SwiftUI

/// A resident found over Bonjour. The TXT record holds the instance ID and
/// the name only.
struct CargoTVOSFoundResident: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let endpoint: NWEndpoint
}

/// Browses `_cargo._tcp` and reports the residents it finds.
@MainActor
final class CargoTVOSBonjourBrowser {
    private var browser: NWBrowser?
    var onChange: (([CargoTVOSFoundResident]) -> Void)?

    func start() {
        stop()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: CargoBonjour.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.resident(from:))
            Task { @MainActor in self?.onChange?(found) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private nonisolated static func resident(from result: NWBrowser.Result) -> CargoTVOSFoundResident? {
        guard case .bonjour(let record) = result.metadata,
              let rawID = record[CargoBonjour.idKey], let id = UUID(uuidString: rawID) else { return nil }
        var name = record[CargoBonjour.nameKey] ?? ""
        if name.isEmpty, case .service(let serviceName, _, _, _) = result.endpoint { name = serviceName }
        return CargoTVOSFoundResident(id: id, name: name.isEmpty ? "Cargo" : name, endpoint: result.endpoint)
    }

    /// Opens one short TCP connection to learn the IPv4 address and port.
    nonisolated static func resolve(_ endpoint: NWEndpoint) async -> URL? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let parameters = NWParameters.tcp
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
            let connection = NWConnection(to: endpoint, using: parameters)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
                        let address = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                        once.resume(URL(string: "http://\(address):\(port.rawValue)"))
                    } else {
                        once.resume(nil)
                    }
                    connection.cancel()
                case .failed, .cancelled:
                    once.resume(nil)
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                once.resume(nil)
                connection.cancel()
            }
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL?, Never>?

    init(_ continuation: CheckedContinuation<URL?, Never>) { self.continuation = continuation }

    func resume(_ value: URL?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// Pairs this screen by code: find the resident, ask for a request, show the
/// QR code, poll until a paired phone or the Mac approves.
@MainActor
@Observable
final class CargoTVOSCodePairing {
    enum Phase: Equatable {
        case idle
        case searching
        case choosing
        case waiting
        case denied
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var residents: [CargoTVOSFoundResident] = []
    private(set) var ticket: CargoScreenPairingTicket?
    /// True when no resident answered within 10 s.
    private(set) var noResidentFound = false

    /// Called with the resident address and the token once approved. Returns
    /// an error message when the connection fails.
    @ObservationIgnored var onApproved: ((String, String) async -> String?)?
    @ObservationIgnored private let browser = CargoTVOSBonjourBrowser()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var chosenID: UUID?
    @ObservationIgnored private var screenName = "Apple TV"

    func start(screenName: String) {
        stop()
        self.screenName = screenName
        phase = .searching
        noResidentFound = false
        residents = []
        browser.onChange = { [weak self] found in self?.residents = found }
        browser.start()
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        browser.stop()
        browser.onChange = nil
        ticket = nil
        chosenID = nil
        if phase != .idle { phase = .idle }
    }

    func choose(_ resident: CargoTVOSFoundResident) {
        chosenID = resident.id
    }

    func retry() {
        start(screenName: screenName)
    }

    private func run() async {
        let startedAt = Date()
        var resident: CargoTVOSFoundResident?
        while !Task.isCancelled, resident == nil {
            if let id = chosenID {
                resident = residents.first { $0.id == id }
            } else if residents.count == 1 {
                resident = residents.first
            } else if residents.count > 1 {
                phase = .choosing
            }
            if resident == nil {
                if Date().timeIntervalSince(startedAt) > 10 { noResidentFound = true }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        guard let resident, !Task.isCancelled else { return }
        noResidentFound = false
        phase = .searching
        guard let baseURL = await CargoTVOSBonjourBrowser.resolve(resident.endpoint) else {
            if !Task.isCancelled { phase = .failed("Cargo found \(resident.name) but could not reach it.") }
            return
        }
        await pair(at: baseURL)
    }

    private func pair(at baseURL: URL) async {
        while !Task.isCancelled {
            let created: CargoScreenPairingTicket
            do {
                created = try await CargoRemoteAPIClient.createScreenPairing(
                    at: baseURL, screenName: screenName, platform: "tvOS"
                )
            } catch {
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
                return
            }
            ticket = created
            phase = .waiting
            switch await poll(created, at: baseURL) {
            case .token(let token):
                ticket = nil
                if let message = await onApproved?(baseURL.absoluteString, token) {
                    phase = .failed(message)
                } else {
                    phase = .idle
                }
                return
            case .denied:
                phase = .denied
                return
            case .expired:
                continue
            case .cancelled:
                return
            }
        }
    }

    private enum Outcome { case token(String), denied, expired, cancelled }

    private func poll(_ ticket: CargoScreenPairingTicket, at baseURL: URL) async -> Outcome {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { break }
            if Date() > ticket.expiresAt.addingTimeInterval(5) { return .expired }
            guard let status = try? await CargoRemoteAPIClient.pollScreenPairing(
                at: baseURL, requestID: ticket.requestID, secret: ticket.secret
            ) else { continue }
            switch status.state {
            case .pending: continue
            case .approved:
                if let token = status.token, !token.isEmpty { return .token(token) }
                return .expired
            case .denied: return .denied
            case .expired: return .expired
            }
        }
        return .cancelled
    }
}

enum CargoTVOSQRCode {
    /// A crisp QR image: nearest-neighbour scaling, no smoothing.
    static func image(for text: String, side: CGFloat) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(side / output.extent.width))
        let scaled = output
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
