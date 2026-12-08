import AppKit
import CargoRemoteKit
import XCTest
@testable import Cargo

final class PersonFilmographyTests: XCTestCase {
    private func credit(
        tmdbID: Int,
        title: String,
        mediaType: CargoIMDbLiteMediaType = .movie,
        year: Int? = nil,
        rating: Double? = nil,
        actingRoles: [String] = [],
        crewJobs: [String] = [],
        isActing: Bool? = nil,
        isCrew: Bool? = nil,
        libraryItemID: String? = nil
    ) -> CargoIMDbLitePersonCredit {
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: tmdbID,
            imdbID: nil,
            mediaType: mediaType,
            title: title,
            year: year,
            overview: "A long synopsis that should not bloat compact filmography rows.",
            posterURL: nil,
            tmdbRating: rating,
            libraryItemID: libraryItemID,
            isWatchlisted: false
        )
        return CargoIMDbLitePersonCredit(
            title: hit,
            actingRoles: actingRoles,
            crewJobs: crewJobs,
            isActing: isActing ?? !actingRoles.isEmpty,
            isCrew: isCrew ?? !crewJobs.isEmpty
        )
    }

    func testRowFormattingOmitsRedundantPrefixesAndFormatsEmptyValues() {
        let dual = credit(
            tmdbID: 1,
            title: "Heat",
            mediaType: .movie,
            year: 1995,
            rating: 8.34,
            actingRoles: ["Neil McCauley", "  "],
            crewJobs: ["Producer"]
        )
        let combinedRow = CargoPersonCreditRow(credit: dual, roleFilter: .all)
        XCTAssertEqual(combinedRow.yearText, "1995")
        XCTAssertEqual(combinedRow.typeLabel, "Movie")
        XCTAssertEqual(combinedRow.ratingText, "8.3")
        XCTAssertEqual(combinedRow.roleText, "Neil McCauley / Producer")

        XCTAssertEqual(CargoPersonCreditRow.roleText(for: dual, filter: .acting), "Neil McCauley")
        XCTAssertEqual(CargoPersonCreditRow.roleText(for: dual, filter: .crew), "Producer")

        let sparse = credit(
            tmdbID: 2,
            title: "Untitled Show",
            mediaType: .tv,
            year: nil,
            rating: nil,
            actingRoles: [],
            crewJobs: [],
            isActing: true,
            isCrew: true
        )
        let sparseRow = CargoPersonCreditRow(credit: sparse)
        XCTAssertEqual(sparseRow.yearText, "")
        XCTAssertEqual(sparseRow.typeLabel, "TV Show")
        XCTAssertEqual(sparseRow.ratingText, "")
        XCTAssertEqual(sparseRow.roleText, "Actor / Crew")
    }

    func testFilteringAndSortingKeepsMissingValuesLast() {
        let credits = [
            credit(tmdbID: 10, title: "Apollo 13", mediaType: .movie, year: 1995, rating: 7.6, actingRoles: ["Jim Lovell"]),
            credit(tmdbID: 11, title: "Band of Brothers", mediaType: .tv, year: 2001, rating: 8.6, crewJobs: ["Director", "Producer"]),
            credit(tmdbID: 12, title: "Upcoming Drama", mediaType: .movie, year: nil, rating: nil, actingRoles: ["Guest"])
        ]

        let moviesOnly = CargoPersonCreditRow.filter(credits, mediaType: .movie)
        XCTAssertEqual(moviesOnly.map(\.title.tmdbID), [10, 12])

        let crewOnly = CargoPersonCreditRow.filter(credits, roleFilter: .crew)
        XCTAssertEqual(crewOnly.map(\.title.tmdbID), [11])

        let searchMatch = CargoPersonCreditRow.filter(credits, query: "director")
        XCTAssertEqual(searchMatch.map(\.title.tmdbID), [11])

        let rows = credits.map { CargoPersonCreditRow(credit: $0) }
        XCTAssertEqual(
            CargoPersonCreditRow.sort(rows, by: .year, ascending: false).map(\.credit.title.tmdbID),
            [11, 10, 12]
        )
        XCTAssertEqual(
            CargoPersonCreditRow.sort(rows, by: .year, ascending: true).map(\.credit.title.tmdbID),
            [10, 11, 12]
        )
        XCTAssertEqual(
            CargoPersonCreditRow.sort(rows, by: .rating, ascending: false).map(\.credit.title.tmdbID),
            [11, 10, 12]
        )
        XCTAssertEqual(
            CargoPersonCreditRow.sort(rows, by: .rating, ascending: true).map(\.credit.title.tmdbID),
            [10, 11, 12]
        )
        XCTAssertEqual(
            CargoPersonCreditRow.sort(rows, by: .title, ascending: true).map(\.credit.title.tmdbID),
            [10, 11, 12]
        )
    }

    @MainActor
    func testMacFilmographyTableSortsReusesColumnsAndPreservesSelection() {
        let controller = PersonFilmographyTableController()
        controller.loadView()

        let entries = [
            PersonFilmographyTableController.Entry(
                row: CargoPersonCreditRow(credit: credit(
                    tmdbID: 20, title: "Zeta", mediaType: .movie, year: 1999, rating: 7.1, actingRoles: ["Hero"]
                )),
                marks: [.watched],
                watchedNote: "Watched today"
            ),
            PersonFilmographyTableController.Entry(
                row: CargoPersonCreditRow(credit: credit(
                    tmdbID: 21, title: "Alpha", mediaType: .tv, year: 2022, rating: 8.9, actingRoles: ["Captain"]
                )),
                marks: [.inLibrary],
                watchedNote: nil
            )
        ]

        controller.apply(entries)
        XCTAssertEqual(controller.sortColumn, .year)
        XCTAssertFalse(controller.sortAscending)
        XCTAssertEqual(controller.displayedEntries.map(\.row.credit.title.title), ["Alpha", "Zeta"])

        let table = controller.tableViewForTesting
        XCTAssertEqual(table.numberOfColumns, 5)
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertEqual(table.rowHeight, 40)

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false) // Zeta
        table.sortDescriptors = [NSSortDescriptor(key: CargoPersonCreditSortColumn.title.rawValue, ascending: false)]
        controller.tableView(table, sortDescriptorsDidChange: [])
        XCTAssertEqual(controller.sortColumn, .title)
        XCTAssertEqual(controller.displayedEntries.map(\.row.credit.title.title), ["Zeta", "Alpha"])
        XCTAssertEqual(table.selectedRow, 0)

        controller.resetSort()
        XCTAssertEqual(controller.sortColumn, .year)
        XCTAssertFalse(controller.sortAscending)
        XCTAssertEqual(controller.displayedEntries.map(\.row.credit.title.title), ["Alpha", "Zeta"])
        XCTAssertEqual(table.selectedRow, 1)

        // Cells construct cleanly for every column without failing.
        for column in table.tableColumns {
            XCTAssertNotNil(controller.tableView(table, viewFor: column, row: 0))
        }
    }
}
