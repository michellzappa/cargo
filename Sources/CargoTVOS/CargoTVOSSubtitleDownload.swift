import CargoRemoteKit
import UIKit

/// The Download item of the Apple TV Subtitles menu (cargo#481). AVKit's player
/// menus take no submenu, so the results show in system sheets over the player.
/// The system draws the focused row, so it stays readable.
@MainActor
struct CargoTVOSSubtitleDownload {
    let service: CargoSubtitleSearchService
    /// The line over the video while Cargo works. Nil removes it.
    let progress: (String?) -> Void

    private static let resultLimit = 10

    /// Nil: the person closed the sheets with no pick.
    func run(from presenter: UIViewController) async -> CargoSubtitleGetResult? {
        var language: String?
        var languages: [CargoSubtitleLanguage] = []
        while !Task.isCancelled {
            progress(CargoSubtitleSearch.searching)
            var results: [CargoSubtitleCandidate] = []
            var shownLanguage = language
            var message: String?
            do {
                let answer = try await service.search(language)
                results = Array(answer.results.prefix(Self.resultLimit))
                shownLanguage = answer.language
                if !answer.languages.isEmpty { languages = answer.languages }
                if results.isEmpty { message = answer.reason ?? CargoSubtitleSearch.noBestResult }
            } catch {
                message = CargoSubtitleSearchService.message(for: error)
            }
            progress(nil)
            guard !Task.isCancelled else { return nil }

            var options = results.map(CargoSubtitleSearch.resultLabel)
            if !languages.isEmpty { options.append(CargoSubtitleSearch.otherLanguage) }
            let name = languages.first { $0.code == shownLanguage }?.name
            guard let pick = await choose(
                CargoSubtitleSearch.downloadDialogTitle(languageName: name),
                message: message, options: options, from: presenter
            ) else { return nil }

            if results.indices.contains(pick) {
                progress(CargoSubtitleSearch.saving)
                do {
                    let saved = try await service.get(results[pick].fileID, shownLanguage ?? results[pick].language)
                    progress(nil)
                    return saved
                } catch {
                    progress(nil)
                    _ = await choose(
                        CargoSubtitleSearch.sheetTitle, message: CargoSubtitleSearchService.message(for: error),
                        options: [], from: presenter
                    )
                }
            } else if let index = await choose(
                CargoSubtitleSearch.languageTitle, message: nil, options: languages.map(\.name), from: presenter
            ) {
                language = languages[index].code
            }
        }
        return nil
    }

    /// One system sheet. Nil: Cancel or Back.
    private func choose(
        _ title: String, message: String?, options: [String], from presenter: UIViewController
    ) async -> Int? {
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        guard top.viewIfLoaded?.window != nil else { return nil }
        return await withCheckedContinuation { continuation in
            let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
            for (index, option) in options.enumerated() {
                sheet.addAction(UIAlertAction(title: option, style: .default) { _ in
                    continuation.resume(returning: index)
                })
            }
            sheet.addAction(UIAlertAction(title: CargoSubtitleSearch.cancel, style: .cancel) { _ in
                continuation.resume(returning: nil)
            })
            top.present(sheet, animated: true)
        }
    }
}
