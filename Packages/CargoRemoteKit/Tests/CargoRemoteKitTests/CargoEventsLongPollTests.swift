import XCTest
@testable import CargoRemoteKit

private final class EventsFixtureURLProtocol: URLProtocol {
    nonisolated(unsafe) static var lastURL: URL?
    nonisolated(unsafe) static var lastTimeout: TimeInterval?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "events.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastURL = request.url
        Self.lastTimeout = request.timeoutInterval
        let json = #"{"ok":true,"requestID":"r1","data":{"revision":7,"changed":false}}"#
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class CargoEventsLongPollTests: XCTestCase {
    private func makeClient() -> (CargoRemoteAPIClient, URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventsFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://events.example")!, token: "fixture-token", clientID: UUID(), session: session
        )
        return (client, session)
    }

    private func query(_ name: String) -> String? {
        EventsFixtureURLProtocol.lastURL
            .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == name }?.value
    }

    func testEventsSendsSinceAndWaitAndWidensTheTimeout() async throws {
        let (client, session) = makeClient()
        defer { session.invalidateAndCancel() }
        let event = try await client.events(since: 7, wait: 25)
        XCTAssertEqual(EventsFixtureURLProtocol.lastURL?.path, "/v1/events")
        XCTAssertEqual(query("since"), "7")
        XCTAssertEqual(query("wait"), "25")
        XCTAssertEqual(EventsFixtureURLProtocol.lastTimeout, 35)
        XCTAssertEqual(event.revision, 7)
        XCTAssertFalse(event.changed)
    }

    func testEventsWithoutWaitKeepsTheOldRequest() async throws {
        let (client, session) = makeClient()
        defer { session.invalidateAndCancel() }
        _ = try await client.events(since: 3)
        XCTAssertEqual(query("since"), "3")
        XCTAssertNil(query("wait"))
        XCTAssertEqual(EventsFixtureURLProtocol.lastTimeout, 10)
    }

    func testEventsWithNothingSendsNoQuery() async throws {
        let (client, session) = makeClient()
        defer { session.invalidateAndCancel() }
        _ = try await client.events()
        XCTAssertNil(EventsFixtureURLProtocol.lastURL?.query)
    }
}
