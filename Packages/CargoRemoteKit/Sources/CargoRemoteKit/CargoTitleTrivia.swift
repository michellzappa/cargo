import Foundation

// Title trivia from IMDb, for the Trivia section of a title page on Mac, iPhone and Apple TV.
// The resident reads the IMDb trivia page in a hidden web view and serves the result on
// `/v1/titles/trivia`. The parser here is pure, so unit tests cover it without a web view.

/// One trivia item.
public struct CargoTriviaItem: Codable, Equatable, Identifiable, Sendable {
    /// The IMDb trivia ID (`tr` and digits), or a stable index key for an item read from the page text.
    public let id: String
    /// Plain text. No HTML.
    public let text: String
    /// True when IMDb marks the item as a spoiler. Every surface hides the text until the person asks.
    public let isSpoiler: Bool
    /// The IMDb category, such as "Cameo" or "Director trademark". Nil for uncategorized items.
    public let category: String?
    /// How many people found the item interesting, when IMDb gives it.
    public let interested: Int?
    /// How many people voted on the item, when IMDb gives it.
    public let votes: Int?

    public init(
        id: String, text: String, isSpoiler: Bool = false, category: String? = nil,
        interested: Int? = nil, votes: Int? = nil
    ) {
        self.id = id
        self.text = text
        self.isSpoiler = isSpoiler
        self.category = category
        self.interested = interested
        self.votes = votes
    }

    /// "312 of 340 found this interesting", or nil without votes.
    public var interestLine: String? {
        guard let interested, let votes, votes > 0 else { return nil }
        return "\(interested) of \(votes) found this interesting"
    }
}

/// The trivia of one title. A failed read has no items and a reason.
public struct CargoTitleTrivia: Codable, Equatable, Sendable {
    public let imdbID: String
    public let items: [CargoTriviaItem]
    public let fetchedAt: Date
    /// The IMDb page the items come from.
    public let sourceURL: String
    /// Why there are no items, when the read failed. Nil for a good read.
    public let reason: String?

    public init(imdbID: String, items: [CargoTriviaItem], fetchedAt: Date, sourceURL: String, reason: String? = nil) {
        self.imdbID = imdbID
        self.items = items
        self.fetchedAt = fetchedAt
        self.sourceURL = sourceURL
        self.reason = reason
    }

    /// The IMDb trivia page of a title.
    public static func sourceURL(imdbID: String) -> String {
        "https://www.imdb.com/title/\(imdbID)/trivia/"
    }

    /// The sections of the Trivia page (cargo#485): one per IMDb category, in IMDb order, then one
    /// Spoilers section. An item without a category goes in a section named Trivia.
    public var sections: [CargoTriviaSection] {
        var order: [String] = []
        var grouped: [String: [CargoTriviaItem]] = [:]
        for item in items where !item.isSpoiler {
            let name = item.category.flatMap { $0.isEmpty ? nil : $0 } ?? CargoTriviaSection.uncategorized
            if grouped[name] == nil { order.append(name) }
            grouped[name, default: []].append(item)
        }
        var result = order.map { CargoTriviaSection(name: $0, items: grouped[$0] ?? [], isSpoilers: false) }
        let spoilers = items.filter(\.isSpoiler)
        if !spoilers.isEmpty {
            result.append(CargoTriviaSection(name: CargoTriviaSection.spoilers, items: spoilers, isSpoilers: true))
        }
        return result
    }
}

/// One section of the Trivia page: an IMDb category, or the spoilers of every category.
public struct CargoTriviaSection: Equatable, Identifiable, Sendable {
    /// The name of a section of items without a category.
    public static let uncategorized = "Trivia"
    /// The name of the section that holds every spoiler.
    public static let spoilers = "Spoilers"

    public let name: String
    public let items: [CargoTriviaItem]
    /// True for the Spoilers section: its items stay hidden until the person shows them.
    public let isSpoilers: Bool

    public var id: String { isSpoilers ? "spoilers" : "category-\(name)" }

    public init(name: String, items: [CargoTriviaItem], isSpoilers: Bool) {
        self.name = name
        self.items = items
        self.isSpoilers = isSpoilers
    }
}

/// Which spoilers of a Trivia page the person can read: one at a time, or every one.
public struct CargoSpoilerReveal: Equatable, Sendable {
    public private(set) var showsAll = false
    private var shown: Set<String> = []

    public init() {}

    public func isHidden(_ item: CargoTriviaItem) -> Bool {
        item.isSpoiler && !showsAll && !shown.contains(item.id)
    }

    public mutating func show(_ item: CargoTriviaItem) {
        shown.insert(item.id)
    }

    /// Show All Spoilers, or Hide Spoilers, which also hides the ones shown one by one.
    public mutating func toggleAll() {
        showsAll.toggle()
        if !showsAll { shown = [] }
    }

    public var toggleTitle: String { showsAll ? CargoTitleSubpage.hideSpoilers : CargoTitleSubpage.showAllSpoilers }
    public var toggleSymbol: String { showsAll ? "eye.slash" : "eye" }
}

/// The body of `/v1/titles/trivia`.
public struct CargoTitleTriviaRequest: Codable, Equatable, Sendable {
    public let imdbID: String
    /// True reads IMDb again and replaces the cached answer.
    public let refresh: Bool?

    public init(imdbID: String, refresh: Bool? = nil) {
        self.imdbID = imdbID
        self.refresh = refresh
    }

    /// The route of the trivia request.
    public static let path = "/v1/titles/trivia"

    /// The IMDb ID when it is valid (`tt` and digits), else nil.
    public var validIMDbID: String? {
        CargoIMDbTitleID.valid(imdbID)
    }
}

/// An IMDb title ID, checked once for every IMDb page read (trivia, connections).
public enum CargoIMDbTitleID {
    /// The ID lowercased when it is valid (`tt` and digits), else nil.
    public static func valid(_ raw: String) -> String? {
        CargoIMDbLiteKey.normalized(raw).flatMap { $0.hasPrefix("tt") ? $0 : nil }
    }
}

/// The answer of one IMDb page read: trivia and connections share it. A failed read has a reason.
/// The resident caches an answer on disk per IMDb ID, for `CargoIMDbPageCache` lifetimes.
public protocol CargoIMDbPageAnswer: Codable, Equatable, Sendable {
    var imdbID: String { get }
    var fetchedAt: Date { get }
    /// Why the read has no result. Nil for a good read.
    var reason: String? { get }
}

/// How long the resident keeps an IMDb page answer.
public enum CargoIMDbPageCache {
    /// A read with items.
    public static let hitLifetime: TimeInterval = 7 * 24 * 3600
    /// A failed or empty read.
    public static let failureLifetime: TimeInterval = 3600
}

extension CargoTitleTrivia: CargoIMDbPageAnswer {}

/// One trivia text that the web view read from the rendered page. The page text holds every item after
/// the see-more clicks; `__NEXT_DATA__` holds only the first items of each category.
public struct CargoTriviaPageText: Codable, Equatable, Sendable {
    /// The IMDb trivia ID of the row (`tr` and digits), when the page gives it.
    public let id: String?
    public let text: String
    /// The title of the page section (the IMDb category) the text sits in, such as "Director Trademark",
    /// or the category ID when the section has no title.
    public let section: String?
    /// True when the text sits in the spoilers of its category, false when it sits in the plain items.
    /// Nil when the page does not say: the parser then treats the item as a spoiler (fail closed).
    public let spoiler: Bool?
    /// The up and down vote counts as the page shows them, such as "312" or "4.4K".
    public let up: String?
    public let down: String?

    public init(
        text: String, section: String? = nil, id: String? = nil, spoiler: Bool? = nil,
        up: String? = nil, down: String? = nil
    ) {
        self.id = id
        self.text = text
        self.section = section
        self.spoiler = spoiler
        self.up = up
        self.down = down
    }
}

/// Reads trivia items from what the IMDb trivia page holds. Pure: no network, no web view.
///
/// The parser walks the whole `__NEXT_DATA__` JSON and takes every object that looks like a trivia
/// item: an `id` that starts with `tr` and a text field. It knows these shapes:
///
/// - The page data: `props.pageProps.contentData.categories[]`, each with `id`, `name`,
///   `section.items[]` and `spoilerSection.items[]`. Every item under a `spoilerSection` is a spoiler.
///   An item has `id`, `htmlContent`, and `userVotingProps` (`upVotes`, `downVotes`) or
///   `interestScore` (`usersInterested`, `usersVoted`). A category named Spoilers also holds spoilers.
/// - The GraphQL shape: `trivia.edges[].node` with `id`, `text.plaidHtml` (or `text.plainText`),
///   `category { id text }`, `isSpoiler` and `interestScore { usersInterested usersVoted }`.
///
/// A shape it does not know gives no items, and the resident then uses the page text.
public enum CargoIMDbTriviaParser {
    public struct Result: Equatable, Sendable {
        public let items: [CargoTriviaItem]
        /// Why there are no items. Nil when there are items.
        public let reason: String?
    }

    /// The items of the page. IMDb puts only the first items of each category in `__NEXT_DATA__`; the
    /// reader clicks the see-more and Spoilers buttons, so the page text holds all of them. When the text
    /// holds more items than the data, the result is the text items in page order, and an item the data
    /// also holds (same ID, else same text) takes the data's ID and text. Either side marking it a spoiler
    /// makes it a spoiler; category and votes come from the data, else from the text.
    public static func parse(nextData: String?, pageText: [CargoTriviaPageText]) -> Result {
        let fromData = nextData.map(items(nextData:)) ?? []
        let fromText = items(pageText: pageText)
        if !fromData.isEmpty {
            return Result(items: fromText.count > fromData.count ? merged(text: fromText, data: fromData) : fromData, reason: nil)
        }
        if !fromText.isEmpty { return Result(items: fromText, reason: nil) }
        let reason: String
        if nextData == nil {
            reason = "The IMDb page had no page data and no trivia text."
        } else if nextData.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) == nil {
            reason = "The IMDb page data is not valid JSON, and the page had no trivia text."
        } else {
            reason = "The IMDb page lists no trivia, or its shape changed."
        }
        return Result(items: [], reason: reason)
    }

    /// The items in the `__NEXT_DATA__` JSON text. Empty when the JSON is not valid or holds no trivia.
    public static func items(nextData: String) -> [CargoTriviaItem] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(nextData.utf8)) else { return [] }
        var found: [CargoTriviaItem] = []
        var seen = Set<String>()
        walk(root, category: nil, spoiler: false, found: &found, seen: &seen, depth: 0)
        return found
    }

    /// The text items, with the data item in place of each one the data also holds. Data items the text
    /// lacks follow at the end. A match is a spoiler when either side says so (fail closed).
    static func merged(text: [CargoTriviaItem], data: [CargoTriviaItem]) -> [CargoTriviaItem] {
        var byID: [String: CargoTriviaItem] = [:]
        var byText: [String: CargoTriviaItem] = [:]
        for item in data {
            byID[item.id] = item
            byText[item.text] = item
        }
        var used = Set<String>()
        var result: [CargoTriviaItem] = []
        for item in text {
            let match = byID[item.id] ?? byText[item.text]
            if let match {
                guard used.insert(match.id).inserted else { continue }
                let spoiler = match.isSpoiler || item.isSpoiler
                let hasVotes = match.votes != nil
                result.append(CargoTriviaItem(
                    id: match.id, text: match.text, isSpoiler: spoiler,
                    category: spoiler ? nil : (match.category ?? item.category),
                    interested: hasVotes ? match.interested : item.interested,
                    votes: hasVotes ? match.votes : item.votes
                ))
            } else {
                result.append(item)
            }
        }
        return result + data.filter { !used.contains($0.id) }
    }

    /// Items from the page text. Blank texts and repeated texts are skipped. An item is a spoiler when the
    /// page puts it in the spoilers of its category, when its section is named Spoilers, or when the page
    /// does not say (fail closed). Votes come from the shown counts when both are exact numbers.
    public static func items(pageText: [CargoTriviaPageText]) -> [CargoTriviaItem] {
        var seen = Set<String>()
        var result: [CargoTriviaItem] = []
        for entry in pageText {
            let text = plainText(fromHTML: entry.text)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            let section = entry.section.map(plainText(fromHTML:)).flatMap { $0.isEmpty ? nil : $0 }
            let spoiler = (entry.spoiler ?? true) || section.map(isSpoilerName) == true
            let pageID = entry.id.flatMap { $0.hasPrefix("tr") && $0.count > 2 && $0.dropFirst(2).allSatisfy(\.isNumber) ? $0 : nil }
            let up = entry.up.flatMap(exactCount)
            let down = entry.down.flatMap(exactCount)
            let votes = up.flatMap { up in down.map { up + $0 } }
            result.append(CargoTriviaItem(
                id: pageID ?? "text-\(result.count + 1)", text: text, isSpoiler: spoiler,
                category: spoiler ? nil : section.flatMap(categoryLabel),
                interested: votes == nil ? nil : up, votes: votes
            ))
        }
        return result
    }

    /// A vote count as the page shows it, when it is exact: "312" gives 312. IMDb rounds counts of a
    /// thousand and more ("4.4K"), and a rounded count gives nil.
    static func exactCount(_ shown: String) -> Int? {
        let trimmed = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < 10, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(trimmed)
    }

    // MARK: Walk

    private static let maxDepth = 40

    /// `spoiler` is true below a `spoilerSection` key: IMDb keeps the spoilers of a category there.
    private static func walk(
        _ value: Any, category: String?, spoiler: Bool, found: inout [CargoTriviaItem], seen: inout Set<String>, depth: Int
    ) {
        guard depth < maxDepth else { return }
        if let array = value as? [Any] {
            for element in array {
                walk(element, category: category, spoiler: spoiler, found: &found, seen: &seen, depth: depth + 1)
            }
            return
        }
        guard let object = value as? [String: Any] else { return }
        if let item = item(from: object, category: category, inSpoilers: spoiler) {
            if seen.insert(item.id).inserted { found.append(item) }
            return
        }
        // A category object: `{ id, name, section: { items }, spoilerSection: { items } }`. Its name
        // passes down to its items.
        var inner = category
        if object["section"] is [String: Any] || object["spoilerSection"] is [String: Any] {
            if let name = object["name"] as? String, !name.isEmpty {
                inner = name
            } else if let id = object["id"] as? String, !id.isEmpty {
                inner = id
            }
        }
        // Sorted keys keep the order stable: a dictionary has no order of its own.
        // `section` sorts before `spoilerSection`, so the plain items of a category come first.
        for key in object.keys.sorted() {
            walk(
                object[key]!, category: inner, spoiler: spoiler || key == "spoilerSection",
                found: &found, seen: &seen, depth: depth + 1
            )
        }
    }

    private static func item(from object: [String: Any], category: String?, inSpoilers: Bool) -> CargoTriviaItem? {
        guard let id = object["id"] as? String, id.hasPrefix("tr"), id.count > 2,
              id.dropFirst(2).allSatisfy(\.isNumber),
              let raw = rawText(of: object) else { return nil }
        let text = plainText(fromHTML: raw)
        guard !text.isEmpty else { return nil }
        // GraphQL nodes carry their own category.
        var name = category
        if let own = object["category"] as? [String: Any] {
            name = (own["text"] as? String) ?? (own["name"] as? String) ?? (own["id"] as? String) ?? name
        } else if let own = object["category"] as? String {
            name = own
        }
        let spoiler = inSpoilers || (object["isSpoiler"] as? Bool) == true || (object["spoiler"] as? Bool) == true
            || name.map(isSpoilerName) == true
        let (interested, votes) = interest(in: object)
        return CargoTriviaItem(
            id: id, text: text, isSpoiler: spoiler, category: spoiler ? nil : name.flatMap(categoryLabel),
            interested: interested, votes: votes
        )
    }

    private static func rawText(of object: [String: Any]) -> String? {
        if let html = object["htmlContent"] as? String { return html }
        if let text = object["text"] as? String { return text }
        if let text = object["text"] as? [String: Any] {
            return (text["plaidHtml"] as? String) ?? (text["plainText"] as? String)
        }
        if let article = object["displayableArticle"] as? [String: Any],
           let body = article["body"] as? [String: Any] {
            return (body["plaidHtml"] as? String) ?? (body["plainText"] as? String)
        }
        return nil
    }

    /// `usersInterested` and `usersVoted` anywhere inside the item, else `upVotes` and `downVotes`.
    private static func interest(in object: [String: Any]) -> (Int?, Int?) {
        var interested: Int?
        var voted: Int?
        var up: Int?
        var down: Int?
        func scan(_ value: Any, depth: Int) {
            guard depth < 6 else { return }
            if let array = value as? [Any] {
                array.forEach { scan($0, depth: depth + 1) }
            } else if let dict = value as? [String: Any] {
                for (key, child) in dict {
                    switch key {
                    case "usersInterested": interested = interested ?? number(child)
                    case "usersVoted": voted = voted ?? number(child)
                    case "upVotes": up = up ?? number(child)
                    case "downVotes": down = down ?? number(child)
                    default: scan(child, depth: depth + 1)
                    }
                }
            }
        }
        scan(object, depth: 0)
        if let interested, let voted, voted >= interested { return (interested, voted) }
        if let up, let down { return (up, up + down) }
        return (nil, nil)
    }

    private static func number(_ value: Any) -> Int? {
        if let int = value as? Int, int >= 0 { return int }
        if let double = value as? Double, double >= 0, double < 1e12 { return Int(double) }
        return nil
    }

    private static func isSpoilerName(_ name: String) -> Bool {
        name.lowercased().contains("spoiler")
    }

    /// A readable category label. "uncategorized" has none. An ID such as `director-trademark`
    /// becomes "Director trademark", and `cameo` becomes "Cameo".
    static func categoryLabel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "uncategorized", trimmed.lowercased() != "trivia" else { return nil }
        let isID = trimmed.contains("-") || trimmed.contains("_") || trimmed == trimmed.lowercased()
        guard isID, !trimmed.contains(" ") else { return trimmed }
        let words = trimmed.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let first = words.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst()).joined(separator: " ")
    }

    // MARK: HTML to text

    /// Plain text from IMDb's small HTML: tags removed, entities decoded, white space collapsed.
    public static func plainText(fromHTML html: String) -> String {
        var output = ""
        output.reserveCapacity(html.count)
        var index = html.startIndex
        while index < html.endIndex {
            let character = html[index]
            if character == "<" {
                guard let close = html[index...].firstIndex(of: ">") else {
                    output.append(contentsOf: html[index...])
                    break
                }
                let tag = html[html.index(after: index)..<close].lowercased()
                if tag.hasPrefix("br") || tag.hasPrefix("/p") || tag.hasPrefix("/li") || tag.hasPrefix("/div") {
                    output.append(" ")
                }
                index = html.index(after: close)
            } else if character == "&", let semicolon = html[index...].prefix(12).firstIndex(of: ";"),
                      let decoded = entity(String(html[html.index(after: index)..<semicolon])) {
                output.append(decoded)
                index = html.index(after: semicolon)
            } else {
                output.append(character)
                index = html.index(after: index)
            }
        }
        return output.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func entity(_ name: String) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "hellip": return "\u{2026}"
        case "mdash": return "\u{2014}"
        case "ndash": return "\u{2013}"
        case "rsquo", "lsquo": return name == "rsquo" ? "\u{2019}" : "\u{2018}"
        case "rdquo", "ldquo": return name == "rdquo" ? "\u{201D}" : "\u{201C}"
        default: break
        }
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            return UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        if name.hasPrefix("#") {
            return UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        return nil
    }
}
