import CargoRemoteKit
import Foundation

enum CargoPersonCreditRoleFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case acting
    case crew

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .acting: "Acting"
        case .crew: "Crew"
        }
    }
}

enum CargoPersonCreditSortColumn: String, CaseIterable, Sendable {
    case year
    case title
    case type
    case role
    case rating
}

/// Shared row formatting, filtering and sorting for a person's filmography on Mac and iPhone.
struct CargoPersonCreditRow: Equatable, Identifiable, Sendable {
    let credit: CargoIMDbLitePersonCredit
    let yearText: String
    let typeLabel: String
    let roleText: String
    let ratingText: String

    var id: String { credit.id }

    init(credit: CargoIMDbLitePersonCredit, roleFilter: CargoPersonCreditRoleFilter = .all) {
        self.credit = credit
        if let year = credit.title.year, year > 0 {
            yearText = String(year)
        } else {
            yearText = ""
        }
        typeLabel = credit.title.mediaType.noun
        roleText = Self.roleText(for: credit, filter: roleFilter)
        if let rating = credit.title.tmdbRating, rating > 0 {
            ratingText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rating)
        } else {
            ratingText = ""
        }
    }

    static func roleText(
        for credit: CargoIMDbLitePersonCredit,
        filter: CargoPersonCreditRoleFilter = .all
    ) -> String {
        let acting = credit.actingRoles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let crew = credit.crewJobs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var parts: [String] = []
        if filter != .crew && credit.isActing {
            parts.append(acting.isEmpty ? "Actor" : acting.joined(separator: ", "))
        }
        if filter != .acting && credit.isCrew {
            parts.append(crew.isEmpty ? "Crew" : crew.joined(separator: ", "))
        }
        return parts.joined(separator: " / ")
    }

    static func filter(
        _ credits: [CargoIMDbLitePersonCredit],
        mediaType: CargoIMDbLiteMediaType = .all,
        roleFilter: CargoPersonCreditRoleFilter = .all,
        query: String = ""
    ) -> [CargoIMDbLitePersonCredit] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return credits.filter { credit in
            let mediaMatches = mediaType == .all || credit.title.mediaType == mediaType
            let roleMatches: Bool
            switch roleFilter {
            case .all: roleMatches = credit.isActing || credit.isCrew
            case .acting: roleMatches = credit.isActing
            case .crew: roleMatches = credit.isCrew
            }
            let searchValues = [credit.title.title] + credit.actingRoles + credit.crewJobs
            let searchMatches = trimmedQuery.isEmpty || searchValues.contains {
                $0.localizedCaseInsensitiveContains(trimmedQuery)
            }
            return mediaMatches && roleMatches && searchMatches
        }
    }

    static func sort(
        _ rows: [CargoPersonCreditRow],
        by column: CargoPersonCreditSortColumn,
        ascending: Bool
    ) -> [CargoPersonCreditRow] {
        rows.sorted { lhs, rhs in
            if let ordered = comparePrimary(lhs, rhs, by: column, ascending: ascending) {
                return ordered
            }
            if let yearOrder = compareOptionalDescending(validYear(lhs), validYear(rhs)) {
                return yearOrder
            }
            let titleOrder = lhs.credit.title.title.localizedStandardCompare(rhs.credit.title.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func comparePrimary(
        _ lhs: CargoPersonCreditRow,
        _ rhs: CargoPersonCreditRow,
        by column: CargoPersonCreditSortColumn,
        ascending: Bool
    ) -> Bool? {
        switch column {
        case .year:
            return compareOptional(validYear(lhs), validYear(rhs), ascending: ascending)
        case .title:
            let order = lhs.credit.title.title.localizedStandardCompare(rhs.credit.title.title)
            return order == .orderedSame ? nil : (order == .orderedAscending) == ascending
        case .type:
            let order = lhs.typeLabel.localizedStandardCompare(rhs.typeLabel)
            return order == .orderedSame ? nil : (order == .orderedAscending) == ascending
        case .role:
            let leftEmpty = lhs.roleText.isEmpty
            let rightEmpty = rhs.roleText.isEmpty
            if leftEmpty != rightEmpty { return !leftEmpty }
            if leftEmpty && rightEmpty { return nil }
            let order = lhs.roleText.localizedStandardCompare(rhs.roleText)
            return order == .orderedSame ? nil : (order == .orderedAscending) == ascending
        case .rating:
            return compareOptional(validRating(lhs), validRating(rhs), ascending: ascending)
        }
    }

    private static func validYear(_ row: CargoPersonCreditRow) -> Int? {
        guard let year = row.credit.title.year, year > 0 else { return nil }
        return year
    }

    private static func validRating(_ row: CargoPersonCreditRow) -> Double? {
        guard let rating = row.credit.title.tmdbRating, rating > 0 else { return nil }
        return rating
    }

    private static func compareOptional<Value: Comparable>(
        _ lhs: Value?,
        _ rhs: Value?,
        ascending: Bool
    ) -> Bool? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (nil, _):
            return false
        case (_, nil):
            return true
        case let (left?, right?):
            if left == right { return nil }
            return ascending ? (left < right) : (left > right)
        }
    }

    private static func compareOptionalDescending<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> Bool? {
        compareOptional(lhs, rhs, ascending: false)
    }
}
