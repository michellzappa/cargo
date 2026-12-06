import AppKit
import CargoRemoteKit
import XCTest
@testable import Cargo

/// Smoke test: every page lays out inside the window without constraint conflicts
/// and its list fills the content pane. Prints the frame tree for inspection.
@MainActor
final class LayoutDumpTests: XCTestCase {
    func testDiscoverDetailPreservesWindowSizeWhenArtworkLoads() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoDiscoverLayoutTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let dashboard = MainWindowController(coordinator: coordinator)
        let window = try XCTUnwrap(dashboard.window)
        window.isRestorable = false
        window.setFrameAutosaveName("")
        dashboard.navigation.select(.discover)
        let page = try XCTUnwrap(dashboard.navigation.currentPage as? IMDbLiteDiscoverPageViewController)
        let header = try XCTUnwrap(page.view.subviews.first { $0 is CargoWrappingView })
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 1, imdbID: nil, mediaType: .movie, title: String(repeating: "A long title ", count: 32),
            year: nil, overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )

        for width in [820.0, 1020.0, 1450.0] {
            window.setContentSize(NSSize(width: width, height: 680))
            window.layoutIfNeeded()
            let frame = window.frame
            page.showDetail(for: hit)
            window.layoutIfNeeded()
            XCTAssertEqual(window.frame, frame, "Opening a title at width \(width)")
            XCTAssertTrue(header.isHidden)

            let detail = try XCTUnwrap(page.children.compactMap { $0 as? DiscoverDetailViewController }.first)
            let scroll = try XCTUnwrap(detail.view.subviews.compactMap { $0 as? NSScrollView }.first)
            let stack = try XCTUnwrap(scroll.documentView as? NSStackView)
            let artwork = try XCTUnwrap(stack.arrangedSubviews.first as? NSImageView)
            artwork.image = NSImage(size: NSSize(width: 3_000, height: 1_688), flipped: false) { _ in true }
            artwork.isHidden = false
            window.layoutIfNeeded()

            XCTAssertEqual(artwork.intrinsicContentSize.width, NSView.noIntrinsicMetric)
            XCTAssertEqual(window.frame, frame, "Loading artwork at width \(width)")
            XCTAssertEqual(stack.frame.width, scroll.contentView.bounds.width, accuracy: 1)
            XCTAssertLessThanOrEqual(artwork.frame.height, 360)
            XCTAssertGreaterThan(artwork.frame.height, 0)

            let topBar = try XCTUnwrap(detail.view.subviews.compactMap { $0 as? NSStackView }.first)
            let backButton = try XCTUnwrap(topBar.arrangedSubviews.first as? NSButton)
            backButton.performClick(nil)
            window.layoutIfNeeded()
            XCTAssertFalse(header.isHidden)
            XCTAssertEqual(window.frame, frame, "Returning to Discover at width \(width)")
        }
    }

    func testPersonFilmographyTablePreservesWindowSize() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoPersonLayoutTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let dashboard = MainWindowController(coordinator: coordinator)
        let window = try XCTUnwrap(dashboard.window)
        window.isRestorable = false
        window.setFrameAutosaveName("")
        dashboard.navigation.select(.discover)
        let page = try XCTUnwrap(dashboard.navigation.currentPage as? IMDbLiteDiscoverPageViewController)

        let longHit = CargoIMDbLiteSearchHit(
            tmdbID: 101, imdbID: nil, mediaType: .movie,
            title: String(repeating: "Long Film Title ", count: 8),
            year: 2024, overview: "Long overview", posterURL: nil, tmdbRating: 8.1,
            libraryItemID: nil, isWatchlisted: false
        )
        let seriesHit = CargoIMDbLiteSearchHit(
            tmdbID: 102, imdbID: nil, mediaType: .tv,
            title: "Short Series",
            year: 2021, overview: nil, posterURL: nil, tmdbRating: 7.5,
            libraryItemID: nil, isWatchlisted: false
        )
        let person = CargoIMDbLitePerson(
            id: 77,
            name: "Test Person",
            profileURL: nil,
            biography: "Bio",
            credits: [
                CargoIMDbLitePersonCredit(
                    title: longHit,
                    actingRoles: [String(repeating: "Character ", count: 10)],
                    crewJobs: ["Producer"],
                    isActing: true,
                    isCrew: true
                ),
                CargoIMDbLitePersonCredit(
                    title: seriesHit,
                    actingRoles: ["Lead"],
                    crewJobs: [],
                    isActing: true,
                    isCrew: false
                )
            ]
        )

        page.showPersonForTesting(person, asList: true)

        for width in [820.0, 1020.0, 1450.0] {
            window.setContentSize(NSSize(width: width, height: 680))
            window.layoutIfNeeded()
            let frame = window.frame
            XCTAssertTrue(page.isShowingPersonTableForTesting)
            XCTAssertFalse(page.isShowingPosterGridForTesting)
            XCTAssertFalse(page.isShowingListForTesting)
            XCTAssertFalse(page.view.hasAmbiguousLayout, "Person table has ambiguous layout at width \(width)")
            XCTAssertEqual(window.frame, frame)

            page.showDetail(for: longHit)
            window.layoutIfNeeded()
            XCTAssertEqual(window.frame, frame, "Opening credit detail at width \(width)")
            XCTAssertFalse(page.isShowingPersonTableForTesting)

            let detail = try XCTUnwrap(page.children.compactMap { $0 as? DiscoverDetailViewController }.first)
            let topBar = try XCTUnwrap(detail.view.subviews.compactMap { $0 as? NSStackView }.first)
            let backButton = try XCTUnwrap(topBar.arrangedSubviews.first as? NSButton)
            backButton.performClick(nil)
            window.layoutIfNeeded()
            XCTAssertTrue(page.isShowingPersonTableForTesting)
            XCTAssertEqual(window.frame, frame, "Returning to person filmography table at width \(width)")
        }
    }

    func testPagesFillContentPane() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoLayoutTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient())
        let windowController = MainWindowController(coordinator: coordinator)
        guard let window = windowController.window else { return XCTFail("no window") }
        window.setContentSize(NSSize(width: 1020, height: 680))
        window.layoutIfNeeded()

        for page in Page.macSidebarOrder {
            windowController.navigation.select(page)
            window.contentView?.layoutSubtreeIfNeeded()
            guard let pageView = windowController.navigation.currentPage?.view else {
                return XCTFail("no page view for \(page)")
            }
            print("===== \(page)")
            dump(pageView, depth: 0)
            XCTAssertGreaterThan(pageView.frame.width, 500, "\(page) too narrow")
            XCTAssertGreaterThan(pageView.frame.height, 400, "\(page) too short")
            XCTAssertFalse(pageView.hasAmbiguousLayout, "\(page) has ambiguous layout")
        }
    }

    private func dump(_ view: NSView, depth: Int) {
        guard depth < 8, !(view is NSScroller) else { return }
        var desc = "\(String(repeating: "  ", count: depth))\(type(of: view)) \(NSStringFromRect(view.frame))"
        if let tf = view as? NSTextField { desc += " \"\(tf.stringValue.prefix(30))\"" }
        if let b = view as? NSButton { desc += " \"\(b.title)\"" }
        print(desc)
        for sub in view.subviews { dump(sub, depth: depth + 1) }
    }
}
