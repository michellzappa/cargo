import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoScreenPairingTests: XCTestCase {
    private let resident = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let request = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    func testApproveLinkRoundTrips() throws {
        let link = CargoApproveScreenLink(residentID: resident, requestID: request, code: "012345")
        XCTAssertEqual(
            link.urlString,
            "cargo://approve-screen?resident=11111111-2222-3333-4444-555555555555&request=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee&code=012345"
        )
        XCTAssertEqual(CargoApproveScreenLink(parsing: link.urlString), link)
        XCTAssertEqual(CargoApproveScreenLink(parsing: try XCTUnwrap(URL(string: " \(link.urlString)\n".trimmingCharacters(in: .whitespacesAndNewlines)))), link)
    }

    func testApproveLinkRejectsOtherLinks() {
        XCTAssertNil(CargoApproveScreenLink(parsing: "cargo://pair?url=http://x:1&token=t"))
        XCTAssertNil(CargoApproveScreenLink(parsing: "https://approve-screen?resident=\(resident)&request=\(request)&code=123456"))
        XCTAssertNil(CargoApproveScreenLink(parsing: "cargo://approve-screen?resident=\(resident)&request=\(request)"))
        XCTAssertNil(CargoApproveScreenLink(parsing: "cargo://approve-screen?resident=nope&request=\(request)&code=123456"))
        XCTAssertNil(CargoApproveScreenLink(parsing: "cargo://approve-screen?resident=\(resident)&request=\(request)&code=12345"))
        XCTAssertNil(CargoApproveScreenLink(parsing: "cargo://approve-screen?resident=\(resident)&request=\(request)&code=12345a"))
    }

    func testPairingLinkIsNotAnApproveLink() {
        let pairing = CargoPairingLink(serverURL: "http://cargo.tailnet.ts.net:39817", token: "t")
        XCTAssertNil(CargoApproveScreenLink(parsing: pairing.urlString))
    }

    func testCodeValidation() {
        XCTAssertTrue(CargoScreenPairingCode.isValid("000123"))
        XCTAssertFalse(CargoScreenPairingCode.isValid("12345"))
        XCTAssertFalse(CargoScreenPairingCode.isValid("1234567"))
        XCTAssertFalse(CargoScreenPairingCode.isValid("12 456"))
        XCTAssertFalse(CargoScreenPairingCode.isValid("١٢٣٤٥٦"))
        XCTAssertEqual(CargoScreenPairingCode.normalized("123 456"), "123456")
        XCTAssertEqual(CargoScreenPairingCode.normalized("123-456"), "123456")
    }

    func testTicketCarriesNoTokenAndBuildsTheQRLink() throws {
        let ticket = CargoScreenPairingTicket(
            requestID: request, code: "123456", secret: "s3cret",
            expiresAt: Date(timeIntervalSince1970: 1_800_000_300), residentID: resident, residentName: "Mini"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(ticket)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(CargoScreenPairingTicket.self, from: data), ticket)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["token"])
        XCTAssertFalse(ticket.approveLink.urlString.contains("s3cret"))
        XCTAssertEqual(ticket.approveLink.code, "123456")
    }

    func testStatusAndPendingContracts() throws {
        let status = try JSONDecoder().decode(
            CargoScreenPairingStatus.self,
            from: Data(#"{"state":"approved","token":"abc"}"#.utf8)
        )
        XCTAssertEqual(status, CargoScreenPairingStatus(state: .approved, token: "abc"))
        let waiting = try JSONDecoder().decode(CargoScreenPairingStatus.self, from: Data(#"{"state":"pending"}"#.utf8))
        XCTAssertNil(waiting.token)

        let json = """
        {"requestID":"\(request.uuidString)","screenName":"Den","platform":"tvOS","code":"123456",
         "createdAt":"2026-12-01T10:00:00Z","expiresAt":"2026-12-01T10:05:00Z"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pending = try decoder.decode(CargoPendingScreenPairing.self, from: Data(json.utf8))
        XCTAssertEqual(pending.id, request)
        XCTAssertEqual(pending.expiresAt.timeIntervalSince(pending.createdAt), CargoScreenPairingLimits.lifetime)
    }

    func testBonjourContract() {
        XCTAssertEqual(CargoBonjour.serviceType, "_cargo._tcp")
        XCTAssertEqual([CargoBonjour.idKey, CargoBonjour.nameKey, CargoBonjour.apiKey].sorted(), ["api", "id", "name"])
    }
}
