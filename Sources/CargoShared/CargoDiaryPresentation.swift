import CargoRemoteKit
import Foundation

/// One line of the Year in Review: a title, the value and an optional second line.
struct CargoReviewLine: Equatable, Sendable {
    let title: String
    let value: String
    let detail: String?
}

/// Words and lines for the viewing diary on Mac and iPhone (#405). The rules stay in `CargoViewingDiary`
/// (CargoRemoteKit). This file only formats what the rules return, so both platforms say the same thing.
enum CargoDiaryPresentation {
    /// The years that hold a watch, newest first. The current year is always there.
    static func years(in catalog: CargoPersonalCatalog, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        var years = Set(catalog.viewingHistory.map { CargoViewingDiary.year(of: $0.watchedAt, calendar: calendar) })
        years.insert(CargoViewingDiary.year(of: now, calendar: calendar))
        return years.sorted(by: >)
    }

    /// The second line of a diary row: the episode, the watch date and the Rewatch mark.
    static func detailLines(_ entry: CargoDiaryEntry) -> [String] {
        var lines: [String] = []
        if let season = entry.season, let episode = entry.episode {
            let code = CargoEpisodeCode.text(season: season, episode: episode)
            lines.append([code, entry.episodeName].compactMap { $0 }.joined(separator: " · "))
        }
        var when = entry.watchedAt.formatted(date: .abbreviated, time: .omitted)
        if entry.rewatch { when += " · Rewatch" }
        lines.append(when)
        return lines
    }

    static func monthName(_ month: Int, calendar: Calendar = .current) -> String {
        let names = calendar.monthSymbols
        return names.indices.contains(month - 1) ? names[month - 1] : String(month)
    }

    /// The headline stats. The second line of hours says how many watches have no runtime.
    static func lines(_ review: CargoYearInReview) -> [CargoReviewLine] {
        var result = [
            CargoReviewLine(
                title: "Watches", value: "\(review.watches)",
                detail: "\(review.titles) title\(review.titles == 1 ? "" : "s"), \(review.rewatches) rewatch\(review.rewatches == 1 ? "" : "es")"
            ),
            CargoReviewLine(title: "Movies and episodes", value: "\(review.movies) movies, \(review.episodes) episodes", detail: nil)
        ]
        if let hours = review.hoursWatched {
            result.append(CargoReviewLine(
                title: "Hours watched", value: "\(hours) hours",
                detail: review.watchesWithoutRuntime > 0
                    ? "\(review.watchesWithoutRuntime) watch\(review.watchesWithoutRuntime == 1 ? " has" : "es have") no runtime and \(review.watchesWithoutRuntime == 1 ? "is" : "are") not counted."
                    : nil
            ))
        } else if review.watches > 0 {
            result.append(CargoReviewLine(
                title: "Hours watched", value: "Unknown",
                detail: "No watched title has a known runtime. Runtimes come from titles on the SSD."
            ))
        }
        if let split = review.documentaryVsOther {
            result.append(CargoReviewLine(
                title: "Documentary and other", value: "\(split.documentary) documentary, \(split.other) other",
                detail: split.unknown > 0 ? "\(split.unknown) watch\(split.unknown == 1 ? " has" : "es have") no genre data." : nil
            ))
        }
        return result
    }

    static func topTitleLine(_ title: CargoReviewTitle) -> String {
        let name = title.year.map { "\(title.title) (\($0))" } ?? title.title
        return "\(name): \(title.watches) watch\(title.watches == 1 ? "" : "es")"
    }

    static func exportLabel(_ format: CargoDiaryExportFormat) -> String {
        switch format {
        case .letterboxd: "Letterboxd CSV"
        case .json: "JSON"
        }
    }

    /// One line after a save: the rows written and the watches the format leaves out.
    static func exportSummary(_ file: CargoDiaryExport) -> String {
        var text = "Saved \(file.count) watch\(file.count == 1 ? "" : "es")."
        if file.skipped > 0 {
            text += " \(file.skipped) left out: Letterboxd takes movies only."
        }
        return text
    }
}
