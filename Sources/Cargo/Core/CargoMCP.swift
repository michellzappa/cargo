import Foundation

/// MCP server for local agents: `Cargo --mcp`, installed as `cargo-mcp`. It
/// speaks newline-delimited JSON-RPC on stdin and stdout and maps each tool to
/// a `cargoctl` command, so the CLI stays the one implementation. Like the CLI
/// it runs inside the signed app binary and never returns a credential.
enum CargoMCP {
    static var isInvocation: Bool {
        CommandLine.arguments.dropFirst().first == "--mcp"
    }

    static func runAndExit() -> Never {
        Task.detached {
            await serve()
            exit(0)
        }
        dispatchMain()
    }

    private static let protocolVersion = "2025-06-18"

    private struct Tool {
        let name: String
        let description: String
        let properties: [String: Any]
        let required: [String]
        let arguments: ([String: Any]) throws -> [String]
    }

    private struct InvalidArguments: Error {
        let message: String
    }

    private static var idempotencyKeyProperty: [String: Any] {
        ["type": "string", "description": "Optional. Cargo runs a command with one key once for 24 hours. Send the same key when you retry, so a lost answer never starts a second transfer. 1 to 128 letters, digits, - _ . or :."]
    }

    /// The `--key` option of cargoctl, when the tool call has a key.
    private static func idempotencyArguments(_ input: [String: Any]) -> [String] {
        guard let key = input["idempotency_key"] as? String, !key.isEmpty else { return [] }
        return ["--key", key]
    }

    private static var listOptions: [String: Any] {
        [
            "grep": ["type": "string", "description": "Keep only entries whose JSON contains this text, ignoring case."],
            "limit": ["type": "integer", "minimum": 0, "description": "Keep only the first n entries."]
        ]
    }

    private static func discoverQueryProperties(includePage: Bool) -> [String: Any] {
        var props: [String: Any] = [
            "kind": ["type": "string", "enum": ["movie", "tv"], "description": "Defaults to movie."],
            "source": ["type": "string", "description": "trending, new, top, my-services, free, for-you, premieres, ontheair, returning (TV only), chart:<moviemeter|top250|rt|trakt|yts> (movies only), collection:<id> (movies only), list:<criterion|letterboxd500|imdbTop250> (movies only), streamer:<provider id from cargo_discover_streamers>, genre:<id>, company:<id>, person:<id>, network:<TMDB network id> (TV only; IDs from cargo_discover_networks), or extension:<extension id>:<catalog id> (an extension catalog from cargo_extensions). Defaults to trending."],
            "genre": ["type": "integer", "minimum": 1, "description": "Genre filter (TMDB genre ID)."],
            "keyword": ["type": "integer", "minimum": 1, "description": "Keyword filter (TMDB keyword ID from cargo_discover_lookup)."],
            "country": ["type": "string", "description": "Two-letter ISO 3166-1 origin country code (for example US, GB, FR)."],
            "language": ["type": "string", "description": "Two-letter ISO 639-1 original language code (for example en, fr, ja)."],
            "from": ["type": "integer", "description": "First year."],
            "to": ["type": "integer", "description": "Last year."],
            "min_runtime": ["type": "integer", "minimum": 1, "description": "Minimum runtime in minutes."],
            "max_runtime": ["type": "integer", "minimum": 1, "description": "Maximum runtime in minutes."],
            "min_rating": ["type": "number", "minimum": 0, "maximum": 10, "description": "Minimum TMDB rating."],
            "free": ["type": "boolean", "description": "Limit to titles available free to watch in the resident's region."],
            "sort": ["type": "string", "enum": ["popularity", "rating", "newest", "oldest"], "description": "Result sort order. A film list keeps its own order without it."],
            "hide_library": ["type": "boolean", "description": "Hide titles already in the Library."],
            "hide_watchlist": ["type": "boolean", "description": "Hide titles on the Watchlist."],
            "show_watched": ["type": "boolean", "description": "Bring watched titles back. Not Interested titles stay hidden. Not for a film list."],
            "hide_watched": ["type": "boolean", "description": "Film lists only: hide watched films."],
            "search": ["type": "string", "description": "Narrow the list by title."]
        ]
        if includePage {
            props["page"] = ["type": "integer", "minimum": 1, "maximum": 500]
        }
        return props
    }

    private static func discoverQueryArguments(from input: [String: Any]) -> [String] {
        var args: [String] = []
        for (key, flag) in [
            ("kind", "--kind"), ("source", "--source"), ("country", "--country"),
            ("language", "--language"), ("sort", "--sort"), ("search", "--search")
        ] {
            if let value = input[key] as? String { args += [flag, value] }
        }
        for (key, flag) in [
            ("genre", "--genre"), ("keyword", "--keyword"), ("from", "--from"), ("to", "--to"),
            ("min_runtime", "--min-runtime"), ("max_runtime", "--max-runtime"), ("page", "--page")
        ] {
            if let value = input[key] as? Int { args += [flag, String(value)] }
        }
        if let rating = input["min_rating"] as? Double { args += ["--min-rating", String(rating)] }
        else if let rating = input["min_rating"] as? Int { args += ["--min-rating", String(rating)] }
        if input["free"] as? Bool == true { args.append("--free") }
        if input["hide_library"] as? Bool == true { args.append("--hide-library") }
        if input["hide_watchlist"] as? Bool == true { args.append("--hide-watchlist") }
        if input["show_watched"] as? Bool == true { args.append("--show-watched") }
        if input["hide_watched"] as? Bool == true { args.append("--hide-watched") }
        return args
    }

    private static var tools: [Tool] { [
        Tool(
            name: "cargo_status",
            description: "Cargo's build, Put.io and Chill state, disk space, and counts of transfers, media, library items, subscriptions, ledger entries and jobs, and the Network setting with the failed sign-ins (count, time, address, route; never a token).",
            properties: [:],
            required: [],
            arguments: { _ in ["status"] }
        ),
        Tool(
            name: "cargo_search_releases",
            description: "Search Chill releases through the running resident.",
            properties: ["query": ["type": "string", "description": "Title and optional year."]],
            required: ["query"],
            arguments: { input in
                guard let query = input["query"] as? String else { throw InvalidArguments(message: "query is required.") }
                return ["search-releases", query]
            }
        ),
        Tool(
            name: "cargo_imdb_lite_title",
            description: "Read title details, cast, ratings, and IMDb links from the paired Cargo resident.",
            properties: ["key": ["type": "string", "description": "An IMDb ID such as tt14218830 or typed TMDB key such as tmdb:tv:125935."]],
            required: ["key"],
            arguments: { input in
                guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                return ["imdb-lite", key]
            }
        ),
        Tool(
            name: "cargo_imdb_lite_season",
            description: "Read episodes and Cargo library/ledger status for one TV season by TMDB show ID and season number.",
            properties: [
                "tmdb_id": ["type": "integer", "minimum": 1, "description": "TMDB TV show ID."],
                "season": ["type": "integer", "minimum": 1, "description": "Season number."]
            ],
            required: ["tmdb_id", "season"],
            arguments: { input in
                guard let tmdbID = input["tmdb_id"] as? Int, tmdbID > 0 else {
                    throw InvalidArguments(message: "tmdb_id must be a positive integer.")
                }
                guard let season = input["season"] as? Int, season > 0 else {
                    throw InvalidArguments(message: "season must be a positive integer.")
                }
                return ["imdb-lite", "season", "\(tmdbID)", "\(season)"]
            }
        ),
        Tool(
            name: "cargo_imdb_lite_search",
            description: "Search for movie or TV titles, or browse titles by a TMDB production company or genre ID.",
            properties: [
                "query": ["type": "string", "description": "A title or IMDb ID."],
                "company_id": ["type": "integer", "minimum": 1],
                "genre_id": ["type": "integer", "minimum": 1],
                "media_type": ["type": "string", "enum": ["all", "movie", "tv"]],
                "page": ["type": "integer", "minimum": 1, "maximum": 500]
            ],
            required: [],
            arguments: { input in
                let query = input["query"] as? String
                let companyID = input["company_id"] as? Int
                var args: [String]
                switch (query, companyID, input["genre_id"] as? Int) {
                case (let query?, nil, nil): args = ["imdb-lite", "search", query]
                case (nil, let id?, nil): args = ["imdb-lite", "browse", String(id)]
                case (nil, nil, let id?): args = ["imdb-lite", "genre", String(id)]
                default: throw InvalidArguments(message: "Provide one of query, company_id, or genre_id.")
                }
                if let type = input["media_type"] as? String { args += ["--type", type] }
                if let page = input["page"] as? Int { args += ["--page", String(page)] }
                return args
            }
        ),
        Tool(
            name: "cargo_imdb_lite_companies",
            description: "Find production companies by name and return their TMDB IDs.",
            properties: ["query": ["type": "string"]],
            required: ["query"],
            arguments: { input in
                guard let query = input["query"] as? String else { throw InvalidArguments(message: "query is required.") }
                return ["imdb-lite", "companies", query]
            }
        ),
        Tool(
            name: "cargo_imdb_lite_genres",
            description: "List TMDB genre IDs for movies and TV.",
            properties: [:],
            required: [],
            arguments: { _ in ["imdb-lite", "genres"] }
        ),
        Tool(
            name: "cargo_imdb_lite_recent",
            description: "Read released movies or new TV series from the last 90 days, newest first.",
            properties: [
                "media_type": ["type": "string", "enum": ["movie", "tv"]],
                "page": ["type": "integer", "minimum": 1, "maximum": 500],
                "show_watched": ["type": "boolean", "description": "Bring watched titles back. Not Interested titles stay hidden."]
            ],
            required: [],
            arguments: { input in
                let type = input["media_type"] as? String ?? "movie"
                let page = input["page"] as? Int ?? 1
                return ["imdb-lite", "recent", "--type", type, "--page", String(page)]
                    + (input["show_watched"] as? Bool == true ? ["--show-watched"] : [])
            }
        ),
        Tool(
            name: "cargo_imdb_lite_trending",
            description: "Read the weekly trending movie list from the resident.",
            properties: ["page": ["type": "integer", "minimum": 1, "maximum": 500]],
            required: [],
            arguments: { input in
                ["imdb-lite", "trending", String(input["page"] as? Int ?? 1)]
            }
        ),
        Tool(
            name: "cargo_discover",
            description: "Browse one Discover list of Movies or TV from the resident. Pick a source (trending, new, top rated, on my services, free to watch, personal For You mix, TV premieres, on the air, returning from your library, a Chill chart, TMDB collection or film list (list:criterion, list:letterboxd500, list:imdbTop250) for movies, a streamer, genre, company, person, TV network, or extension catalog), add filters, or search inside the kind. Returns titles with Library and Watchlist status. Hides watched and Not Interested titles unless show_watched is set; a search shows everything. A film list shows every film in list order. It takes genre, from, to, min_rating, sort, search, hide_library, hide_watchlist and hide_watched only.",
            properties: discoverQueryProperties(includePage: true),
            required: [],
            arguments: { input in ["discover"] + discoverQueryArguments(from: input) }
        ),
        Tool(
            name: "cargo_discover_streamers",
            description: "List the streaming services Discover offers for the resident's region, ordered by regional priority, with the provider IDs that cargo_discover takes as streamer:<id>.",
            properties: ["kind": ["type": "string", "enum": ["movie", "tv"], "description": "Defaults to movie."]],
            required: [],
            arguments: { input in
                var args = ["discover", "streamers"]
                if let kind = input["kind"] as? String { args += ["--kind", kind] }
                return args
            }
        ),
        Tool(
            name: "cargo_discover_networks",
            description: "List TV networks by country (including custom networks added by TMDB network ID), search TMDB for networks, or add/remove custom TV networks.",
            properties: [
                "action": ["type": "string", "enum": ["list", "add", "remove"], "description": "Defaults to list."],
                "search": ["type": "string", "description": "Optional network name or TMDB ID to search when listing."],
                "id": ["type": "integer", "minimum": 1, "description": "TMDB network ID for add or remove."],
                "name": ["type": "string", "description": "Optional display name for add. Omit to read the name from TMDB."]
            ],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                switch action {
                case "list":
                    if let search = (input["search"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !search.isEmpty {
                        return ["discover", "networks", "--search", search]
                    }
                    return ["discover", "networks"]
                case "add":
                    guard let id = input["id"] as? Int, id > 0 else {
                        throw InvalidArguments(message: "add needs a positive id.")
                    }
                    var args = ["discover", "network", "add", String(id)]
                    if let name = (input["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !name.isEmpty {
                        args += ["--name", name]
                    }
                    return args
                case "remove":
                    guard let id = input["id"] as? Int, id > 0 else {
                        throw InvalidArguments(message: "remove needs a positive id.")
                    }
                    return ["discover", "network", "remove", String(id)]
                default:
                    throw InvalidArguments(message: "action must be list, add, or remove.")
                }
            }
        ),
        Tool(
            name: "cargo_discover_views",
            description: "List, save, or remove Saved Discover views on the resident (optionally pinned to Apple TV Home).",
            properties: discoverQueryProperties(includePage: false).merging([
                "action": ["type": "string", "enum": ["list", "save", "remove"], "description": "Defaults to list."],
                "name": ["type": "string", "description": "View name. Required for save."],
                "id": ["type": "string", "description": "Saved view ID. Optional for save to overwrite; required for remove."],
                "pin": ["type": "boolean", "description": "Pin this view as a row on Apple TV Home when saving."]
            ]) { $1 },
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                switch action {
                case "list":
                    return ["discover", "views"]
                case "save":
                    guard let name = (input["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty else {
                        throw InvalidArguments(message: "save needs a non-empty name.")
                    }
                    var args = ["discover", "view", "save", name]
                    if let id = (input["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                        args += ["--id", id]
                    }
                    if input["pin"] as? Bool == true { args.append("--pin") }
                    return args + discoverQueryArguments(from: input)
                case "remove":
                    guard let id = (input["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                        throw InvalidArguments(message: "remove needs an id.")
                    }
                    return ["discover", "view", "remove", id]
                default:
                    throw InvalidArguments(message: "action must be list, save, or remove.")
                }
            }
        ),
        Tool(
            name: "cargo_discover_recommendations",
            description: "Fetch personal Movie or TV recommendation rows built privately on the resident from viewing history (Because you watched, top director or creator, and top studio).",
            properties: [
                "kind": ["type": "string", "enum": ["movie", "tv"], "description": "Defaults to movie."],
                "show_watched": ["type": "boolean", "description": "Bring watched titles back. Not Interested titles stay hidden."]
            ],
            required: [],
            arguments: { input in
                var args = ["discover", "recommendations"]
                if let kind = input["kind"] as? String { args += ["--kind", kind] }
                if input["show_watched"] as? Bool == true { args.append("--show-watched") }
                return args
            }
        ),
        Tool(
            name: "cargo_discover_destinations",
            description: "List built-in and extension Discover destinations with their IDs, facets, sorts, search support and Surprise support.",
            properties: [:],
            required: [],
            arguments: { _ in ["discover", "destinations"] }
        ),
        Tool(
            name: "cargo_discover_destination",
            description: "Open one Discover destination page by ID (ext:<ext>:<dest>, video, view:<id>, streamer:<id>, network:<id>), drill into a collection, apply facets or sorts, search within it, paginate grid results, or pick one Surprise item.",
            properties: [
                "destination_id": ["type": "string", "description": "Destination ID from cargo_discover_destinations."],
                "collection_id": ["type": "string", "description": "Optional topic tile or See All collection ID to drill into."],
                "facets": ["type": "object", "additionalProperties": ["type": "string"], "description": "Optional facet filter map (facet ID to option ID)."],
                "sort": ["type": "string", "description": "Optional sort ID supported by the destination."],
                "query": ["type": "string", "description": "Optional scoped search query within the destination."],
                "cursor": ["type": "string", "description": "Optional pagination cursor from the previous grid section."],
                "surprise": ["type": "boolean", "description": "When true, pick and return one unwatched item from the destination instead of the full page."]
            ],
            required: ["destination_id"],
            arguments: { input in
                guard let id = (input["destination_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else {
                    throw InvalidArguments(message: "destination_id is required.")
                }
                var args = ["discover", "destination", id]
                if let cid = input["collection_id"] as? String, !cid.isEmpty { args += ["--collection", cid] }
                if let facets = input["facets"] as? [String: Any] {
                    for (k, v) in facets.sorted(by: { $0.key < $1.key }) {
                        if let text = v as? String, !text.isEmpty { args += ["--facet", "\(k)=\(text)"] }
                    }
                }
                if let sort = input["sort"] as? String, !sort.isEmpty { args += ["--sort", sort] }
                if let query = input["query"] as? String, !query.isEmpty { args += ["--query", query] }
                if let cursor = input["cursor"] as? String, !cursor.isEmpty { args += ["--cursor", cursor] }
                if input["surprise"] as? Bool == true { args.append("--surprise") }
                return args
            }
        ),
        Tool(
            name: "cargo_discover_lookup",
            description: "Search TMDB keywords (for cargo_discover keyword filter) or TMDB movie collections (for cargo_discover source collection:<id>).",
            properties: [
                "kind": ["type": "string", "enum": ["keywords", "collections"]],
                "query": ["type": "string", "description": "Search text."]
            ],
            required: ["kind", "query"],
            arguments: { input in
                guard let kind = input["kind"] as? String, kind == "keywords" || kind == "collections" else {
                    throw InvalidArguments(message: "kind must be keywords or collections.")
                }
                guard let query = (input["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !query.isEmpty else {
                    throw InvalidArguments(message: "query is required.")
                }
                return ["discover", kind, query]
            }
        ),
        Tool(
            name: "cargo_services",
            description: "List the streaming services mz has and the services TMDB lists for the resident's region. Or add or remove a service. Title pages and the Watchlist mark titles on these services.",
            properties: [
                "action": ["type": "string", "enum": ["list", "set", "remove"], "description": "Defaults to list."],
                "provider_id": ["type": "integer", "minimum": 1, "description": "TMDB provider ID from the list. Required for set or remove."]
            ],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                guard action != "list" else { return ["services"] }
                guard action == "set" || action == "remove", let id = input["provider_id"] as? Int else {
                    throw InvalidArguments(message: "set and remove need a provider_id.")
                }
                return ["services", action, String(id)]
            }
        ),
        Tool(
            name: "cargo_availability",
            description: "Where one title streams in the resident's region (flat-rate, free and ad-supported), with mz's own services marked.",
            properties: ["key": ["type": "string", "description": "Typed TMDB key, such as tmdb:movie:603 or tmdb:tv:1396."]],
            required: ["key"],
            arguments: { input in
                guard let key = input["key"] as? String else { throw InvalidArguments(message: "Provide a typed TMDB key.") }
                return ["availability", key]
            }
        ),
        Tool(
            name: "cargo_watchlist_services",
            description: "For each Watchlist title (not watched): whether it streams on mz's services, only on other services, or not at all in the resident's region. Keyed by typed TMDB key.",
            properties: [:],
            required: [],
            arguments: { _ in ["watchlist-services"] }
        ),
        Tool(
            name: "cargo_imdb_lite_people",
            description: "Find people by name, or open a person's biography and filmography by TMDB person ID.",
            properties: ["query": ["type": "string"], "id": ["type": "integer", "minimum": 1]],
            required: [],
            arguments: { input in
                switch (input["query"] as? String, input["id"] as? Int) {
                case (let query?, nil): return ["imdb-lite", "people", query]
                case (nil, let id?): return ["imdb-lite", "person", String(id)]
                default: throw InvalidArguments(message: "Provide either a query or a person ID.")
                }
            }
        ),
        Tool(
            name: "cargo_imdb_lite_bookmarks",
            description: "List, save, or remove titles in Cargo's own watchlist.",
            properties: [
                "action": ["type": "string", "enum": ["list", "save", "remove"]],
                "key": ["type": "string", "description": "Typed TMDB key. Required for save or remove."]
            ],
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "list": return ["imdb-lite", "bookmarks"]
                case let action? where action == "save" || action == "remove":
                    guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                    return ["imdb-lite", action, key]
                default: throw InvalidArguments(message: "Choose list, save, or remove.")
                }
            }
        ),
        Tool(
            name: "cargo_not_interested",
            description: "List the titles marked Not Interested, or mark or unmark one. Not Interested hides a title from Discover. It never starts or cancels a download and it clears the Watchlist entry.",
            properties: [
                "action": ["type": "string", "enum": ["list", "add", "remove"]],
                "key": ["type": "string", "description": "Typed TMDB key. Required for add or remove."]
            ],
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "list": return ["not-interested"]
                case let action? where action == "add" || action == "remove":
                    guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                    return ["not-interested", action, key]
                default: throw InvalidArguments(message: "Choose list, add, or remove.")
                }
            }
        ),
        Tool(
            name: "cargo_title_state",
            description: "One title's state from the resident: Library items, transfer stage, Watchlist, watched with date, Not Interested, and series progress.",
            properties: ["key": ["type": "string", "description": "IMDb ID or typed TMDB key."]],
            required: ["key"],
            arguments: { input in
                guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                return ["title-state", key]
            }
        ),
        Tool(
            name: "cargo_title_trivia",
            description: "The IMDb trivia of one title through the running resident: each item with plain text, a spoiler flag, the category and interest votes when IMDb gives them. The resident reads the IMDb trivia page in a hidden web view and clicks its see-more buttons until every item shows (up to 500 items, up to 25 seconds), and caches the answer 7 days (1 hour after a failed read). A failed read has no items and a reason.",
            properties: [
                "imdbID": ["type": "string", "description": "An IMDb title ID such as tt0111161."],
                "refresh": ["type": "boolean", "description": "Read IMDb again instead of the cache. Optional."]
            ],
            required: ["imdbID"],
            arguments: { input in
                guard let imdbID = input["imdbID"] as? String, !imdbID.isEmpty else { throw InvalidArguments(message: "imdbID is required.") }
                return ["trivia", imdbID] + ((input["refresh"] as? Bool) == true ? ["--refresh"] : [])
            }
        ),
        Tool(
            name: "cargo_title_connections",
            description: "The IMDb movie connections of one title through the running resident, grouped by category (Follows, Followed by, Remake of, References, Referenced in, Spoofs, Edited into, and so on). Each item has the connected title's IMDb ID, title, year and IMDb's note when it gives one. The resident reads the IMDb connections page in a hidden web view and clicks its see-more buttons until every item shows (up to 500 items, up to 25 seconds), and caches the answer 7 days (1 hour after a failed read or an empty page). A failed read has no groups and a reason.",
            properties: [
                "imdbID": ["type": "string", "description": "An IMDb title ID such as tt0080684."],
                "refresh": ["type": "boolean", "description": "Read IMDb again instead of the cache. Optional."]
            ],
            required: ["imdbID"],
            arguments: { input in
                guard let imdbID = input["imdbID"] as? String, !imdbID.isEmpty else { throw InvalidArguments(message: "imdbID is required.") }
                return ["connections", imdbID] + ((input["refresh"] as? Bool) == true ? ["--refresh"] : [])
            }
        ),
        Tool(
            name: "cargo_list_import",
            description: "Import a list of movies and TV shows from a web page link. extract fetches the page, reads the titles with Apple's on-device model (JSON-LD first), matches them to TMDB and returns a review. It changes nothing. confirm adds the chosen typed TMDB keys from that review to Cargo's own watchlist with the source, date and blurb. Confirm within 30 minutes of extract.",
            properties: [
                "action": ["type": "string", "enum": ["extract", "confirm"]],
                "url": ["type": "string", "description": "The page address, or the sourceURL of the review."],
                "keys": ["type": "array", "items": ["type": "string"], "description": "Typed TMDB keys from the review. Required for confirm."]
            ],
            required: ["action", "url"],
            arguments: { input in
                guard let url = input["url"] as? String else { throw InvalidArguments(message: "url is required.") }
                switch input["action"] as? String {
                case "extract": return ["list-import", "extract", url]
                case "confirm":
                    guard let keys = input["keys"] as? [String], !keys.isEmpty else {
                        throw InvalidArguments(message: "keys is required for confirm.")
                    }
                    return ["list-import", "confirm", url] + keys
                default: throw InvalidArguments(message: "Choose extract or confirm.")
                }
            }
        ),
        Tool(
            name: "cargo_list_sources",
            description: "Manage followed web list sources that re-import on a schedule (cargo#114). sources lists all followed sources; follow adds or updates a source URL; unfollow/pause/resume manage one by UUID; check re-imports due sources (or a specific ID, with optional force).",
            properties: [
                "action": ["type": "string", "enum": ["sources", "follow", "unfollow", "pause", "resume", "check"]],
                "url": ["type": "string", "description": "List URL (required for follow)."],
                "name": ["type": "string", "description": "Optional display name for follow."],
                "interval": ["type": "string", "enum": ["daily", "weekly", "monthly"], "description": "Schedule interval for follow."],
                "id": ["type": "string", "description": "Source UUID (required for unfollow, pause, resume; optional for check)."],
                "force": ["type": "boolean", "description": "For check: run even when not yet due."]
            ],
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "sources": return ["list-import", "sources"]
                case "follow":
                    guard let url = input["url"] as? String, !url.isEmpty else { throw InvalidArguments(message: "url is required for follow.") }
                    var args = ["list-import", "follow", url]
                    if let name = input["name"] as? String, !name.isEmpty { args += ["--name", name] }
                    if let interval = input["interval"] as? String, !interval.isEmpty { args += ["--interval", interval] }
                    return args
                case "unfollow", "pause", "resume":
                    let action = input["action"] as! String
                    guard let id = input["id"] as? String, !id.isEmpty else { throw InvalidArguments(message: "id is required for \(action).") }
                    return ["list-import", action, id]
                case "check":
                    var args = ["list-import", "check"]
                    if let id = input["id"] as? String, !id.isEmpty { args.append(id) }
                    if (input["force"] as? Bool) == true { args.append("--force") }
                    return args
                default: throw InvalidArguments(message: "Choose sources, follow, unfollow, pause, resume, or check.")
                }
            }
        ),
        Tool(
            name: "cargo_quality",
            description: "Inspect or update the resident's hardware-matched quality profile (preferred resolution, Dolby Vision, HDR10, Atmos, original audio, MB/min size cap, banned release groups). upgrades lists library movies whose probed format is below the profile. upgrade previews the releases that beat one file (id), and with confirm sends one; it never removes the old file.",
            properties: [
                "action": ["type": "string", "enum": ["show", "set", "upgrades", "upgrade"]],
                "id": ["type": "string"],
                "pick": ["type": "number"],
                "confirm": ["type": "boolean"],
                "resolution": ["type": "string", "enum": ["2160p", "1080p", "720p"]],
                "dv": ["type": "boolean"],
                "hdr10": ["type": "boolean"],
                "atmos": ["type": "boolean"],
                "originalAudio": ["type": "boolean"],
                "maxMegabytesPerMinute": ["type": "number"],
                "bannedReleaseGroups": ["type": "array", "items": ["type": "string"]]
            ],
            required: [],
            arguments: { input in
                let action = (input["action"] as? String) ?? "show"
                if action == "show" { return ["quality", "show"] }
                if action == "upgrades" { return ["quality", "upgrades"] }
                if action == "upgrade" {
                    guard let id = input["id"] as? String, !id.isEmpty else { throw InvalidArguments(message: "upgrade needs the library id.") }
                    var args = ["quality", "upgrade", id]
                    if let pick = input["pick"] as? Double { args += ["--pick", String(Int(pick))] }
                    if (input["confirm"] as? Bool) == true { args.append("--confirm") }
                    return args
                }
                guard action == "set" else { throw InvalidArguments(message: "Choose show, set, upgrades, or upgrade.") }
                var args = ["quality", "set"]
                if let res = input["resolution"] as? String { args += ["--resolution", res] }
                if let v = input["dv"] as? Bool { args += ["--dv", v ? "on" : "off"] }
                if let v = input["hdr10"] as? Bool { args += ["--hdr10", v ? "on" : "off"] }
                if let v = input["atmos"] as? Bool { args += ["--atmos", v ? "on" : "off"] }
                if let v = input["originalAudio"] as? Bool { args += ["--original-audio", v ? "on" : "off"] }
                if let cap = input["maxMegabytesPerMinute"] as? Double { args += ["--max-mb-per-min", String(cap)] }
                if let groups = input["bannedReleaseGroups"] as? [String] { args += ["--ban", groups.joined(separator: ",")] }
                return args
            }
        ),
        Tool(
            name: "cargo_list",
            description: "One list from the running resident's snapshot. media is the downloadable video on Put.io; jobs are local downloads; library is the organized local library; subscriptions are followed series and feeds; ledger is the episode ledger.",
            properties: listOptions.merging([
                "list": ["type": "string", "enum": ["transfers", "files", "media", "jobs", "history", "library", "watchlist", "subscriptions", "ledger", "theater", "pending-trash"]]
            ]) { $1 },
            required: ["list"],
            arguments: { input in
                guard let list = input["list"] as? String else { throw InvalidArguments(message: "list is required.") }
                return [list] + options(input)
            }
        ),
        Tool(
            name: "cargo_disk",
            description: "The library volume: free and total space, size per shelf, a forecast (\"full in about N weeks\" or \"not filling up\") and the largest titles. The forecast uses the bytes added per day over the last 30 days. Deletes do not lower it. theaterCache, vodIndexCache, seekPreviewCache and localVideoArtCache give the path and size of each cache folder in .cargo-cache on the library volume.",
            properties: listOptions,
            required: [],
            arguments: { input in ["disk"] + options(input) }
        ),
        Tool(
            name: "cargo_cleanup",
            description: "Watched clean-up. A title is done when it is watched (a movie) or every episode on the SSD is watched (a series). Cargo moves a done title to the Trash after the wait (30 days by default) through the library trash queue. Theater links still protect it. keep stops clean-up for a title, unkeep lets it see the title again. run moves the due titles now. It only previews unless confirm is true.",
            properties: [
                "action": ["type": "string", "enum": ["status", "run", "keep", "unkeep"]],
                "library_id": ["type": "string", "description": "Library item ID (movie:... or show:...) for keep or unkeep."],
                "confirm": ["type": "boolean", "description": "Set true to carry out run. Without it, run only lists what is due."]
            ],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "status"
                switch action {
                case "status":
                    return ["cleanup", "status"]
                case "run":
                    return ["cleanup", "run"] + ((input["confirm"] as? Bool) == true ? [] : ["--dry-run"])
                case "keep", "unkeep":
                    guard let item = input["library_id"] as? String else { throw InvalidArguments(message: "\(action) requires library_id.") }
                    return ["cleanup", action, item]
                default:
                    throw InvalidArguments(message: "Unknown cleanup action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_health",
            description: "File health of the library. Cargo probes each video file once in the background. It flags unreadable or cut-short files, an episode of the wrong length, audio that is dubbed only, and missing subtitles in the EasySubs language. Each finding has a kind, a message and an action: Get another release, or Fetch subtitles. subtitles fetches the missing subtitles of one title.",
            properties: [
                "action": ["type": "string", "enum": ["status", "subtitles"]],
                "title": ["type": "string", "description": "Library ID (movie:... or show:...) or typed TMDB key. Filters status to one title. Required for subtitles."]
            ],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "status"
                let title = input["title"] as? String
                switch action {
                case "status":
                    return ["health"] + (title.map { ["--title", $0] } ?? [])
                case "subtitles":
                    guard let title else { throw InvalidArguments(message: "subtitles requires title.") }
                    return ["health", "subtitles", title]
                default:
                    throw InvalidArguments(message: "Unknown health action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_subscriptions",
            description: "List, add, pause, resume, remove, or check series and feed subscriptions on the running resident. check is Check now: it sends each aired, missing episode that is due. get_season sends the missing aired episodes of one season (one release per episode, never a season pack). profile sets the quality profile of one series, or clears it with clear.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "add_series", "add_feed", "pause", "resume", "remove", "check", "get_season", "profile"]],
                "id": ["type": "string", "description": "Subscription UUID for pause, resume, remove, get_season, or profile. Optional for check: without it every series is checked."],
                "imdb_id": ["type": "string", "description": "IMDb ID for add_series, such as tt11280740."],
                "tmdb_id": ["type": "integer", "minimum": 1, "description": "TMDB TV ID for add_series."],
                "title": ["type": "string", "description": "Series or feed title."],
                "year": ["type": "integer", "description": "Optional first air year for add_series."],
                "url": ["type": "string", "description": "RSS or Atom URL for add_feed."],
                "keywords": ["type": "array", "items": ["type": "string"], "description": "Required keywords for add_feed."],
                "unwanted_keywords": ["type": "array", "items": ["type": "string"], "description": "Excluded keywords for add_feed."],
                "backfill": ["type": "string", "enum": ["newOnly", "currentSeason", "all"], "description": "Backfill policy. Defaults to newOnly."],
                "season": ["type": "integer", "minimum": 1, "description": "Season number for get_season."],
                "resolution": ["type": "string", "description": "Preferred resolution for profile, such as 1080p. Defaults to 1080p."],
                "max_gb": ["type": "number", "minimum": 0, "description": "Size cap per episode in GB for profile. 0 removes the cap. Defaults to 4."],
                "codec": ["type": "string", "description": "Preferred codec for profile, such as x265. Defaults to any."],
                "pool": ["type": "integer", "minimum": 1, "description": "Seeder pool size for profile. Defaults to 3."],
                "clear": ["type": "boolean", "description": "For profile: clear the profile so the series uses the global one."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                guard let action = input["action"] as? String else {
                    throw InvalidArguments(message: "action is required.")
                }
                switch action {
                case "list":
                    return ["subscriptions"] + options(input)
                case "add_series":
                    guard let imdbID = input["imdb_id"] as? String,
                          let tmdbID = input["tmdb_id"] as? Int,
                          let title = input["title"] as? String else {
                        throw InvalidArguments(message: "add_series requires imdb_id, tmdb_id, and title.")
                    }
                    var args = ["subscriptions", "add-series", imdbID, String(tmdbID), title]
                    if let year = input["year"] as? Int { args += ["--year", String(year)] }
                    if let backfill = input["backfill"] as? String { args += ["--backfill", backfill] }
                    return args
                case "add_feed":
                    guard let url = input["url"] as? String,
                          let title = input["title"] as? String else {
                        throw InvalidArguments(message: "add_feed requires url and title.")
                    }
                    var args = ["subscriptions", "add-feed", url, title]
                    if let keywords = input["keywords"] as? [String] {
                        for keyword in keywords { args += ["--keyword", keyword] }
                    }
                    if let unwanted = input["unwanted_keywords"] as? [String] {
                        for keyword in unwanted { args += ["--unwanted", keyword] }
                    }
                    if let backfill = input["backfill"] as? String { args += ["--backfill", backfill] }
                    return args
                case "pause", "resume", "remove":
                    guard let id = input["id"] as? String else {
                        throw InvalidArguments(message: "\(action) requires id.")
                    }
                    return ["subscriptions", action, id]
                case "check":
                    if let id = input["id"] as? String { return ["subscriptions", "check", id] }
                    return ["subscriptions", "check"]
                case "get_season":
                    guard let id = input["id"] as? String, let season = input["season"] as? Int else {
                        throw InvalidArguments(message: "get_season requires id and season.")
                    }
                    return ["subscriptions", "get-season", id, String(season)]
                case "profile":
                    guard let id = input["id"] as? String else {
                        throw InvalidArguments(message: "profile requires id.")
                    }
                    var args = ["subscriptions", "profile", id]
                    if input["clear"] as? Bool == true { return args + ["--clear"] }
                    if let resolution = input["resolution"] as? String { args += ["--resolution", resolution] }
                    if let maxGB = input["max_gb"] as? Double { args += ["--max-gb", String(maxGB)] }
                    else if let maxGB = input["max_gb"] as? Int { args += ["--max-gb", String(maxGB)] }
                    if let codec = input["codec"] as? String { args += ["--codec", codec] }
                    if let pool = input["pool"] as? Int { args += ["--pool", String(pool)] }
                    return args
                default:
                    throw InvalidArguments(message: "Unknown subscriptions action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_ledger",
            description: "List the shared episode ledger or set one episode's state.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "set"]],
                "imdb_id": ["type": "string", "description": "IMDb ID of the series for set."],
                "season": ["type": "integer", "minimum": 1, "description": "Season number for set."],
                "episode": ["type": "integer", "minimum": 1, "description": "Episode number for set."],
                "state": ["type": "string", "enum": EpisodeLedgerState.allCases.map(\.rawValue), "description": "New ledger state for set."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                guard let action = input["action"] as? String else {
                    throw InvalidArguments(message: "action is required.")
                }
                switch action {
                case "list":
                    return ["ledger"] + options(input)
                case "set":
                    guard let imdbID = input["imdb_id"] as? String,
                          let season = input["season"] as? Int,
                          let episode = input["episode"] as? Int,
                          let state = input["state"] as? String else {
                        throw InvalidArguments(message: "set requires imdb_id, season, episode, and state.")
                    }
                    return ["ledger", "set", imdbID, String(season), String(episode), state]
                default:
                    throw InvalidArguments(message: "Unknown ledger action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_shelves",
            description: "List library shelves (special-interest folders beside Movies and TV Shows, such as Documentaries), add, change or remove one, or move one library title to a shelf. move shows a preview unless confirm is true. Cargo never overwrites a file.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "add", "set", "remove", "move"]],
                "id": ["type": "string", "description": "Shelf ID for set or remove."],
                "name": ["type": "string", "description": "Shelf name for add or set."],
                "folder": ["type": "string", "description": "One folder name under the library root. Defaults to the name for add."],
                "media": ["type": "string", "enum": ["movies", "tv", "both"], "description": "Which media the shelf takes."],
                "genres": ["type": "array", "items": ["type": "integer", "minimum": 1], "description": "TMDB genre IDs that route new files to the shelf. 99 is Documentary. An empty list clears the rule on set."],
                "symbol": ["type": "string", "description": "SF Symbol name for the shelf in Library on every app, such as music.note. An empty string uses the generic symbol."],
                "show_in_home": ["type": "boolean", "description": "False keeps the shelf's titles out of the iPhone All scope and the Apple TV Home rows On Your Watchlist and Recently Added."],
                "keep_titles": ["type": "boolean", "description": "True exempts the shelf's titles from watched clean-up."],
                "sort": ["type": "string", "enum": ["added", "oldest", "title", "year", "default"], "description": "The shelf's order in Library on every app. default uses each app's own sort."],
                "library_id": ["type": "string", "description": "Library item ID (movie:... or show:...) for move."],
                "shelf": ["type": "string", "description": "Target shelf ID for move, or default for the built-in Movies or TV Shows folder."],
                "confirm": ["type": "boolean", "description": "Set true to carry out a move. Without it, move only previews."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                guard let action = input["action"] as? String else {
                    throw InvalidArguments(message: "action is required.")
                }
                func flags() -> [String] {
                    var result: [String] = []
                    if let name = input["name"] as? String, action == "set" { result += ["--name", name] }
                    if let folder = input["folder"] as? String { result += ["--folder", folder] }
                    if let media = input["media"] as? String { result += ["--media", media] }
                    if let genres = input["genres"] as? [Int] { result += ["--genre", genres.map(String.init).joined(separator: ",")] }
                    if let symbol = input["symbol"] as? String { result += ["--symbol", symbol] }
                    if let home = input["show_in_home"] as? Bool { result += ["--home", home ? "on" : "off"] }
                    if let keep = input["keep_titles"] as? Bool { result += ["--keep", keep ? "on" : "off"] }
                    if let sort = input["sort"] as? String { result += ["--sort", sort] }
                    return result
                }
                switch action {
                case "list":
                    return ["shelves"] + options(input)
                case "add":
                    guard let name = input["name"] as? String else { throw InvalidArguments(message: "add requires name.") }
                    return ["shelves", "add", name] + flags()
                case "set":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "set requires id.") }
                    return ["shelves", "set", id] + flags()
                case "remove":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "remove requires id.") }
                    return ["shelves", "remove", id]
                case "move":
                    guard let item = input["library_id"] as? String, let shelf = input["shelf"] as? String else {
                        throw InvalidArguments(message: "move requires library_id and shelf.")
                    }
                    return ["shelves", "move", item, shelf] + ((input["confirm"] as? Bool) == true ? ["--yes"] : [])
                default:
                    throw InvalidArguments(message: "Unknown shelves action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_theater",
            description: "List, create, update, revoke, or remove private expiring Theater screening links, match a link on TMDB, or check/toggle Tailscale Funnel.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "share", "update", "revoke", "remove", "match", "funnel_status", "funnel_enable", "funnel_disable"]],
                "target": ["type": "string", "description": "Local file path or library item id (movie:... / show:...) for share, or share UUID/token for update/revoke/remove/match."],
                "title": ["type": "string", "description": "Optional display title for share. For match: the title to search on TMDB (the link keeps its own title)."],
                "year": ["type": "integer", "minimum": 1, "description": "Release year to narrow the TMDB search for match."],
                "days": ["type": "integer", "minimum": 0, "description": "Days until link expires (0 for no expiry)."],
                "views": ["type": "integer", "minimum": 0, "description": "Maximum full views allowed (0 for unlimited)."],
                "viewers": ["type": "integer", "minimum": 0, "description": "Maximum unique viewers allowed (0 for unlimited)."],
                "allow_download": ["type": "boolean", "description": "Whether the viewer can download the file."],
                "season": ["type": "integer", "minimum": 1, "description": "Season number when sharing a show library item."],
                "episode": ["type": "integer", "minimum": 1, "description": "Episode number when sharing a show library item."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                guard let action = input["action"] as? String else {
                    throw InvalidArguments(message: "action is required.")
                }
                switch action {
                case "list":
                    return ["theater"] + options(input)
                case "share":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "share requires target.")
                    }
                    var args = ["theater", "share", target]
                    if let title = input["title"] as? String { args += ["--title", title] }
                    if let days = input["days"] as? Int { args += ["--days", String(days)] }
                    if let views = input["views"] as? Int { args += ["--views", String(views)] }
                    if let viewers = input["viewers"] as? Int { args += ["--viewers", String(viewers)] }
                    if let allow = input["allow_download"] as? Bool {
                        args.append(allow ? "--allow-download" : "--no-download")
                    }
                    if let season = input["season"] as? Int { args += ["--season", String(season)] }
                    if let episode = input["episode"] as? Int { args += ["--episode", String(episode)] }
                    return args
                case "update":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "update requires target.")
                    }
                    var args = ["theater", "update", target]
                    if let days = input["days"] as? Int { args += ["--days", String(days)] }
                    if let views = input["views"] as? Int { args += ["--views", String(views)] }
                    if let viewers = input["viewers"] as? Int { args += ["--viewers", String(viewers)] }
                    if let allow = input["allow_download"] as? Bool {
                        args.append(allow ? "--allow-download" : "--no-download")
                    }
                    return args
                case "revoke", "remove":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "\(action) requires target.")
                    }
                    return ["theater", action, target]
                case "match":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "match requires target.")
                    }
                    var args = ["theater", "match", target]
                    if let title = input["title"] as? String, !title.isEmpty { args += ["--title", title] }
                    if let year = input["year"] as? Int { args += ["--year", String(year)] }
                    return args
                case "funnel_status":
                    return ["theater", "funnel", "status"]
                case "funnel_enable":
                    return ["theater", "funnel", "enable"]
                case "funnel_disable":
                    return ["theater", "funnel", "disable"]
                default:
                    throw InvalidArguments(message: "Unknown theater action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_streams",
            description: "Mac CPU and Cargo's share of it (with ffmpeg apart), and every active media stream: title, screen, mode (direct, remux, transcode), delivered rate now, and the source resolution, codec and bitrate.",
            properties: [:],
            required: [],
            arguments: { _ in ["streams"] }
        ),
        Tool(
            name: "cargo_calendar",
            description: "The calendar feed of episodes of followed series and digital releases of Watchlist movies. status lists the feed events and the Watchlist release dates. check reads the release dates from TMDB now (Cargo also checks once a day and posts a notice on the release day). The feed URL holds a token: get it with cargoctl calendar url in a terminal, never through this tool.",
            properties: ["action": ["type": "string", "enum": ["status", "check"]]],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "status"
                guard ["status", "check"].contains(action) else { throw InvalidArguments(message: "action is status or check.") }
                return ["calendar", action]
            }
        ),
        Tool(
            name: "cargo_digest",
            description: "A digest of the last days (7 by default) from Cargo's own data: library titles that landed, episodes of followed series that Cargo downloaded, seasons that started, episodes that air in the next days, Watchlist titles that stream on mz's services now, and the newest unwatched titles that wait on the SSD (with runtime, genres and rating). Use it to write a weekly summary.",
            properties: ["days": ["type": "integer", "minimum": 1, "maximum": 90, "description": "How many days back. 7 by default."]],
            required: [],
            arguments: { input in
                guard let days = input["days"] else { return ["digest"] }
                guard let number = days as? Int else { throw InvalidArguments(message: "days must be an integer.") }
                return ["digest", "--days", String(number)]
            }
        ),
        Tool(
            name: "cargo_film_lists",
            description: "The film lists: Criterion Collection (spine numbers), Letterboxd Top 500 narrative films and IMDb Top 250. list gives each list's film count, fetch date, and how many are in the Library and watched. refresh fetches them again now; it downloads no films. To see the films of a list, use cargo_discover with source list:criterion, list:letterboxd500 or list:imdbTop250.",
            properties: ["action": ["type": "string", "enum": ["list", "refresh"]]],
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "list": return ["film-lists"]
                case "refresh": return ["film-lists", "refresh"]
                default: throw InvalidArguments(message: "action must be list or refresh.")
                }
            }
        ),
        Tool(
            name: "cargo_tonight",
            description: "Picks for tonight from the unwatched movies and series on the SSD that fit the time. Each pick has the runtime (of the movie or the next episode), how many episodes fit, genres, TMDB rating, a score and the reasons. A mood favours some genres: light (comedy, animation, family), tense (thriller, crime, mystery, action), thoughtful (drama, documentary, history), romantic, epic (adventure, fantasy, science fiction, war) or scary (horror). Titles with no known runtime rank lower.",
            properties: [
                "minutes": ["type": "integer", "minimum": 10, "maximum": 600, "description": "The time available, in minutes."],
                "mood": ["type": "string", "enum": ["light", "tense", "thoughtful", "romantic", "epic", "scary"]],
                "limit": ["type": "integer", "minimum": 1, "maximum": 25, "description": "How many picks. 5 by default."]
            ],
            required: ["minutes"],
            arguments: { input in
                guard let minutes = input["minutes"] as? Int else { throw InvalidArguments(message: "minutes is required.") }
                var args = ["tonight", "--minutes", String(minutes)]
                if let mood = input["mood"] as? String { args += ["--mood", mood] }
                if let limit = input["limit"] as? Int { args += ["--limit", String(limit)] }
                return args
            }
        ),
        Tool(
            name: "cargo_youtube_search",
            description: "Search YouTube through the running resident, or read one YouTube link. Returns up to 25 videos with title, channel, duration, upload date and video ID. Needs the Data API key. A repeat query within 24 hours is cached and costs no quota; when the daily quota is used up it says so until midnight Pacific.",
            properties: ["query": ["type": "string", "description": "Search words or a YouTube link."]],
            required: ["query"],
            arguments: { input in
                guard let query = input["query"] as? String else { throw InvalidArguments(message: "query is required.") }
                return ["youtube", "search", query]
            }
        ),
        Tool(
            name: "cargo_youtube_video",
            description: "The details of one YouTube video through the running resident: title, channel and channel ID, upload date, length, view count and description. Costs 1 quota unit (videos.list), cached 24 hours.",
            properties: ["video": ["type": "string", "description": "A YouTube link or an 11-character video ID."]],
            required: ["video"],
            arguments: { input in
                guard let video = input["video"] as? String, !video.isEmpty else { throw InvalidArguments(message: "video is required.") }
                return ["youtube", "video", video]
            }
        ),
        Tool(
            name: "cargo_youtube_channel",
            description: "One YouTube channel through the running resident: name, handle, subscriber count and its latest uploads (25 per page, newest first) with title, duration, upload date and video ID. Costs 1 to 3 quota units (channels.list, playlistItems.list, videos.list), never search.list, cached 24 hours. Read the next page with the nextPageToken of the answer.",
            properties: [
                "channel": ["type": "string", "description": "A channel ID (UC and 22 characters) or a @handle."],
                "pageToken": ["type": "string", "description": "The nextPageToken of the previous answer. Optional."]
            ],
            required: ["channel"],
            arguments: { input in
                guard let channel = input["channel"] as? String, !channel.isEmpty else { throw InvalidArguments(message: "channel is required.") }
                var command = ["youtube", "channel", channel]
                if let token = input["pageToken"] as? String, !token.isEmpty { command += ["--page", token] }
                return command
            }
        ),
        Tool(
            name: "cargo_youtube_discover",
            description: "The YouTube Discover mix of the running resident (ADR 0003): rows For You, New from Following, Because you watched <channel>, Trending and Picked for You, each video with ID, title, channel, length, upload date and source. The resident builds the mix from channel feeds, Trending and seeds, with no Google account, and refreshes every 3 hours. The answer shows the quota units used today of the 1,500 budget, and a note when the budget is used up. Needs the Data API key.",
            properties: [
                "row": ["type": "string", "description": "One row ID: for-you, following, trending, picked or because-<channel ID>. Optional."],
                "refresh": ["type": "boolean", "description": "Rebuild the feeds first. Costs quota. Optional."]
            ],
            required: [],
            arguments: { input in
                var command = ["youtube", "discover"]
                if let row = input["row"] as? String, !row.isEmpty { command += ["--row", row] }
                if input["refresh"] as? Bool == true { command.append("--refresh") }
                return command
            }
        ),
        Tool(
            name: "cargo_youtube_seeds",
            description: "The YouTube Discover seeds of the running resident: topics, channels and playlists that are injected into the mix, each with ID, weight (normal or boost) and end date, and the quota units they cost per day (a topic costs 100 units a day, a channel or playlist 8, of the 1,500 budget).",
            properties: [:],
            required: [],
            arguments: { _ in ["youtube", "seeds"] }
        ),
        Tool(
            name: "cargo_youtube_seed_add",
            description: "Add a seed to YouTube Discover: a topic (search text), a @handle or channel link, or a playlist link. The same seed again edits its options. A topic costs 100 quota units a day.",
            properties: [
                "seed": ["type": "string", "description": "A topic, a @handle, a channel ID or link, or a playlist link."],
                "boost": ["type": "boolean", "description": "Double the weight of the seed. Optional."],
                "until": ["type": "string", "description": "Last day, YYYY-MM-DD. Optional."],
                "min_duration_seconds": ["type": "integer", "description": "Minimum video duration in seconds. Optional."],
                "allow_back_catalog": ["type": "boolean", "description": "Keep back-catalog items older than 60 days. Optional."]
            ],
            required: ["seed"],
            arguments: { input in
                guard let seed = input["seed"] as? String, !seed.isEmpty else { throw InvalidArguments(message: "seed is required.") }
                var command = ["youtube", "seed", "add", seed]
                if input["boost"] as? Bool == true { command.append("--boost") }
                if let until = input["until"] as? String, !until.isEmpty { command += ["--until", until] }
                if let minDuration = input["min_duration_seconds"] as? Int, minDuration > 0 {
                    command += ["--min-duration", String(minDuration)]
                }
                if input["allow_back_catalog"] as? Bool == true { command.append("--back-catalog") }
                return command
            }
        ),
        Tool(
            name: "cargo_youtube_seed_remove",
            description: "Remove a YouTube Discover seed by the ID that cargo_youtube_seeds lists.",
            properties: ["id": ["type": "string", "description": "The seed ID."]],
            required: ["id"],
            arguments: { input in
                guard let id = input["id"] as? String, !id.isEmpty else { throw InvalidArguments(message: "id is required.") }
                return ["youtube", "seed", "remove", id]
            }
        ),
        Tool(
            name: "cargo_youtube_feedback",
            description: "Tell YouTube Discover what you think of a video. not-interested hides the video for good, fewer-channel halves the weight of its channel, more raises the weight of its channel. The signal stays on the resident.",
            properties: [
                "video": ["type": "string", "description": "A YouTube link or an 11-character video ID."],
                "action": ["type": "string", "enum": ["not-interested", "fewer-channel", "more"], "description": "The feedback."]
            ],
            required: ["video", "action"],
            arguments: { input in
                guard let video = input["video"] as? String, !video.isEmpty else { throw InvalidArguments(message: "video is required.") }
                guard let action = input["action"] as? String, !action.isEmpty else { throw InvalidArguments(message: "action is required.") }
                return ["youtube", "feedback", video, action]
            }
        ),
        Tool(
            name: "cargo_youtube_play",
            description: "Play a YouTube video now, with no download. The resident reads the video with yt-dlp and streams it through ffmpeg as HLS. Give a screen name or ID (from cargo_players) and that screen plays it, like a Library item. Without a screen the resident opens a session and returns it. A live, members-only or login-only video is refused. Needs yt-dlp and ffmpeg on the resident. The stream saves no position and no viewing event.",
            properties: [
                "video": ["type": "string", "description": "A YouTube link or an 11-character video ID."],
                "screen": ["type": "string", "description": "Screen name or ID from cargo_players. Optional."]
            ],
            required: ["video"],
            arguments: { input in
                guard let video = input["video"] as? String, !video.isEmpty else { throw InvalidArguments(message: "video is required.") }
                var command = ["youtube", "play", video]
                if let screen = input["screen"] as? String, !screen.isEmpty { command += ["--screen", screen] }
                return command
            }
        ),
        Tool(
            name: "cargo_youtube_get",
            description: "Download one YouTube video into the YouTube shelf of the running resident, with yt-dlp, one job at a time. Takes a YouTube link or the 11-character video ID. It returns the queued job. Read progress with cargo_youtube_jobs. It refuses live streams, members-only videos and videos that need a login. A failure from an old yt-dlp says to run brew upgrade yt-dlp.",
            properties: ["video": ["type": "string", "description": "A YouTube link or a video ID."]],
            required: ["video"],
            arguments: { input in
                guard let video = input["video"] as? String else { throw InvalidArguments(message: "video is required.") }
                return ["youtube", "get", video]
            }
        ),
        Tool(
            name: "cargo_youtube_follow",
            description: "Follow a YouTube channel on the running resident. Cargo downloads its 5 newest uploads, then checks the channel every 3 hours and downloads new uploads (1 quota unit a check, never search.list). Watched clean-up removes them like any YouTube video; Keep Forever exempts. Takes a channel ID or a @handle. Returns the followed channel.",
            properties: ["channel": ["type": "string", "description": "A channel ID (UC and 22 characters) or a @handle."]],
            required: ["channel"],
            arguments: { input in
                guard let channel = input["channel"] as? String else { throw InvalidArguments(message: "channel is required.") }
                return ["youtube", "follow", channel]
            }
        ),
        Tool(
            name: "cargo_youtube_unfollow",
            description: "Stop following a YouTube channel. Videos that Cargo already downloaded stay. Takes a channel ID or a @handle.",
            properties: ["channel": ["type": "string", "description": "A channel ID or a @handle."]],
            required: ["channel"],
            arguments: { input in
                guard let channel = input["channel"] as? String else { throw InvalidArguments(message: "channel is required.") }
                return ["youtube", "unfollow", channel]
            }
        ),
        Tool(
            name: "cargo_youtube_following",
            description: "The YouTube channels that the resident follows: name, handle, when the last check ran and the error of a failed check.",
            properties: [:],
            required: [],
            arguments: { _ in ["youtube", "following"] }
        ),
        Tool(
            name: "cargo_youtube_jobs",
            description: "The YouTube download jobs of the running resident, newest first: video title, state (queued, running, done, failed), progress from 0 to 1, and the error of a failed job.",
            properties: [:],
            required: [],
            arguments: { _ in ["youtube", "jobs"] }
        ),
        Tool(
            name: "cargo_youtube_status",
            description: "The YouTube setup on the resident: whether the Data API key is set (never the key), and whether yt-dlp, deno and ffmpeg are found, with the yt-dlp version. Says what is missing and the command that fixes it.",
            properties: [:],
            required: [],
            arguments: { _ in ["youtube", "status"] }
        ),
        Tool(
            name: "cargo_players",
            description: "The player state of every connected screen (Apple TV, iPhone): status, title, position, tracks and the screen ID.",
            properties: listOptions,
            required: [],
            arguments: { input in ["players"] + options(input) }
        ),
        Tool(
            name: "cargo_player_commands",
            description: "The player commands of the last minutes, oldest first: screen, sender, time and status. Status is pending, delivered (the screen took it; acknowledgedAt is set when the screen confirmed it) or expired (no screen took it in 60 s, so the controller shows that the screen did not respond).",
            properties: listOptions,
            required: [],
            arguments: { input in ["players", "commands"] + options(input) }
        ),
        Tool(
            name: "cargo_player",
            description: "Send one player command to a screen by name or ID. The screen takes it within a second or the command expires after 60 s. Read the result with cargo_players, and the delivery with cargo_player_commands.",
            properties: [
                "screen": ["type": "string", "description": "Screen name or ID from cargo_players."],
                "action": ["type": "string", "enum": ["play", "pause", "resume", "seek", "skip", "subtitle", "audio", "next", "stop", "volume-up", "volume-down", "mute", "unmute", "sleep", "use-subtitle"]],
                "item": ["type": "string", "description": "For play: a Library ID (movie:... / show:...), an IMDb ID, a typed TMDB key or a title name. Without season and episode a series plays its next unwatched episode and a title resumes at its saved position. A name that matches more than one title sends nothing and returns the candidates."],
                "season": ["type": "integer", "minimum": 1, "description": "Season for play, with episode."],
                "episode": ["type": "integer", "minimum": 1, "description": "Episode for play, with season."],
                "start_at": ["type": "string", "description": "Start time for play, in seconds, mm:ss or h:mm:ss."],
                "seconds": ["type": "string", "description": "Time for seek (seconds, mm:ss or h:mm:ss) or offset for skip (negative goes back)."],
                "track": ["type": "string", "description": "Track ID for subtitle or audio. Use off for subtitle to hide subtitles."],
                "timer": ["type": "string", "description": "For sleep: minutes (1 to 600), end for the end of the episode, or off."],
                "language": ["type": "string", "description": "OpenSubtitles language code for use-subtitle, such as en or pt-br."]
            ],
            required: ["screen", "action"],
            arguments: { input in
                guard let screen = input["screen"] as? String, let action = input["action"] as? String else {
                    throw InvalidArguments(message: "screen and action are required.")
                }
                func text(_ key: String) -> String? {
                    if let value = input[key] as? String { return value }
                    if let value = input[key] as? Int { return String(value) }
                    if let value = input[key] as? Double { return String(value) }
                    return nil
                }
                var args = ["player", screen]
                switch action {
                case "play":
                    guard let item = text("item") else { throw InvalidArguments(message: "play requires item.") }
                    args += ["play", item]
                    if let season = text("season"), let episode = text("episode") { args += [season, episode] }
                    else if text("season") != nil || text("episode") != nil {
                        throw InvalidArguments(message: "play needs season and episode together.")
                    }
                    if let start = text("start_at") { args.append(start) }
                case "seek", "skip":
                    guard let seconds = text("seconds") else { throw InvalidArguments(message: "\(action) requires seconds.") }
                    args += [action, seconds]
                case "subtitle", "audio":
                    guard let track = text("track") else { throw InvalidArguments(message: "\(action) requires track.") }
                    args += [action, track]
                case "sleep":
                    guard let timer = text("timer") else { throw InvalidArguments(message: "sleep requires timer.") }
                    args += ["sleep", timer]
                case "volume-up":
                    args += ["volume", "up"]
                case "volume-down":
                    args += ["volume", "down"]
                case "use-subtitle":
                    guard let language = text("language") else { throw InvalidArguments(message: "use-subtitle requires language.") }
                    args += ["use-subtitle", language]
                case "pause", "resume", "next", "stop", "mute", "unmute":
                    args.append(action)
                default:
                    throw InvalidArguments(message: "Unknown player action \(action).")
                }
                return args
            }
        ),
        Tool(
            name: "cargo_handoff",
            description: "Move what one screen plays to another screen at the same position, then stop the source screen.",
            properties: [
                "from": ["type": "string", "description": "Source screen name or ID from cargo_players."],
                "to": ["type": "string", "description": "Target screen name or ID."]
            ],
            required: ["from", "to"],
            arguments: { input in
                guard let from = input["from"] as? String, let to = input["to"] as? String else {
                    throw InvalidArguments(message: "from and to are required.")
                }
                return ["handoff", from, to]
            }
        ),
        Tool(
            name: "cargo_pairing",
            description: "Screens (Apple TV) that wait to join, each with a 6-digit code and a name. Pass action approve or deny with the code to decide. Without an action it lists the open requests.",
            properties: [
                "action": ["type": "string", "enum": ["list", "approve", "deny"]],
                "code": ["type": "string", "description": "The 6-digit code of the request, for approve or deny."]
            ],
            required: [],
            arguments: { input in
                let action = (input["action"] as? String) ?? "list"
                switch action {
                case "list":
                    return ["pairing"]
                case "approve", "deny":
                    guard let code = input["code"] as? String, !code.isEmpty else {
                        throw InvalidArguments(message: "\(action) requires code.")
                    }
                    return ["pairing", action, code]
                default:
                    throw InvalidArguments(message: "Unknown pairing action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_paired_devices",
            description: "Every paired device with its own token (name, platform, paired and last seen) and the clients that still use the shared resident token. It never shows a token. This tool cannot revoke a device: mz does that in Settings > Devices or with cargoctl devices revoke in a terminal.",
            properties: [:],
            required: [],
            arguments: { _ in ["devices", "paired"] }
        ),
        Tool(
            name: "cargo_screens",
            description: "The Apple TV screens Cargo knows (even when offline): online and suspended state, and the Apple TV that wakes each.",
            properties: listOptions,
            required: [],
            arguments: { input in ["screens"] + options(input) }
        ),
        Tool(
            name: "cargo_wake",
            description: "Wake a screen's Apple TV over Companion and open Cargo on it. Takes a screen name or ID from cargo_screens. The call waits until Companion launches the app, up to about 25 s.",
            properties: [
                "screen": ["type": "string", "description": "Screen name or ID from cargo_screens."]
            ],
            required: ["screen"],
            arguments: { input in
                guard let screen = input["screen"] as? String, !screen.isEmpty else {
                    throw InvalidArguments(message: "screen is required.")
                }
                return ["wake", screen]
            }
        ),
        Tool(
            name: "cargo_sleep",
            description: "Put a screen's Apple TV to sleep over Companion. The TV turns off with it. Takes a screen name or ID from cargo_screens.",
            properties: [
                "screen": ["type": "string", "description": "Screen name or ID from cargo_screens."]
            ],
            required: ["screen"],
            arguments: { input in
                guard let screen = input["screen"] as? String, !screen.isEmpty else {
                    throw InvalidArguments(message: "screen is required.")
                }
                return ["sleep", screen]
            }
        ),
        Tool(
            name: "cargo_state",
            description: "The resident's whole snapshot, including the latest Chill search results. Large; prefer cargo_list.",
            properties: [:],
            required: [],
            arguments: { _ in ["state"] }
        ),
        Tool(
            name: "cargo_local",
            description: "Cargo's state file, with local paths and settings. Without key, it lists the keys and the size of each list.",
            properties: listOptions.merging(["key": ["type": "string"]]) { $1 },
            required: [],
            arguments: { input in
                ["local"] + ((input["key"] as? String).map { [$0] } ?? []) + options(input)
            }
        ),
        Tool(
            name: "cargo_putio",
            description: "Put.io's raw, unfiltered data: a files listing, transfers with error messages, the activity feed, or the trash.",
            properties: listOptions.merging([
                "listing": ["type": "string", "enum": ["files", "transfers", "events", "trash"]],
                "parent_id": ["type": "integer", "description": "Folder to list for files. 0 is the root."]
            ]) { $1 },
            required: ["listing"],
            arguments: { input in
                guard let listing = input["listing"] as? String else { throw InvalidArguments(message: "listing is required.") }
                var arguments = ["putio", listing]
                if listing == "files", let parent = input["parent_id"] as? Int { arguments.append(String(parent)) }
                return arguments + options(input)
            }
        ),
        Tool(
            name: "cargo_refresh",
            description: "Re-list Put.io now. The next cycle queues new media for download.",
            properties: [:],
            required: [],
            arguments: { _ in ["refresh"] }
        ),
        Tool(
            name: "cargo_command",
            description: """
            Send one command to the resident. The object has a type and that type's fields:
            refresh, searchChill {query}, sendChillResult {id},
            sendChillRelease {url, title?}, addTransfer {url}, cancelTransfer {id: int}, retryTransfer {id: int},
            cleanFinishedTransfers, requestExtraction {remoteFileID}, deleteRemoteFile {remoteFileID},
            enqueueLocalSync {remoteFileID}, organizeLocalJob {id: uuid}, skipInboxJob {id: uuid}, organizeInboxItem {id: path inside _Inbox, from cargo_inbox files}, skipInboxItem {id}, replaceInboxItem {id: as organizeInboxItem; the old movie file goes to the macOS Trash}, refreshWatchlist,
            refreshPersonalWatchlist {url?}, clearFailedJobs, clearHistory,
            refreshSubscriptionSchedule,
            addSeriesSubscription {imdbID?, tmdbID?, title, year?, backfill?} (at least one title ID),
            addFeedSubscription {url, title, keywords?, unwantedKeywords?, backfill?}, removeSubscription {id: uuid},
            setSubscriptionPaused {id: uuid, paused}, checkSubscriptions {id?: uuid} (Check now),
            getSeason {subscriptionID: uuid, season} (send the missing aired episodes of a season),
            setSubscriptionQuality {id: uuid, profile?: {preferredResolution, maxSizeBytes, preferredCodec?, topSeedersPoolSize}} (no profile clears it),
            setEpisodeLedgerState {imdbID, season, episode, state}.
            Read the outcome with cargo_list or cargo_state. For addTransfer, sendChillResult and sendChillRelease,
            pass idempotency_key and send the same key on a retry: Cargo then starts the work once.
            The answer holds the transfer or job ID that the command started.
            """,
            properties: [
                "command": ["type": "object", "properties": ["type": ["type": "string"]], "required": ["type"]],
                "idempotency_key": idempotencyKeyProperty
            ],
            required: ["command"],
            arguments: { input in
                guard let command = input["command"] as? [String: Any], command["type"] is String,
                      let data = try? JSONSerialization.data(withJSONObject: command) else {
                    throw InvalidArguments(message: "command must be an object with a type.")
                }
                return ["command", String(decoding: data, as: UTF8.self)] + idempotencyArguments(input)
            }
        ),
        Tool(
            name: "cargo_get",
            description: "Get a movie, a season or one episode into the Library. Finds releases for the title, best first (1080p or 2160p of a sane size, then seeders). Without confirm it only previews the ranked releases and the title's Library state. With confirm it sends the best release (or pick n) to Put.io; Cargo then downloads and organizes it. A movie already in the Library needs force. Follow progress with cargo_activity and cargo_list transfers.",
            properties: [
                "key": ["type": "string", "description": "IMDb ID (tt...) or typed TMDB key (tmdb:movie:603, tmdb:tv:1396)."],
                "season": ["type": "integer", "minimum": 0, "description": "Required for a series."],
                "episode": ["type": "integer", "minimum": 1, "description": "One episode of the season. Omit for the whole season."],
                "pick": ["type": "integer", "minimum": 1, "description": "The release number from the preview. Defaults to 1."],
                "confirm": ["type": "boolean", "description": "Send the release to Put.io. Default false: preview only."],
                "force": ["type": "boolean", "description": "Get a movie again although it is in the Library."]
            ],
            required: ["key"],
            arguments: { input in
                guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                var args = ["get", key]
                if let season = input["season"] as? Int { args += ["--season", String(season)] }
                if let episode = input["episode"] as? Int { args += ["--episode", String(episode)] }
                if let pick = input["pick"] as? Int { args += ["--pick", String(pick)] }
                if input["confirm"] as? Bool == true { args.append("--confirm") }
                if input["force"] as? Bool == true { args.append("--force") }
                return args
            }
        ),
        Tool(
            name: "cargo_library",
            description: "Find library titles by name (find, with ID, kind, path, size and TMDB key), or open one library title (show, with its episodes, title state and file health), or list its media file names and their format (files: the movie or video file, one per episode of a series, no folders; format has resolution, video codec, dynamic range and audio for a movie or an episode), or fix a wrong or missing TMDB match (match: give ref, a TMDB ID, an IMDb ID, or a TMDB or IMDb link; reset true goes back to the automatic lookup). The library ID is what cargo_player play and cargo_playback take.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["find", "show", "files", "match"]],
                "text": ["type": "string", "description": "Part of the title, for find."],
                "id": ["type": "string", "description": "Library ID (movie:... or show:...), for show, files and match."],
                "ref": ["type": "string", "description": "For match: a TMDB ID, an IMDb ID, or a TMDB or IMDb link."],
                "reset": ["type": "boolean", "description": "For match: forget the picked match."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "find":
                    guard let text = input["text"] as? String, !text.isEmpty else { throw InvalidArguments(message: "find needs text.") }
                    return ["library", "find", text] + options(input)
                case "show":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "show needs an id.") }
                    return ["library", "show", id]
                case "files":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "files needs an id.") }
                    return ["library", "files", id]
                case "match":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "match needs an id.") }
                    if input["reset"] as? Bool == true { return ["library", "match", id, "--reset"] }
                    guard let ref = input["ref"] as? String, !ref.isEmpty else {
                        throw InvalidArguments(message: "match needs ref, or reset true.")
                    }
                    return ["library", "match", id, ref]
                default:
                    throw InvalidArguments(message: "action is find, show, files or match.")
                }
            }
        ),
        Tool(
            name: "cargo_history",
            description: "The viewing history: the titles and episodes the person watched, with dates, newest first. Each row has the title, year, key, IMDb ID, season and episode, the watch date, the source (playback or manual) and whether the title is on the SSD now. Use it for what did I watch and for recommendations.",
            properties: listOptions.merging([
                "since": ["type": "string", "description": "An ISO date, or an age like 12h, 3d or 30d. Without it, the whole history."]
            ]) { $1 },
            required: [],
            arguments: { input in
                var args = ["watched"]
                if let since = input["since"] as? String { args += ["--since", since] }
                return args + options(input)
            }
        ),
        Tool(
            name: "cargo_activity",
            description: "What happened, newest first: downloads, organized files, subtitles, stuck or failed transfers, clean-up moves. Use it to tell whether a Get finished. 24 hours by default.",
            properties: listOptions.merging([
                "since": ["type": "string", "description": "An ISO date, or an age like 30m, 12h or 3d."],
                "warnings_only": ["type": "boolean", "description": "Only entries that are not a success."]
            ]) { $1 },
            required: [],
            arguments: { input in
                var args = ["activity"]
                if let since = input["since"] as? String { args += ["--since", since] }
                if input["warnings_only"] as? Bool == true { args.append("--warnings") }
                return args + options(input)
            }
        ),
        Tool(
            name: "cargo_playback",
            description: "Diagnose playback. check opens a real playback session for a library title, makes its first media piece the way a screen gets it, decodes it with ffmpeg and returns the codecs, the stream mode (direct, vod-hls for copied H.264, vod-hls-fmp4 for copied HEVC, vod-hls-dovi for copied Dolby Vision, hls, transcode) as a current iPhone or Apple TV gets it (legacy: as an older client that copies only H.264), the decode problems and the recent player errors for that title. errors lists the last player failures the screens reported, with error domain and code. report sums the finished sessions since a time (default 7 days): start time median and p95, stalls per hour, errors, and the worst sessions. previews with an id queues the seek previews of that movie or episode (one frame every 10 s for the Apple TV and iPhone scrubbers; the job runs when no stream plays) and answers ready, queued, making or unavailable; without an id it returns the job status. soak opens real sessions and fetches them the way AVPlayer does (first segments, segments at playback speed, seeks to 25, 50 and 90 percent), times every request and flags requests over 2 s and past the 4 s player limit; without ids it picks one Library title per stream mode. player: true also plays each title in Apple's own player on this Mac, muted, at the start and after a seek to the middle, and marks a title failing when that player rejects it.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["check", "errors", "report", "previews", "soak"]],
                "id": ["type": "string", "description": "Library ID, for check and previews."],
                "ids": ["type": "array", "items": ["type": "string"], "description": "For soak: Library IDs. Without them, one title per stream mode."],
                "capabilities": ["type": "string", "enum": ["appletv", "iphone", "legacy"], "description": "For soak: the player to play as. Default appletv."],
                "paced": ["type": "number", "minimum": 0, "maximum": 3600, "description": "For soak: seconds at playback speed per title. Default 30."],
                "player": ["type": "boolean", "description": "For soak: also play each title in Apple's own player."],
                "since": ["type": "string", "description": "For report: an ISO date or an age such as 24h or 7d."],
                "season": ["type": "integer", "minimum": 0],
                "episode": ["type": "integer", "minimum": 1],
                "legacy": ["type": "boolean", "description": "For check: play as an older client that sends no decoder list."],
                "audio": ["type": "integer", "minimum": 0, "description": "For check: the audio track of the file to stream, from 0."]
            ]) { $1 },
            required: ["action"],
            arguments: { input in
                switch input["action"] as? String {
                case "errors":
                    return ["playback", "errors"] + options(input)
                case "report":
                    return ["playback", "report"] + ((input["since"] as? String).map { ["--since", $0] } ?? [])
                case "soak":
                    var args = ["playback", "soak"] + (input["ids"] as? [String] ?? [])
                    if let capabilities = input["capabilities"] as? String { args += ["--capabilities", capabilities] }
                    if let paced = input["paced"] as? NSNumber { args += ["--paced", paced.stringValue] }
                    if input["player"] as? Bool == true { args.append("--player") }
                    if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                        args += ["--season", String(season), "--episode", String(episode)]
                    }
                    return args
                case "check":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "check needs an id.") }
                    var args = ["playback", "check", id]
                    if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                        args += ["--season", String(season), "--episode", String(episode)]
                    }
                    if let audio = input["audio"] as? Int { args += ["--audio", String(audio)] }
                    if input["legacy"] as? Bool == true { args.append("--legacy") }
                    return args
                case "previews":
                    guard let id = input["id"] as? String else { return ["previews", "status"] }
                    var args = ["previews", "make", id]
                    if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                        args += ["--season", String(season), "--episode", String(episode)]
                    }
                    return args
                default:
                    throw InvalidArguments(message: "action is check, errors, report, previews or soak.")
                }
            }
        ),
        Tool(
            name: "cargo_markers",
            description: "Show the Skip Intro markers of a library movie or episode: embedded chapters named Intro or Credits, what TheIntroDB.org and IntroDB.app return, and the one set a screen gets (intro, recap, credits, preview, with start and end in seconds and the source). A source answer stays 30 days in the cache. fresh asks the services again.",
            properties: [
                "id": ["type": "string", "description": "Library ID (movie:... / show:...)."],
                "season": ["type": "integer", "minimum": 0],
                "episode": ["type": "integer", "minimum": 1],
                "fresh": ["type": "boolean", "description": "Skip the 30-day cache."]
            ],
            required: ["id"],
            arguments: { input in
                guard let id = input["id"] as? String else { throw InvalidArguments(message: "id is required.") }
                var args = ["markers", id]
                if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                    args += ["--season", String(season), "--episode", String(episode)]
                }
                if input["fresh"] as? Bool == true { args.append("--fresh") }
                return args
            }
        ),
        Tool(
            name: "cargo_subtitles",
            description: "Search OpenSubtitles for the file of a library movie or episode, or get one result. search returns release names, hash or name match, download counts and file IDs; the language defaults to Cargo's subtitle setting. get downloads one file ID and saves it next to the media file as <name>.<code>.<release>.srt, the folder Fetch Subtitles writes to; the same release replaces its own file, and every screen shows it on the next play. best searches and gets the first result (exact file matches first, then most downloads) in one step and saves it as get does. The resident makes every OpenSubtitles call.",
            properties: [
                "action": ["type": "string", "enum": ["search", "get", "best"]],
                "id": ["type": "string", "description": "Library ID (movie:... / show:...)."],
                "season": ["type": "integer", "minimum": 0],
                "episode": ["type": "integer", "minimum": 1],
                "fileID": ["type": "integer", "minimum": 1, "description": "The file ID of a search result. Required for get."],
                "language": ["type": "string", "description": "OpenSubtitles language code such as en, nl or pt-br. Optional."]
            ],
            required: ["action", "id"],
            arguments: { input in
                guard let action = input["action"] as? String, ["search", "get", "best"].contains(action) else {
                    throw InvalidArguments(message: "Choose search, get or best.")
                }
                guard let id = input["id"] as? String, !id.isEmpty else { throw InvalidArguments(message: "id is required.") }
                var args = ["subtitles", action, id]
                if action == "get" {
                    guard let fileID = input["fileID"] as? Int, fileID > 0 else { throw InvalidArguments(message: "fileID is required for get.") }
                    args.append(String(fileID))
                }
                if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                    args += ["--season", String(season), "--episode", String(episode)]
                }
                if let language = input["language"] as? String, !language.isEmpty { args += ["--lang", language] }
                return args
            }
        ),
        Tool(
            name: "cargo_watched",
            description: "Mark a title, or one episode, watched or unwatched. Watched removes the title from the Watchlist and starts its clean-up wait.",
            properties: [
                "key": ["type": "string", "description": "Typed TMDB key, such as tmdb:movie:603 or tmdb:tv:1396."],
                "season": ["type": "integer", "minimum": 0],
                "episode": ["type": "integer", "minimum": 1],
                "watched": ["type": "boolean", "description": "Default true. false marks it unwatched."]
            ],
            required: ["key"],
            arguments: { input in
                guard let key = input["key"] as? String else { throw InvalidArguments(message: "key is required.") }
                var args = ["watched", "set", key]
                if let season = input["season"] as? Int, let episode = input["episode"] as? Int {
                    args += [String(season), String(episode)]
                }
                if input["watched"] as? Bool == false { args.append("--unwatched") }
                return args
            }
        ),
        Tool(
            name: "cargo_viewing_entry",
            description: "Correct or remove one viewing history entry (IDs from cargoctl personal-catalog or cargo_state, personalCatalog.viewingHistory). date sets the watch date of that entry. remove deletes it. Other watches of the title, the watched state and the Library stay.",
            properties: [
                "action": ["type": "string", "enum": ["date", "remove"]],
                "id": ["type": "string", "description": "The viewing event ID."],
                "date": ["type": "string", "description": "date: an ISO date, such as 2026-11-30 or 2026-11-30T20:00:00Z."]
            ],
            required: ["action", "id"],
            arguments: { input in
                guard let action = input["action"] as? String, let id = input["id"] as? String else {
                    throw InvalidArguments(message: "action and id are required.")
                }
                switch action {
                case "remove": return ["watched", "remove", id]
                case "date":
                    guard let date = input["date"] as? String else { throw InvalidArguments(message: "date is required.") }
                    return ["watched", "date", id, date]
                default: throw InvalidArguments(message: "action is date or remove.")
                }
            }
        ),
        Tool(
            name: "cargo_diary",
            description: "The viewing diary, built from the viewing history. list returns watches newest first with the watch date, a rewatch flag and the person's one-line note (optional year and limit). year returns the year in review: watches, titles, rewatches, hours (only watches with a known runtime), watches per month, most watched titles and documentary against other (genres come from titles on the SSD). It lists the stats the data cannot support (top directors, together against solo). note sets or clears the one-line note of a title (give text, or clear true). export returns the whole file as plain JSON or as a Letterboxd import CSV (movies only) in the content field.",
            properties: [
                "action": ["type": "string", "enum": ["list", "year", "note", "export"]],
                "year": ["type": "integer", "description": "list and export: only this calendar year. year: the year, default this year."],
                "limit": ["type": "integer", "minimum": 1, "description": "list: at most this many watches."],
                "key": ["type": "string", "description": "note: typed TMDB key, such as tmdb:movie:603."],
                "text": ["type": "string", "description": "note: one line, up to 280 characters."],
                "clear": ["type": "boolean", "description": "note: remove the note."],
                "format": ["type": "string", "enum": ["json", "letterboxd"], "description": "export: default json."]
            ],
            required: ["action"],
            arguments: { input in
                let year = (input["year"] as? Int).map { String($0) }
                switch input["action"] as? String {
                case "list":
                    var args = ["diary"]
                    if let year { args += ["--year", year] }
                    if let limit = input["limit"] as? Int { args += ["--limit", String(limit)] }
                    return args
                case "year":
                    return ["diary", "year"] + (year.map { [$0] } ?? [])
                case "note":
                    guard let key = input["key"] as? String else { throw InvalidArguments(message: "note needs a key.") }
                    if input["clear"] as? Bool == true { return ["diary", "note", key, "--clear"] }
                    guard let text = input["text"] as? String else { throw InvalidArguments(message: "note needs text or clear.") }
                    return ["diary", "note", key, text]
                case "export":
                    var args = ["diary", "export", "--format", (input["format"] as? String) ?? "json"]
                    if let year { args += ["--year", year] }
                    return args
                default:
                    throw InvalidArguments(message: "action is list, year, note or export.")
                }
            }
        ),
        Tool(
            name: "cargo_trash",
            description: "Move a library title to the Trash in two steps. prepare returns a plan (title, series or movie, Theater links that protect it) and moves nothing. confirm moves the planned title through the trash queue, with Cargo's undo wait. cancel stops a pending request (IDs from cargo_list pending-trash or cargo_cleanup).",
            properties: [
                "action": ["type": "string", "enum": ["prepare", "confirm", "cancel"]],
                "id": ["type": "string", "description": "prepare: library ID. confirm: plan ID. cancel: request ID."]
            ],
            required: ["action", "id"],
            arguments: { input in
                guard let action = input["action"] as? String, let id = input["id"] as? String else {
                    throw InvalidArguments(message: "action and id are required.")
                }
                switch action {
                case "prepare": return ["trash", id]
                case "confirm", "cancel": return ["trash", action, id]
                default: throw InvalidArguments(message: "action is prepare, confirm or cancel.")
                }
            }
        ),
        Tool(
            name: "cargo_transfer",
            description: "Retry or cancel one Put.io transfer (IDs from cargo_list transfers), or add one from a magnet link or torrent URL. clean clears the finished transfers. For a title, prefer cargo_get: it finds and ranks the release.",
            properties: [
                "action": ["type": "string", "enum": ["retry", "cancel", "add", "clean"]],
                "id": ["type": "integer", "description": "For retry and cancel."],
                "url": ["type": "string", "description": "Magnet link or torrent URL, for add."],
                "idempotency_key": idempotencyKeyProperty
            ],
            required: ["action"],
            arguments: { input in
                let action = input["action"] as? String
                if action == "clean" { return ["transfer", "clean"] }
                if action == "add" {
                    guard let url = input["url"] as? String else { throw InvalidArguments(message: "add needs a url.") }
                    return ["transfer", "add", url] + idempotencyArguments(input)
                }
                guard let action, let id = input["id"] as? Int else {
                    throw InvalidArguments(message: "retry and cancel need an id.")
                }
                return ["transfer", action, String(id)]
            }
        ),
        Tool(
            name: "cargo_send_release",
            description: "Send one release link to Put.io through the resident, such as a link from cargo_search_releases. For a title, prefer cargo_get: it finds and ranks the release. With watchlist_imdb_id, Cargo follows the Get of that Watchlist title until it lands in the Library.",
            properties: [
                "link": ["type": "string", "description": "Magnet link or http(s) URL of the release."],
                "title": ["type": "string", "description": "Release name for History."],
                "watchlist_imdb_id": ["type": "string", "description": "IMDb ID of a Watchlist title, such as tt0133093."],
                "idempotency_key": idempotencyKeyProperty
            ],
            required: ["link"],
            arguments: { input in
                guard let link = input["link"] as? String else { throw InvalidArguments(message: "link is required.") }
                var args = ["send-release", link]
                if let title = input["title"] as? String { args += ["--title", title] }
                if let imdbID = input["watchlist_imdb_id"] as? String { args += ["--watchlist", imdbID] }
                return args + idempotencyArguments(input)
            }
        ),
        Tool(
            name: "cargo_inbox",
            description: "The Inbox on the resident: downloaded files that wait for organization, that download or that failed. files lists the files in _Inbox that no job covers, such as a file an extension put there. organize moves one waiting file into the library (its shelf, Movies or TV Shows). skip moves one waiting file to the macOS Trash and removes its entry (no undo from here). organize and skip take a job UUID from list, or the id of a file from files. clear_failed removes the failed entries. scan looks at the Inbox now, organizes what the settings allow and returns what it organized, what waits and what failed.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "files", "scan", "organize", "replace", "skip", "clear_failed"]],
                "id": ["type": "string", "description": "Inbox entry UUID from list, or the id of an other file from files. Required for organize, replace and skip."]
            ]) { $1 },
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                switch action {
                case "list":
                    return ["inbox"] + options(input)
                case "files":
                    return ["inbox", "files"] + options(input)
                case "scan":
                    return ["inbox", "scan"]
                case "organize":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "organize requires id.") }
                    return ["inbox", "organize", id]
                case "replace":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "replace requires id.") }
                    return ["inbox", "replace", id]
                case "skip":
                    guard let id = input["id"] as? String else { throw InvalidArguments(message: "skip requires id.") }
                    return ["inbox", "skip", id]
                case "clear_failed":
                    return ["inbox", "clear-failed"]
                default:
                    throw InvalidArguments(message: "Unknown inbox action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_extensions",
            description: "The cargo.ext.v1 extensions on the resident: local HTTP services that add Discover destinations, catalogs, video sources, title actions, jobs and hooks. list returns each extension with its online state and capabilities, never a URL or a token. refresh reads manifests and jobs again. add registers a local extension without a token. destination opens an extension destination page. catalog reads one page of an extension catalog. video_feed, video_search, and video_channel read a declared video source. options and run inspect or invoke a title action.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "refresh", "add", "destination", "catalog", "video_feed", "video_search", "video_channel", "options", "run"]],
                "id": ["type": "string", "description": "Extension ID. Optional for refresh."],
                "url": ["type": "string", "description": "Extension base URL. Required for add."],
                "target": ["type": "string", "description": "<extID>:<destID> for destination, <extID>:<catalogID> for catalog, <extID>:<sourceID> for video actions, <extID>:<actionID> for options and run."],
                "collection_id": ["type": "string", "description": "Optional collection ID for destination."],
                "facets": ["type": "object", "additionalProperties": ["type": "string"], "description": "Optional facet filter map for destination."],
                "sort": ["type": "string", "description": "Optional sort ID for destination."],
                "surprise": ["type": "boolean", "description": "When true on destination, return one Surprise item."],
                "kind": ["type": "string", "enum": ["movie", "tv"], "description": "Media type. Default movie for catalog; required for options and run."],
                "page": ["type": "integer", "description": "Catalog page, from 1."],
                "cursor": ["type": "string", "description": "Pagination cursor for destination, video_feed, video_search, or video_channel."],
                "query": ["type": "string", "description": "Search query for destination or video_search."],
                "channel_id": ["type": "string", "description": "Channel ID for video_channel."],
                "tmdb_id": ["type": "integer"],
                "imdb_id": ["type": "string", "description": "IMDb ID such as tt0063350."],
                "title": ["type": "string"],
                "year": ["type": "integer"],
                "season": ["type": "integer"],
                "episode": ["type": "integer"],
                "option": ["type": "string", "description": "Option ID from options. For run of a picker action."]
            ]) { $1 },
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                switch action {
                case "list":
                    return ["extensions", "list"] + options(input)
                case "refresh":
                    return ["extensions", "refresh"] + ((input["id"] as? String).map { [$0] } ?? []) + options(input)
                case "add":
                    guard let url = input["url"] as? String, !url.isEmpty else { throw InvalidArguments(message: "add requires url.") }
                    return ["extensions", "add", url]
                case "destination":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "destination requires target.")
                    }
                    var args = ["extensions", "destination", target]
                    if let cid = input["collection_id"] as? String, !cid.isEmpty { args += ["--collection", cid] }
                    if let facets = input["facets"] as? [String: Any] {
                        for (k, v) in facets.sorted(by: { $0.key < $1.key }) {
                            if let text = v as? String, !text.isEmpty { args += ["--facet", "\(k)=\(text)"] }
                        }
                    }
                    if let sort = input["sort"] as? String, !sort.isEmpty { args += ["--sort", sort] }
                    if let query = input["query"] as? String, !query.isEmpty { args += ["--query", query] }
                    if let cursor = input["cursor"] as? String, !cursor.isEmpty { args += ["--cursor", cursor] }
                    if input["surprise"] as? Bool == true { args.append("--surprise") }
                    return args
                case "video_feed":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "video_feed requires target.")
                    }
                    var args = ["extensions", "video-feed", target]
                    if let cursor = input["cursor"] as? String, !cursor.isEmpty { args += ["--cursor", cursor] }
                    return args + options(input)
                case "video_search":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "video_search requires target.")
                    }
                    guard let query = input["query"] as? String, !query.isEmpty else {
                        throw InvalidArguments(message: "video_search requires query.")
                    }
                    var args = ["extensions", "video-search", target, query]
                    if let cursor = input["cursor"] as? String, !cursor.isEmpty { args += ["--cursor", cursor] }
                    return args + options(input)
                case "video_channel":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "video_channel requires target.")
                    }
                    guard let channelID = input["channel_id"] as? String, !channelID.isEmpty else {
                        throw InvalidArguments(message: "video_channel requires channel_id.")
                    }
                    var args = ["extensions", "video-channel", target, channelID]
                    if let cursor = input["cursor"] as? String, !cursor.isEmpty { args += ["--cursor", cursor] }
                    return args + options(input)
                case "catalog", "options", "run":
                    guard let target = input["target"] as? String, !target.isEmpty else {
                        throw InvalidArguments(message: "\(action) requires target.")
                    }
                    if action == "catalog" {
                        var args = ["extensions", "catalog", target, input["kind"] as? String ?? "movie"]
                        if let page = input["page"] as? Int { args += ["--page", String(page)] }
                        return args + options(input)
                    }
                    guard let kind = input["kind"] as? String else { throw InvalidArguments(message: "\(action) requires kind.") }
                    var args = ["extensions", action, target, kind]
                    for (key, flag) in [("tmdb_id", "--tmdb"), ("year", "--year"), ("season", "--season"), ("episode", "--episode")] {
                        if let value = input[key] as? Int { args += [flag, String(value)] }
                    }
                    for (key, flag) in [("imdb_id", "--imdb"), ("title", "--title")] {
                        if let value = input[key] as? String, !value.isEmpty { args += [flag, value] }
                    }
                    if action == "run", let option = input["option"] as? String, !option.isEmpty { args += ["--option", option] }
                    return args
                default:
                    throw InvalidArguments(message: "Unknown extensions action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_jobs",
            description: "The jobs that the resident's extensions report (imports, syncs), active first, each with its extension, state, progress and the actions it allows. retry, cancel and remove send that action for one job to its extension. These are not the Put.io Inbox jobs: cargo_inbox lists those.",
            properties: listOptions.merging([
                "action": ["type": "string", "enum": ["list", "retry", "cancel", "remove"]],
                "job": ["type": "string", "description": "<extID>:<jobID> from list. Required for retry, cancel and remove."]
            ]) { $1 },
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "list"
                switch action {
                case "list":
                    return ["extensions", "jobs"] + options(input)
                case "retry", "cancel", "remove":
                    guard let job = input["job"] as? String, !job.isEmpty else {
                        throw InvalidArguments(message: "\(action) requires job.")
                    }
                    return ["extensions", "job", job, action]
                default:
                    throw InvalidArguments(message: "Unknown jobs action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_settings",
            description: "Resident settings: library folder, Inbox folder, Put.io refresh, IMDb watchlist link, automation, subtitles, clean-up rules, notifications and Theater defaults. read returns every setting and, for each token, key and password, only set or not set. keys lists the names and the values each takes. set changes one setting and refuses a bad value. This tool cannot read or change a secret: mz sets those with cargoctl settings secret in a terminal.",
            properties: [
                "action": ["type": "string", "enum": ["read", "keys", "set"]],
                "key": ["type": "string", "description": "Setting name from keys, such as cleanup.wait-days. Required for set."],
                "value": ["type": "string", "description": "New value. on or off for a switch. Required for set."]
            ],
            required: [],
            arguments: { input in
                let action = input["action"] as? String ?? "read"
                switch action {
                case "read": return ["settings"]
                case "keys": return ["settings", "keys"]
                case "set":
                    guard let key = input["key"] as? String else { throw InvalidArguments(message: "set requires key.") }
                    let value: String
                    switch input["value"] {
                    case let text as String: value = text
                    case let flag as Bool: value = flag ? "on" : "off"
                    case let number as Int: value = String(number)
                    default: throw InvalidArguments(message: "set requires value.")
                    }
                    return ["settings", "set", key, value]
                default:
                    throw InvalidArguments(message: "Unknown settings action \(action).")
                }
            }
        ),
        Tool(
            name: "cargo_logs",
            description: "Cargo's unified log for the last n minutes.",
            properties: ["minutes": ["type": "integer", "minimum": 1, "default": 60]],
            required: [],
            arguments: { input in ["logs", String(input["minutes"] as? Int ?? 60)] }
        )
    ] }

    static var toolNames: [String] {
        tools.map(\.name)
    }

    static func cliArguments(forTool name: String, input: [String: Any]) throws -> [String] {
        guard let tool = tools.first(where: { $0.name == name }) else {
            throw InvalidArguments(message: "Unknown tool \(name).")
        }
        return try tool.arguments(input)
    }

    private static func options(_ input: [String: Any]) -> [String] {
        var arguments: [String] = []
        if let grep = input["grep"] as? String { arguments += ["--grep", grep] }
        if let limit = input["limit"] as? Int { arguments += ["--limit", String(limit)] }
        return arguments
    }

    // MARK: - JSON-RPC

    private static func serve() async {
        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                guard let data = line.data(using: .utf8),
                      let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    write(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                    continue
                }
                // A message without an id is a notification and gets no reply.
                guard let id = message["id"] else { continue }
                write(await reply(id: id, method: message["method"] as? String, params: message["params"] as? [String: Any] ?? [:]))
            }
        } catch {
            FileHandle.standardError.write(Data("cargo-mcp: \(error.localizedDescription)\n".utf8))
        }
    }

    private static func reply(id: Any, method: String?, params: [String: Any]) async -> [String: Any] {
        var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            response["result"] = [
                "protocolVersion": params["protocolVersion"] as? String ?? protocolVersion,
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "cargo", "version": version],
                "instructions": "Cargo is mz's Put.io and media library resident. Cargo must run for every tool except cargo_local, cargo_putio and cargo_logs."
            ]
        case "ping":
            response["result"] = [:]
        case "tools/list":
            response["result"] = ["tools": tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": ["type": "object", "properties": tool.properties, "required": tool.required]
                ]
            }]
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                response["error"] = ["code": -32602, "message": "Unknown tool."]
                return response
            }
            response["result"] = await call(tool, input: params["arguments"] as? [String: Any] ?? [:])
        default:
            response["error"] = ["code": -32601, "message": "Method not found."]
        }
        return response
    }

    private static func call(_ tool: Tool, input: [String: Any]) async -> [String: Any] {
        do {
            let text = try await CargoCLI.output(of: try tool.arguments(input))
            return ["content": [["type": "text", "text": text]], "isError": false]
        } catch let invalid as InvalidArguments {
            return ["content": [["type": "text", "text": invalid.message]], "isError": true]
        } catch {
            return ["content": [["type": "text", "text": CargoCLI.message(for: error)]], "isError": true]
        }
    }

    private static func write(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
