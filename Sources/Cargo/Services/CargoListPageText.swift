import Foundation

/// Turns a list page into the lines a reader sees, and tells page content from
/// page internals. Pure: no network, no model. Import from Link uses it for a
/// page the resident loads and for a page the iPhone Share extension captures.
///
/// It drops scripts, styles, navigation, hidden elements, ad slots, cookie and
/// sign-in overlays, and error boxes. When the page marks its content with
/// `<main>` or `<article>`, only that content counts.
enum CargoListPageText {
    /// Elements whose content is never page content.
    static let skippedTags: Set<String> = [
        "script", "style", "noscript", "svg", "template", "nav", "header", "footer", "aside", "form",
        "iframe", "button", "select", "dialog", "canvas", "video", "audio", "object", "embed", "math"
    ]
    /// Elements whose content is raw text: a `<` inside is not a tag.
    private static let rawTextTags: Set<String> = ["script", "style", "textarea", "title", "xmp", "noscript"]
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]
    private static let blockTags: Set<String> = [
        "p", "li", "ul", "ol", "div", "br", "tr", "td", "th", "h1", "h2", "h3", "h4", "h5", "h6", "article", "section",
        "blockquote", "figure", "figcaption", "dd", "dt", "dl", "main", "table", "hr", "pre"
    ]
    private static let scopeTags: Set<String> = ["main", "article"]
    /// Class and ID words that mark ads, overlays and error boxes.
    private static let internalWords: Set<String> = [
        "ad", "ads", "adv", "advert", "adverts", "advertisement", "advertising", "adslot", "adunit", "adcontainer",
        "adwrapper", "dfp", "gpt", "sponsor", "sponsored", "promo", "promoted", "outbrain", "taboola", "cookie",
        "cookies", "consent", "paywall", "modal", "popup", "newsletter", "toast", "error", "errors"
    ]
    private static let hiddenRoles: Set<String> = [
        "dialog", "alertdialog", "alert", "banner", "navigation", "complementary", "contentinfo", "search"
    ]

    /// The visible lines of the page, one block per line. Page internals are
    /// removed unless `keepInternal` is true.
    static func lines(_ html: String, keepInternal: Bool = false) -> [String] {
        let text = visibleText(html)
        let scoped = clean(text.scoped, keepInternal: keepInternal)
        return scoped.count >= 3 ? scoped : clean(text.all, keepInternal: keepInternal)
    }

    // MARK: Lines

    /// True when a line is part of the page machinery and not page content:
    /// ad labels, script or error text, sign-in prompts and identifiers.
    static func isPageInternal(_ raw: String) -> Bool {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return true }
        let lower = line.lowercased()
        let bare = lower.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if internalLines.contains(bare) { return true }
        if internalPhrases.contains(where: { lower.contains($0) }) { return true }
        if codeMarkers.contains(where: { line.contains($0) }) { return true }
        if !line.contains(where: \.isLetter) && line.count > 12 { return true }
        // An identifier: one word with underscores, or with hyphens and digits, or a long hex run.
        if !line.contains(where: \.isWhitespace) {
            let hasLetter = line.contains(where: \.isLetter)
            let hasDigit = line.contains(where: \.isNumber)
            if line.contains("_") && line.count > 2 { return true }
            if line.contains("-") && hasLetter && hasDigit { return true }
            if hasLetter, line == lower, line.filter({ $0 == "-" }).count >= 2 { return true }
            if line.count >= 12 && hasLetter && hasDigit && line.allSatisfy({ $0.isLetter || $0.isNumber }) { return true }
        }
        return false
    }

    /// Whole lines that sites put around content.
    private static let internalLines: Set<String> = [
        "ad", "ads", "advertisement", "skip advertisement", "advertisement skip advertisement", "sponsored",
        "sponsored content", "supported by", "continue reading the main story", "story continues below advertisement",
        "loading", "share full article", "read more", "see more", "show more", "sign in", "log in", "log out",
        "subscribe", "cookie settings", "accept all", "reject all"
    ]

    /// Phrases that only appear in script errors, browser checks and blockers.
    private static let internalPhrases: [String] = [
        "javascript", "typeerror", "referenceerror", "syntaxerror", "rangeerror", "uncaught", "undefined is not",
        "is not a function", "is not defined", "null is not an object", "cannot read propert", "stack trace",
        "enable cookies", "ad blocker", "adblock", "your browser", "something went wrong", "we are having trouble",
        "unexpected error", "an error occurred", "error occurred", "failed to load", "please try again",
        "are you a robot", "verify you are human", "captcha"
    ]

    private static let codeMarkers: [String] = [
        "{", "}", "=>", "();", "function(", "function (", "var ", "const ", "window.", "document.", "&&", "||",
        "===", "!==", "</", "/>", "\\u00"
    ]

    // MARK: Sign-in pages

    private static let signInPhrases: [String] = [
        "log in", "login", "sign in", "create a free account", "create an account", "create your free account",
        "subscribe", "subscriber", "subscription", "logged out", "continue reading", "register", "unlock"
    ]

    /// True when the page text asks the reader to sign in or subscribe.
    static func asksToSignIn(_ lines: [String]) -> Bool {
        let text = lines.joined(separator: "\n").lowercased()
        return signInPhrases.filter({ text.contains($0) }).count >= 2
    }

    // MARK: Tokenizer

    struct Text: Equatable {
        var all: String
        var scoped: String
    }

    /// The text of the page outside skipped elements. `scoped` holds the text inside
    /// `<main>` or `<article>`.
    static func visibleText(_ html: String) -> Text {
        let bytes = Array(html.utf8)
        let count = bytes.count
        var all: [UInt8] = []
        var scoped: [UInt8] = []
        all.reserveCapacity(min(count, 400_000))
        var skip: (name: String, depth: Int)?
        var scope: (name: String, depth: Int)?
        var index = 0
        let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/"), newline = UInt8(ascii: "\n")

        func append(_ slice: ArraySlice<UInt8>) {
            guard skip == nil else { return }
            all.append(contentsOf: slice)
            if scope != nil { scoped.append(contentsOf: slice) }
        }

        while index < count {
            guard bytes[index] == lt else {
                var end = index
                while end < count, bytes[end] != lt { end += 1 }
                append(bytes[index..<end])
                index = end
                continue
            }
            // A comment, doctype or processing instruction.
            if index + 1 < count, bytes[index + 1] == UInt8(ascii: "!") || bytes[index + 1] == UInt8(ascii: "?") {
                if starts(bytes, at: index, with: "<!--") {
                    index = find(bytes, "-->", from: index + 4).map { $0 + 3 } ?? count
                } else {
                    index = (bytes[index...].firstIndex(of: gt) ?? count - 1) + 1
                }
                continue
            }
            var cursor = index + 1
            let closing = cursor < count && bytes[cursor] == slash
            if closing { cursor += 1 }
            let nameStart = cursor
            while cursor < count, isNameByte(bytes[cursor]) { cursor += 1 }
            guard cursor > nameStart else {
                append(bytes[index..<index + 1])
                index += 1
                continue
            }
            let name = String(decoding: bytes[nameStart..<cursor], as: UTF8.self).lowercased()
            var end = cursor
            var quote: UInt8?
            while end < count {
                let byte = bytes[end]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == gt {
                    break
                }
                end += 1
            }
            let attributes = String(decoding: bytes[cursor..<min(end, count)], as: UTF8.self)
            let selfClosing = end > cursor && bytes[end - 1] == slash
            index = min(end + 1, count)

            // Raw text: jump to the closing tag, whatever the state.
            if !closing, !selfClosing, rawTextTags.contains(name) {
                if let close = findClosing(bytes, name: name, from: index) {
                    index = (bytes[close...].firstIndex(of: gt) ?? count - 1) + 1
                } else {
                    index = count
                }
                continue
            }
            let isVoid = voidTags.contains(name) || selfClosing

            if var current = skip {
                if name == current.name, !isVoid {
                    current.depth += closing ? -1 : 1
                    skip = current.depth > 0 ? current : nil
                }
                continue
            }
            if closing {
                if var current = scope, current.name == name {
                    current.depth -= 1
                    scope = current.depth > 0 ? current : nil
                    if scope == nil { scoped.append(newline) }
                }
                if blockTags.contains(name) { append(ArraySlice([newline])) }
                continue
            }
            if !isVoid, skippedTags.contains(name) || isInternalElement(attributes) {
                skip = (name, 1)
                continue
            }
            if !isVoid, scopeTags.contains(name) {
                if scope == nil {
                    scope = (name, 1)
                } else if var current = scope, current.name == name {
                    current.depth += 1
                    scope = current
                }
            }
            if blockTags.contains(name) { append(ArraySlice([newline])) }
        }
        return Text(all: String(decoding: all, as: UTF8.self), scoped: String(decoding: scoped, as: UTF8.self))
    }

    /// True when the attributes mark the element as hidden, an ad, an overlay or an error box.
    static func isInternalElement(_ rawAttributes: String) -> Bool {
        let text = rawAttributes.lowercased()
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let values = attributeValues(text)
        if values["hidden"] != nil || values["aria-hidden"] == "true" || values["aria-modal"] == "true" { return true }
        if let style = values["style"]?.replacingOccurrences(of: " ", with: ""),
           style.contains("display:none") || style.contains("visibility:hidden") {
            return true
        }
        if let role = values["role"], hiddenRoles.contains(role) { return true }
        if values.keys.contains(where: { $0 == "data-ad" || $0.hasPrefix("data-ad-") || $0.hasPrefix("data-google-query") }) {
            return true
        }
        for key in ["class", "id", "data-testid"] {
            guard let value = values[key] else { continue }
            let words = value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if words.contains(where: { internalWords.contains($0) || $0.hasPrefix("advert") || $0.hasPrefix("adslot") || $0.hasPrefix("adunit") }) {
                return true
            }
        }
        return false
    }

    /// Attribute names and values. A name without a value maps to an empty string.
    private static func attributeValues(_ text: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"([a-z_:][-a-z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#
        ) else { return [:] }
        var result: [String: String] = [:]
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let nameRange = Range(match.range(at: 1), in: text) else { continue }
            let valueRange = Range(match.range(at: 2), in: text) ?? Range(match.range(at: 3), in: text) ?? Range(match.range(at: 4), in: text)
            let name = String(text[nameRange])
            if result[name] == nil { result[name] = valueRange.map { String(text[$0]).trimmingCharacters(in: .whitespaces) } ?? "" }
        }
        return result
    }

    // MARK: Helpers

    private static func clean(_ text: String, keepInternal: Bool) -> [String] {
        CargoListPage.decodeEntities(text)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            .filter { !$0.isEmpty && (keepInternal || !isPageInternal($0)) }
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":")
    }

    private static func starts(_ bytes: [UInt8], at index: Int, with prefix: String) -> Bool {
        let pattern = Array(prefix.utf8)
        guard index + pattern.count <= bytes.count else { return false }
        return bytes[index..<index + pattern.count].elementsEqual(pattern)
    }

    private static func find(_ bytes: [UInt8], _ needle: String, from start: Int) -> Int? {
        let pattern = Array(needle.utf8)
        guard !pattern.isEmpty, start <= bytes.count - pattern.count else { return nil }
        var index = start
        while index <= bytes.count - pattern.count {
            if bytes[index] == pattern[0], bytes[index..<index + pattern.count].elementsEqual(pattern) { return index }
            index += 1
        }
        return nil
    }

    /// The index of `</name`, any letter case, at or after `start`.
    private static func findClosing(_ bytes: [UInt8], name: String, from start: Int) -> Int? {
        let pattern = Array("</\(name)".utf8)
        guard start <= bytes.count - pattern.count else { return nil }
        var index = start
        while index <= bytes.count - pattern.count {
            if bytes[index] == UInt8(ascii: "<"), bytes[index + 1] == UInt8(ascii: "/") {
                var equal = true
                for offset in 2..<pattern.count where bytes[index + offset] | 0x20 != pattern[offset] {
                    equal = false
                    break
                }
                if equal { return index }
            }
            index += 1
        }
        return nil
    }
}
