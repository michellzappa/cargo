import Foundation

// Movie connections from IMDb, for the Connections section of a title page on Mac, iPhone and
// Apple TV. The resident reads the IMDb connections page with the same hidden web view as trivia
// and serves the result on `/v1/titles/connections`. The parser here is pure, so unit tests cover
// it without a web view.

/// One connected title. It keeps its IMDb ID, so a page can open the title.
public struct CargoConnectionItem: Codable, Equatable, Identifiable, Sendable {
    /// The IMDb title ID (`tt` and digits) of the connected title.
    public let imdbID: String
    /// The title as IMDb writes it. Plain text, no year.
    public let title: String
    public let year: Int?
    /// IMDb's remark on the connection, such as "the story continues". Nil without one.
    public let note: String?

    public var id: String { imdbID }

    public init(imdbID: String, title: String, year: Int? = nil, note: String? = nil) {
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.note = note
    }

    /// "Star Wars (1977)", or the title alone without a year.
    public var line: String { year.map { "\(title) (\($0))" } ?? title }
}

/// The connections of one category, such as "Follows".
public struct CargoConnectionGroup: Codable, Equatable, Identifiable, Sendable {
    /// The category ID, such as `followed_by`.
    public let id: String
    /// The label a page shows, such as "Followed by".
    public let name: String
    public let items: [CargoConnectionItem]

    public init(id: String, name: String, items: [CargoConnectionItem]) {
        self.id = id
        self.name = name
        self.items = items
    }
}

/// The connections of one title. A failed read has no groups and a reason.
public struct CargoTitleConnections: Codable, Equatable, Sendable, CargoIMDbPageAnswer {
    public let imdbID: String
    public let groups: [CargoConnectionGroup]
    public let fetchedAt: Date
    /// The IMDb page the groups come from.
    public let sourceURL: String
    /// Why there are no groups, when the read failed. Nil for a good read.
    public let reason: String?

    public init(imdbID: String, groups: [CargoConnectionGroup], fetchedAt: Date, sourceURL: String, reason: String? = nil) {
        self.imdbID = imdbID
        self.groups = groups
        self.fetchedAt = fetchedAt
        self.sourceURL = sourceURL
        self.reason = reason
    }

    /// How many items of each group a title page shows before Show All.
    public static let previewCount = 3

    /// The IMDb connections page of a title.
    public static func sourceURL(imdbID: String) -> String {
        "https://www.imdb.com/title/\(imdbID)/movieconnections/"
    }

    /// How many connected titles all groups hold.
    public var itemCount: Int { groups.reduce(0) { $0 + $1.items.count } }

    /// True when a page has nothing to show: a failed read or a title without connections.
    public var isEmpty: Bool { itemCount == 0 }

    /// The groups a page shows: every group with its first `previewCount` items, or with all of them.
    public func shownGroups(showAll: Bool) -> [CargoConnectionGroup] {
        guard !showAll else { return groups }
        return groups.map { CargoConnectionGroup(id: $0.id, name: $0.name, items: Array($0.items.prefix(Self.previewCount))) }
    }

    /// True when Show All has more to show.
    public var hasMore: Bool { groups.contains { $0.items.count > Self.previewCount } }

    /// The Show All button title, with the count.
    public var showAllTitle: String { "Show All \(itemCount)" }
}

/// The body of `/v1/titles/connections`.
public struct CargoTitleConnectionsRequest: Codable, Equatable, Sendable {
    public let imdbID: String
    /// True reads IMDb again and replaces the cached answer.
    public let refresh: Bool?

    public init(imdbID: String, refresh: Bool? = nil) {
        self.imdbID = imdbID
        self.refresh = refresh
    }

    /// The route of the connections request.
    public static let path = "/v1/titles/connections"

    /// The IMDb ID when it is valid (`tt` and digits), else nil.
    public var validIMDbID: String? { CargoIMDbTitleID.valid(imdbID) }
}

/// One link that the web view read from the rendered connections page, used when `__NEXT_DATA__`
/// has no connections.
public struct CargoConnectionPageLink: Codable, Equatable, Sendable {
    /// The link target, such as `/title/tt0076759/`.
    public let href: String
    /// The link text, the title.
    public let text: String
    /// The heading of the page section the link sits in, such as "Followed by".
    public let section: String?
    /// The text of the list item around the link. It holds the year.
    public let context: String?

    public init(href: String, text: String, section: String? = nil, context: String? = nil) {
        self.href = href
        self.text = text
        self.section = section
        self.context = context
    }
}

/// A connection category: its ID, its label and its place in the list.
public struct CargoConnectionCategory: Equatable, Sendable {
    public let id: String
    public let name: String
    /// The place in a title page. Known categories come in IMDb's order, then the others.
    public let order: Int
    /// True for a category that IMDb documents. Only known categories count on a rendered page.
    public let isKnown: Bool

    private static let known: [(id: String, name: String)] = [
        ("follows", "Follows"), ("followed_by", "Followed by"),
        ("remake_of", "Remake of"), ("remade_as", "Remade as"),
        ("references", "References"), ("referenced_in", "Referenced in"),
        ("features", "Features"), ("featured_in", "Featured in"),
        ("spoofs", "Spoofs"), ("spoofed_in", "Spoofed in"),
        ("edited_from", "Edited from"), ("edited_into", "Edited into"),
        ("spin_off", "Spin-off"), ("spin_off_from", "Spin-off from"),
        ("version_of", "Version of"), ("alternate_language_version_of", "Alternate language version of")
    ]

    /// The category of a raw name or ID: "Followed by", `followed_by`, `followedBy` and `followed-by` are one category.
    /// Nil for a blank name.
    public init?(raw: String) {
        let key = Self.key(raw)
        guard !key.isEmpty else { return nil }
        if let index = Self.known.firstIndex(where: { $0.id == key }) {
            self.init(id: key, name: Self.known[index].name, order: index, isKnown: true)
        } else {
            self.init(id: key, name: Self.label(raw), order: Self.known.count, isKnown: false)
        }
    }

    private init(id: String, name: String, order: Int, isKnown: Bool) {
        self.id = id
        self.name = name
        self.order = order
        self.isKnown = isKnown
    }

    /// Lowercase words joined by underscores. A capital after a small letter starts a new word.
    static func key(_ raw: String) -> String {
        var spaced = ""
        var previous: Character?
        for character in raw {
            if character.isUppercase, let previous, previous.isLowercase { spaced.append(" ") }
            spaced.append(character)
            previous = character
        }
        var words: [String] = []
        var current = ""
        for character in spaced.lowercased() {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: "_")
    }

    private static func label(_ raw: String) -> String {
        let spaced = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }
}

/// Reads connections from what the IMDb connections page holds. Pure: no network, no web view.
///
/// The parser walks the whole `__NEXT_DATA__` JSON. It knows these shapes:
///
/// - The page data: `props.pageProps.contentData.categories[]`, each with `id`, `name` and
///   `section.items[]`. An item names its title by an `id` of `tt` and digits, or by a link
///   (`/title/tt...`) in its `html`, `htmlContent`, `rowTitle` or `listContent`.
/// - The GraphQL shape: `movieConnections.edges[].node` with `associatedTitle { id titleText { text }
///   releaseYear { year } }`, `category { id text }` and `description { plainText }`.
///
/// A shape it does not know gives no groups, and the resident then uses the links of the page.
public enum CargoIMDbConnectionsParser {
    public struct Result: Equatable, Sendable {
        public let groups: [CargoConnectionGroup]
        /// Why there are no groups. Nil when there are groups.
        public let reason: String?
    }

    /// The groups from `__NEXT_DATA__`, else from the page links. `imdbID` is the title itself: it never
    /// appears as its own connection.
    public static func parse(nextData: String?, links: [CargoConnectionPageLink], imdbID: String? = nil) -> Result {
        let fromData = nextData.map { groups(nextData: $0, excluding: imdbID) } ?? []
        let fromLinks = groups(links: links, excluding: imdbID)
        // IMDb puts only the first items of each category in the page data. The reader clicks the
        // see-more buttons, so the links can hold more: then they win, with the data's notes.
        if !fromData.isEmpty {
            let count: ([CargoConnectionGroup]) -> Int = { $0.reduce(0) { $0 + $1.items.count } }
            let groups = count(fromLinks) > count(fromData) ? merged(links: fromLinks, data: fromData) : fromData
            return Result(groups: groups, reason: nil)
        }
        if !fromLinks.isEmpty { return Result(groups: fromLinks, reason: nil) }
        let reason: String
        if nextData == nil {
            reason = "The IMDb page had no page data and no connection links."
        } else if nextData.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) == nil {
            reason = "The IMDb page data is not valid JSON, and the page had no connection links."
        } else {
            reason = "The IMDb page lists no connections, or its shape changed."
        }
        return Result(groups: [], reason: reason)
    }

    /// The groups in the `__NEXT_DATA__` JSON text. Empty when the JSON is not valid or holds no connections.
    public static func groups(nextData: String, excluding imdbID: String? = nil) -> [CargoConnectionGroup] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(nextData.utf8)) else { return [] }
        var collector = Collector(excluding: imdbID)
        walk(root, category: nil, collector: &collector, depth: 0)
        return collector.groups()
    }

    /// The link groups, where the data holds the same title in the same group: the data item (note, year).
    /// Data items the links lack follow at the end of their group.
    static func merged(links: [CargoConnectionGroup], data: [CargoConnectionGroup]) -> [CargoConnectionGroup] {
        var result = links.map { group -> CargoConnectionGroup in
            let known = data.first { $0.id == group.id }?.items ?? []
            let items = group.items.map { item in known.first { $0.imdbID == item.imdbID } ?? item }
            let extra = known.filter { candidate in !group.items.contains { $0.imdbID == candidate.imdbID } }
            return CargoConnectionGroup(id: group.id, name: group.name, items: items + extra)
        }
        result += data.filter { group in !links.contains { $0.id == group.id } }
        return result
    }

    /// The groups from the rendered page links. Only links under a known category heading count.
    public static func groups(links: [CargoConnectionPageLink], excluding imdbID: String? = nil) -> [CargoConnectionGroup] {
        var collector = Collector(excluding: imdbID)
        for link in links {
            guard let category = link.section.flatMap({ CargoConnectionCategory(raw: plainText($0)) }), category.isKnown,
                  let id = titleID(inLink: link.href) else { continue }
            let title = plainText(link.text)
            guard !title.isEmpty else { continue }
            let year = link.context.flatMap(yearInParentheses)
            collector.add(category: category, item: CargoConnectionItem(imdbID: id, title: title, year: year))
        }
        return collector.groups()
    }

    // MARK: Collector

    /// The items by category. A title appears once in a category.
    private struct Collector {
        let excluded: String?
        var buckets: [String: (category: CargoConnectionCategory, items: [CargoConnectionItem])] = [:]
        var firstSeen: [String] = []

        init(excluding imdbID: String?) { excluded = imdbID.flatMap(CargoIMDbTitleID.valid) }

        mutating func add(category: CargoConnectionCategory, item: CargoConnectionItem) {
            guard item.imdbID != excluded else { return }
            if buckets[category.id] == nil {
                buckets[category.id] = (category, [])
                firstSeen.append(category.id)
            }
            guard buckets[category.id]?.items.contains(where: { $0.imdbID == item.imdbID }) == false else { return }
            buckets[category.id]?.items.append(item)
        }

        /// Known categories in IMDb's order, then the others in page order.
        func groups() -> [CargoConnectionGroup] {
            let ordered = firstSeen.enumerated().sorted { left, right in
                let a = buckets[left.element]?.category.order ?? Int.max
                let b = buckets[right.element]?.category.order ?? Int.max
                return a == b ? left.offset < right.offset : a < b
            }
            return ordered.compactMap { entry in
                guard let bucket = buckets[entry.element], !bucket.items.isEmpty else { return nil }
                return CargoConnectionGroup(id: bucket.category.id, name: bucket.category.name, items: bucket.items)
            }
        }
    }

    // MARK: Walk

    private static let maxDepth = 40

    private static func walk(_ value: Any, category: CargoConnectionCategory?, collector: inout Collector, depth: Int) {
        guard depth < maxDepth else { return }
        if let array = value as? [Any] {
            for element in array { walk(element, category: category, collector: &collector, depth: depth + 1) }
            return
        }
        guard let object = value as? [String: Any] else { return }
        // The GraphQL node: the connected title sits under `associatedTitle`.
        if let linked = object["associatedTitle"] as? [String: Any] {
            let own = ownCategory(of: object) ?? category
            if let own, let item = item(from: linked, note: noteText(of: object)) {
                collector.add(category: own, item: item)
            }
            return
        }
        // A category object: `{ id, name, section: { items } }`. Its name passes down to its items.
        var inner = category
        if object["section"] is [String: Any] {
            inner = ownCategory(of: object) ?? category
        } else if let category, object["items"] == nil, let item = item(from: object, note: noteText(of: object)) {
            collector.add(category: category, item: item)
            return
        }
        // Sorted keys keep the order stable: a dictionary has no order of its own.
        for key in object.keys.sorted() {
            walk(object[key]!, category: inner, collector: &collector, depth: depth + 1)
        }
    }

    /// The category an object names: `name`, `text` or `id`, or a `category` object or string.
    private static func ownCategory(of object: [String: Any]) -> CargoConnectionCategory? {
        if let own = object["category"] as? [String: Any] {
            for key in ["text", "name", "id"] {
                if let raw = own[key] as? String, let category = CargoConnectionCategory(raw: raw) { return category }
            }
            return nil
        }
        if let own = object["category"] as? String { return CargoConnectionCategory(raw: own) }
        if object["section"] is [String: Any] {
            for key in ["name", "id"] {
                if let raw = object[key] as? String, let category = CargoConnectionCategory(raw: raw) { return category }
            }
        }
        return nil
    }

    private static func item(from object: [String: Any], note: String?) -> CargoConnectionItem? {
        guard let id = titleID(in: object, depth: 0) else { return nil }
        var title: String?
        for key in ["titleText", "originalTitleText", "rowTitle", "title", "name", "text", "htmlContent", "html", "listContent"] {
            if let text = plain(object[key]), !text.isEmpty {
                title = text
                break
            }
        }
        guard var title else { return nil }
        var year = number(object["year"]) ?? number((object["releaseYear"] as? [String: Any])?["year"])
        var rest = note
        // "Star Wars (1977) remark" holds the title, the year and a remark in one text.
        if let split = splitYear(title) {
            title = split.title
            year = year ?? split.year
            if rest == nil, !split.rest.isEmpty { rest = split.rest }
        }
        guard !title.isEmpty else { return nil }
        return CargoConnectionItem(imdbID: id, title: title, year: year, note: rest)
    }

    private static func noteText(of object: [String: Any]) -> String? {
        for key in ["description", "note", "comment", "annotation"] {
            if let text = plain(object[key]), !text.isEmpty { return text }
        }
        return nil
    }

    /// The IMDb ID an object names: an `id`, `titleId` or `tconst`, else a title link in its text.
    private static func titleID(in object: [String: Any], depth: Int) -> String? {
        for key in ["id", "titleId", "tconst"] {
            if let raw = object[key] as? String, let id = CargoIMDbTitleID.valid(raw) { return id }
        }
        guard depth < 3 else { return nil }
        for key in object.keys.sorted() {
            if let text = object[key] as? String, let id = titleID(inLink: text) { return id }
            if let child = object[key] as? [String: Any], let id = titleID(in: child, depth: depth + 1) { return id }
            if let array = object[key] as? [Any] {
                for element in array {
                    if let text = element as? String, let id = titleID(inLink: text) { return id }
                    if let child = element as? [String: Any], let id = titleID(in: child, depth: depth + 1) { return id }
                }
            }
        }
        return nil
    }

    // MARK: Text

    private static let linkPattern = try! NSRegularExpression(pattern: "/title/(tt[0-9]{1,30})")
    private static let yearPattern = try! NSRegularExpression(pattern: "^(.*?)\\s*\\(([0-9]{4})\\)\\s*(.*)$", options: [.dotMatchesLineSeparators])
    private static let yearAnywhere = try! NSRegularExpression(pattern: "\\(([0-9]{4})\\)")

    private static func captures(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// The IMDb ID in a link such as `/title/tt0076759/?ref_=tt_cn`, or in text that holds a link.
    static func titleID(inLink text: String) -> String? {
        captures(linkPattern, in: text)?.first
    }

    private static func yearInParentheses(_ text: String) -> Int? {
        captures(yearAnywhere, in: text)?.first.flatMap(Int.init)
    }

    /// "Star Wars (1977) The story goes on." gives the title, the year and the rest. Nil without a year.
    private static func splitYear(_ text: String) -> (title: String, year: Int, rest: String)? {
        guard let parts = captures(yearPattern, in: text), parts.count == 3, let year = Int(parts[1]),
              !parts[0].isEmpty else { return nil }
        return (parts[0], year, parts[2])
    }

    private static func number(_ value: Any?) -> Int? {
        if let int = value as? Int, (1800...2200).contains(int) { return int }
        if let double = value as? Double, (1800...2200).contains(double) { return Int(double) }
        return nil
    }

    /// Plain text of a string, or of the text fields of an object or a list.
    private static func plain(_ value: Any?) -> String? {
        if let text = value as? String { return plainText(text) }
        if let object = value as? [String: Any] {
            for key in ["text", "plainText", "plaidHtml", "html", "value"] {
                if let text = plain(object[key]), !text.isEmpty { return text }
            }
            return nil
        }
        if let array = value as? [Any] {
            let parts = array.compactMap(plain).filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        return nil
    }

    /// Plain text from IMDb's small HTML: tags removed, entities decoded, white space collapsed.
    static func plainText(_ html: String) -> String {
        CargoIMDbTriviaParser.plainText(fromHTML: html)
    }
}

extension CargoIMDbLiteTitle {
    /// The Discover hit of this title, for a page that opens the title. Nil for a title that is not a movie or a show.
    public var searchHit: CargoIMDbLiteSearchHit? {
        guard tmdbID > 0, let type = CargoIMDbLiteMediaType(rawValue: mediaType), type == .movie || type == .tv else { return nil }
        return CargoIMDbLiteSearchHit(
            tmdbID: tmdbID, imdbID: imdbID, mediaType: type, title: title, year: year, overview: overview,
            posterURL: posterURL, tmdbRating: tmdbRating, libraryItemID: nil, isWatchlisted: false
        )
    }
}
