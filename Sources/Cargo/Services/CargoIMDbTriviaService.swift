import CargoRemoteKit
import Foundation

/// Reads the trivia of a title from its IMDb trivia page.
///
/// The page loads in the shared hidden web view (`CargoIMDbPageReader`). The service reads the
/// rendered trivia text and the `__NEXT_DATA__` JSON and gives it to `CargoIMDbTriviaParser`.
/// The reader first clicks the page's "N more" buttons, so the text holds every item. The parser merges the
/// text with the JSON (votes, interest).
/// The answer is cached on disk per IMDb ID by `CargoIMDbPageService`: 7 days for a read with items,
/// 1 hour for a failure. A failure never throws: the answer has no items and a reason.
@MainActor
final class CargoIMDbTriviaService {
    static let shared = CargoIMDbTriviaService()

    private let service = CargoIMDbPageService(kind: CargoIMDbPageKind<CargoTitleTrivia>(
        name: "imdb-trivia",
        script: CargoIMDbTriviaService.readScript,
        itemSelector: ".ipc-html-content-inner-div",
        cacheVersion: 2,
        sourceURL: { CargoTitleTrivia.sourceURL(imdbID: $0) },
        parse: { page, imdbID, source in
            let result = CargoIMDbTriviaParser.parse(nextData: page.nextData, pageText: page.text)
            guard !result.items.isEmpty else {
                return .init(value: nil, reason: result.reason ?? "IMDb lists no trivia for this title.")
            }
            return .init(
                value: CargoTitleTrivia(imdbID: imdbID, items: result.items, fetchedAt: Date(), sourceURL: source),
                reason: ""
            )
        },
        failure: { imdbID, source, reason in
            CargoTitleTrivia(imdbID: imdbID, items: [], fetchedAt: Date(), sourceURL: source, reason: reason)
        }
    ))

    private init() {}

    /// The trivia of a title. `refresh` skips the cache.
    func trivia(imdbID: String, refresh: Bool = false) async -> CargoTitleTrivia {
        await service.answer(imdbID: imdbID, refresh: refresh)
    }

    /// Reads `__NEXT_DATA__` and the rendered trivia texts with their section headings.
    fileprivate static let readScript = """
    (() => {
      const data = document.getElementById('__NEXT_DATA__');
      const text = [];
      document.querySelectorAll('.ipc-html-content-inner-div').forEach((element) => {
        const section = element.closest('section');
        const heading = section ? section.querySelector('h3, .ipc-title__text') : null;
        const row = element.closest('[id^="tr"]');
        text.push({ id: row ? row.id : null, text: element.innerText || '', section: heading ? (heading.innerText || '') : null });
      });
      return JSON.stringify({ ready: document.readyState, nextData: data ? data.textContent : null, text });
    })()
    """
}
