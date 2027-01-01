import CargoRemoteKit
import Foundation

/// Reads the movie connections of a title from its IMDb connections page (follows, followed by,
/// references, spoofs, and so on), with the same reader and cache as trivia.
///
/// The service reads the `__NEXT_DATA__` JSON (else the links of the rendered page) and gives it to
/// `CargoIMDbConnectionsParser`. The cache folder is `~/Library/Caches/Cargo/imdb-connections`: 7 days
/// for a read with connections, 1 hour for a failure or an empty page.
@MainActor
final class CargoIMDbConnectionsService {
    static let shared = CargoIMDbConnectionsService()

    private let service = CargoIMDbPageService(kind: CargoIMDbPageKind<CargoTitleConnections>(
        name: "imdb-connections",
        script: CargoIMDbConnectionsService.readScript,
        itemSelector: "a[href*=\"/title/tt\"]",
        cacheVersion: 2,
        sourceURL: { CargoTitleConnections.sourceURL(imdbID: $0) },
        parse: { page, imdbID, source in
            let result = CargoIMDbConnectionsParser.parse(nextData: page.nextData, links: page.links, imdbID: imdbID)
            guard !result.groups.isEmpty else {
                return .init(value: nil, reason: result.reason ?? "IMDb lists no connections for this title.")
            }
            return .init(
                value: CargoTitleConnections(imdbID: imdbID, groups: result.groups, fetchedAt: Date(), sourceURL: source),
                reason: ""
            )
        },
        failure: { imdbID, source, reason in
            CargoTitleConnections(imdbID: imdbID, groups: [], fetchedAt: Date(), sourceURL: source, reason: reason)
        }
    ))

    private init() {}

    func needsPreload(imdbID: String) -> Bool { service.needsPreload(imdbID: imdbID) }

    /// The connections of a title. `refresh` skips the cache.
    func connections(imdbID: String, refresh: Bool = false) async -> CargoTitleConnections {
        await service.answer(imdbID: imdbID, refresh: refresh)
    }

    /// Reads `__NEXT_DATA__` and the title links of the rendered page with their section headings.
    fileprivate static let readScript = """
    (() => {
      const data = document.getElementById('__NEXT_DATA__');
      const links = [];
      document.querySelectorAll('a[href*="/title/tt"]').forEach((anchor) => {
        const section = anchor.closest('section');
        const heading = section ? section.querySelector('h3, h4, .ipc-title__text') : null;
        const item = anchor.closest('li') || anchor.parentElement;
        links.push({
          href: anchor.getAttribute('href') || '',
          text: anchor.innerText || '',
          section: heading ? (heading.innerText || '') : null,
          context: item ? (item.innerText || '') : null
        });
      });
      return JSON.stringify({ ready: document.readyState, nextData: data ? data.textContent : null, links });
    })()
    """
}
