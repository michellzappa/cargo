import CargoRemoteKit
import Foundation

/// Reads the trivia of a title from its IMDb trivia page.
///
/// The page loads in the shared hidden web view (`CargoIMDbPageReader`). The service reads the
/// rendered trivia text and the `__NEXT_DATA__` JSON and gives it to `CargoIMDbTriviaParser`.
/// The reader first clicks the page's "N more" and Spoilers buttons, so the text holds every item. The
/// parser merges the text with the JSON: spoiler flag, category and votes.
/// The answer is cached on disk per IMDb ID by `CargoIMDbPageService`: 7 days for a read with items,
/// 1 hour for a failure. A failure never throws: the answer has no items and a reason.
@MainActor
final class CargoIMDbTriviaService {
    static let shared = CargoIMDbTriviaService()

    private let service = CargoIMDbPageService(kind: CargoIMDbPageKind<CargoTitleTrivia>(
        name: "imdb-trivia",
        script: CargoIMDbTriviaService.readScript,
        itemSelector: ".ipc-html-content-inner-div",
        cacheVersion: 3,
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

    func needsPreload(imdbID: String) -> Bool { service.needsPreload(imdbID: imdbID) }

    /// The trivia of a title. `refresh` skips the cache.
    func trivia(imdbID: String, refresh: Bool = false) async -> CargoTitleTrivia {
        await service.answer(imdbID: imdbID, refresh: refresh)
    }

    /// Reads `__NEXT_DATA__` and the rendered trivia texts, each with what the page says about it.
    ///
    /// The IMDb trivia page (checked against its scripts, December 2026) renders each category as a
    /// `section` with its title first. The items sit in a `div[data-testid="sub-section-<category id>"]`.
    /// The spoilers of a category sit behind a Spoilers button in the same `section`, in
    /// `div[data-testid="sub-section-<category id>--spoilers"]`; the reader clicks that button with the
    /// see-more buttons. An item is a `[data-testid="item-id"]` card after an empty `div` whose `id` is
    /// the IMDb trivia ID. The votes are the up and down counts of the card's `.ipc-voting`.
    /// `spoiler` is null when the item sits in no sub-section: the parser then treats it as a spoiler.
    fileprivate static let readScript = """
    (() => {
      const data = document.getElementById('__NEXT_DATA__');
      const text = [];
      const count = (root, selector) => {
        const node = root ? root.querySelector(selector) : null;
        return node ? (node.textContent || '').trim() : null;
      };
      document.querySelectorAll('.ipc-html-content-inner-div').forEach((element) => {
        const sub = element.closest('[data-testid^="sub-section"]');
        const testID = sub ? (sub.getAttribute('data-testid') || '') : '';
        const marked = element.closest('[data-testid="spoiler-item-id"], [data-testid="spoiler-category-id"]');
        const spoiler = marked ? true : (sub ? testID.endsWith('--spoilers') : null);
        const categoryID = testID.replace(/^sub-section-?/, '').replace(/--spoilers$/, '');
        const section = element.closest('section');
        const heading = section ? section.querySelector('h3, .ipc-title__text') : null;
        const headingText = heading ? (heading.innerText || heading.textContent || '').trim() : '';
        const card = element.closest('[data-testid="item-id"]');
        let id = null;
        const anchor = card ? card.previousElementSibling : null;
        if (anchor && /^tr[0-9]+$/.test(anchor.id || '')) {
          id = anchor.id;
        } else {
          const row = element.closest('[id^="tr"]');
          id = row ? row.id : null;
        }
        text.push({
          id, text: element.innerText || '', section: headingText || categoryID || null, spoiler,
          up: count(card, '.ipc-voting__label__count--up'), down: count(card, '.ipc-voting__label__count--down')
        });
      });
      return JSON.stringify({ ready: document.readyState, nextData: data ? data.textContent : null, text });
    })()
    """
}
