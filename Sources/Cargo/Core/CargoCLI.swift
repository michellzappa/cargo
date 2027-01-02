import AppKit
import CargoRemoteKit
import Foundation

/// Terminal and agent access to Cargo: `Cargo --cli <command>`, installed as
/// `cargoctl`. It runs inside the signed app binary, so it reads the Keychain
/// items without a prompt and no token has to live in a file. It never prints
/// a credential.
enum CargoCLI {
    static var isInvocation: Bool {
        CommandLine.arguments.dropFirst().first == "--cli"
    }

    static func runAndExit() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst(2))
        Task.detached {
            exit(await run(arguments))
        }
        dispatchMain()
    }

    private static let usage = """
    cargoctl: inspect and drive the running Cargo resident. Output is JSON.

      status                   build, Put.io state, disk, counts, key-frame pre-scan progress, Network setting and failed sign-ins
      transfers | files | media | jobs | history | library | watchlist | subscriptions | ledger | theater
                               one list from the resident's snapshot
      theater share <path-or-library-id> [--title <text>] [--days <n>] [--views <n>] [--viewers <n>] [--no-download] [--season <n> --episode <n>]
                               create a private expiring Theater screening link
      theater update <id-or-token> [--days <n>] [--views <n>] [--viewers <n>] [--allow-download|--no-download]
                               update expiry, view limit, viewer cap, or download setting on an existing link
      theater revoke | remove <id-or-token>
                               revoke or delete a Theater link
      theater match <id-or-token> [--title <text>] [--year <n>]
                               set poster, year, overview and rating on a link from TMDB (the link keeps its title)
      theater funnel status | enable | disable
                               inspect or control Tailscale Funnel for Theater
      subscriptions add-series <imdb-id> <tmdb-id> <title> [--year <n>] [--backfill newOnly|currentSeason|all]
                               add a series subscription
      subscriptions add-feed <url> <title> [--keyword <text>] [--unwanted <text>] [--backfill newOnly|currentSeason|all]
                               add a feed subscription
      subscriptions pause | resume | remove <id>
                               pause, resume, or remove a subscription
      subscriptions check [<id>]
                               Check now: read the schedule and the aired episodes of one followed series, or of all,
                               and send each episode that is due through Chill to Put.io. Paused series are skipped.
      subscriptions get-season <id> <season>
                               Get season: send every aired episode of the season that Cargo does not have,
                               one release per episode (never a season pack)
      subscriptions profile <id> [--resolution <r>] [--max-gb <n>] [--codec <c>] [--pool <n>] | --clear
                               set the quality profile of one series (options left out take the defaults:
                               1080p, 4 GB, any codec, pool 3; --max-gb 0 removes the cap), or clear it to
                               use the global profile
      ledger set <imdb-id> <season> <episode> <state>
                               set one episode's state in the ledger
      shelves                  the library shelves beside Movies and TV Shows, with title counts
      shelves add <name> [--folder <name>] [--media movies|tv|both] [--genre <tmdb-id,...>] [--symbol <sf-symbol>]
                               add a shelf. The folder defaults to the name. Genre 99 is Documentary.
      shelves set <id> [--name <text>] [--folder <name>] [--media movies|tv|both] [--genre <tmdb-id,...>] [--symbol <sf-symbol>]
                       [--home on|off] [--keep on|off] [--sort added|oldest|title|year|default]
                               change a shelf. --genre "" clears the routing rule. --symbol "" uses the generic symbol.
                               --home off keeps its titles out of All and the Apple TV Home rows. --keep on exempts
                               its titles from watched clean-up. --sort sets its order in Library on every app.
      shelves remove <id>      remove an empty shelf. Its folder and files stay on the SSD.
      shelves move <library-id> <shelf-id|default> [--yes]
                               preview moving one library title to a shelf. --yes moves it.
                               Cargo never overwrites. It never moves a title a Theater link uses.
      film-lists               the Criterion Collection, Letterboxd Top 500 and IMDb Top 250: films on each list,
                               when Cargo last fetched it, and how many are in the Library and watched
      film-lists refresh       fetch every list now. Nothing is downloaded. Failures show in cargoctl logs.
      disk                     library volume: free and total space, size per shelf, a forecast ("full in about N
                               weeks" or "not filling up"), and the largest titles. The forecast uses the bytes added
                               per day over the last 30 days. Deletes do not lower it. --limit <n> sets how many
                               titles show (20 by default). --grep filters them. theaterCache, vodIndexCache,
                               seekPreviewCache and localVideoArtCache give the path and size of each cache folder
                               in <library>/.cargo-cache (Theater and playback, key-frame index, seek previews,
                               local video thumbnails).
      cleanup [status]         watched clean-up: settings, the titles that are done, and when each leaves the SSD
      cleanup run [--dry-run]  move every due title to the Trash now, through the library trash queue.
                               --dry-run lists the titles and moves nothing.
      cleanup keep <library-id>
      cleanup unkeep <library-id>
                               keep a title forever, or let clean-up see it again
      health [--title <id>]    file health: unreadable or cut-short files, a wrong episode, dubbed-only audio and
                               missing subtitles. Cargo probes each library file once, in the background. --title
                               takes a library ID (movie:... or show:...) or a typed TMDB key and shows one title.
      health subtitles <library-id>
                               fetch the missing subtitles of one title, then check its files again
      state                    the whole snapshot
      personal-catalog         watched state, Not Interested marks and viewing history
      title-state <key>        one title's state: Library, stage, Watchlist, watched, Not Interested, series progress
      trivia <imdb-id> [--refresh]
                               the IMDb trivia of one title: text, spoiler flag, category and interest votes.
                               The resident reads the IMDb page in a hidden web view and caches it 7 days
                               (1 hour after a failed read). --refresh reads IMDb again.
      connections <imdb-id> [--refresh]
                               the IMDb movie connections of one title (follows, followed by, references,
                               spoofs, edited into, and so on), grouped by category, each with its IMDb ID.
                               Read and cached like trivia.
      not-interested           titles marked Not Interested, newest first
      not-interested add|remove <typed-tmdb-key>
                               hide a title from Discover, or bring it back. Never starts a download.
      pending-trash            library items waiting to move to Trash
      discover [--kind movie|tv] [--source trending|new|top|my-services|free|for-you|premieres|ontheair|returning|chart:<name>|collection:<id>|list:criterion|list:letterboxd500|list:imdbTop250|streamer:<id>|genre:<id>|company:<id>|person:<id>|network:<id>|extension:<extension id>:<catalog id>]
               [--genre <id>] [--keyword <id>] [--country <ISO>] [--language <ISO>] [--from <year>] [--to <year>] [--min-runtime <min>] [--max-runtime <min>] [--min-rating <x>] [--free] [--sort popularity|rating|newest|oldest] [--hide-library] [--hide-watchlist]
               [--show-watched] [--hide-watched] [--search <text>] [--page <n>]
                               one Discover list. It hides watched and Not Interested titles. --show-watched brings
                               watched ones back. A --search list shows everything. Charts (movies only): moviemeter, top250, rt, trakt, yts
                               A film list (list:...) shows every film in list order unless --sort is set. It takes
                               --genre, --from, --to, --min-rating, --sort, --search, --hide-library, --hide-watchlist
                               and --hide-watched.
      discover streamers [--kind movie|tv]
                               streaming services for the resident's region, with their IDs
      discover networks [--search <text-or-id>]
                               TV networks by country plus custom networks; --search queries TMDB
      discover network add <id> [--name <name>] | remove <id>
                               add or remove a custom TV network by TMDB network ID
      discover keywords <query>
                               search TMDB keywords for --keyword
      discover collections <query>
                               search TMDB movie collections for --source collection:<id>
      discover views | view save <name> [--id <id>] [--pin] [discover flags...] | view remove <id>
                               list, save, or remove saved Discover views
      discover recommendations [--kind movie|tv] [--show-watched]
                               personal recommendations built on the resident from viewing history
      discover destinations    list built-in and extension Discover destinations with their IDs, facets and sorts
      discover destination <id> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]
                               open one Discover destination page, drill into a collection, or pick a Surprise item
      services                 the streaming services mz has, and the choices for the resident's region
      services set <provider-id>
                               add a service. Use IDs from cargoctl services.
      services remove <provider-id>
                               remove a service
      availability <typed-tmdb-key>
                               where one title streams in the resident's region, with mz's services marked
      watchlist-services       per Watchlist title: on my services, not on them, or not streaming
      imdb-lite <title-key>    title details by IMDb ID or typed TMDB ID
      imdb-lite season <tmdb-id> <season>
      imdb-lite search <title-or-id> [--type all|movie|tv] [--page <n>]
      imdb-lite companies <name>
      imdb-lite browse <company-id> [--type all|movie|tv] [--page <n>]
      imdb-lite genres
      imdb-lite genre <genre-id> [--type all|movie|tv] [--page <n>]
      imdb-lite recent [--type movie|tv] [--page <n>] [--show-watched]
      imdb-lite trending [page] | people <name> | person <id>
      imdb-lite bookmarks | save <typed-tmdb-key> | remove <typed-tmdb-key>
      list-import extract <url>              read a list page, match titles, change nothing
      list-import confirm <url> <typed-tmdb-key>...   add reviewed titles to the watchlist
      list-import sources                    list followed list sources
      list-import follow <url> [--name <name>] [--interval daily|weekly|monthly]   follow a list source
      list-import unfollow|pause|resume <id> manage a followed list source
      list-import check [<id>] [--force]     re-import due followed list sources
      quality [show|set ...]                 inspect or update the hardware quality profile
      youtube status           the YouTube setup: whether the API key is set, and whether yt-dlp, deno and ffmpeg are
                               found (with the yt-dlp version). Says what is missing and how to fix it.
      youtube search <query>   search YouTube (or read one YouTube link): title, channel, duration, upload date, video ID.
                               A repeat query within 24 hours costs no quota.
      youtube video <link or id>
                               the video page: title, channel and channel ID, upload date, length, views, description.
                               One videos.list call (1 unit), cached 24 hours.
      youtube channel <id or @handle> [--page <token>]
                               the channel page: name, handle, subscribers and 25 uploads, newest first. Pass the
                               nextPageToken of the answer to --page for the next 25. No search.list, cached 24 hours.
      youtube play <link or id> [--screen <name or id>]
                               stream a YouTube video through the resident (Play now), with no download. With --screen
                               the screen plays it, like a Library item. Without it, cargoctl opens a session on the
                               resident and prints it. Needs yt-dlp and ffmpeg. Saves no position. Plays a live
                               stream too (the session has isLive and no length).
      youtube discover [--row <id>] [--refresh]
                               the YouTube Discover mix: rows (for-you, following, because-<channel ID>, trending,
                               picked) with video ID, title, channel and source. --refresh rebuilds the feeds first.
                               Daily budget 1,500 quota units, shown in the answer. Needs the Data API key.
      youtube feedback <video id> <not-interested|fewer-channel|more>
                               tell Discover what you think of a video. Not interested hides it for good.
      youtube seeds            the Discover seeds (topics, channels, playlists) with weight, end date and the quota they
                               cost per day.
      youtube seed add <topic|@channel|playlist URL> [--boost] [--until <YYYY-MM-DD>]
                               add a seed. The same seed again edits its weight and end date. A topic costs 100 units a
                               day, a channel or playlist 8.
      youtube seed remove <id> remove a seed
      youtube get <link or id> download one YouTube video into the YouTube shelf (yt-dlp, one job at a time). Prints
                               the job. Needs yt-dlp, deno and ffmpeg. Refuses live streams and videos that need a login.
      youtube jobs             the YouTube download jobs, newest first: state, progress and the error of a failed job
      youtube follow <id or @handle>
                               follow a YouTube channel: Cargo downloads its 5 newest uploads, then checks every 3
                               hours (1 quota unit a check, no search.list). Watched clean-up removes them as for
                               any YouTube video. Prints the followed channel.
      youtube unfollow <id or @handle>
                               stop following a channel. Downloaded videos stay.
      youtube following        the followed channels: name, handle, last check and the error of a failed check
      youtube key set          read the YouTube Data API key from stdin and save it in the Keychain: pbpaste | cargoctl youtube key set
      youtube key clear        remove the YouTube Data API key
      devices                  every device: the resident, connected Macs, iPhones and Apple TVs, and offline screens
      devices paired           every paired device with its own token: name, platform, paired and last seen, and the
                               clients that still use the shared resident token. Never prints a token.
      devices revoke <id>      cut one paired device. Its token stops working at once. The others stay connected.
      streams                  Mac CPU and Cargo's share of it (ffmpeg apart), and every active stream: title, screen,
                               mode (direct, remux, transcode), delivered rate now, source resolution, codec and bitrate
      players                  the player state of every connected screen
      players commands         the player commands of the last minutes, oldest first: screen, sender and status
                               (pending, delivered, or expired when the screen did not take it in 60 s)
      player <screen-name-or-id> <play ITEM [S E] [AT] | pause | resume | seek S | skip S | subtitle ID | off | audio ID | next | stop
                               | volume up|down | mute | unmute
                               | sleep M | use-subtitle CODE>
                               send one player command to a screen. Times are seconds, mm:ss or h:mm:ss.
                               ITEM is a Library ID, an IMDb ID, a typed TMDB key or a title name ("Severance").
                               Without S E a series plays its next unwatched episode, and a title starts at its
                               saved position. A name that matches more than one title returns the candidates.
                               sleep takes minutes (1 to 600), end (end of the episode) or off.
                               use-subtitle takes an OpenSubtitles language code (en, pt-br): the screen saves it as its
                               subtitle choice and opens the title again at the same position. Get the file first with
                               cargoctl subtitles get.
      handoff <from> <to>      move what one screen plays to another at the same position, then stop the source
                               The command expires after 60 s if the screen does not take it.
      pairing                  the screens that wait for approval, each with its 6-digit code
      pairing approve <code>   let that screen join. pairing deny <code> turns it away.
      screens                  the Apple TV screens Cargo knows: online state and the Apple TV that wakes each
      wake <screen-name-or-id> wake the screen's Apple TV over Companion and open Cargo on it
      sleep <screen-name-or-id>
                               put the screen's Apple TV to sleep. The TV turns off with it.
      search-releases <query>  search Chill through the resident
      get <title-key> [--season <n> [--episode <n>]] [--pick <n>] [--confirm] [--force]
                               find releases for a title (IMDb ID or typed TMDB key), best first. Without --confirm
                               it only previews. --confirm sends the best release (or --pick n) to Put.io. A movie
                               already in the Library needs --force.
      calendar [status]        the calendar feed: on or off, its events (episodes of followed series, digital releases
                               of Watchlist movies) and the Watchlist release dates. It prints no URL.
      calendar url             the feed URL for Apple Calendar (File, New Calendar Subscription). It holds a read-only
                               feed token and turns the feed on when it is off. Share it only with your own devices.
      calendar rotate          a new feed token and URL. The old URL stops working.
      calendar revoke          turn the feed off. Every feed URL stops working.
      calendar check           read the digital release dates of the Watchlist movies from TMDB now. Cargo also does
                               this once a day, and posts a notice on the day a Watchlist movie is out digitally.
      digest [--days <n>]      what happened in the last days (7 by default): titles that landed, new episodes of
                               followed series, seasons that started, episodes that air soon, Watchlist titles on your
                               services, and the unwatched titles that wait on the SSD
      tonight --minutes <n> [--mood <mood>] [--limit <n>]
                               picks from the unwatched titles on the SSD that fit the time, best first, with runtime,
                               genres, rating and the reasons. Moods: light, tense, thoughtful, romantic, epic, scary.
      library find <text>      library titles whose name contains the text, with IDs, paths and sizes
      library show <library-id>
                               one library title with its title state and file health
      library files <library-id>
                               the media file names of one library title: the file of a movie or video, one file per
                               episode of a series. File names only, no folders.
      library match <library-id> <tmdb-id|imdb-id|link>
                               Fix Match: set the TMDB title of a library movie or series. A rescan keeps it.
      library match <library-id> --reset
                               forget the pick and look the title up by its file title again
      activity [--since <iso-date|12h|3d>] [--warnings]
                               the activity feed (downloads, organizes, failures), newest first. 24 hours by default.
      playback check <library-id> [--season <n> --episode <n>] [--audio <n>] [--legacy]
                               open a real playback session as an iPhone or Apple TV, decode its first media piece,
                               report codecs, mode and errors (--legacy: as an older client, H.264 copy only)
      playback soak [<library-id> ...] [--capabilities appletv|iphone|legacy] [--paced <seconds>] [--player]
                               open real playback sessions and fetch them the way AVPlayer does: the first
                               segments, then segments at playback speed (30 s), then seeks to 25, 50 and 90 %.
                               Times each request, flags requests over 2 s and past the 4 s player limit.
                               Without IDs: one Library title per stream mode. Refuses while a screen plays.
      playback errors          the last player failures the screens reported
      playback report [--since 7d]
                               finished sessions: start time, stalls per hour, errors
      previews make <library-id> [--season <n> --episode <n>]
                               queue the seek previews of a movie or episode: one frame every 10 s that the Apple TV
                               and iPhone scrubbers show. The job runs when no stream plays. The first play of a
                               file queues it too.
      previews status          the seek preview job: waiting files, the file in the making, made and failed counts
      markers <library-id> [--season <n> --episode <n>] [--fresh]
                               the Skip Intro markers of a movie or episode: embedded chapters, TheIntroDB.org
                               and IntroDB.app, and the one set a screen gets. --fresh skips the 30-day cache.
      subtitles search <library-id> [--season <n> --episode <n>] [--lang <code>]
                               search OpenSubtitles for one movie or episode file: release name, hash or name
                               match, downloads, file ID. The language defaults to the subtitle setting.
      subtitles get <library-id> <file-id> [--season <n> --episode <n>] [--lang <code>]
                               get one search result. The resident saves it next to the media file as
                               <name>.<code>.<release>.srt; every screen shows it on the next play.
      subtitles best <library-id> [--season <n> --episode <n>] [--lang <code>]
                               search and get the best result in one step: the first result (exact file match
                               first, then most downloads). The resident saves it as subtitles get does.
      watched [--since <iso-date|12h|3d>]
                               the viewing history: watched titles and episodes with dates, newest first
      watched set <typed-tmdb-key> [S E] [--unwatched]
                               mark a title or one episode watched or unwatched
      watched date <event-id> <iso-date>
                               correct the date of one viewing history entry (IDs from personal-catalog)
      watched remove <event-id>
                               remove one viewing history entry. Other watches of the title stay.
      diary [--year <yyyy>] [--limit <n>]
                               the viewing diary, newest first: watch dates, rewatches and your one-line notes
      diary year [<yyyy>]      year in review: watches, hours (titles with a known runtime), watches per month, most
                               watched, documentary against other. Stats the data cannot support are listed.
      diary note <typed-tmdb-key> <text> | --clear
                               set or clear your one-line note on a title (280 characters)
      diary export [--format json|letterboxd] [--year <yyyy>] [--out <file>]
                               the diary as plain JSON or as a Letterboxd import CSV (movies only)
      trash <library-id>       prepare moving a library title to the Trash. It returns a plan and moves nothing.
      trash confirm <plan-id>  move the title of a prepared plan to the Trash (through the trash queue)
      trash cancel <request-id>
                               cancel a pending trash request
      transfer retry | cancel <transfer-id>
                               retry or cancel one Put.io transfer
      transfer add <magnet-or-url>
                               start a Put.io transfer from a magnet link or a torrent URL
      transfer clean           clear the finished transfers from Put.io
      send-release <magnet or URL> [--title <text>] [--watchlist <imdb-id>]
                               send one release link to Put.io, such as a link from search-releases.
                               --watchlist follows the Get of that Watchlist title.
      inbox                    the files that wait for organization, download or failed
      inbox files              the files in _Inbox that no job covers, such as a file an extension put there
      inbox organize <id>      organize one waiting file into the library (its shelf, Movies or TV Shows).
                               The ID is a job UUID, or the id of a file from inbox files
      inbox replace <id>       a waiting file that is a better release of a movie in the library: the old file
                               goes to the macOS Trash, this one takes its place (same IDs)
      inbox skip <id>          move one waiting file to the macOS Trash and remove its entry (same IDs)
      inbox clear-failed       remove the failed entries
      inbox scan               look at the Inbox now and organize what the settings allow
      extensions [list]        the cargo.ext.v1 extensions on the resident: ID, name, online state, catalogs, title
                               actions, jobs and hooks. Never a URL or a token.
      extensions add <url> [--token] [--allow-remote]
                               read the manifest at the URL (http://127.0.0.1:<port>) and register the extension.
                               --token reads its bearer token from a hidden prompt or from stdin, never from an
                               argument, and saves it in the Keychain. A host that is not this Mac needs --allow-remote.
      extensions remove <id>   remove an extension and delete its token
      extensions refresh [id]  read the manifest and the jobs again, of one extension or of all
      extensions setup-save <id> <stepID>
                               send the field values of one setup step to the extension: one JSON object of
                               strings from a hidden prompt or from stdin, never from an argument
      extensions setup-test <id>
                               ask the extension to run its setup check
      extensions jobs          the jobs the extensions report, active first
      extensions job <extID>:<jobID> retry|cancel|remove
                               send one job action to its extension
      extensions catalog <extID>:<catalogID> [movie|tv] [--page <n>] [--limit <n>]
                               one page of an extension catalog (default movie, page 1, 40 titles)
      extensions destination <extID>:<destID> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]
                               open one extension destination page, drill into a collection, or pick a Surprise item
      extensions options <extID>:<actionID> movie|tv <title flags>
                               the options a picker title action offers for one title
      extensions run <extID>:<actionID> movie|tv <title flags> [--option <id>]
                               run a title action. A picker action needs --option from extensions options.
                               Title flags: --tmdb <id>, --imdb <tt…>, --title <text>, --year <yyyy>,
                               --season <n>, --episode <n>. Give --tmdb, --imdb or --title.
      settings                 every resident setting, and for each secret only "set" or "not set"
      settings keys            the setting and secret names, with the values each takes
      settings set <name> <value>
                               change one setting, such as cleanup.wait-days 14. Cargo refuses a bad value.
      settings secret set <name>
                               save a token, key or password in the Keychain. It reads the value from a hidden
                               prompt or from stdin, never from an argument: pbpaste | cargoctl settings secret set chill-token
      settings secret clear <name>
                               remove a token, key or password
      local [key]              Cargo's state file, with local paths and settings, without secrets
      putio files [parent-id]  Put.io's unfiltered listing, with raw file types
      putio transfers          Put.io's raw transfers, with error messages
      putio events             Put.io's raw activity feed
      putio trash              Put.io's trash, which counts against the quota
      refresh                  re-list Put.io now; the next cycle queues new media
      command '<json>'         any /v1/commands body, such as {"type":"retryTransfer","id":1}
      logs [minutes]           Cargo's unified log, 60 minutes by default

    List options: --grep <text> keeps entries that contain the text;
                  --limit <n> keeps the first n entries.
    Command option: --key <text> sends an idempotency key with a command. Cargo runs a command with
                  one key once for 24 hours, so a retry of transfer add, send-release or command
                  starts no second transfer. The answer names the transfer or job it started.
    """

    private static let snapshotLists = [
        "transfers": "transfers",
        "files": "files",
        "media": "mediaFiles",
        "jobs": "syncJobs",
        "history": "history",
        "library": "library",
        "watchlist": "watchlist",
        "subscriptions": "subscriptions",
        "ledger": "episodeLedger",
        "theater": "theaterShares"
    ]

    struct Failure: Error {
        let message: String
    }

    /// The idempotency key of this run (`--key`). The resident runs a command with a key once (#411).
    @TaskLocal private static var idempotencyKey: String?

    private struct ListOptions {
        var grep: String?
        var limit: Int?
    }

    private static func run(_ arguments: [String]) async -> Int32 {
        do {
            print(try await output(of: arguments))
            return 0
        } catch {
            printError(message(for: error))
            return 1
        }
    }

    /// The text a command prints. `CargoMCP` calls this too, so the CLI and
    /// the MCP server stay one implementation.
    static func output(of arguments: [String]) async throws -> String {
        var positional: [String] = []
        var options = ListOptions()
        var key: String?
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--grep":
                guard let value = remaining.popFirst() else { throw Failure(message: "--grep needs a value.") }
                options.grep = value
            case "--key":
                guard let value = remaining.popFirst(), CargoRemoteCommandRequest.isValidKey(value) else {
                    throw Failure(message: "--key needs 1 to 128 letters, digits, - _ . or :.")
                }
                key = value
            case "--limit":
                guard let value = remaining.popFirst().flatMap(Int.init), value >= 0 else {
                    throw Failure(message: "--limit needs a number.")
                }
                options.limit = value
            default:
                positional.append(argument)
            }
        }
        let result = try await $idempotencyKey.withValue(key) {
            try await dispatch(positional, options: options)
        }
        switch result {
        case let text as String:
            return text
        case let value:
            return try json(value)
        }
    }

    static func message(for error: Error) -> String {
        (error as? Failure)?.message ?? error.localizedDescription
    }

    /// A String result is printed as it is; anything else is printed as JSON.
    private static func dispatch(_ arguments: [String], options: ListOptions) async throws -> Any? {
        guard let command = arguments.first else { return usage }
        if command == "subscriptions", arguments.count > 1 {
            let remoteCommand = try parseSubscriptionCommand(Array(arguments.dropFirst()))
            return try await sendCommand(remoteCommand)
        }
        if command == "ledger", arguments.count > 1 {
            let remoteCommand = try parseLedgerCommand(Array(arguments.dropFirst()))
            return try await sendCommand(remoteCommand)
        }
        if command == "shelves" {
            return try await handleShelves(Array(arguments.dropFirst()))
        }
        if command == "watched" {
            return try await handleWatched(Array(arguments.dropFirst()), options: options)
        }
        if command == "diary" {
            return try await handleDiary(Array(arguments.dropFirst()), options: options)
        }
        if command == "library", arguments.count > 1 {
            return try await handleLibrary(Array(arguments.dropFirst()), options: options)
        }
        if command == "film-lists" {
            return try await handleFilmLists(Array(arguments.dropFirst()))
        }
        if command == "cleanup" {
            return try await handleCleanup(Array(arguments.dropFirst()))
        }
        if command == "youtube" {
            return try await handleYouTube(Array(arguments.dropFirst()))
        }
        if command == "health" {
            return try await handleHealth(Array(arguments.dropFirst()))
        }
        if command == "theater", arguments.count > 1 {
            return try await handleTheater(Array(arguments.dropFirst()))
        }
        if command == "settings" {
            return try await handleSettings(Array(arguments.dropFirst()))
        }
        if command == "extensions" {
            return try await handleExtensions(Array(arguments.dropFirst()), options: options)
        }
        if command == "inbox" {
            return try await handleInbox(Array(arguments.dropFirst()), options: options)
        }
        if command == "calendar" {
            let action = try parseCalendarAction(Array(arguments.dropFirst()))
            let body = try JSONEncoder().encode(CargoLocalCalendarRequest(action: action))
            return try await residentData(path: CargoRemoteAPIRouter.localCalendarPath, method: "POST", body: body, localOnly: true)
        }
        if command == "send-release" {
            return try await sendCommand(try parseSendRelease(Array(arguments.dropFirst())))
        }
        if let key = snapshotLists[command] {
            let snapshot = try await residentSnapshot()
            if command == "library", let items = snapshot[key] as? [[String: Any]] {
                let pending = pendingTrashItemIDs(in: snapshot)
                let visible = items.filter { !pending.contains($0["id"] as? String ?? "") }
                return filtered(visible, options: options)
            }
            return filtered(snapshot[key], options: options)
        }
        switch command {
        case "help", "--help", "-h":
            return usage
        case "status":
            return try await status()
        case "disk":
            return try await disk(options: options)
        case "state":
            return try await residentSnapshot()
        case "devices":
            switch arguments.dropFirst().first {
            case nil:
                return filtered(try await devices(), options: options)
            case "paired":
                return try await residentData(path: CargoRemoteAPIRouter.localDevicesPath, localOnly: true)
            case "revoke":
                guard arguments.count == 3, let id = UUID(uuidString: arguments[2]) else {
                    throw Failure(message: "Use cargoctl devices revoke <id>. Run cargoctl devices paired for the IDs.")
                }
                let body = try JSONEncoder().encode(CargoRevokeDeviceRequest(id: id))
                return try await residentData(
                    path: CargoRemoteAPIRouter.localDevicesRevokePath, method: "POST", body: body, localOnly: true
                )
            default:
                throw Failure(message: "Use cargoctl devices, cargoctl devices paired or cargoctl devices revoke <id>.")
            }
        case "streams":
            return try await residentData(path: "/v1/diagnostics/streams")
        case "digest":
            let body = try JSONEncoder().encode(CargoDigestRequest(days: try parseDigestDays(Array(arguments.dropFirst()))))
            return try await residentData(path: "/v1/digest", method: "POST", body: body)
        case "tonight":
            let request = try parseTonight(Array(arguments.dropFirst()), limit: options.limit)
            return try await residentData(path: "/v1/tonight", method: "POST", body: try JSONEncoder().encode(request))
        case "players":
            if arguments.dropFirst().first == "commands" {
                return filtered(try await residentData(path: "/v1/players/commands"), options: options)
            }
            return filtered(try await residentData(path: "/v1/players"), options: options)
        case "player":
            return try await player(Array(arguments.dropFirst()))
        case "handoff":
            return try await handoff(Array(arguments.dropFirst()))
        case "pairing":
            return try await pairing(Array(arguments.dropFirst()), options: options)
        case "screens":
            return filtered(try await residentData(path: "/v1/screens"), options: options)
        case "wake":
            return try await screenPower("wake", Array(arguments.dropFirst()))
        case "sleep":
            return try await screenPower("sleep", Array(arguments.dropFirst()))
        case "trivia":
            return try await trivia(Array(arguments.dropFirst()))
        case "connections":
            return try await connections(Array(arguments.dropFirst()))
        case "title-state":
            return try await titleState(Array(arguments.dropFirst()))
        case "not-interested":
            return try await notInterested(Array(arguments.dropFirst()))
        case "personal-catalog":
            return try await residentSnapshot()["personalCatalog"] ?? [:]
        case "pending-trash":
            return try await residentSnapshot()["pendingLibraryTrash"] ?? []
        case "discover":
            return try await discover(Array(arguments.dropFirst()))
        case "services":
            return try await services(Array(arguments.dropFirst()))
        case "availability":
            guard arguments.count == 2, let key = CargoIMDbLiteTitleKey(arguments[1]), case .tmdb(let type, let id) = key else {
                throw Failure(message: "Use cargoctl availability <typed TMDB key>, such as tmdb:movie:603.")
            }
            let body = try JSONEncoder().encode(CargoAvailabilityRequest(key: "tmdb:\(type.rawValue):\(id)"))
            return try await residentData(path: "/v1/availability", method: "POST", body: body)
        case "watchlist-services":
            return try await residentData(path: "/v1/services/watchlist", method: "POST", body: Data("{}".utf8))
        case "imdb-lite":
            return try await imdbLite(Array(arguments.dropFirst()))
        case "list-import":
            return try await listImport(Array(arguments.dropFirst()))
        case "quality":
            return try await qualityProfile(Array(arguments.dropFirst()))
        case "search-releases":
            let query = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw Failure(message: "Use cargoctl search-releases <query>.") }
            let body = try JSONEncoder().encode(CargoAPISearchRequest(query: query))
            return try await residentData(path: "/v1/discover/search", method: "POST", body: body)
        case "get":
            return try await handleGet(Array(arguments.dropFirst()))
        case "activity":
            return try await activity(Array(arguments.dropFirst()), options: options)
        case "playback":
            return try await handlePlayback(Array(arguments.dropFirst()), options: options)
        case "previews":
            return try await handlePreviews(Array(arguments.dropFirst()))
        case "markers":
            return try await handleMarkers(Array(arguments.dropFirst()))
        case "subtitles":
            return try await handleSubtitles(Array(arguments.dropFirst()))
        case "trash":
            return try await handleTrash(Array(arguments.dropFirst()))
        case "transfer":
            return try await handleTransfer(Array(arguments.dropFirst()))
        case "local":
            return try localState(key: arguments.dropFirst().first, options: options)
        case "putio":
            return try await putIO(Array(arguments.dropFirst()), options: options)
        case "refresh":
            return try await sendCommand(#"{"type":"refresh"}"#)
        case "command":
            guard let body = arguments.dropFirst().first else { throw Failure(message: "command needs a JSON body.") }
            return try await sendCommand(body)
        case "logs":
            return try logs(minutes: arguments.dropFirst().first.flatMap(Int.init) ?? 60)
        default:
            throw Failure(message: "Unknown command \(command).\n\n\(usage)")
        }
    }

    // MARK: - Resident API

    /// The IMDb ID and the refresh flag of `trivia` and `connections`. Throws the usage line for any other input.
    private static func imdbPageArguments(_ arguments: [String], command: String) throws -> (imdbID: String, refresh: Bool?) {
        let usage = "Use cargoctl \(command) <IMDb ID such as tt0111161> [--refresh]."
        let refresh = arguments.contains("--refresh")
        let words = arguments.filter { $0 != "--refresh" }
        guard words.count == 1, let imdbID = CargoIMDbTitleID.valid(words[0]) else {
            throw Failure(message: usage)
        }
        return (imdbID, refresh ? true : nil)
    }

    /// `trivia <imdb-id> [--refresh]`. Parses the arguments without the resident, so tests can call it.
    static func triviaRequest(from arguments: [String]) throws -> CargoTitleTriviaRequest {
        let parsed = try imdbPageArguments(arguments, command: "trivia")
        return CargoTitleTriviaRequest(imdbID: parsed.imdbID, refresh: parsed.refresh)
    }

    /// `connections <imdb-id> [--refresh]`. Parses the arguments without the resident, so tests can call it.
    static func connectionsRequest(from arguments: [String]) throws -> CargoTitleConnectionsRequest {
        let parsed = try imdbPageArguments(arguments, command: "connections")
        return CargoTitleConnectionsRequest(imdbID: parsed.imdbID, refresh: parsed.refresh)
    }

    private static func connections(_ arguments: [String]) async throws -> Any {
        let body = try JSONEncoder().encode(try connectionsRequest(from: arguments))
        return try await residentData(path: CargoTitleConnectionsRequest.path, method: "POST", body: body)
    }

    private static func trivia(_ arguments: [String]) async throws -> Any {
        let body = try JSONEncoder().encode(try triviaRequest(from: arguments))
        return try await residentData(path: CargoTitleTriviaRequest.path, method: "POST", body: body)
    }


    /// Builds a `CargoDiscoverQuery` from flags. Pure, so tests can call it.
    static func discoverQuery(from arguments: [String]) throws -> CargoDiscoverQuery {
        var query = CargoDiscoverQuery()
        var values = arguments[...]
        func value(_ flag: String) throws -> String {
            guard let raw = values.popFirst() else { throw Failure(message: "\(flag) needs a value.") }
            return raw
        }
        func number<T: LosslessStringConvertible>(_ flag: String, as _: T.Type) throws -> T {
            guard let parsed = T(try value(flag)) else { throw Failure(message: "\(flag) needs a number.") }
            return parsed
        }
        while let flag = values.popFirst() {
            switch flag {
            case "--kind":
                guard let kind = CargoDiscoverKind(rawValue: try value(flag)) else {
                    throw Failure(message: "--kind needs movie or tv.")
                }
                query.kind = kind
            case "--source": query.source = try discoverSource(try value(flag))
            case "--genre": query.filters.genreID = try number(flag, as: Int.self)
            case "--keyword": query.filters.keywordID = try number(flag, as: Int.self)
            case "--country": query.filters.originCountry = try value(flag).uppercased()
            case "--language": query.filters.originalLanguage = try value(flag).lowercased()
            case "--from": query.filters.yearFrom = try number(flag, as: Int.self)
            case "--to": query.filters.yearTo = try number(flag, as: Int.self)
            case "--min-runtime": query.filters.minRuntime = try number(flag, as: Int.self)
            case "--max-runtime": query.filters.maxRuntime = try number(flag, as: Int.self)
            case "--min-rating": query.filters.minRating = try number(flag, as: Double.self)
            case "--free": query.filters.freeOnly = true
            case "--sort":
                guard let sort = CargoDiscoverSort(rawValue: try value(flag)) else {
                    throw Failure(message: "--sort needs popularity, rating, newest, or oldest.")
                }
                query.filters.sortBy = sort
            case "--hide-library": query.filters.hideInLibrary = true
            case "--hide-watchlist": query.filters.hideOnWatchlist = true
            case "--show-watched": query.showWatched = true
            case "--hide-watched": query.filters.hideWatched = true
            case "--search": query.searchText = try value(flag)
            case "--page": query.page = try number(flag, as: Int.self)
            default: throw Failure(message: "Unknown discover option \(flag). Run cargoctl help.")
            }
        }
        let filters = query.filters
        if query.source.isFilmList {
            guard filters.keywordID == nil, filters.originCountry == nil, filters.originalLanguage == nil,
                  filters.minRuntime == nil, filters.maxRuntime == nil, !filters.freeOnly, !query.showWatched else {
                throw Failure(message: "A film list does not take --keyword, --country, --language, --min-runtime, --max-runtime, --free or --show-watched. It shows watched films unless --hide-watched is set.")
            }
        } else if filters.hideWatched {
            throw Failure(message: "--hide-watched works on a film list only. Other lists already hide watched titles.")
        }
        guard let valid = query.validated() else {
            throw Failure(message: "Use a valid page, year range, runtime range, rating, country, and language. Charts and collections need --kind movie. New, premieres, ontheair, returning, and networks need --kind tv.")
        }
        return valid
    }

    private static func titleState(_ arguments: [String]) async throws -> Any {
        guard arguments.count == 1, let key = CargoIMDbLiteKey.normalized(arguments[0]) else {
            throw Failure(message: "Use cargoctl title-state <IMDb ID or typed TMDB key>.")
        }
        let states = try await residentSnapshot()["titleStates"] as? [String: Any] ?? [:]
        return states[key] ?? ["key": key, "state": "none"]
    }

    private static func notInterested(_ arguments: [String]) async throws -> Any {
        if arguments.isEmpty {
            let entries = (try await residentSnapshot()["personalCatalog"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
            return entries.filter { $0["isNotInterested"] as? Bool == true && $0["episode"] == nil }
        }
        guard arguments.count == 2, ["add", "remove"].contains(arguments[0]),
              let key = CargoIMDbLiteTitleKey(arguments[1]), case .tmdb = key else {
            throw Failure(message: "Use cargoctl not-interested [add|remove <typed TMDB key>].")
        }
        let body = try JSONEncoder().encode(CargoIMDbLiteTitleRequest(key: arguments[1]))
        guard let details = try await residentData(path: "/v1/imdb-lite/title", method: "POST", body: body) as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: details),
              let title = try? JSONDecoder().decode(CargoIMDbLiteTitle.self, from: json),
              let type = CargoIMDbLiteMediaType(rawValue: title.mediaType), type != .all else {
            throw Failure(message: "Cargo could not find that title.")
        }
        let personal = CargoPersonalTitle(
            mediaType: type, tmdbID: title.tmdbID, imdbID: title.imdbID, title: title.title, year: title.year,
            posterURL: title.posterURL
        )
        return try await sendCommand(.editPersonalCatalog(.setNotInterested(
            title: personal, notInterested: arguments[0] == "add", requestID: UUID()
        )))
    }

    private static func discoverSource(_ raw: String) throws -> CargoDiscoverQuerySource {
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count == 2 ? parts[1] : nil
        func id() throws -> Int {
            guard let id = argument.flatMap(Int.init), id > 0 else { throw Failure(message: "Use \(parts[0]):<positive id>.") }
            return id
        }
        switch parts.first {
        case "trending": return .trending
        case "new": return .new
        case "top": return .topRated
        case "my-services", "myservices": return .myServices
        case "free": return .free
        case "for-you", "foryou": return .forYou
        case "premieres": return .premieres
        case "ontheair", "on-the-air": return .onTheAir
        case "returning": return .returning
        case "list":
            guard let list = argument.flatMap(CargoFilmList.init(rawValue:)) else {
                throw Failure(message: "Use list:criterion, list:letterboxd500 or list:imdbTop250.")
            }
            return .filmList(list)
        case "chart":
            guard let chart = argument.flatMap(CargoDiscoverChart.init(name:)) else {
                throw Failure(message: "Use chart:moviemeter, top250, rt, trakt, or yts.")
            }
            return .chart(chart)
        case "collection": return .collection(id: try id(), name: "")
        case "streamer": return .streamer(providerID: try id(), name: "")
        case "genre": return .genre(id: try id(), name: "")
        case "company": return .company(CargoIMDbLiteCompany(id: try id(), name: "", logoURL: nil, originCountry: nil))
        case "person": return .person(id: try id(), name: "")
        case "network": return .network(id: try id(), name: "")
        case "extension":
            let ids = (argument ?? "").split(separator: ":", maxSplits: 1).map(String.init)
            guard ids.count == 2 else { throw Failure(message: "Use extension:<extension id>:<catalog id>.") }
            return .extensionCatalog(extensionID: ids[0], catalogID: ids[1], name: "")
        default:
            throw Failure(message: "--source needs trending, new, top, my-services, free, for-you, premieres, ontheair, returning (TV only), chart:<name>, collection:<id>, streamer:<id>, genre:<id>, company:<id>, person:<id>, network:<id> (TV only), or extension:<extension id>:<catalog id>.")
        }
    }

    private static func discover(_ arguments: [String]) async throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        switch arguments.first {
        case "keywords":
            let query = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw Failure(message: "Use cargoctl discover keywords <query>.") }
            let body = try encoder.encode(CargoDiscoverLookupRequest(query: query))
            return try await residentData(path: "/v1/discover/keywords", method: "POST", body: body)
        case "collections":
            let query = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw Failure(message: "Use cargoctl discover collections <query>.") }
            let body = try encoder.encode(CargoDiscoverLookupRequest(query: query))
            return try await residentData(path: "/v1/discover/collections", method: "POST", body: body)
        case "networks":
            var query: String?
            if arguments.count > 1 {
                guard arguments.count == 3, arguments[1] == "--search",
                      !arguments[2].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Failure(message: "Use cargoctl discover networks [--search <text-or-id>].")
                }
                query = arguments[2]
            }
            let body = try encoder.encode(CargoDiscoverNetworksRequest(query: query))
            return try await residentData(path: "/v1/discover/networks", method: "POST", body: body)
        case "network":
            return try await discoverCustomNetwork(Array(arguments.dropFirst()), encoder: encoder)
        case "views":
            guard arguments.count == 1 else { throw Failure(message: "Use cargoctl discover views.") }
            let body = try encoder.encode(CargoSavedDiscoverViewRequest(action: .list))
            return try await residentData(path: "/v1/discover/views", method: "POST", body: body)
        case "view":
            return try await discoverSavedView(Array(arguments.dropFirst()), encoder: encoder)
        case "recommendations":
            return try await discoverRecommendations(Array(arguments.dropFirst()), encoder: encoder)
        case "destinations":
            guard arguments.count == 1 else { throw Failure(message: "Use cargoctl discover destinations.") }
            return try await residentData(path: "/v1/discover/destinations")
        case "destination":
            return try await discoverDestination(Array(arguments.dropFirst()), encoder: encoder)
        case "streamers":
            var kind = CargoDiscoverKind.movie
            var rest = arguments.dropFirst()
            while let flag = rest.popFirst() {
                guard flag == "--kind", let raw = rest.popFirst(), let parsed = CargoDiscoverKind(rawValue: raw) else {
                    throw Failure(message: "Use cargoctl discover streamers [--kind movie|tv].")
                }
                kind = parsed
            }
            let body = try encoder.encode(CargoDiscoverStreamersRequest(kind: kind))
            return try await residentData(path: "/v1/discover/streamers", method: "POST", body: body)
        default:
            let body = try encoder.encode(try discoverQuery(from: arguments))
            return try await residentData(path: "/v1/discover/query", method: "POST", body: body)
        }
    }

    private static func discoverCustomNetwork(_ arguments: [String], encoder: JSONEncoder) async throws -> Any {
        let usage = "Use cargoctl discover network add <id> [--name <name>] or discover network remove <id>."
        var rest = arguments[...]
        guard let action = rest.popFirst() else { throw Failure(message: usage) }
        switch action {
        case "add":
            guard let rawID = rest.popFirst(), let id = Int(rawID), id > 0 else { throw Failure(message: usage) }
            var name = ""
            while let flag = rest.popFirst() {
                guard flag == "--name", let value = rest.popFirst() else { throw Failure(message: usage) }
                name = value
            }
            let request = CargoCustomNetworkRequest(action: .add, network: CargoTVNetwork(id: id, name: name))
            return try await residentData(path: "/v1/discover/custom-networks", method: "POST", body: encoder.encode(request))
        case "remove":
            guard rest.count == 1, let rawID = rest.popFirst(), let id = Int(rawID), id > 0 else {
                throw Failure(message: usage)
            }
            let request = CargoCustomNetworkRequest(action: .remove, id: id)
            return try await residentData(path: "/v1/discover/custom-networks", method: "POST", body: encoder.encode(request))
        default:
            throw Failure(message: usage)
        }
    }

    private static func discoverSavedView(_ arguments: [String], encoder: JSONEncoder) async throws -> Any {
        let usage = "Use cargoctl discover view save <name> [--id <id>] [--pin] [discover flags...] or discover view remove <id>."
        var rest = arguments[...]
        guard let action = rest.popFirst() else { throw Failure(message: usage) }
        switch action {
        case "save":
            guard let name = rest.popFirst(), !name.hasPrefix("--"),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(message: usage)
            }
            var customID: String?
            var pinned = false
            var queryArguments: [String] = []
            while let token = rest.popFirst() {
                switch token {
                case "--id":
                    guard let id = rest.popFirst(), !id.isEmpty else { throw Failure(message: usage) }
                    customID = id
                case "--pin":
                    pinned = true
                default:
                    queryArguments.append(token)
                }
            }
            let query = try discoverQuery(from: queryArguments)
            let draft = CargoSavedDiscoverView(
                id: customID ?? UUID().uuidString.lowercased(),
                name: name,
                query: query,
                pinnedOnHome: pinned
            )
            guard let valid = draft.sanitized() else { throw Failure(message: usage) }
            let request = CargoSavedDiscoverViewRequest(action: .save, view: valid)
            return try await residentData(path: "/v1/discover/views", method: "POST", body: encoder.encode(request))
        case "remove":
            guard rest.count == 1, let id = rest.popFirst(),
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(message: usage)
            }
            let request = CargoSavedDiscoverViewRequest(action: .remove, id: id)
            return try await residentData(path: "/v1/discover/views", method: "POST", body: encoder.encode(request))
        default:
            throw Failure(message: usage)
        }
    }

    private static func discoverDestination(_ arguments: [String], encoder: JSONEncoder) async throws -> Any {
        let usage = "Use cargoctl discover destination <id> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]."
        var rest = arguments[...]
        guard let destinationID = rest.popFirst(), !destinationID.isEmpty, !destinationID.hasPrefix("-") else {
            throw Failure(message: usage)
        }
        let parsed = try parseDestinationFlags(Array(rest), usage: usage)
        let body = try encoder.encode(CargoDestinationPageRequest(
            destinationID: destinationID,
            collectionID: parsed.collectionID,
            facets: parsed.facets,
            sort: parsed.sort,
            query: parsed.query,
            cursor: parsed.cursor
        ))
        let data = try await residentData(path: "/v1/discover/destination", method: "POST", body: body, timeout: 25)
        if parsed.surprise {
            return try surprisePayload(from: data, encoder: encoder)
        }
        return data
    }

    static func parseDestinationFlags(
        _ arguments: [String], usage: String
    ) throws -> (
        collectionID: String?, facets: [String: String], sort: String?, query: String, cursor: String?, surprise: Bool
    ) {
        var collectionID: String?
        var facets: [String: String] = [:]
        var sort: String?
        var query = ""
        var cursor: String?
        var surprise = false
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--collection":
                guard let value = rest.popFirst(), !value.isEmpty else { throw Failure(message: "--collection needs an ID.") }
                collectionID = value
            case "--facet":
                guard let value = rest.popFirst(),
                      let eq = value.firstIndex(of: "=") else {
                    throw Failure(message: "--facet needs <key>=<value>.")
                }
                let k = String(value[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let v = String(value[value.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty, !v.isEmpty else { throw Failure(message: "--facet needs <key>=<value>.") }
                facets[k] = v
            case "--sort":
                guard let value = rest.popFirst(), !value.isEmpty else { throw Failure(message: "--sort needs an ID.") }
                sort = value
            case "--query":
                guard let value = rest.popFirst() else { throw Failure(message: "--query needs text.") }
                query = value
            case "--cursor":
                guard let value = rest.popFirst(), !value.isEmpty else { throw Failure(message: "--cursor needs a value.") }
                cursor = value
            case "--surprise":
                surprise = true
            case "--json":
                break
            default:
                throw Failure(message: usage)
            }
        }
        return (collectionID, facets, sort, query, cursor, surprise)
    }

    private static func surprisePayload(from raw: Any, encoder: JSONEncoder) throws -> Any {
        guard JSONSerialization.isValidJSONObject(raw) else {
            return ["surprise": NSNull()]
        }
        let data = try JSONSerialization.data(withJSONObject: raw)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let page = try decoder.decode(CargoDestinationPage.self, from: data)
        guard let pick = page.surpriseItem() else {
            return ["surprise": NSNull()]
        }
        let encoded = try encoder.encode(pick)
        return try JSONSerialization.jsonObject(with: encoded)
    }

    private static func discoverRecommendations(_ arguments: [String], encoder: JSONEncoder) async throws -> Any {
        var kind = CargoDiscoverKind.movie
        var showWatched = false
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--kind":
                guard let raw = rest.popFirst(), let parsed = CargoDiscoverKind(rawValue: raw) else {
                    throw Failure(message: "Use cargoctl discover recommendations [--kind movie|tv] [--show-watched].")
                }
                kind = parsed
            case "--show-watched":
                showWatched = true
            default:
                throw Failure(message: "Use cargoctl discover recommendations [--kind movie|tv] [--show-watched].")
            }
        }
        let body = try encoder.encode(CargoDiscoverRecommendationsRequest(kind: kind, showWatched: showWatched))
        return try await residentData(path: "/v1/discover/recommendations", method: "POST", body: body)
    }

    private static func listImport(_ arguments: [String]) async throws -> Any {
        let encoder = JSONEncoder()
        let usage = "Use cargoctl list-import extract|confirm|sources|follow|unfollow|pause|resume|check."
        guard let action = arguments.first else {
            throw Failure(message: usage)
        }
        switch action {
        case "extract" where arguments.count == 2:
            let body = try encoder.encode(CargoListImportExtractRequest(url: arguments[1]))
            return try await residentData(path: "/v1/list-import/extract", method: "POST", body: body, timeout: 300)
        case "confirm" where arguments.count >= 3:
            let body = try encoder.encode(CargoListImportConfirmRequest(sourceURL: arguments[1], keys: Array(arguments.dropFirst(2))))
            return try await residentData(path: "/v1/list-import/confirm", method: "POST", body: body)
        case "sources" where arguments.count == 1:
            return try await residentData(path: "/v1/list-sources", method: "GET")
        case "follow" where arguments.count >= 2:
            let url = arguments[1]
            var name: String?
            var interval: CargoFollowedListInterval?
            var i = 2
            while i < arguments.count {
                switch arguments[i] {
                case "--name" where i + 1 < arguments.count:
                    name = arguments[i + 1]; i += 2
                case "--interval" where i + 1 < arguments.count:
                    guard let parsed = CargoFollowedListInterval(rawValue: arguments[i + 1].lowercased()) else {
                        throw Failure(message: "--interval must be daily, weekly, or monthly.")
                    }
                    interval = parsed; i += 2
                default:
                    throw Failure(message: usage)
                }
            }
            let body = try encoder.encode(CargoFollowedListFollowRequest(url: url, name: name, interval: interval))
            return try await residentData(path: "/v1/list-sources/follow", method: "POST", body: body)
        case "unfollow" where arguments.count == 2:
            guard let id = UUID(uuidString: arguments[1]) else {
                throw Failure(message: "Provide a valid source UUID.")
            }
            let body = try encoder.encode(CargoFollowedListUnfollowRequest(id: id))
            return try await residentData(path: "/v1/list-sources/unfollow", method: "POST", body: body)
        case "pause", "resume":
            guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else {
                throw Failure(message: "Provide a valid source UUID.")
            }
            let body = try encoder.encode(CargoFollowedListPauseRequest(id: id, paused: action == "pause"))
            return try await residentData(path: "/v1/list-sources/pause", method: "POST", body: body)
        case "check":
            var id: UUID?
            var force = false
            for arg in arguments.dropFirst() {
                if arg == "--force" {
                    force = true
                } else if id == nil, let parsed = UUID(uuidString: arg) {
                    id = parsed
                } else {
                    throw Failure(message: usage)
                }
            }
            let body = try encoder.encode(CargoFollowedListCheckRequest(id: id, force: force))
            return try await residentData(path: "/v1/list-sources/check", method: "POST", body: body, timeout: 300)
        default:
            throw Failure(message: usage)
        }
    }

    /// `quality upgrade <library-id> [--pick n] [--confirm]`. Searches releases for one title on the
    /// upgrade list and keeps only those that beat the current file under the hardware profile. A preview
    /// unless `--confirm`. It sends the release and never removes the old file: the person trashes it
    /// with `cargoctl trash` after the new file lands. A title that a Theater link holds is not on the list.
    private static func qualityUpgrade(_ arguments: [String]) async throws -> Any {
        let usage = "Use cargoctl quality upgrade <library-id> [--pick <n>] [--confirm]. IDs come from cargoctl quality upgrades."
        var rest = arguments[...]
        guard let itemID = rest.popFirst(), !itemID.hasPrefix("--") else { throw Failure(message: usage) }
        var pick = 1
        var confirm = false
        while let flag = rest.popFirst() {
            switch flag {
            case "--pick":
                guard let value = rest.popFirst().flatMap(Int.init), value > 0 else { throw Failure(message: "--pick needs a number from the preview.") }
                pick = value
            case "--confirm": confirm = true
            default: throw Failure(message: "Unknown quality upgrade option \(flag).")
            }
        }
        let upgradesRaw = try await residentData(path: "/v1/quality/upgrades", method: "GET")
        let upgrades = try decoded([CargoQualityUpgradeCandidate].self, from: upgradesRaw)
        guard let candidate = upgrades.first(where: { $0.id == itemID }) else {
            throw Failure(message: "That title is not on the upgrade list. It meets the profile, is held by a Theater link, has no format read yet, or is not a movie. Run cargoctl quality upgrades.")
        }
        let library = try await residentSnapshot()["library"] as? [[String: Any]] ?? []
        guard let item = library.first(where: { $0["id"] as? String == itemID }) else {
            throw Failure(message: "No library title has that ID.")
        }
        let title = candidate.title
        let year = candidate.year
        let profileRaw = try await residentData(path: "/v1/quality/profile", method: "GET")
        let profile = try JSONDecoder().decode(
            CargoHardwareQualityProfile.self, from: JSONSerialization.data(withJSONObject: profileRaw)
        )
        let range = candidate.currentDynamicRange.flatMap(CargoDynamicRange.init(rawValue:))
        let current = CargoReleaseQualitySignal(
            resolutionHeight: candidate.currentHeight,
            isDolbyVision: range == .dolbyVision,
            isHDR10: range == .hdr10
        )
        let currentScore = candidate.currentScore
        let query = CargoReleaseRanking.query(title: title, year: year, season: nil, episode: nil)
        let search = try await residentData(
            path: "/v1/discover/search", method: "POST", body: try encodedBody(CargoAPISearchRequest(query: query)), timeout: 180
        )
        let searchState = try decoded(CargoRemoteSearchState.self, from: search)
        let imdbID = (item["metadata"] as? [String: Any])?["imdbID"] as? String
        let better = CargoReleaseRanking.ranked(searchState.results, imdbID: imdbID, hardwareProfile: profile).filter {
            CargoQualityScorer.isMeasuredUpgrade(
                candidate: CargoReleaseQualitySignal.parse(title: $0.title, sizeBytes: $0.size),
                over: current,
                profile: profile
            )
        }
        var result: [String: Any] = [
            "id": itemID, "title": title, "year": year as Any, "query": query,
            "currentScore": currentScore, "searchStatus": searchState.status,
            "releases": better.prefix(8).enumerated().map { index, release -> [String: Any] in
                [
                    "pick": index + 1, "name": release.title, "summary": CargoReleaseRanking.summary(release),
                    "score": CargoQualityScorer.score(
                        CargoReleaseQualitySignal.parse(title: release.title, sizeBytes: release.size), profile: profile
                    )
                ]
            }
        ]
        guard confirm else {
            result["next"] = better.isEmpty
                ? "No release beats the current file. Nothing to send."
                : "Run again with --confirm to send pick 1, or --pick <n> --confirm for another release."
            return result
        }
        guard pick <= better.count else { throw Failure(message: "No release with pick \(pick). The search found \(better.count) upgrades.") }
        let release = better[pick - 1]
        _ = try await sendCommand(.sendChillRelease(url: release.link, title: release.title))
        result["sent"] = ["name": release.title, "summary": CargoReleaseRanking.summary(release)]
        result["next"] = "Follow it with cargoctl transfers. Cargo keeps the old file. After the new file lands, run cargoctl trash \(itemID) to remove the old one."
        result.removeValue(forKey: "releases")
        return result
    }

    private static func qualityProfile(_ arguments: [String]) async throws -> Any {
        if arguments.isEmpty || arguments == ["show"] {
            return try await residentData(path: "/v1/quality/profile", method: "GET")
        }
        if arguments == ["upgrades"] {
            return try await residentData(path: "/v1/quality/upgrades", method: "GET")
        }
        if arguments.first == "upgrade" {
            return try await qualityUpgrade(Array(arguments.dropFirst()))
        }
        guard arguments.first == "set" else {
            throw Failure(message: "Use cargoctl quality [show], quality upgrades, quality upgrade <library-id> [--pick n] [--confirm], or cargoctl quality set [--resolution 2160p|1080p|720p] [--dv on|off] [--hdr10 on|off] [--atmos on|off] [--original-audio on|off] [--max-mb-per-min <n>|off] [--ban <group,...>].")
        }
        let currentRaw = try await residentData(path: "/v1/quality/profile", method: "GET")
        let currentData = try JSONSerialization.data(withJSONObject: currentRaw)
        var profile = try JSONDecoder().decode(CargoHardwareQualityProfile.self, from: currentData)

        func parseToggle(_ value: String) throws -> Bool {
            switch value.lowercased() {
            case "on", "true", "1", "yes": return true
            case "off", "false", "0", "no": return false
            default: throw Failure(message: "Expected on or off, got \(value).")
            }
        }

        var i = 1
        while i < arguments.count {
            guard i + 1 < arguments.count else {
                throw Failure(message: "Missing value for \(arguments[i]).")
            }
            let flag = arguments[i], val = arguments[i + 1]
            switch flag {
            case "--resolution": profile.preferredResolution = val.lowercased()
            case "--dv": profile.preferDolbyVision = try parseToggle(val)
            case "--hdr10": profile.preferHDR10 = try parseToggle(val)
            case "--atmos": profile.preferAtmos = try parseToggle(val)
            case "--original-audio": profile.preferOriginalAudio = try parseToggle(val)
            case "--max-mb-per-min":
                if val.lowercased() == "off" || val.lowercased() == "none" {
                    profile.maxMegabytesPerMinute = nil
                } else if let n = Double(val), n > 0 {
                    profile.maxMegabytesPerMinute = n
                } else {
                    throw Failure(message: "--max-mb-per-min must be a positive number or off.")
                }
            case "--ban":
                profile.bannedReleaseGroups = val.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            default:
                throw Failure(message: "Unknown flag: \(flag).")
            }
            i += 2
        }
        let body = try JSONEncoder().encode(profile)
        return try await residentData(path: "/v1/quality/profile", method: "POST", body: body)
    }

    /// `services`, `services set <id>` and `services remove <id>`.
    private static func services(_ arguments: [String]) async throws -> Any {
        let empty = Data("{}".utf8)
        guard let action = arguments.first else {
            return try await residentData(path: "/v1/services", method: "POST", body: empty)
        }
        guard action == "set" || action == "remove", arguments.count == 2,
              let providerID = Int(arguments[1]), providerID > 0 else {
            throw Failure(message: "Use cargoctl services set <provider id> or cargoctl services remove <provider id>.")
        }
        let current = try await residentData(path: "/v1/services", method: "POST", body: empty)
        guard let config = current as? [String: Any] else { throw Failure(message: "Cargo returned an unexpected services reply.") }
        var services = (config["services"] as? [[String: Any]]) ?? []
        let options = (config["options"] as? [[String: Any]]) ?? []
        if action == "remove" {
            services.removeAll { $0["providerID"] as? Int == providerID }
        } else if services.contains(where: { $0["providerID"] as? Int == providerID }) {
            return config
        } else {
            guard let option = options.first(where: { $0["providerID"] as? Int == providerID }),
                  let name = option["name"] as? String else {
                throw Failure(message: "No streaming service with ID \(providerID) in this region. Run cargoctl services.")
            }
            services.append(["providerID": providerID, "name": name])
        }
        let body = try JSONSerialization.data(withJSONObject: ["services": services])
        return try await residentData(path: "/v1/services/set", method: "POST", body: body)
    }

    private static func imdbLite(_ arguments: [String]) async throws -> Any {
        guard let action = arguments.first else {
            throw Failure(message: "Use cargoctl imdb-lite with a title key or a subcommand from cargoctl help.")
        }
        let encoder = JSONEncoder()
        if action == "bookmarks" {
            return try await residentSnapshot()["imdbLiteBookmarks"] ?? []
        }
        if action == "save" || action == "remove" {
            guard arguments.count == 2, let raw = arguments.last,
                  let key = CargoIMDbLiteTitleKey(raw), case .tmdb(let type, let id) = key else {
                throw Failure(message: "Use cargoctl imdb-lite \(action) <typed TMDB key>.")
            }
            let typedKey = "tmdb:\(type.rawValue):\(id)"
            let saving = action == "save"
            let title: CargoIMDbLiteSearchHit?
            if saving {
                let body = try encoder.encode(CargoIMDbLiteSearchRequest(
                    query: typedKey, mediaType: .all, companyID: nil, page: 1
                ))
                let result = try await residentData(path: "/v1/imdb-lite/search", method: "POST", body: body) as? [String: Any]
                guard let hit = (result?["results"] as? [[String: Any]])?.first else {
                    throw Failure(message: "Cargo could not find that title.")
                }
                title = try JSONDecoder().decode(CargoIMDbLiteSearchHit.self, from: JSONSerialization.data(withJSONObject: hit))
            } else {
                title = nil
            }
            let body = try encoder.encode(CargoIMDbLiteBookmarkRequest(key: typedKey, title: title, isSaved: saving))
            _ = try await residentData(path: "/v1/imdb-lite/bookmark", method: "POST", body: body)
            return ["key": typedKey, "isSaved": saving]
        }
        if action == "companies" {
            let query = arguments.dropFirst().joined(separator: " ")
            let body = try encoder.encode(CargoAPISearchRequest(query: query))
            return try await residentData(path: "/v1/imdb-lite/companies", method: "POST", body: body)
        }
        if action == "genres" {
            guard arguments.count == 1 else { throw Failure(message: "Use cargoctl imdb-lite genres.") }
            return try await residentData(path: "/v1/imdb-lite/genres", method: "POST", body: Data("{}".utf8))
        }
        if action == "trending" {
            let page = arguments.count == 1 ? 1 : arguments.last.flatMap(Int.init)
            guard arguments.count <= 2, let page, (1...500).contains(page) else {
                throw Failure(message: "Use cargoctl imdb-lite trending [page].")
            }
            let body = try encoder.encode(CargoIMDbLiteTrendingRequest(page: page, showWatched: nil))
            return try await residentData(path: "/v1/imdb-lite/trending", method: "POST", body: body)
        }
        if action == "people" {
            let query = arguments.dropFirst().joined(separator: " ")
            let body = try encoder.encode(CargoIMDbLitePeopleRequest(query: query, page: 1))
            return try await residentData(path: "/v1/imdb-lite/people", method: "POST", body: body)
        }
        if action == "person" {
            guard arguments.count == 2, let id = arguments.last.flatMap(Int.init), id > 0 else {
                throw Failure(message: "Use cargoctl imdb-lite person <TMDB person ID>.")
            }
            let body = try encoder.encode(CargoIMDbLitePersonRequest(id: id))
            return try await residentData(path: "/v1/imdb-lite/person", method: "POST", body: body)
        }
        if action == "season" {
            guard arguments.count == 3,
                  let tmdbID = Int(arguments[1]), tmdbID > 0,
                  let season = Int(arguments[2]), season > 0 else {
                throw Failure(message: "Use cargoctl imdb-lite season <tmdb-id> <season>.")
            }
            let body = try encoder.encode(CargoIMDbLiteSeasonRequest(tmdbID: tmdbID, season: season))
            return try await residentData(path: "/v1/imdb-lite/season", method: "POST", body: body)
        }
        guard ["search", "browse", "genre", "recent"].contains(action) else {
            guard arguments.count == 1, CargoIMDbLiteTitleKey(action) != nil else {
                throw Failure(message: "Use cargoctl imdb-lite <IMDb ID or typed TMDB key>.")
            }
            let body = try encoder.encode(CargoIMDbLiteTitleRequest(key: action))
            return try await residentData(path: "/v1/imdb-lite/title", method: "POST", body: body)
        }

        var values = arguments.dropFirst()
        var words: [String] = []
        var mediaType: CargoIMDbLiteMediaType = action == "recent" ? .movie : .all
        var page = 1
        var showWatched = false
        while let argument = values.popFirst() {
            switch argument {
            case "--type":
                guard let raw = values.popFirst(), let parsed = CargoIMDbLiteMediaType(rawValue: raw) else {
                    throw Failure(message: "--type needs all, movie, or tv.")
                }
                mediaType = parsed
            case "--page":
                guard let raw = values.popFirst(), let parsed = Int(raw), (1...500).contains(parsed) else {
                    throw Failure(message: "--page needs a number from 1 to 500.")
                }
                page = parsed
            case "--show-watched":
                showWatched = true
            default:
                words.append(argument)
            }
        }

        if action == "recent" {
            let request = CargoIMDbLiteRecentRequest(mediaType: mediaType, page: page, showWatched: showWatched)
            guard words.isEmpty, request.isValid else {
                throw Failure(message: "Use cargoctl imdb-lite recent [--type movie|tv] [--page <n>].")
            }
            let body = try encoder.encode(request)
            return try await residentData(path: "/v1/imdb-lite/recent", method: "POST", body: body)
        }

        let request: CargoIMDbLiteSearchRequest
        if action == "search" {
            request = CargoIMDbLiteSearchRequest(query: words.joined(separator: " "), mediaType: mediaType, page: page)
        } else {
            guard words.count == 1, let id = words.first.flatMap(Int.init), id > 0 else {
                throw Failure(message: "Provide a positive \(action == "genre" ? "genre" : "company") ID.")
            }
            request = CargoIMDbLiteSearchRequest(
                query: "", mediaType: mediaType, companyID: action == "browse" ? id : nil,
                genreID: action == "genre" ? id : nil, page: page, showWatched: showWatched
            )
        }
        guard let search = request.validated() else { throw Failure(message: "Provide a title or IMDb ID.") }
        let body = try encoder.encode(search)
        return try await residentData(path: "/v1/imdb-lite/search", method: "POST", body: body)
    }

    /// The Devices list from Settings, as JSON.
    private static func devices() async throws -> [[String: Any]] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let presenceJSON = try await residentData(path: "/v1/presence")
        let playersJSON = try await residentData(path: "/v1/players")
        let presence = try decoder.decode(CargoRemotePresence.self, from: JSONSerialization.data(withJSONObject: presenceJSON))
        let players = try decoder.decode([CargoRemotePlayerState].self, from: JSONSerialization.data(withJSONObject: playersJSON))
        let now = Date()
        return CargoDeviceListItem.build(presence: presence, players: players, thisDeviceID: nil, thisDeviceTag: "This Mac").map { item in
            var entry: [String: Any] = [
                "id": item.id,
                "name": item.name,
                "kind": item.kind.title,
                "role": item.role.title,
                "status": item.status.rawValue,
                "detail": item.detailText(now: now)
            ]
            if item.isResident { entry["resident"] = true }
            if let text = item.nowPlayingText { entry["nowPlaying"] = text }
            if let progress = item.progress { entry["progress"] = progress }
            return entry
        }
    }

    static func residentData(
        path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 120, localOnly: Bool = false
    ) async throws -> Any {
        // Every call takes the CLI token, so cargoctl does not depend on the
        // shared resident token. Paired clients never get the CLI token, and
        // the resident accepts it only from this Mac. `localOnly` marks the
        // routes that accept nothing else.
        guard let token = KeychainStore().readLocalCLIToken(), !token.isEmpty else {
            throw Failure(message: "Could not read the CLI token from Keychain. Open Cargo once, then retry.")
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(CargoHTTPServer.Configuration.defaultPort)\(path)")!)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch {
            throw Failure(message: "Could not reach the resident API: \(error.localizedDescription) Is Cargo running?")
        }
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "The resident API returned an unexpected response.")
        }
        guard envelope["ok"] as? Bool == true else {
            let error = envelope["error"] as? [String: Any]
            throw Failure(message: error?["message"] as? String ?? "The resident API rejected the request.")
        }
        return envelope["data"] ?? NSNull()
    }

    private static func residentSnapshot() async throws -> [String: Any] {
        guard let snapshot = try await residentData(path: "/v1/state") as? [String: Any] else {
            throw Failure(message: "The resident API returned an unexpected snapshot.")
        }
        return snapshot
    }

    /// The snapshot as the apps decode it, for the rules that live in CargoRemoteKit.
    static func typedSnapshot() async throws -> CargoRemoteSnapshot {
        let raw = try await residentSnapshot()
        do {
            return try snapshotDecoder.decode(CargoRemoteSnapshot.self, from: JSONSerialization.data(withJSONObject: raw))
        } catch {
            throw Failure(message: "cargoctl cannot read the resident snapshot: \(error.localizedDescription)")
        }
    }

    /// The library volume summary from the snapshot, with the largest titles. It holds no path.
    private static func disk(options: ListOptions) async throws -> Any {
        let snapshot = try await residentSnapshot()
        guard let raw = snapshot["libraryDisk"] as? [String: Any] else {
            throw Failure(message: "The resident has no disk reading yet. It measures the library volume with each library scan. Check that a library folder is set and mounted.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let summary = try decoder.decode(CargoLibraryDiskSummary.self, from: JSONSerialization.data(withJSONObject: raw))
        let library = snapshot["library"] as? [[String: Any]] ?? []
        func size(_ item: [String: Any]) -> Int64 { (item["sizeBytes"] as? NSNumber)?.int64Value ?? 0 }
        let titles = library.sorted { size($0) > size($1) }.map { item -> [String: Any] in
            var entry: [String: Any] = ["id": item["id"] ?? NSNull(), "title": item["title"] ?? NSNull(), "sizeBytes": size(item)]
            if let year = item["year"] { entry["year"] = year }
            if let shelf = item["shelfID"] { entry["shelfID"] = shelf }
            return entry
        }
        var listOptions = options
        if listOptions.limit == nil { listOptions.limit = 20 }
        var result: [String: Any] = [
            "free": summary.freeLine,
            "forecast": summary.forecast.line,
            "summary": raw,
            "titles": filtered(titles, options: listOptions) ?? []
        ]
        let caches: [(key: String, folder: (URL) -> URL)] = [
            ("theaterCache", TheaterMediaEngine.cacheRoot(inLibrary:)),
            ("vodIndexCache", CargoVODHLS.indexDirectory(inLibrary:)),
            ("seekPreviewCache", CargoSeekPreviews.folder(inLibrary:)),
            ("localVideoArtCache", CargoLocalVideoArt.folder(inLibrary:))
        ]
        for (key, folder) in caches {
            if let cache = libraryCache(folder) { result[key] = cache }
        }
        return result
    }

    /// The library folder from the resident's state file. Nil when none is set.
    static func libraryRootURL() -> URL? {
        // Not `CargoStore()`: its init moves an undecodable state file aside.
        guard let data = try? Data(contentsOf: CargoStore.defaultStateURL),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let settings = state["settings"] as? [String: Any],
              let rootPath = settings["libraryRootPath"] as? String else { return nil }
        return URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    /// Path and size of one cache folder on the library volume. Nil when no library folder is set.
    private static func libraryCache(_ cacheFolder: (URL) -> URL) -> [String: Any]? {
        guard let root = libraryRootURL() else { return nil }
        let folder = cacheFolder(root)
        let bytes = TheaterMediaEngine.allocatedSize(of: folder)
        return [
            "path": folder.path,
            "bytes": bytes,
            "size": ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        ]
    }

    private static func status() async throws -> [String: Any] {
        let health = try await residentData(path: "/v1/health")
        let snapshot = try await residentSnapshot()
        var result: [String: Any] = ["health": health]
        for key in ["generatedAt", "lastUpdated", "putIO", "chill", "disk"] {
            result[key] = snapshot[key]
        }
        let jobs = snapshot["syncJobs"] as? [[String: Any]] ?? []
        let jobCounts: [String: Int] = Dictionary(grouping: jobs) { $0["status"] as? String ?? "unknown" }
            .mapValues(\.count)
        var counts: [String: Any] = ["jobs": jobCounts]
        for (name, key) in [
            ("transfers", "transfers"),
            ("media", "mediaFiles"),
            ("library", "library"),
            ("subscriptions", "subscriptions"),
            ("ledger", "episodeLedger"),
            ("extensions", "extensions"),
            ("externalJobs", "externalJobs"),
            ("inboxItems", "inboxItems")
        ] {
            counts[name] = (snapshot[key] as? [Any])?.count ?? 0
        }
        result["counts"] = counts
        // An older resident has no key-frame route. Status still answers.
        if let keyframes = try? await residentData(path: "/v1/diagnostics/keyframes") {
            result["keyframeScan"] = keyframes
        }
        // The Network setting and the failed sign-ins (count, time, address, route; no token). An older resident has no such route.
        if let devices = try? await residentData(path: CargoRemoteAPIRouter.localDevicesPath, localOnly: true) as? [String: Any] {
            result["remoteAccess"] = [
                "networkScope": devices["networkScope"] ?? "unknown",
                "failedSignIns": devices["authFailures"] ?? [String: Any]()
            ] as [String: Any]
        }
        return result
    }

    private static func sendCommand(_ body: String) async throws -> [String: Any] {
        guard let data = body.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw Failure(message: "The command body is not valid JSON.")
        }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "The command body must be a JSON object.")
        }
        if let key = idempotencyKey { object["idempotencyKey"] = key }
        return try await postCommand(JSONSerialization.data(withJSONObject: object))
    }

    private static func sendCommand(_ command: CargoRemoteCommand) async throws -> [String: Any] {
        try await postCommand(JSONEncoder().encode(CargoRemoteCommandRequest(command, idempotencyKey: idempotencyKey)))
    }

    /// Posts one command. The answer names the transfer or job that the command started, when it started one.
    private static func postCommand(_ body: Data) async throws -> [String: Any] {
        let snapshot = try await residentData(path: "/v1/commands", method: "POST", body: body) as? [String: Any]
        var answer: [String: Any] = ["ok": true]
        if let result = snapshot?["commandResult"] { answer["result"] = result }
        return answer
    }

    // MARK: - Player commands

    private static func player(_ arguments: [String]) async throws -> Any {
        guard arguments.count >= 2 else {
            throw Failure(message: "Use cargoctl player <screen-name-or-id> <command>. Run cargoctl help for the commands.")
        }
        var action = try parsePlayerAction(Array(arguments.dropFirst()))
        let target = try await resolveScreen(arguments[0])
        if case let .play(text, season, episode, startAt) = action {
            let snapshot = try await typedSnapshot()
            switch lookUpPlayTitle(text, in: snapshot.library) {
            case .item(let item):
                action = try playAction(
                    for: item, season: season, episode: episode, startAt: startAt,
                    playbackProgress: snapshot.playbackProgress, personalCatalog: snapshot.personalCatalog
                )
            case .candidates(let items):
                return [
                    "sent": false,
                    "message": "More than one Library title matches \(text). Play one by its ID.",
                    "candidates": items.map { item -> [String: Any] in
                        var entry: [String: Any] = ["id": item.id, "title": item.title, "kind": item.kind.rawValue]
                        if let year = item.year { entry["year"] = year }
                        if let key = item.personalTitle?.key { entry["key"] = key }
                        return entry
                    }
                ] as [String: Any]
            case .notFound:
                throw Failure(message: "No Library title matches \(text). Run cargoctl library find <text>.")
            }
        }
        let body = try JSONEncoder().encode(CargoRemotePlayerCommandRequest(
            target: target,
            action: action,
            issuedByName: "cargoctl"
        ))
        return try await residentData(path: "/v1/players/commands", method: "POST", body: body)
    }

    /// Moves what one screen plays to another screen at the same position,
    /// then stops the source.
    private static func handoff(_ arguments: [String]) async throws -> Any {
        guard arguments.count == 2 else {
            throw Failure(message: "Use cargoctl handoff <from-screen> <to-screen>. Run cargoctl players for the screens.")
        }
        let source = try await resolveScreen(arguments[0])
        let target = try await resolveScreen(arguments[1])
        guard source != target else { throw Failure(message: "Pick two different screens.") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let players = try decoder.decode(
            [CargoRemotePlayerState].self,
            from: JSONSerialization.data(withJSONObject: try await residentData(path: "/v1/players"))
        )
        guard let from = players.first(where: { $0.screenID == source }),
              let play = CargoHandoff.playAction(
                for: from, positionSeconds: CargoHandoff.estimatedPosition(of: from, at: Date())
              ) else {
            throw Failure(message: "The source screen plays nothing. Run cargoctl players.")
        }
        let started = try await residentData(
            path: "/v1/players/commands", method: "POST",
            body: JSONEncoder().encode(CargoRemotePlayerCommandRequest(target: target, action: play, issuedByName: "cargoctl"))
        )
        _ = try await residentData(
            path: "/v1/players/commands", method: "POST",
            body: JSONEncoder().encode(CargoRemotePlayerCommandRequest(target: source, action: .stop, issuedByName: "cargoctl"))
        )
        return started
    }

    private static func pairing(_ arguments: [String], options: ListOptions) async throws -> Any? {
        guard let action = arguments.first else {
            return filtered(try await residentData(path: "/v1/pairing/requests"), options: options)
        }
        guard ["approve", "deny"].contains(action), arguments.count == 2 else {
            throw Failure(message: "Use cargoctl pairing, cargoctl pairing approve <code> or cargoctl pairing deny <code>.")
        }
        let code = arguments[1].filter { $0.isASCII && $0.isNumber }
        guard code.count == 6 else { throw Failure(message: "The code has 6 digits. Run cargoctl pairing to see it.") }
        let body = try JSONSerialization.data(withJSONObject: ["code": code])
        return try await residentData(path: "/v1/pairing/\(action)", method: "POST", body: body)
    }

    /// `action` is wake or sleep.
    private static func screenPower(_ action: String, _ arguments: [String]) async throws -> Any {
        guard arguments.count == 1 else {
            throw Failure(message: "Use cargoctl \(action) <screen-name-or-id>. Run cargoctl screens for the names.")
        }
        guard let screens = try await residentData(path: "/v1/screens") as? [[String: Any]] else {
            throw Failure(message: "The resident API returned unexpected screen data.")
        }
        let value = arguments[0]
        let known = screens.compactMap { screen -> (id: UUID, name: String)? in
            guard let raw = screen["id"] as? String, let id = UUID(uuidString: raw),
                  let name = screen["name"] as? String else { return nil }
            return (id, name)
        }
        let match = UUID(uuidString: value).flatMap { id in known.first { $0.id == id } }
        let byName = known.filter { $0.name.caseInsensitiveCompare(value) == .orderedSame }
        if match == nil, byName.count > 1 {
            throw Failure(message: "More than one screen is named \(value). Use its ID from cargoctl screens.")
        }
        guard let target = match ?? byName.first else {
            let names = known.map(\.name).joined(separator: ", ")
            throw Failure(message: "No known screen is named \(value).\(names.isEmpty ? "" : " Known: \(names).")")
        }
        let body = try JSONSerialization.data(withJSONObject: ["target": target.id.uuidString])
        return try await residentData(path: "/v1/screens/\(action)", method: "POST", body: body)
    }

    /// A screen ID, or the name of a connected client (case-insensitive).
    private static func resolveScreen(_ value: String) async throws -> UUID {
        guard let presence = try await residentData(path: "/v1/presence") as? [String: Any],
              let clients = presence["clients"] as? [[String: Any]] else {
            throw Failure(message: "The resident API returned unexpected presence data.")
        }
        let screens = clients.compactMap { client -> (id: UUID, name: String)? in
            guard let raw = client["id"] as? String, let id = UUID(uuidString: raw),
                  let name = client["name"] as? String else { return nil }
            return (id, name)
        }
        if let id = UUID(uuidString: value) { return id }
        let matches = screens.filter { $0.name.caseInsensitiveCompare(value) == .orderedSame }
        guard let match = matches.first else {
            let known = screens.map(\.name).joined(separator: ", ")
            throw Failure(message: "No connected screen is named \(value).\(known.isEmpty ? "" : " Connected: \(known).")")
        }
        guard matches.count == 1 else {
            throw Failure(message: "More than one connected screen is named \(value). Use its ID from cargoctl players.")
        }
        return match.id
    }

    /// The Library title that `play` names. The rule lives in CargoShared (`CargoPlayTitle`),
    /// so the iPhone App Intents play the same way.
    typealias PlayLookup = CargoPlayTitle.Lookup

    static func lookUpPlayTitle(_ text: String, in library: [CargoRemoteLibraryItem]) -> PlayLookup {
        CargoPlayTitle.lookUp(text, in: library)
    }

    static func playAction(
        for item: CargoRemoteLibraryItem, season: Int?, episode: Int?, startAt: Double?,
        playbackProgress: [CargoRemotePlaybackProgress], personalCatalog: CargoPersonalCatalog
    ) throws -> CargoRemotePlayerAction {
        do {
            return try CargoPlayTitle.action(
                for: item, season: season, episode: episode, startAt: startAt,
                playbackProgress: playbackProgress, personalCatalog: personalCatalog
            )
        } catch let error as CargoPlayTitle.Failure {
            throw Failure(message: error.message)
        }
    }

    static func parsePlayerAction(_ arguments: [String]) throws -> CargoRemotePlayerAction {
        guard let name = arguments.first else { throw Failure(message: "player needs a command.") }
        let rest = Array(arguments.dropFirst())
        func noArguments() throws {
            guard rest.isEmpty else { throw Failure(message: "\(name) takes no arguments.") }
        }
        func oneTime() throws -> Double {
            guard rest.count == 1, let seconds = parsePlayerTime(rest[0]) else {
                throw Failure(message: "\(name) needs one time in seconds, mm:ss or h:mm:ss.")
            }
            return seconds
        }
        switch name {
        case "play":
            guard let item = rest.first else { throw Failure(message: "play needs a title: a Library ID, a key or a name.") }
            let numbers = Array(rest.dropFirst())
            func positive(_ value: String) throws -> Int {
                guard let number = Int(value), number > 0 else {
                    throw Failure(message: "Season and episode must be positive numbers.")
                }
                return number
            }
            func startTime(_ value: String) throws -> Double {
                guard let seconds = parsePlayerTime(value), seconds >= 0 else {
                    throw Failure(message: "The start time must be seconds, mm:ss or h:mm:ss.")
                }
                return seconds
            }
            switch numbers.count {
            case 0:
                return .play(libraryItemID: item, season: nil, episode: nil, startAt: nil)
            case 1:
                return .play(libraryItemID: item, season: nil, episode: nil, startAt: try startTime(numbers[0]))
            case 2:
                return .play(libraryItemID: item, season: try positive(numbers[0]), episode: try positive(numbers[1]), startAt: nil)
            case 3:
                return .play(
                    libraryItemID: item,
                    season: try positive(numbers[0]),
                    episode: try positive(numbers[1]),
                    startAt: try startTime(numbers[2])
                )
            default:
                throw Failure(message: "Use play ITEM [S E] [AT].")
            }
        case "pause": try noArguments(); return .pause
        case "resume": try noArguments(); return .resume
        case "seek": return .seek(seconds: try oneTime())
        case "skip":
            guard rest.count == 1, let seconds = Double(rest[0]), seconds.isFinite else {
                throw Failure(message: "skip needs a number of seconds. Use a negative number to go back.")
            }
            return .skip(seconds: seconds)
        case "subtitle":
            guard rest.count == 1, !rest[0].isEmpty else { throw Failure(message: "subtitle needs a track ID. Use off to hide subtitles.") }
            return .setSubtitle(trackID: rest[0] == "off" ? nil : rest[0])
        case "off": try noArguments(); return .setSubtitle(trackID: nil)
        case "audio":
            guard rest.count == 1, !rest[0].isEmpty else { throw Failure(message: "audio needs a track ID.") }
            return .setAudio(trackID: rest[0])
        case "next": try noArguments(); return .nextEpisode
        case "volume":
            guard rest == ["up"] || rest == ["down"] else { throw Failure(message: "volume needs up or down.") }
            return .volume(step: rest[0] == "up" ? 1 : -1)
        case "mute": try noArguments(); return .mute(true)
        case "unmute": try noArguments(); return .mute(false)
        case "stop": try noArguments(); return .stop
        case "sleep":
            guard rest.count == 1, let setting = CargoSleepTimerSetting(argument: rest[0]) else {
                throw Failure(message: "sleep needs minutes (1 to 600), end, or off.")
            }
            return .sleepTimer(setting)
        case "use-subtitle":
            guard rest.count == 1, !rest[0].isEmpty else {
                throw Failure(message: "use-subtitle needs an OpenSubtitles language code, such as en or pt-br.")
            }
            return .useSubtitle(language: rest[0])
        default:
            throw Failure(message: "Unknown player command \(name). Use play, pause, resume, seek, skip, subtitle, off, audio, next, stop, volume, mute, unmute, sleep, or use-subtitle.")
        }
    }

    static func parseCalendarAction(_ arguments: [String]) throws -> CargoLocalCalendarRequest.Action {
        guard arguments.count <= 1 else { throw Failure(message: "Use cargoctl calendar [status|url|rotate|revoke|check].") }
        guard let action = CargoLocalCalendarRequest.Action(rawValue: arguments.first ?? "status") else {
            throw Failure(message: "Unknown calendar action \(arguments[0]). Use status, url, rotate, revoke or check.")
        }
        return action
    }

    // MARK: - Digest and tonight

    static func parseDigestDays(_ arguments: [String]) throws -> Int {
        let usage = "Use cargoctl digest [--days <n>], with n from 1 to \(CargoDigestBuilder.days.upperBound)."
        switch arguments.count {
        case 0:
            return CargoDigestBuilder.defaultDays
        case 2 where arguments[0] == "--days":
            guard let days = Int(arguments[1]), CargoDigestBuilder.days.contains(days) else { throw Failure(message: usage) }
            return days
        default:
            throw Failure(message: usage)
        }
    }

    /// `limit` is the global `--limit` list option: here it sets how many picks come back.
    static func parseTonight(_ arguments: [String], limit: Int?) throws -> CargoTonightRequest {
        let usage = "Use cargoctl tonight --minutes <n> [--mood \(CargoTonightMood.allCases.map(\.rawValue).joined(separator: "|"))] [--limit <n>]."
        var minutes: Int?
        var mood: CargoTonightMood?
        var index = 0
        while index < arguments.count {
            guard index + 1 < arguments.count else { throw Failure(message: usage) }
            let value = arguments[index + 1]
            switch arguments[index] {
            case "--minutes":
                guard let number = Int(value), CargoTonight.minutes.contains(number) else {
                    throw Failure(message: "--minutes takes a number from \(CargoTonight.minutes.lowerBound) to \(CargoTonight.minutes.upperBound).")
                }
                minutes = number
            case "--mood":
                guard let parsed = CargoTonightMood(rawValue: value.lowercased()) else {
                    throw Failure(message: "Unknown mood \(value). Moods: \(CargoTonightMood.namesLine).")
                }
                mood = parsed
            default:
                throw Failure(message: usage)
            }
            index += 2
        }
        guard let minutes else { throw Failure(message: usage) }
        if let limit, !CargoTonight.limits.contains(limit) {
            throw Failure(message: "--limit takes a number from 1 to \(CargoTonight.limits.upperBound).")
        }
        return CargoTonightRequest(minutes: minutes, mood: mood, limit: limit)
    }

    /// Seconds, mm:ss or h:mm:ss.
    static func parsePlayerTime(_ value: String) -> Double? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let number = Double(part), number.isFinite, number >= 0 else { return nil }
            total = total * 60 + number
        }
        return total
    }

    // MARK: - Subscriptions and ledger commands

    static func parseSubscriptionCommand(_ arguments: [String]) throws -> CargoRemoteCommand {
        guard let action = arguments.first else {
            throw Failure(message: "subscriptions needs add-series, add-feed, pause, resume, remove, check, get-season, or profile.")
        }
        let rest = Array(arguments.dropFirst())
        switch action {
        case "add-series":
            var positional: [String] = []
            var year: Int?
            var backfill: CargoRemoteSubscriptionBackfillPolicy?
            var remaining = rest[...]
            while let token = remaining.popFirst() {
                switch token {
                case "--year":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw) else {
                        throw Failure(message: "--year needs a number.")
                    }
                    year = parsed
                case "--backfill":
                    guard let raw = remaining.popFirst(), let parsed = CargoRemoteSubscriptionBackfillPolicy(rawValue: raw) else {
                        throw Failure(message: "--backfill must be newOnly, currentSeason, or all.")
                    }
                    backfill = parsed
                default:
                    positional.append(token)
                }
            }
            guard positional.count >= 3 else {
                throw Failure(message: "add-series needs <imdb-id> <tmdb-id> <title>.")
            }
            guard let tmdbID = Int(positional[1]), tmdbID > 0 else {
                throw Failure(message: "tmdb-id must be a positive integer.")
            }
            let title = positional.dropFirst(2).joined(separator: " ")
            return .addSeriesSubscription(
                imdbID: positional[0],
                tmdbID: tmdbID,
                title: title,
                year: year,
                backfill: backfill
            )
        case "add-feed":
            var positional: [String] = []
            var keywords: [String] = []
            var unwanted: [String] = []
            var backfill: CargoRemoteSubscriptionBackfillPolicy?
            var remaining = rest[...]
            while let token = remaining.popFirst() {
                switch token {
                case "--keyword":
                    guard let value = remaining.popFirst() else { throw Failure(message: "--keyword needs a value.") }
                    keywords.append(value)
                case "--unwanted":
                    guard let value = remaining.popFirst() else { throw Failure(message: "--unwanted needs a value.") }
                    unwanted.append(value)
                case "--backfill":
                    guard let raw = remaining.popFirst(), let parsed = CargoRemoteSubscriptionBackfillPolicy(rawValue: raw) else {
                        throw Failure(message: "--backfill must be newOnly, currentSeason, or all.")
                    }
                    backfill = parsed
                default:
                    positional.append(token)
                }
            }
            guard positional.count >= 2 else {
                throw Failure(message: "add-feed needs <url> <title>.")
            }
            let title = positional.dropFirst().joined(separator: " ")
            return .addFeedSubscription(
                url: positional[0],
                title: title,
                keywords: keywords,
                unwantedKeywords: unwanted,
                backfill: backfill
            )
        case "pause":
            guard let raw = rest.first, let id = UUID(uuidString: raw) else {
                throw Failure(message: "pause needs a subscription UUID.")
            }
            return .setSubscriptionPaused(id: id, paused: true)
        case "resume":
            guard let raw = rest.first, let id = UUID(uuidString: raw) else {
                throw Failure(message: "resume needs a subscription UUID.")
            }
            return .setSubscriptionPaused(id: id, paused: false)
        case "remove":
            guard let raw = rest.first, let id = UUID(uuidString: raw) else {
                throw Failure(message: "remove needs a subscription UUID.")
            }
            return .removeSubscription(id: id)
        case "check":
            guard let raw = rest.first else { return .checkSubscriptions(id: nil) }
            guard let id = UUID(uuidString: raw) else {
                throw Failure(message: "check takes a subscription UUID, or nothing to check every series.")
            }
            return .checkSubscriptions(id: id)
        case "get-season":
            guard rest.count == 2, let id = UUID(uuidString: rest[0]) else {
                throw Failure(message: "get-season needs <subscription UUID> <season>.")
            }
            guard let season = Int(rest[1]), season > 0 else {
                throw Failure(message: "season must be a positive integer.")
            }
            return .getSeason(subscriptionID: id, season: season)
        case "profile":
            return try parseSubscriptionProfile(Array(rest))
        default:
            throw Failure(message: "Unknown subscriptions action \(action). Use add-series, add-feed, pause, resume, remove, check, get-season, or profile.")
        }
    }

    /// `profile <id> [--resolution <r>] [--max-gb <n>] [--codec <c>] [--pool <n>]` or `profile <id> --clear`.
    /// An option left out takes the profile default: 1080p, 4 GB, any codec, pool of 3. `--max-gb 0` removes the cap.
    static func parseSubscriptionProfile(_ rest: [String]) throws -> CargoRemoteCommand {
        guard let raw = rest.first, let id = UUID(uuidString: raw) else {
            throw Failure(message: "profile needs a subscription UUID.")
        }
        var remaining = rest.dropFirst()[...]
        var clear = false
        var resolution: String?
        var maxGB: Double?
        var codec: String?
        var pool: Int?
        while let token = remaining.popFirst() {
            switch token {
            case "--clear":
                clear = true
            case "--resolution":
                guard let value = remaining.popFirst(), !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw Failure(message: "--resolution needs a value such as 1080p.")
                }
                resolution = value
            case "--max-gb":
                guard let value = remaining.popFirst(), let parsed = Double(value), parsed >= 0, parsed.isFinite else {
                    throw Failure(message: "--max-gb needs a number of 0 or more. 0 removes the cap.")
                }
                maxGB = parsed
            case "--codec":
                guard let value = remaining.popFirst(), !value.isEmpty else {
                    throw Failure(message: "--codec needs a value such as x265.")
                }
                codec = value
            case "--pool":
                guard let value = remaining.popFirst(), let parsed = Int(value), parsed >= 1 else {
                    throw Failure(message: "--pool needs a whole number of 1 or more.")
                }
                pool = parsed
            default:
                throw Failure(message: "Unknown profile option \(token). Use --resolution, --max-gb, --codec, --pool, or --clear.")
            }
        }
        let hasOption = resolution != nil || maxGB != nil || codec != nil || pool != nil
        if clear {
            guard !hasOption else { throw Failure(message: "--clear cannot go with other profile options.") }
            return .setSubscriptionQuality(id: id, profile: nil)
        }
        guard hasOption else {
            throw Failure(message: "profile needs --resolution, --max-gb, --codec, --pool, or --clear.")
        }
        return .setSubscriptionQuality(id: id, profile: CargoRemoteQualityProfile(
            preferredResolution: resolution ?? "1080p",
            maxSizeBytes: maxGB.map { Int64(($0 * 1_000_000_000).rounded()) } ?? CargoRemoteQualityProfile.defaultMaxSizeBytes,
            preferredCodec: codec,
            topSeedersPoolSize: pool ?? CargoRemoteQualityProfile.defaultTopSeedersPoolSize
        ))
    }

    static func parseLedgerCommand(_ arguments: [String]) throws -> CargoRemoteCommand {
        guard let action = arguments.first else {
            throw Failure(message: "ledger needs set <imdb-id> <season> <episode> <state>.")
        }
        guard action == "set" else {
            throw Failure(message: "Unknown ledger action \(action). Use set <imdb-id> <season> <episode> <state>.")
        }
        let rest = Array(arguments.dropFirst())
        guard rest.count == 4 else {
            throw Failure(message: "ledger set needs <imdb-id> <season> <episode> <state>.")
        }
        guard let season = Int(rest[1]), season > 0, let episode = Int(rest[2]), episode > 0 else {
            throw Failure(message: "season and episode must be positive integers.")
        }
        guard let state = CargoRemoteEpisodeLedgerState(rawValue: rest[3]) else {
            let valid = CargoRemoteEpisodeLedgerState.allCases.map(\.rawValue).joined(separator: ", ")
            throw Failure(message: "Invalid ledger state \(rest[3]). Valid states: \(valid).")
        }
        return .setEpisodeLedgerState(imdbID: rest[0], season: season, episode: episode, state: state)
    }

    // MARK: - Transfers, Get and Inbox

    /// A Put.io transfer source: a magnet link or an http(s) URL. Pure, so tests can call it.
    static func transferLink(_ raw: String) throws -> String {
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.count <= 8192, !link.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw Failure(message: "Give one magnet link or http(s) URL.")
        }
        if link.lowercased().hasPrefix("magnet:?") { return link }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else {
            throw Failure(message: "Give one magnet link or http(s) URL.")
        }
        return link
    }

    /// `send-release <link> [--title <text>] [--watchlist <imdb-id>]`. With --watchlist, Cargo
    /// follows the Get on that Watchlist title until it lands in the Library.
    static func parseSendRelease(_ arguments: [String]) throws -> CargoRemoteCommand {
        let usage = "Use cargoctl send-release <magnet or URL> [--title <text>] [--watchlist <imdb-id>]."
        var link: String?
        var title: String?
        var imdbID: String?
        var values = arguments[...]
        while let token = values.popFirst() {
            switch token {
            case "--title":
                guard let value = values.popFirst()?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                      value.count <= 500 else {
                    throw Failure(message: "--title needs a value.")
                }
                title = value
            case "--watchlist":
                guard let value = values.popFirst(), let id = CargoIMDbLiteKey.normalized(value), id.hasPrefix("tt") else {
                    throw Failure(message: "--watchlist needs an IMDb ID, such as tt0133093.")
                }
                imdbID = id
            default:
                guard link == nil else { throw Failure(message: usage) }
                link = try transferLink(token)
            }
        }
        guard let link else { throw Failure(message: usage) }
        if let imdbID {
            return .sendWatchlistRelease(imdbID: imdbID, url: link, title: title ?? link, requestID: UUID())
        }
        return .sendChillRelease(url: link, title: title)
    }

    /// `inbox` lists the files that wait for organization or that failed. `inbox files` lists the files
    /// in `_Inbox` that no job covers (an extension put them there). `inbox organize <id>` organizes one
    /// into the library. `inbox replace <id>` does the same for a better release of a movie that the Library
    /// holds, and puts the old file in the macOS Trash. `inbox skip <id>` moves its file to the macOS Trash. The ID is a job UUID, or the
    /// ID of a file with no job, as `inbox files` shows it. `inbox clear-failed` drops the failed
    /// entries. `inbox scan` looks at the Inbox now.
    private static func handleInbox(_ arguments: [String], options: ListOptions) async throws -> Any? {
        if arguments == ["scan"] {
            // A companion that wrote a file into _Inbox calls this after its atomic rename.
            return try await residentData(path: "/v1/inbox/scan", method: "POST", body: Data("{}".utf8))
        }
        let snapshot = try await residentSnapshot()
        let jobs = snapshot["syncJobs"] as? [[String: Any]] ?? []
        let otherFiles = (snapshot["inboxItems"] as? [[String: Any]] ?? []).filter { $0["jobID"] == nil }
        if arguments.first == "replace", arguments.count == 2 {
            // The file is a better release of a movie in the Library. The resident puts the old file in the
            // macOS Trash, then organizes this one in its place. The ID is a job UUID or an item ID.
            let wanted = arguments[1].lowercased()
            let items = snapshot["inboxItems"] as? [[String: Any]] ?? []
            guard let item = items.first(where: {
                ($0["id"] as? String)?.lowercased() == wanted || ($0["jobID"] as? String)?.lowercased() == wanted
            }) else {
                throw Failure(message: "No Inbox entry has the ID \(arguments[1]). Run cargoctl inbox or cargoctl inbox files.")
            }
            guard let id = item["id"] as? String, let replaces = item["replaces"] as? [String: Any] else {
                throw Failure(message: "\(item["name"] as? String ?? "That file") does not replace a movie in the Library. It must be a better release of a movie that Cargo has read. Use inbox organize instead.")
            }
            _ = try await sendCommand(.replaceInboxItem(id: id))
            return [
                "replaced": replaces["libraryItemID"] ?? NSNull(), "with": item["name"] ?? NSNull(),
                "next": "The old file is in the macOS Trash on the resident. Run cargoctl library show to see the new one."
            ] as [String: Any]
        }
        switch (arguments.first, arguments.count) {
        case (nil, _):
            return filtered(jobs.filter { $0["status"] as? String != CargoRemoteLocalSyncStatus.completed.rawValue }, options: options)
        case ("files", 1):
            return filtered(otherFiles, options: options)
        case ("organize", 2), ("skip", 2):
            guard let id = UUID(uuidString: arguments[1]) else {
                // Not a job ID: a file with no job, by the ID that `inbox files` shows.
                guard let file = otherFiles.first(where: { $0["id"] as? String == arguments[1] }) else {
                    throw Failure(message: "No Inbox entry has the ID \(arguments[1]). Run cargoctl inbox or cargoctl inbox files.")
                }
                if arguments[0] == "skip" {
                    _ = try await sendCommand(.skipInboxItem(id: arguments[1]))
                    return ["skipped": file["name"] ?? NSNull(), "next": "The file is in the macOS Trash on the resident."] as [String: Any]
                }
                guard file["canOrganize"] as? Bool == true else {
                    throw Failure(message: "Cargo cannot name \(file["name"] as? String ?? "that file"). Rename it, or skip it.")
                }
                _ = try await sendCommand(.organizeInboxItem(id: arguments[1]))
                return ["organized": file["name"] ?? NSNull(), "next": "Run cargoctl library to see it."] as [String: Any]
            }
            guard let job = jobs.first(where: { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id }) else {
                throw Failure(message: "No Inbox entry has the ID \(arguments[1]). Run cargoctl inbox.")
            }
            guard job["status"] as? String == CargoRemoteLocalSyncStatus.needsReview.rawValue else {
                throw Failure(message: "\(job["name"] as? String ?? "That file") does not wait for organization. Its status is \(job["statusLabel"] as? String ?? "unknown").")
            }
            if arguments[0] == "skip" {
                _ = try await sendCommand(.skipInboxJob(id: id))
                return ["skipped": job["name"] ?? NSNull(), "next": "The file is in the macOS Trash on the resident."] as [String: Any]
            }
            _ = try await sendCommand(.organizeLocalJob(id: id))
            return ["organized": job["name"] ?? NSNull(), "next": "Run cargoctl library to see it."] as [String: Any]
        case ("clear-failed", 1):
            return try await sendCommand(.clearFailedJobs)
        default:
            throw Failure(message: "Use cargoctl inbox, inbox files, inbox scan, inbox organize <id>, inbox replace <id>, inbox skip <id> or inbox clear-failed.")
        }
    }

    // MARK: - Extensions

    enum ExtensionCommand: Equatable {
        case list
        case add(url: String, readsToken: Bool, allowNonLoopback: Bool)
        case remove(id: String)
        case refresh(id: String?)
        case setupSave(id: String, stepID: String)
        case setupTest(id: String)
        case jobs
        case jobAction(extensionID: String, jobID: String, action: CargoExtensionJobAction)
        case catalog(extensionID: String, catalogID: String, kind: CargoIMDbLiteMediaType, page: Int)
        case destination(
            extensionID: String, destinationID: String,
            collectionID: String?, facets: [String: String], sort: String?, query: String, cursor: String?, surprise: Bool
        )
        case videoFeed(extensionID: String, sourceID: String, cursor: String?, limit: Int?)
        case videoSearch(extensionID: String, sourceID: String, query: String, cursor: String?, limit: Int?)
        case videoChannel(extensionID: String, sourceID: String, channelID: String, cursor: String?, limit: Int?)
        case options(extensionID: String, actionID: String, title: CargoExtensionTitleRef)
        case run(extensionID: String, actionID: String, title: CargoExtensionTitleRef, optionID: String?)
    }

    private static func parseExtensionPair(
        _ args: [String], usage: String
    ) throws -> (extensionID: String, targetID: String, rest: ArraySlice<String>) {
        guard let first = args.first else { throw Failure(message: usage) }
        if first.contains(":") {
            let (ext, target) = try parseExtensionTarget(first, usage: usage)
            return (ext, target, args.dropFirst())
        }
        guard args.count >= 2,
              CargoExtensionProtocol.isValidIdentifier(args[0]),
              CargoExtensionProtocol.isValidIdentifier(args[1]) else {
            throw Failure(message: usage)
        }
        return (args[0], args[1], args.dropFirst(2))
    }

    /// `<extID>:<targetID>`, both valid cargo.ext.v1 identifiers.
    private static func parseExtensionTarget(_ text: String, usage: String) throws -> (String, String) {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2,
              CargoExtensionProtocol.isValidIdentifier(parts[0]),
              CargoExtensionProtocol.isValidIdentifier(parts[1]) else {
            throw Failure(message: usage)
        }
        return (parts[0], parts[1])
    }

    /// `movie|tv` and the title flags of `extensions options` and `extensions run`. `--option`
    /// is read only when `allowsOption`.
    private static func parseExtensionTitle(
        _ arguments: [String], allowsOption: Bool, usage: String
    ) throws -> (title: CargoExtensionTitleRef, optionID: String?) {
        guard let kindText = arguments.first,
              let kind = CargoIMDbLiteMediaType(rawValue: kindText), kind == .movie || kind == .tv else {
            throw Failure(message: usage)
        }
        var tmdbID: Int?, imdbID: String?, title: String?, year: Int?, season: Int?, episode: Int?, optionID: String?
        var rest = Array(arguments.dropFirst())[...]
        func positive(_ flag: String, _ value: String) throws -> Int {
            guard let number = Int(value), number > 0 else { throw Failure(message: "\(flag) needs a number above 0.") }
            return number
        }
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { throw Failure(message: "\(flag) needs a value. \(usage)") }
            switch flag {
            case "--tmdb": tmdbID = try positive(flag, value)
            case "--imdb": imdbID = value
            case "--title": title = value
            case "--year": year = try positive(flag, value)
            case "--season": season = try positive(flag, value)
            case "--episode": episode = try positive(flag, value)
            case "--option" where allowsOption: optionID = value
            default: throw Failure(message: usage)
            }
        }
        let ref = CargoExtensionTitleRef(
            mediaType: kind, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year, season: season, episode: episode
        )
        guard ref.tmdbID != nil || ref.imdbID != nil || ref.title != nil else {
            throw Failure(message: "Give --tmdb, --imdb or --title. \(usage)")
        }
        if imdbID != nil, ref.imdbID == nil { throw Failure(message: "--imdb takes an IMDb ID such as tt0063350.") }
        if let optionID, CargoExtensionProtocol.sanitizeText(optionID, maxLength: 256) == nil {
            throw Failure(message: "--option needs an option ID.")
        }
        return (ref, optionID)
    }

    /// `extensions [list] | add <url> [--token] [--allow-remote] | remove <id> | refresh [id] | jobs
    /// | job <extID>:<jobID> <action>`. Pure, so tests can call it.
    static func parseExtensionCommand(_ arguments: [String]) throws -> ExtensionCommand {
        let addUsage = "Use cargoctl extensions add <url> [--token] [--allow-remote]. --token reads the token from stdin."
        guard let subcommand = arguments.first else { return .list }
        let rest = Array(arguments.dropFirst())
        switch subcommand {
        case "list" where rest.isEmpty:
            return .list
        case "add":
            var url: String?
            var readsToken = false
            var allowRemote = false
            for argument in rest {
                switch argument {
                case "--token": readsToken = true
                case "--allow-remote": allowRemote = true
                default:
                    guard !argument.hasPrefix("-"), url == nil else { throw Failure(message: addUsage) }
                    url = argument
                }
            }
            guard let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(message: addUsage)
            }
            return .add(url: url, readsToken: readsToken, allowNonLoopback: allowRemote)
        case "remove":
            guard rest.count == 1, CargoExtensionProtocol.isValidIdentifier(rest[0]) else {
                throw Failure(message: "Use cargoctl extensions remove <id>. Run cargoctl extensions for the IDs.")
            }
            return .remove(id: rest[0])
        case "refresh":
            guard rest.count <= 1, rest.allSatisfy(CargoExtensionProtocol.isValidIdentifier) else {
                throw Failure(message: "Use cargoctl extensions refresh [id].")
            }
            return .refresh(id: rest.first)
        case "setup-save":
            guard rest.count == 2, rest.allSatisfy(CargoExtensionProtocol.isValidIdentifier) else {
                throw Failure(message: "Use cargoctl extensions setup-save <id> <stepID>, with a JSON object of field values on stdin.")
            }
            return .setupSave(id: rest[0], stepID: rest[1])
        case "setup-test":
            guard rest.count == 1, CargoExtensionProtocol.isValidIdentifier(rest[0]) else {
                throw Failure(message: "Use cargoctl extensions setup-test <id>.")
            }
            return .setupTest(id: rest[0])
        case "jobs" where rest.isEmpty:
            return .jobs
        case "job":
            let usage = "Use cargoctl extensions job <extID>:<jobID> retry|cancel|remove. Run cargoctl extensions jobs for the IDs."
            guard rest.count == 2 else { throw Failure(message: usage) }
            let parts = rest[0].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2,
                  CargoExtensionProtocol.isValidIdentifier(parts[0]),
                  CargoExtensionProtocol.isValidIdentifier(parts[1]),
                  let action = CargoExtensionJobAction(rawValue: rest[1]) else {
                throw Failure(message: usage)
            }
            return .jobAction(extensionID: parts[0], jobID: parts[1], action: action)
        case "catalog":
            let usage = "Use cargoctl extensions catalog <extID>:<catalogID> [movie|tv] [--page <n>]. Run cargoctl extensions for the IDs."
            guard let target = rest.first else { throw Failure(message: usage) }
            let (extensionID, catalogID) = try parseExtensionTarget(target, usage: usage)
            var kind = CargoIMDbLiteMediaType.movie
            var page = 1
            var flags = Array(rest.dropFirst())[...]
            while let argument = flags.popFirst() {
                switch argument {
                case "movie": kind = .movie
                case "tv": kind = .tv
                case "--page":
                    guard let value = flags.popFirst().flatMap(Int.init), value >= 1 else {
                        throw Failure(message: "--page needs a number of 1 or more.")
                    }
                    page = value
                default: throw Failure(message: usage)
                }
            }
            return .catalog(extensionID: extensionID, catalogID: catalogID, kind: kind, page: page)
        case "destination":
            let usage = "Use cargoctl extensions destination <extID>:<destID> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]."
            let parsedTarget = try parseExtensionPair(rest, usage: usage)
            let flags = try parseDestinationFlags(Array(parsedTarget.rest), usage: usage)
            return .destination(
                extensionID: parsedTarget.extensionID,
                destinationID: parsedTarget.targetID,
                collectionID: flags.collectionID,
                facets: flags.facets,
                sort: flags.sort,
                query: flags.query,
                cursor: flags.cursor,
                surprise: flags.surprise
            )
        case "video-feed":
            let usage = "Use cargoctl extensions video-feed <extID>:<sourceID> [--cursor <c>] [--limit <n>]."
            let parsed = try parseExtensionPair(rest, usage: usage)
            var cursor: String?, limit: Int?
            var flags = Array(parsed.rest)[...]
            while let flag = flags.popFirst() {
                switch flag {
                case "--cursor":
                    guard let value = flags.popFirst(), !value.isEmpty else { throw Failure(message: "--cursor needs a value.") }
                    cursor = value
                case "--limit":
                    guard let value = flags.popFirst().flatMap(Int.init), (1...100).contains(value) else {
                        throw Failure(message: "--limit needs a number from 1 to 100.")
                    }
                    limit = value
                default: throw Failure(message: usage)
                }
            }
            return .videoFeed(extensionID: parsed.extensionID, sourceID: parsed.targetID, cursor: cursor, limit: limit)
        case "video-search":
            let usage = "Use cargoctl extensions video-search <extID>:<sourceID> <query> [--cursor <c>] [--limit <n>]."
            let parsed = try parseExtensionPair(rest, usage: usage)
            var words: [String] = []
            var cursor: String?, limit: Int?
            var flags = Array(parsed.rest)[...]
            while let arg = flags.popFirst() {
                switch arg {
                case "--cursor":
                    guard let value = flags.popFirst(), !value.isEmpty else { throw Failure(message: "--cursor needs a value.") }
                    cursor = value
                case "--limit":
                    guard let value = flags.popFirst().flatMap(Int.init), (1...100).contains(value) else {
                        throw Failure(message: "--limit needs a number from 1 to 100.")
                    }
                    limit = value
                default:
                    guard !arg.hasPrefix("-") else { throw Failure(message: usage) }
                    words.append(arg)
                }
            }
            let query = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw Failure(message: usage) }
            return .videoSearch(extensionID: parsed.extensionID, sourceID: parsed.targetID, query: query, cursor: cursor, limit: limit)
        case "video-channel":
            let usage = "Use cargoctl extensions video-channel <extID>:<sourceID> <channelID> [--cursor <c>] [--limit <n>]."
            let parsed = try parseExtensionPair(rest, usage: usage)
            var flags = Array(parsed.rest)[...]
            guard let channelID = flags.popFirst(), CargoExtensionProtocol.isValidIdentifier(channelID) else {
                throw Failure(message: usage)
            }
            var cursor: String?, limit: Int?
            while let flag = flags.popFirst() {
                switch flag {
                case "--cursor":
                    guard let value = flags.popFirst(), !value.isEmpty else { throw Failure(message: "--cursor needs a value.") }
                    cursor = value
                case "--limit":
                    guard let value = flags.popFirst().flatMap(Int.init), (1...100).contains(value) else {
                        throw Failure(message: "--limit needs a number from 1 to 100.")
                    }
                    limit = value
                default: throw Failure(message: usage)
                }
            }
            return .videoChannel(extensionID: parsed.extensionID, sourceID: parsed.targetID, channelID: channelID, cursor: cursor, limit: limit)
        case "options":
            let usage = "Use cargoctl extensions options <extID>:<actionID> movie|tv --tmdb <id> | --imdb <tt…> | --title <text> [--year <yyyy>] [--season <n>] [--episode <n>]."
            guard let target = rest.first else { throw Failure(message: usage) }
            let (extensionID, actionID) = try parseExtensionTarget(target, usage: usage)
            let parsed = try parseExtensionTitle(Array(rest.dropFirst()), allowsOption: false, usage: usage)
            return .options(extensionID: extensionID, actionID: actionID, title: parsed.title)
        case "run":
            let usage = "Use cargoctl extensions run <extID>:<actionID> movie|tv --tmdb <id> | --imdb <tt…> | --title <text> [--year <yyyy>] [--season <n>] [--episode <n>] [--option <id>]."
            guard let target = rest.first else { throw Failure(message: usage) }
            let (extensionID, actionID) = try parseExtensionTarget(target, usage: usage)
            let parsed = try parseExtensionTitle(Array(rest.dropFirst()), allowsOption: true, usage: usage)
            return .run(extensionID: extensionID, actionID: actionID, title: parsed.title, optionID: parsed.optionID)
        default:
            throw Failure(message: "Use cargoctl extensions, extensions add, remove, refresh, setup-save, setup-test, jobs, job, catalog, video-feed, video-search, video-channel, options or run. Run cargoctl help.")
        }
    }

    private static func handleExtensions(_ arguments: [String], options: ListOptions) async throws -> Any? {
        let encoder = JSONEncoder()
        func manage(_ request: CargoLocalExtensionsRequest) async throws -> Any {
            try await residentData(
                path: CargoRemoteAPIRouter.localExtensionsPath, method: "POST",
                body: try encoder.encode(request), timeout: 30, localOnly: true
            )
        }
        switch try parseExtensionCommand(arguments) {
        case .list:
            return filtered(try await residentData(path: "/v1/extensions"), options: options)
        case .add(let url, let readsToken, let allowNonLoopback):
            var token: String?
            if readsToken {
                guard !CargoMCP.isInvocation else {
                    throw Failure(message: "cargo-mcp cannot set an extension token. Run cargoctl extensions add <url> --token in a terminal.")
                }
                token = try readSecret(prompt: "Extension token: ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard token?.isEmpty == false else { throw Failure(message: "The token is empty.") }
            }
            return try await manage(CargoLocalExtensionsRequest(
                action: .add, url: url, token: token, allowNonLoopback: allowNonLoopback
            ))
        case .remove(let id):
            return try await manage(CargoLocalExtensionsRequest(action: .remove, id: id))
        case .refresh(let id):
            return filtered(try await manage(CargoLocalExtensionsRequest(action: .refresh, id: id)), options: options)
        case .setupSave(let id, let stepID):
            guard !CargoMCP.isInvocation else {
                throw Failure(message: "cargo-mcp cannot save extension setup values. Run cargoctl extensions setup-save in a terminal.")
            }
            // The values come from a hidden prompt or stdin as one JSON object, never from an argument.
            let raw = try readSecret(prompt: "Field values as JSON: ")
            guard let values = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] else {
                throw Failure(message: "The values must be one JSON object of strings, such as {\"apiKey\": \"…\"}.")
            }
            return filtered(try await manage(CargoLocalExtensionsRequest(
                action: .setupSave, id: id, stepID: stepID, values: values
            )), options: options)
        case .setupTest(let id):
            return filtered(try await manage(CargoLocalExtensionsRequest(action: .setupTest, id: id)), options: options)
        case .jobs:
            return filtered(try await residentData(path: "/v1/extensions/jobs"), options: options)
        case .jobAction(let extensionID, let jobID, let action):
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/jobs/\(jobID)/action", method: "POST",
                body: try encoder.encode(CargoExtensionJobActionRequest(action: action)), timeout: 30
            )
        case .catalog(let extensionID, let catalogID, let kind, let page):
            // --limit is the page size here: the extension pages the catalog, not cargoctl.
            let request = CargoExtensionCatalogRequest(kind: kind, page: page, limit: options.limit ?? 40)
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/catalogs/\(catalogID)", method: "POST",
                body: try encoder.encode(request), timeout: 30
            )
        case .destination(let extensionID, let destinationID, let collectionID, let facets, let sort, let query, let cursor, let surprise):
            let request = CargoDestinationPageRequest(
                destinationID: destinationID,
                collectionID: collectionID,
                facets: facets,
                sort: sort,
                query: query,
                cursor: cursor
            )
            let data = try await residentData(
                path: "/v1/extensions/\(extensionID)/destinations/\(destinationID)", method: "POST",
                body: try encoder.encode(request), timeout: 30
            )
            if surprise {
                return try surprisePayload(from: data, encoder: encoder)
            }
            return data
        case .videoFeed(let extensionID, let sourceID, let cursor, let limit):
            let request = CargoExtensionVideoFeedRequest(cursor: cursor, limit: limit ?? options.limit ?? 40)
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/video/\(sourceID)/feed", method: "POST",
                body: try encoder.encode(request), timeout: 30
            )
        case .videoSearch(let extensionID, let sourceID, let query, let cursor, let limit):
            let request = CargoExtensionVideoSearchRequest(query: query, cursor: cursor, limit: limit ?? options.limit ?? 25)
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/video/\(sourceID)/search", method: "POST",
                body: try encoder.encode(request), timeout: 30
            )
        case .videoChannel(let extensionID, let sourceID, let channelID, let cursor, let limit):
            let request = CargoExtensionVideoChannelRequest(
                channelID: channelID, cursor: cursor, limit: limit ?? options.limit ?? 40
            )
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/video/\(sourceID)/channel", method: "POST",
                body: try encoder.encode(request), timeout: 30
            )
        case .options(let extensionID, let actionID, let title):
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/actions/\(actionID)/options", method: "POST",
                body: try encoder.encode(CargoExtensionOptionsRequest(title: title)), timeout: 30
            )
        case .run(let extensionID, let actionID, let title, let optionID):
            return try await residentData(
                path: "/v1/extensions/\(extensionID)/actions/\(actionID)/run", method: "POST",
                body: try encoder.encode(CargoExtensionRunRequest(title: title, optionID: optionID)), timeout: 30
            )
        }
    }

    // MARK: - Settings

    /// `settings`, `settings keys`, `settings set <name> <value>`, `settings secret set|clear <name>`.
    /// A secret comes from a hidden prompt or from stdin, never from an argument, and never prints.
    private static func handleSettings(_ arguments: [String]) async throws -> Any {
        let usage = "Use cargoctl settings, settings keys, settings set <name> <value>, settings secret set <name> (value on stdin) or settings secret clear <name>."
        let request: CargoLocalSettingsRequest
        switch (arguments.first, arguments.count) {
        case (nil, _):
            request = CargoLocalSettingsRequest(action: .read)
        case ("keys", 1):
            return [
                "settings": Dictionary(uniqueKeysWithValues: CargoSettingKey.allCases.map { ($0.rawValue, $0.help) }),
                "secrets": Dictionary(uniqueKeysWithValues: CargoSecretName.allCases.map { ($0.rawValue, $0.help) })
            ]
        case ("set", 3):
            if CargoSecretName(rawValue: arguments[1]) != nil {
                throw Failure(message: "\(arguments[1]) is a secret. Use cargoctl settings secret set \(arguments[1]), with the value on stdin.")
            }
            guard let key = CargoSettingKey(rawValue: arguments[1]) else {
                throw Failure(message: "Unknown setting \(arguments[1]). Run cargoctl settings keys.")
            }
            // Check here too, so a bad value fails before it reaches the resident.
            do { _ = try key.change(from: arguments[2]) } catch { throw Failure(message: error.localizedDescription) }
            request = CargoLocalSettingsRequest(action: .set, key: key.rawValue, value: arguments[2])
        case ("secret", 3) where ["set", "clear"].contains(arguments[1]):
            guard !CargoMCP.isInvocation else {
                throw Failure(message: "cargo-mcp cannot change a secret. Run cargoctl settings secret in a terminal.")
            }
            guard let name = CargoSecretName(rawValue: arguments[2]) else {
                throw Failure(message: "Unknown secret \(arguments[2]). Run cargoctl settings keys.")
            }
            if arguments[1] == "clear" {
                request = CargoLocalSettingsRequest(action: .clearSecret, key: name.rawValue)
            } else {
                let value: String
                do { value = try name.validated(try readSecret(prompt: "\(name.rawValue): ")) } catch let failure as Failure {
                    throw failure
                } catch {
                    throw Failure(message: error.localizedDescription)
                }
                request = CargoLocalSettingsRequest(action: .setSecret, key: name.rawValue, value: value)
            }
        default:
            throw Failure(message: usage)
        }
        return try await residentData(
            path: CargoRemoteAPIRouter.localSettingsPath,
            method: "POST",
            body: JSONEncoder().encode(request),
            localOnly: true
        )
    }

    /// A hidden prompt on a terminal, else all of stdin. The value is never echoed.
    private static func readSecret(prompt: String) throws -> String {
        if isatty(STDIN_FILENO) != 0 {
            var buffer = [CChar](repeating: 0, count: 4098)
            defer { for index in buffer.indices { buffer[index] = 0 } }
            guard readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF | RPP_REQUIRE_TTY) != nil else {
                throw Failure(message: "Cargo could not read the secret from the terminal.")
            }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard data.count <= 8192 else { throw Failure(message: "The secret on stdin is too long.") }
        return String(decoding: data, as: UTF8.self)
    }


    // MARK: - Watched

    /// The title behind a typed TMDB key, as the personal catalog stores it.
    private static func personalTitle(typedKey raw: String) async throws -> CargoPersonalTitle {
        guard let key = CargoIMDbLiteTitleKey(raw), case .tmdb(let type, let id) = key else {
            throw Failure(message: "Use a typed TMDB key such as tmdb:tv:1396.")
        }
        let body = try JSONEncoder().encode(CargoIMDbLiteSearchRequest(
            query: "tmdb:\(type.rawValue):\(id)", mediaType: .all, companyID: nil, page: 1
        ))
        let result = try await residentData(path: "/v1/imdb-lite/search", method: "POST", body: body) as? [String: Any]
        guard let hit = (result?["results"] as? [[String: Any]])?.first else {
            throw Failure(message: "Cargo could not find that title.")
        }
        return try JSONDecoder().decode(CargoIMDbLiteSearchHit.self, from: JSONSerialization.data(withJSONObject: hit)).personalTitle
    }

    private static func handleWatched(_ arguments: [String], options: ListOptions) async throws -> Any {
        var rest = arguments
        if rest.first == "date" || rest.first == "remove" {
            return try await handleViewingEntry(rest)
        }
        if rest.isEmpty || rest.first == "--since" {
            var since: Date?
            if !rest.isEmpty {
                guard rest.count == 2, let date = parseSince(rest[1]) else {
                    throw Failure(message: "--since takes an ISO date, or an age like 12h or 3d.")
                }
                since = date
            }
            let snapshot = try await typedSnapshot()
            let rows = viewingHistory(
                snapshot.personalCatalog, library: snapshot.library,
                libraryAvailable: snapshot.libraryAvailable, since: since
            )
            return filtered(rows, options: options) ?? []
        }
        guard rest.first == "set" else {
            throw Failure(message: "Use cargoctl watched [--since <date>] or watched set <typed-tmdb-key> [S E] [--unwatched].")
        }
        rest.removeFirst()
        var watched = true
        if let flag = rest.firstIndex(of: "--unwatched") {
            watched = false
            rest.remove(at: flag)
        }
        var episode: CargoPersonalEpisode?
        switch rest.count {
        case 1:
            break
        case 3:
            guard let season = Int(rest[1]), let number = Int(rest[2]), season >= 0, number > 0 else {
                throw Failure(message: "season and episode must be numbers.")
            }
            episode = CargoPersonalEpisode(season: season, episode: number)
        default:
            throw Failure(message: "Use cargoctl watched set <typed-tmdb-key> [S E] [--unwatched].")
        }
        let title = try await personalTitle(typedKey: rest[0])
        return try await sendCommand(.editPersonalCatalog(
            .setWatched(title: title, episode: episode, watched: watched, requestID: UUID())
        ))
    }

    // MARK: - Diary (#106)

    private static func parseYear(_ text: String) throws -> Int {
        guard let year = Int(text), CargoViewingDiary.years.contains(year) else {
            throw Failure(message: "Give a year such as 2026.")
        }
        return year
    }

    private static func handleDiary(_ arguments: [String], options: ListOptions) async throws -> Any {
        func post<Body: Encodable>(_ path: String, _ body: Body) async throws -> Any {
            try await residentData(path: path, method: "POST", body: try JSONEncoder().encode(body))
        }
        var rest = arguments
        switch rest.first {
        case "year":
            rest.removeFirst()
            guard rest.count <= 1 else { throw Failure(message: "Use cargoctl diary year [<yyyy>].") }
            let year = try rest.first.map(parseYear) ?? Calendar.current.component(.year, from: Date())
            return try await post("/v1/diary/year", CargoYearInReviewRequest(year: year))
        case "note":
            rest.removeFirst()
            let usage = "Use cargoctl diary note <typed-tmdb-key> <text>, or cargoctl diary note <typed-tmdb-key> --clear."
            guard rest.count >= 2 else { throw Failure(message: usage) }
            let key = rest.removeFirst()
            let note: String? = rest == ["--clear"] ? nil : rest.joined(separator: " ")
            if let note, note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Failure(message: usage) }
            let title = try await personalTitle(typedKey: key)
            return try await sendCommand(.editPersonalCatalog(.setViewingNote(title: title, note: note)))
        case "export":
            rest.removeFirst()
            var format = CargoDiaryExportFormat.json
            var year: Int?
            var out: String?
            while !rest.isEmpty {
                let flag = rest.removeFirst()
                guard !rest.isEmpty else { throw Failure(message: "\(flag) needs a value.") }
                let value = rest.removeFirst()
                switch flag {
                case "--format":
                    guard let parsed = CargoDiaryExportFormat(rawValue: value) else {
                        throw Failure(message: "--format is json or letterboxd.")
                    }
                    format = parsed
                case "--year": year = try parseYear(value)
                case "--out": out = value
                default: throw Failure(message: "Use cargoctl diary export [--format json|letterboxd] [--year <yyyy>] [--out <file>].")
                }
            }
            let reply = try await post("/v1/diary/export", CargoDiaryExportRequest(format: format, year: year))
            guard let out else { return reply }
            guard var object = reply as? [String: Any], let content = object["content"] as? String else {
                throw Failure(message: "The resident sent no export.")
            }
            let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw Failure(message: "\(url.path) exists. Choose a new file name.")
            }
            try Data(content.utf8).write(to: url, options: .atomic)
            object["content"] = nil
            object["path"] = url.path
            return object
        default:
            var year: Int?
            while !rest.isEmpty {
                let flag = rest.removeFirst()
                guard flag == "--year", !rest.isEmpty else {
                    throw Failure(message: "Use cargoctl diary [--year <yyyy>] [--limit <n>].")
                }
                year = try parseYear(rest.removeFirst())
            }
            return try await post("/v1/diary", CargoDiaryRequest(year: year, limit: options.limit))
        }
    }

    /// The viewing history, newest first: one row per watch, with the event ID that
    /// `watched date` and `watched remove` take. `onSSD` says if the Library holds it now.
    static func viewingHistory(
        _ catalog: CargoPersonalCatalog, library: [CargoRemoteLibraryItem], libraryAvailable: Bool?, since: Date?
    ) -> [[String: Any]] {
        let formatter = ISO8601DateFormatter()
        return catalog.viewingHistory
            .filter { event in since.map { event.watchedAt >= $0 } ?? true }
            .sorted { $0.watchedAt > $1.watchedAt }
            .map { event in
                var row: [String: Any] = [
                    "id": event.id.uuidString,
                    "title": event.title.title,
                    "mediaType": event.title.mediaType.rawValue,
                    "watchedAt": formatter.string(from: event.watchedAt),
                    "source": event.source.rawValue,
                    "onSSD": event.isAvailable(in: library, libraryAvailable: libraryAvailable)
                ]
                if let year = event.title.year { row["year"] = year }
                if let key = event.title.key { row["key"] = key }
                if let imdbID = event.title.imdbID { row["imdbID"] = imdbID }
                if let episode = event.episode {
                    row["season"] = episode.season
                    row["episode"] = episode.episode
                    if let name = episode.name { row["episodeName"] = name }
                }
                return row
            }
    }

    /// Corrects or removes one viewing history entry by its ID.
    private static func handleViewingEntry(_ arguments: [String]) async throws -> Any {
        let usage = "Use cargoctl watched date <event-id> <iso-date> or cargoctl watched remove <event-id>."
        guard arguments.count >= 2, let id = UUID(uuidString: arguments[1]) else { throw Failure(message: usage) }
        if arguments[0] == "remove", arguments.count == 2 {
            return try await sendCommand(.editPersonalCatalog(.removeViewingEvent(id: id)))
        }
        guard arguments[0] == "date", arguments.count == 3 else { throw Failure(message: usage) }
        let full = ISO8601DateFormatter()
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        guard let date = full.date(from: arguments[2]) ?? day.date(from: arguments[2]) else {
            throw Failure(message: "Use an ISO date such as 2026-11-30 or 2026-11-30T20:00:00Z.")
        }
        return try await sendCommand(.editPersonalCatalog(.setViewingEventDate(id: id, watchedAt: date)))
    }

    // MARK: - Film lists

    private static func handleFilmLists(_ arguments: [String]) async throws -> Any? {
        if arguments.first == "refresh", arguments.count == 1 {
            return try await sendCommand(.refreshFilmLists)
        }
        guard arguments.isEmpty else { throw Failure(message: "Use cargoctl film-lists or cargoctl film-lists refresh.") }
        let snapshot = try await typedSnapshot()
        let formatter = ISO8601DateFormatter()
        return CargoFilmList.allCases.map { list -> [String: Any] in
            var row: [String: Any] = ["id": list.rawValue, "title": list.title]
            if let data = snapshot.filmList(list), let progress = snapshot.filmListProgress(list) {
                row["films"] = progress.total
                row["inLibrary"] = progress.owned
                row["watched"] = progress.watched
                row["fetchedAt"] = formatter.string(from: data.refreshedAt)
                row["withoutTMDBMatch"] = data.entries.filter { $0.tmdbID == nil }.count
            } else {
                row["status"] = "not fetched yet"
            }
            return row
        }
    }

    // MARK: - Clean-up

    private static func handleCleanup(_ arguments: [String]) async throws -> Any {
        let snapshot = try await residentSnapshot()
        guard let raw = snapshot["libraryCleanup"] as? [String: Any] else {
            throw Failure(message: "The resident has no clean-up report. Update Cargo on the resident.")
        }
        let report = try snapshotDecoder.decode(CargoCleanupReport.self, from: JSONSerialization.data(withJSONObject: raw))
        let now = Date()
        let formatter = ISO8601DateFormatter()
        func describe(_ title: CargoCleanupTitle) -> [String: Any] {
            [
                "id": title.id, "title": title.title, "doneAt": formatter.string(from: title.doneAt),
                "leavesAt": formatter.string(from: title.leavesAt), "kept": title.isKept,
                "status": title.isKept ? "kept" : title.leavesAt <= now ? "due" : "waiting"
            ]
        }
        switch arguments.first ?? "status" {
        case "status":
            return [
                "summary": report.summaryLine(at: now),
                "enabled": report.settings.enabled,
                "waitDays": report.settings.waitDays,
                "activeSince": report.settings.cleanupActiveSince.map { formatter.string(from: $0) } ?? "not set",
                "libraryOffline": report.libraryOffline,
                "leavingSoon": report.leavingSoon(at: now).map(describe),
                "titles": report.titles.map(describe)
            ] as [String: Any]
        case "run":
            let due = report.due(at: now)
            guard report.settings.enabled else { throw Failure(message: "Clean-up is off. Turn it on in Settings, Automation, or run cargoctl settings set cleanup.enabled on.") }
            guard !report.libraryOffline else { throw Failure(message: "The library volume is offline. Cargo moves nothing.") }
            if arguments.dropFirst().contains("--dry-run") {
                return ["dryRun": true, "wouldMove": due.map(describe)] as [String: Any]
            }
            _ = try await sendCommand(.runLibraryCleanup)
            return ["requested": due.map(describe), "next": "Run cargoctl pending-trash and cargoctl history to see the result."] as [String: Any]
        case "keep", "unkeep":
            guard arguments.count == 2 else { throw Failure(message: "Use cargoctl cleanup keep|unkeep <library-id>.") }
            let library = snapshot["library"] as? [[String: Any]] ?? []
            guard let entry = library.first(where: { $0["id"] as? String == arguments[1] }) else {
                throw Failure(message: "No library title has the ID \(arguments[1]). Run cargoctl library.")
            }
            let item = try snapshotDecoder.decode(CargoRemoteLibraryItem.self, from: JSONSerialization.data(withJSONObject: entry))
            guard let title = item.personalTitle else {
                throw Failure(message: "\(item.title) has no TMDB match, so clean-up never touches it.")
            }
            let keep = arguments[0] == "keep"
            _ = try await sendCommand(.editPersonalCatalog(.setKeepForever(title: title, keep: keep)))
            return ["title": item.title, "kept": keep]
        default:
            throw Failure(message: "Unknown cleanup action \(arguments[0]). Use status, run, keep or unkeep.")
        }
    }

    // MARK: - File health

    /// True when a followed channel in the snapshot is the channel ID or the @handle.
    private static func follow(_ follow: [String: Any], matches ref: CargoYouTubeChannelRef) -> Bool {
        switch ref {
        case .id(let id):
            return follow["channelID"] as? String == id
        case .handle(let handle):
            let held = (follow["handle"] as? String ?? "").lowercased().replacingOccurrences(of: "@", with: "")
            return held == handle.lowercased().replacingOccurrences(of: "@", with: "")
        }
    }

    /// `youtube status | key set | key clear`. The key comes from stdin, never from an argument,
    /// so it stays out of the shell history and the process list. The output never holds the key.
    private static func handleYouTube(_ arguments: [String]) async throws -> Any {
        let usage = "Use cargoctl youtube status, youtube search <query>, youtube video <link or id>, youtube channel <id or @handle> [--page <token>], youtube discover [--row <id>] [--refresh], youtube seeds, youtube seed add <topic|@channel|playlist URL> [--boost] [--until <YYYY-MM-DD>], youtube seed remove <id>, youtube feedback <video ID> <not-interested|fewer-channel|more>, youtube get <link or id>, youtube jobs, youtube follow <id or @handle>, youtube unfollow <id or @handle>, youtube following, youtube key set (key on stdin) or youtube key clear."
        if arguments.first == "play" {
            return try await youtubePlay(Array(arguments.dropFirst()))
        }
        if arguments.first == "get" {
            let text = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let videoID = CargoYouTubeLink.isValidID(text) ? text : CargoYouTubeLink.videoID(from: text) else {
                throw Failure(message: "Use cargoctl youtube get <YouTube link or 11-character video ID>.")
            }
            _ = try await sendCommand(.youtubeGet(videoID: videoID))
            let jobs = try await residentSnapshot()["downloadJobs"] as? [[String: Any]] ?? []
            let jobID = CargoCoordinator.youtubeJobID(videoID)
            let queued: [String: Any] = ["id": jobID, "state": "queued"]
            return jobs.first(where: { $0["id"] as? String == jobID }) ?? queued
        }
        if arguments.first == "video" {
            let text = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let videoID = CargoYouTubeLink.isValidID(text) ? text : CargoYouTubeLink.videoID(from: text) else {
                throw Failure(message: "Use cargoctl youtube video <YouTube link or 11-character video ID>.")
            }
            let body = try JSONEncoder().encode(CargoYouTubeVideoRequest(videoID: videoID))
            return try await residentData(path: "/v1/youtube/video", method: "POST", body: body)
        }
        if arguments.first == "channel" {
            let usage = "Use cargoctl youtube channel <channel ID or @handle> [--page <token>]."
            var words: [String] = []
            var token: String?
            var index = 1
            while index < arguments.count {
                if arguments[index] == "--page" {
                    guard index + 1 < arguments.count else { throw Failure(message: usage) }
                    token = arguments[index + 1]
                    index += 2
                } else {
                    words.append(arguments[index])
                    index += 1
                }
            }
            guard words.count == 1, let ref = CargoYouTubeChannelRef(words[0]) else { throw Failure(message: usage) }
            let body = try JSONEncoder().encode(CargoYouTubeChannelRequest(channel: ref.text, pageToken: token))
            return try await residentData(path: "/v1/youtube/channel", method: "POST", body: body)
        }
        if let action = arguments.first, ["follow", "unfollow"].contains(action) {
            let word = action == "follow" ? "follow" : "unfollow"
            let text = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let ref = CargoYouTubeChannelRef(text) else {
                throw Failure(message: "Use cargoctl youtube \(word) <channel ID or @handle>.")
            }
            if action == "follow" {
                _ = try await sendCommand(.youtubeFollow(channel: ref.text))
                let follows = try await residentSnapshot()["youtubeFollows"] as? [[String: Any]] ?? []
                return follows.first { Self.follow($0, matches: ref) } ?? ["channel": ref.text, "state": "following"]
            }
            let follows = try await residentSnapshot()["youtubeFollows"] as? [[String: Any]] ?? []
            guard let held = follows.first(where: { Self.follow($0, matches: ref) }),
                  let channelID = held["channelID"] as? String else {
                throw Failure(message: "Cargo does not follow that channel. Run cargoctl youtube following.")
            }
            _ = try await sendCommand(.youtubeUnfollow(channelID: channelID))
            return ["unfollowed": held["title"] as? String ?? channelID]
        }
        if arguments.first == "following" {
            return try await residentSnapshot()["youtubeFollows"] as? [[String: Any]] ?? []
        }
        if arguments.first == "discover" {
            let usage = "Use cargoctl youtube discover [--row <id>] [--refresh]."
            var row: String?
            var refresh = false
            var index = 1
            while index < arguments.count {
                switch arguments[index] {
                case "--refresh":
                    refresh = true
                    index += 1
                case "--row":
                    guard index + 1 < arguments.count else { throw Failure(message: usage) }
                    row = arguments[index + 1]
                    index += 2
                default:
                    throw Failure(message: usage)
                }
            }
            let body = try JSONEncoder().encode(CargoYouTubeDiscoverRequest(row: row, refresh: refresh))
            return try await residentData(path: "/v1/youtube/discover", method: "POST", body: body)
        }
        if arguments.first == "seeds" || arguments.first == "seed" {
            let usage = "Use cargoctl youtube seeds, youtube seed add <topic|@channel|playlist URL> [--boost] [--until <YYYY-MM-DD>] [--min-duration <seconds>] [--back-catalog], youtube seed edit <id> [--boost|--normal] [--until <YYYY-MM-DD>|--clear-until] [--min-duration <seconds>|--clear-min-duration] [--back-catalog|--no-back-catalog] or youtube seed remove <id>."
            var request = CargoYouTubeSeedRequest(action: .list)
            if arguments.first == "seed" {
                guard arguments.count >= 3 else { throw Failure(message: usage) }
                switch arguments[1] {
                case "remove":
                    guard arguments.count == 3 else { throw Failure(message: usage) }
                    request = CargoYouTubeSeedRequest(action: .remove, id: arguments[2])
                case "add":
                    var words: [String] = []
                    var weight = CargoYouTubeSeedWeight.normal
                    var until: String?
                    var minDurationSeconds: Int?
                    var allowBackCatalog = false
                    var index = 2
                    while index < arguments.count {
                        if arguments[index] == "--boost" {
                            weight = .boost
                            index += 1
                        } else if arguments[index] == "--until" {
                            guard index + 1 < arguments.count else { throw Failure(message: usage) }
                            until = arguments[index + 1]
                            index += 2
                        } else if arguments[index] == "--min-duration" {
                            guard index + 1 < arguments.count, let value = Int(arguments[index + 1]), value > 0 else {
                                throw Failure(message: "--min-duration needs seconds above 0.")
                            }
                            minDurationSeconds = value
                            index += 2
                        } else if arguments[index] == "--back-catalog" {
                            allowBackCatalog = true
                            index += 1
                        } else {
                            words.append(arguments[index])
                            index += 1
                        }
                    }
                    guard !words.isEmpty else { throw Failure(message: usage) }
                    request = CargoYouTubeSeedRequest(
                        action: .add, text: words.joined(separator: " "), weight: weight, until: until,
                        minDurationSeconds: minDurationSeconds, allowBackCatalog: allowBackCatalog
                    )
                case "edit":
                    let id = arguments[2]
                    var weight: CargoYouTubeSeedWeight?
                    var until: String?
                    var clearUntil = false
                    var minDurationSeconds: Int?
                    var clearMinDuration = false
                    var allowBackCatalog: Bool?
                    var index = 3
                    while index < arguments.count {
                        switch arguments[index] {
                        case "--boost":
                            weight = .boost
                            index += 1
                        case "--normal":
                            weight = .normal
                            index += 1
                        case "--until":
                            guard index + 1 < arguments.count else { throw Failure(message: usage) }
                            until = arguments[index + 1]
                            index += 2
                        case "--clear-until":
                            clearUntil = true
                            index += 1
                        case "--min-duration":
                            guard index + 1 < arguments.count, let value = Int(arguments[index + 1]), value > 0 else {
                                throw Failure(message: "--min-duration needs seconds above 0.")
                            }
                            minDurationSeconds = value
                            index += 2
                        case "--clear-min-duration":
                            clearMinDuration = true
                            index += 1
                        case "--back-catalog":
                            allowBackCatalog = true
                            index += 1
                        case "--no-back-catalog":
                            allowBackCatalog = false
                            index += 1
                        default:
                            throw Failure(message: usage)
                        }
                    }
                    request = CargoYouTubeSeedRequest(
                        action: .edit, id: id, weight: weight, until: until,
                        clearUntil: clearUntil ? true : nil,
                        minDurationSeconds: minDurationSeconds,
                        clearMinDuration: clearMinDuration ? true : nil,
                        allowBackCatalog: allowBackCatalog
                    )
                default:
                    throw Failure(message: usage)
                }
            } else if arguments.count != 1 {
                throw Failure(message: usage)
            }
            return try await residentData(path: "/v1/youtube/seeds", method: "POST", body: try JSONEncoder().encode(request))
        }
        if arguments.first == "feedback" {
            let usage = "Use cargoctl youtube feedback <video ID or extvideo play ID> <not-interested|fewer-channel|more>."
            guard arguments.count == 3, let action = CargoYouTubeFeedbackAction(cliName: arguments[2]) else {
                throw Failure(message: usage)
            }
            let text = arguments[1]
            let videoID: String? = CargoExtensionVideoPlayID.target(from: text) != nil
                ? text
                : (CargoYouTubeLink.isValidID(text) ? text : CargoYouTubeLink.videoID(from: text))
            guard let videoID else {
                throw Failure(message: usage)
            }
            let body = try JSONEncoder().encode(CargoYouTubeFeedbackRequest(videoID: videoID, action: action))
            return try await residentData(path: "/v1/youtube/feedback", method: "POST", body: body)
        }
        if arguments.first == "jobs" {
            return try await residentSnapshot()["downloadJobs"] as? [[String: Any]] ?? []
        }
        if arguments.first == "search" {
            let query = arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw Failure(message: "Use cargoctl youtube search <query>.") }
            let body = try JSONEncoder().encode(CargoAPISearchRequest(query: query))
            return try await residentData(path: "/v1/youtube/search", method: "POST", body: body)
        }
        let request: CargoLocalYouTubeRequest
        switch (arguments.first, arguments.dropFirst().first) {
        case ("status", nil):
            request = CargoLocalYouTubeRequest(action: .status)
        case ("key", "clear") where arguments.count == 2:
            request = CargoLocalYouTubeRequest(action: .clearKey)
        case ("key", "set") where arguments.count == 2:
            guard isatty(STDIN_FILENO) == 0 else {
                throw Failure(message: "Pipe the key in, so it stays out of the shell history: pbpaste | cargoctl youtube key set")
            }
            let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw Failure(message: "No key on stdin.") }
            request = CargoLocalYouTubeRequest(action: .setKey, key: key)
        default:
            throw Failure(message: usage)
        }
        let raw = try await residentData(
            path: CargoRemoteAPIRouter.localYouTubePath,
            method: "POST",
            body: JSONEncoder().encode(request),
            localOnly: true
        )
        guard JSONSerialization.isValidJSONObject(raw),
              let status = try? JSONDecoder().decode(
                  CargoYouTubeStatus.self, from: JSONSerialization.data(withJSONObject: raw)
              ) else {
            throw Failure(message: "The resident API returned an unexpected YouTube status.")
        }
        var result = raw as? [String: Any] ?? [:]
        result["ready"] = status.isReady
        result["summary"] = status.summary
        result["fixes"] = status.fixes
        return result
    }

    /// `youtube play <link or id> [--screen <name>]`. The play ID goes where a Library item ID goes,
    /// so a screen starts the stream the same way it starts a movie.
    private static func youtubePlay(_ arguments: [String]) async throws -> Any {
        let usage = "Use cargoctl youtube play <link or video ID> [--screen <name or ID>]."
        var words: [String] = []
        var screen: String?
        var index = 0
        while index < arguments.count {
            if arguments[index] == "--screen" {
                guard index + 1 < arguments.count else { throw Failure(message: usage) }
                screen = arguments[index + 1]
                index += 2
            } else {
                words.append(arguments[index])
                index += 1
            }
        }
        guard words.count == 1 else { throw Failure(message: usage) }
        let text = words[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let videoID = CargoYouTubeLink.isValidID(text) ? text : CargoYouTubeLink.videoID(from: text) else {
            throw Failure(message: "That is not a YouTube video link or ID. \(usage)")
        }
        let playID = CargoYouTubePlayID.id(forVideo: videoID)
        if let screen {
            let target = try await resolveScreen(screen)
            let body = try JSONEncoder().encode(CargoRemotePlayerCommandRequest(
                target: target,
                action: .play(libraryItemID: playID, season: nil, episode: nil, startAt: nil),
                issuedByName: "cargoctl"
            ))
            return try await residentData(path: "/v1/players/commands", method: "POST", body: body)
        }
        let body = try JSONEncoder().encode(CargoRemotePlaybackSessionRequest(libraryItemID: playID))
        return try await residentData(path: "/v1/playback/sessions", method: "POST", body: body)
    }

    private static func handleHealth(_ arguments: [String]) async throws -> Any {
        let snapshot = try await residentSnapshot()
        let library = snapshot["library"] as? [[String: Any]] ?? []
        func item(_ query: String) throws -> CargoRemoteLibraryItem {
            let items = try library.map {
                try snapshotDecoder.decode(CargoRemoteLibraryItem.self, from: JSONSerialization.data(withJSONObject: $0))
            }
            guard let hit = items.first(where: { $0.id == query || $0.personalTitle?.key == query }) else {
                throw Failure(message: "No library title matches \(query). Run cargoctl library.")
            }
            return hit
        }
        if arguments.first == "subtitles" {
            guard arguments.count == 2 else { throw Failure(message: "Use cargoctl health subtitles <library-id>.") }
            let target = try item(arguments[1])
            _ = try await sendCommand(.fetchLibrarySubtitles(id: target.id))
            return ["title": target.title, "requested": "subtitles", "next": "Run cargoctl health --title \(target.id) to check."] as [String: Any]
        }
        guard let raw = snapshot["fileHealth"] as? [String: Any] else {
            throw Failure(message: "The resident has no file health report. Update Cargo on the resident.")
        }
        let report = try snapshotDecoder.decode(CargoFileHealthReport.self, from: JSONSerialization.data(withJSONObject: raw))
        func describe(_ finding: CargoHealthFinding) -> [String: Any] {
            var entry: [String: Any] = [
                "kind": finding.kind.rawValue, "message": finding.message, "action": finding.action.label, "file": finding.path
            ]
            if let episode = finding.episode { entry["episode"] = episode }
            return entry
        }
        var filter: String?
        if let index = arguments.firstIndex(of: "--title") {
            guard arguments.indices.contains(index + 1) else { throw Failure(message: "Use cargoctl health --title <id>.") }
            filter = try item(arguments[index + 1]).id
        } else if let extra = arguments.first {
            throw Failure(message: "Unknown health argument \(extra). Use --title <id> or subtitles <library-id>.")
        }
        let titles = report.titles.filter { filter == nil || $0.libraryItemID == filter }
        return [
            "summary": report.summaryLine,
            "filesChecked": report.filesChecked,
            "filesWaiting": report.filesWaiting,
            "titles": titles.map { ["id": $0.libraryItemID, "title": $0.title, "findings": $0.findings.map(describe)] as [String: Any] }
        ] as [String: Any]
    }

    // MARK: - Shelves

    private static func handleShelves(_ arguments: [String]) async throws -> Any {
        let snapshot = try await residentSnapshot()
        let shelves = try decodeShelves(snapshot["shelves"])
        guard let action = arguments.first else {
            let library = snapshot["library"] as? [[String: Any]] ?? []
            return shelves.map { shelf -> [String: Any] in
                [
                    "id": shelf.id, "name": shelf.name, "folderName": shelf.folderName,
                    "media": shelf.media.rawValue, "genreIDs": shelf.genreIDs, "symbol": shelf.displaySymbol,
                    "showInHome": shelf.showsInHome, "keepTitles": shelf.keepsTitles, "sort": shelf.sort?.rawValue ?? "default",
                    "titles": library.filter { $0["shelfID"] as? String == shelf.id }.count
                ]
            }
        }
        let rest = Array(arguments.dropFirst())
        switch action {
        case "add":
            guard let name = rest.first, !name.hasPrefix("--") else { throw Failure(message: "Use shelves add <name> [--folder <name>] [--media movies|tv|both] [--genre <ids>].") }
            let flags = try shelfFlags(Array(rest.dropFirst()))
            var shelf = CargoShelf(id: "", name: name, folderName: flags.folder ?? name)
            flags.apply(to: &shelf)
            return try await sendCommand(.saveShelf(shelf))
        case "set":
            guard let id = rest.first, var shelf = shelves.first(where: { $0.id == id }) else {
                throw Failure(message: "Use shelves set <id> with a shelf ID from cargoctl shelves.")
            }
            try shelfFlags(Array(rest.dropFirst())).apply(to: &shelf)
            return try await sendCommand(.saveShelf(shelf))
        case "remove":
            guard rest.count == 1 else { throw Failure(message: "Use shelves remove <id>.") }
            return try await sendCommand(.removeShelf(id: rest[0]))
        case "move":
            guard rest.count >= 2 else { throw Failure(message: "Use shelves move <library-id> <shelf-id|default> [--yes].") }
            let target = rest[1] == "default" ? nil : rest[1]
            let library = snapshot["library"] as? [[String: Any]] ?? []
            guard let entry = library.first(where: { $0["id"] as? String == rest[0] }) else {
                throw Failure(message: "No library title has the ID \(rest[0]). Run cargoctl library.")
            }
            let data = try JSONSerialization.data(withJSONObject: entry)
            let remote = try CargoCLI.snapshotDecoder.decode(CargoRemoteLibraryItem.self, from: data)
            let item = LibraryItem(
                id: remote.id, kind: remote.kind.twin(), title: remote.title, year: remote.year,
                relativePath: remote.relativePath, sizeBytes: remote.sizeBytes, addedAt: remote.addedAt,
                episodes: remote.episodes, shelfID: remote.shelfID
            )
            var settings = CargoStore().snapshot().settings
            settings.shelves = shelves
            let plan = try CargoShelfPlanner.movePlan(item: item, shelfID: target, settings: settings)
            guard rest.dropFirst(2).contains("--yes") else {
                return ["preview": true, "title": plan.title, "from": plan.from, "to": plan.to,
                        "next": "Run again with --yes to move it."]
            }
            _ = try await sendCommand(.moveToShelf(libraryItemID: item.id, shelfID: target))
            return ["moved": true, "title": plan.title, "from": plan.from, "to": plan.to]
        default:
            throw Failure(message: "Unknown shelves action \(action). Use add, set, remove or move.")
        }
    }

    static var snapshotDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func decodeShelves(_ value: Any?) throws -> [CargoShelf] {
        guard let value else { return [] }
        return try JSONDecoder().decode([CargoShelf].self, from: JSONSerialization.data(withJSONObject: value))
    }

    private struct ShelfFlags {
        var name: String?
        var folder: String?
        var media: CargoShelfMedia?
        var genres: [Int]?
        var symbol: String?
        var home: Bool?
        var keep: Bool?
        /// `.some(nil)` means default: the app's own sort.
        var sort: CargoShelfSort??

        func apply(to shelf: inout CargoShelf) {
            if let name { shelf.name = name }
            if let folder { shelf.folderName = folder }
            if let media { shelf.media = media }
            if let genres { shelf.genreIDs = genres }
            if let symbol { shelf.symbol = symbol.isEmpty ? nil : symbol }
            if let home { shelf.showInHome = home }
            if let keep { shelf.keepTitles = keep }
            if let sort { shelf.sort = sort }
        }
    }

    private static func onOff(_ flag: String, _ value: String) throws -> Bool {
        switch value.lowercased() {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw Failure(message: "\(flag) needs on or off.")
        }
    }

    private static func shelfFlags(_ arguments: [String]) throws -> ShelfFlags {
        var result = ShelfFlags()
        var values = arguments[...]
        while let flag = values.popFirst() {
            guard let value = values.popFirst() else { throw Failure(message: "\(flag) needs a value.") }
            switch flag {
            case "--home": result.home = try onOff(flag, value)
            case "--keep": result.keep = try onOff(flag, value)
            case "--sort":
                if value == "default" {
                    result.sort = .some(nil)
                } else {
                    guard let sort = CargoShelfSort(rawValue: value) else {
                        throw Failure(message: "--sort needs added, oldest, title, year or default.")
                    }
                    result.sort = sort
                }
            case "--name": result.name = value
            case "--folder": result.folder = value
            case "--symbol":
                let symbol = value.trimmingCharacters(in: .whitespaces)
                guard symbol.isEmpty || NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil else {
                    throw Failure(message: "--symbol needs an SF Symbol name, such as music.note.")
                }
                result.symbol = symbol
            case "--media":
                guard let media = CargoShelfMedia(rawValue: value) else { throw Failure(message: "--media needs movies, tv or both.") }
                result.media = media
            case "--genre":
                let ids = value.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard !ids.contains(nil), ids.allSatisfy({ ($0 ?? 0) > 0 }) else {
                    throw Failure(message: "--genre needs TMDB genre IDs, such as 99 or 99,36.")
                }
                result.genres = ids.compactMap { $0 }
            default: throw Failure(message: "Unknown shelves option \(flag).")
            }
        }
        return result
    }

    // MARK: - Theater commands

    private static func handleTheater(_ arguments: [String]) async throws -> Any {
        guard let action = arguments.first else {
            throw Failure(message: "theater needs share, update, revoke, remove, match, or funnel.")
        }
        let rest = Array(arguments.dropFirst())
        if action == "funnel" {
            let sub = rest.first ?? "status"
            let port = CargoStore().snapshot().settings.theaterPort
            switch sub {
            case "status":
                let settings = CargoStore().snapshot().settings
                let status = await TheaterFunnelService.exposureStatus(settings: settings)
                return [
                    "baseURL": status.baseURL,
                    "funnelActive": status.funnelActive,
                    "detail": status.detail
                ]
            case "enable":
                let base = try await TheaterFunnelService.enableFunnel(port: port)
                _ = try? await sendCommand(.refreshTheaterExposure)
                return ["ok": true, "baseURL": base]
            case "disable":
                try await TheaterFunnelService.disableFunnel()
                _ = try? await sendCommand(.refreshTheaterExposure)
                return ["ok": true]
            default:
                throw Failure(message: "theater funnel needs status, enable, or disable.")
            }
        }
        let remoteCommand = try parseTheaterCommand(arguments)
        let snapshotData: Any
        if let local = localTheaterShareRequest(for: remoteCommand) {
            // A file path never goes through /v1/commands. It uses the local CLI route,
            // and the resident accepts only paths inside the library folder.
            let encoder = JSONEncoder()
            snapshotData = try await residentData(
                path: CargoRemoteAPIRouter.localTheaterSharePath,
                method: "POST",
                body: encoder.encode(local),
                localOnly: true
            )
        } else {
            snapshotData = try await residentData(
                path: "/v1/commands",
                method: "POST",
                body: JSONEncoder().encode(remoteCommand)
            )
        }
        if action == "share",
           let snapshot = snapshotData as? [String: Any],
           let shares = snapshot["theaterShares"] as? [[String: Any]],
           let newest = shares.first {
            return newest
        }
        if action == "update" || action == "match",
           let target = rest.first,
           let snapshot = snapshotData as? [String: Any],
           let shares = snapshot["theaterShares"] as? [[String: Any]],
           let updated = shares.first(where: {
               ($0["token"] as? String)?.caseInsensitiveCompare(target) == .orderedSame
                   || ($0["id"] as? String)?.caseInsensitiveCompare(target) == .orderedSame
           }) {
            return updated
        }
        return ["ok": true]
    }

    /// The local-route body for a `theater share <path>` command. Nil for every other command.
    /// The path is made absolute here, because the resident has another working folder.
    static func localTheaterShareRequest(for command: CargoRemoteCommand) -> CargoLocalTheaterShareRequest? {
        guard case .createTheaterShare(let filePath?, _, _, _, let title, let days, let views, let viewers, let download) = command else {
            return nil
        }
        let absolute = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath).standardizedFileURL.path
        return CargoLocalTheaterShareRequest(
            filePath: absolute,
            title: title,
            expiresAfterDays: days,
            maxFullViews: views,
            maxUniqueViewers: viewers,
            allowDownload: download
        )
    }

    static func parseTheaterCommand(_ arguments: [String]) throws -> CargoRemoteCommand {
        guard let action = arguments.first else {
            throw Failure(message: "theater needs share, update, revoke, remove, or match.")
        }
        let rest = Array(arguments.dropFirst())
        switch action {
        case "share":
            var positional: [String] = []
            var title: String?
            var days: Int?
            var views: Int?
            var viewers: Int?
            var season: Int?
            var episode: Int?
            var allowDownload: Bool?
            var remaining = rest[...]
            while let token = remaining.popFirst() {
                switch token {
                case "--title":
                    guard let value = remaining.popFirst() else { throw Failure(message: "--title needs a value.") }
                    title = value
                case "--days":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--days needs a non-negative integer.")
                    }
                    days = parsed
                case "--views":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--views needs a non-negative integer.")
                    }
                    views = parsed
                case "--viewers":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--viewers needs a non-negative integer.")
                    }
                    viewers = parsed
                case "--season":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed > 0 else {
                        throw Failure(message: "--season needs a positive integer.")
                    }
                    season = parsed
                case "--episode":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed > 0 else {
                        throw Failure(message: "--episode needs a positive integer.")
                    }
                    episode = parsed
                case "--no-download":
                    allowDownload = false
                case "--allow-download":
                    allowDownload = true
                default:
                    positional.append(token)
                }
            }
            guard let target = positional.first, !target.isEmpty else {
                throw Failure(message: "theater share needs a local file path or library item id.")
            }
            let isLibraryID = target.hasPrefix("movie:") || target.hasPrefix("show:")
            return .createTheaterShare(
                filePath: isLibraryID ? nil : target,
                libraryItemID: isLibraryID ? target : nil,
                season: season,
                episode: episode,
                title: title,
                expiresAfterDays: days,
                maxFullViews: views,
                maxUniqueViewers: viewers,
                allowDownload: allowDownload
            )
        case "update":
            var positional: [String] = []
            var days: Int?
            var views: Int?
            var viewers: Int?
            var allowDownload: Bool?
            var remaining = rest[...]
            while let token = remaining.popFirst() {
                switch token {
                case "--days":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--days needs a non-negative integer.")
                    }
                    days = parsed
                case "--views":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--views needs a non-negative integer.")
                    }
                    views = parsed
                case "--viewers":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed >= 0 else {
                        throw Failure(message: "--viewers needs a non-negative integer.")
                    }
                    viewers = parsed
                case "--no-download":
                    allowDownload = false
                case "--allow-download":
                    allowDownload = true
                default:
                    positional.append(token)
                }
            }
            guard let target = positional.first, !target.isEmpty else {
                throw Failure(message: "theater update needs a share UUID or token.")
            }
            return .updateTheaterShare(
                idOrToken: target,
                expiresAfterDays: days,
                maxFullViews: views,
                maxUniqueViewers: viewers,
                allowDownload: allowDownload
            )
        case "revoke":
            guard let target = rest.first, !target.isEmpty else {
                throw Failure(message: "theater revoke needs a share UUID or token.")
            }
            return .revokeTheaterShare(idOrToken: target)
        case "remove":
            guard let target = rest.first, !target.isEmpty else {
                throw Failure(message: "theater remove needs a share UUID or token.")
            }
            return .deleteTheaterShare(idOrToken: target)
        case "match":
            var positional: [String] = []
            var title: String?
            var year: Int?
            var remaining = rest[...]
            while let token = remaining.popFirst() {
                switch token {
                case "--title":
                    guard let value = remaining.popFirst(), !value.isEmpty else { throw Failure(message: "--title needs a value.") }
                    title = value
                case "--year":
                    guard let raw = remaining.popFirst(), let parsed = Int(raw), parsed > 0 else {
                        throw Failure(message: "--year needs a positive integer.")
                    }
                    year = parsed
                default:
                    positional.append(token)
                }
            }
            guard let target = positional.first, !target.isEmpty else {
                throw Failure(message: "theater match needs a share UUID or token.")
            }
            return .matchTheaterShare(idOrToken: target, title: title, year: year)
        default:
            throw Failure(message: "Unknown theater action \(action). Use share, update, revoke, remove, match, or funnel.")
        }
    }

    // MARK: - Local state

    private static func localState(key: String?, options: ListOptions) throws -> Any {
        // Not `CargoStore()`: its init moves an undecodable state file aside.
        let data = try Data(contentsOf: CargoStore.defaultStateURL)
        guard var state = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "Cargo's state file has an unexpected shape.")
        }
        if let subscriptions = state["subscriptions"] as? [[String: Any]] {
            state["subscriptions"] = subscriptions.map(sanitizedLocalSubscription)
        }
        // The OpenSubtitles API key sits in the state file. It never prints.
        if var settings = state["settings"] as? [String: Any] {
            if let key = settings["openSubtitlesAPIKey"] as? String {
                settings["openSubtitlesAPIKey"] = key.isEmpty ? "not set" : "set"
            }
            settings.removeValue(forKey: "libraryRootBookmark")
            state["settings"] = settings
        }
        guard let key else {
            return state.mapValues { value -> Any in
                (value as? [Any]).map { "\($0.count) entries" } ?? value
            }
        }
        guard let value = state[key] else {
            throw Failure(message: "The state file has no key \(key). Keys: \(state.keys.sorted().joined(separator: ", "))")
        }
        return filtered(value, options: options) ?? NSNull()
    }

    private static func sanitizedLocalSubscription(_ entry: [String: Any]) -> [String: Any] {
        var copy = entry
        if var kind = copy["kind"] as? [String: Any],
           kind["type"] as? String == "feed",
           let url = kind["url"] as? String {
            kind["url"] = CargoRemoteLinkSanitizer.sanitizeFeedURL(url)
            copy["kind"] = kind
        }
        return copy
    }

    // MARK: - Put.io

    private static func putIO(_ arguments: [String], options: ListOptions) async throws -> Any {
        guard let token = KeychainStore().readToken(), !token.isEmpty else {
            throw Failure(message: "Could not read the Put.io token from Keychain.")
        }
        let client = PutIOAPIClient(token: token)
        let path: String
        let listKey: String
        var query: [URLQueryItem] = []
        switch arguments.first {
        case "files":
            path = "files/list"
            listKey = "files"
            query = [
                URLQueryItem(name: "parent_id", value: arguments.dropFirst().first ?? "0"),
                URLQueryItem(name: "per_page", value: "1000"),
                URLQueryItem(name: "no_cursor", value: "1")
            ]
        case "transfers":
            path = "transfers/list"
            listKey = "transfers"
            query = [URLQueryItem(name: "per_page", value: "100")]
        case "events":
            path = "events/list"
            listKey = "events"
        case "trash":
            path = "trash/list"
            listKey = "files"
            query = [URLQueryItem(name: "per_page", value: "1000")]
        default:
            throw Failure(message: "putio needs files, transfers, events or trash.")
        }
        let data = try await client.rawGET(path: path, queryItems: query)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = envelope[listKey] as? [[String: Any]] else {
            throw Failure(message: "Put.io returned an unexpected response.")
        }
        // A transfer's source and callback URL can carry a tracker passkey.
        let safe = list.map { entry in
            entry.filter { $0.key != "source" && $0.key != "callback_url" }
        }
        return filtered(safe, options: options) ?? []
    }

    // MARK: - Logs

    /// The test host and a build in DerivedData log under the same subsystem, so a test run would
    /// read as failed sign-ins and a missing library volume of the installed app.
    static let logPredicate = #"subsystem == "app.cargo.Cargo" AND NOT processImagePath CONTAINS "/Build/Products/""#

    private static func logs(minutes: Int) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = [
            "show", "--last", "\(max(minutes, 1))m", "--info", "--style", "compact",
            "--predicate", logPredicate
        ]
        process.standardOutput = pipe
        try process.run()
        // Read before the wait: a full pipe blocks `log` and the wait never ends.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Output

    private static func filtered(_ value: Any?, options: ListOptions) -> Any? {
        guard var list = value as? [Any] else { return value }
        if let grep = options.grep {
            list = list.filter { entry in
                guard JSONSerialization.isValidJSONObject(entry),
                      let data = try? JSONSerialization.data(withJSONObject: entry, options: [.withoutEscapingSlashes]),
                      let text = String(data: data, encoding: .utf8) else {
                    return String(describing: entry).localizedCaseInsensitiveContains(grep)
                }
                return text.localizedCaseInsensitiveContains(grep)
            }
        }
        if let limit = options.limit {
            list = Array(list.prefix(limit))
        }
        return list
    }

    private static func json(_ value: Any?) throws -> String {
        let value = value ?? NSNull()
        let data = try JSONSerialization.data(
            withJSONObject: value,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        )
        return String(decoding: data, as: UTF8.self)
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data("cargoctl: \(message)\n".utf8))
    }

    // MARK: - Agent verbs: get, library, activity, playback, trash, transfer

    static func encodedBody<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    static func decoded<T: Decodable>(_ type: T.Type, from value: Any) throws -> T {
        try snapshotDecoder.decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    /// `get <key> [--season n [--episode n]] [--pick n] [--confirm] [--force]`.
    private static func handleGet(_ arguments: [String]) async throws -> Any {
        var rest = arguments[...]
        guard let rawKey = rest.popFirst(), let key = CargoIMDbLiteKey.normalized(rawKey) else {
            throw Failure(message: "Use cargoctl get <IMDb ID or typed TMDB key> [--season n [--episode n]] [--pick n] [--confirm].")
        }
        var season: Int?
        var episode: Int?
        var pick = 1
        var confirm = false
        var force = false
        while let flag = rest.popFirst() {
            switch flag {
            case "--season":
                guard let value = rest.popFirst().flatMap(Int.init), value >= 0 else { throw Failure(message: "--season needs a number.") }
                season = value
            case "--episode":
                guard let value = rest.popFirst().flatMap(Int.init), value > 0 else { throw Failure(message: "--episode needs a number.") }
                episode = value
            case "--pick":
                guard let value = rest.popFirst().flatMap(Int.init), value > 0 else { throw Failure(message: "--pick needs a number from the preview.") }
                pick = value
            case "--confirm": confirm = true
            case "--force": force = true
            default: throw Failure(message: "Unknown get option \(flag).")
            }
        }
        if episode != nil && season == nil { throw Failure(message: "--episode needs --season.") }

        let details = try await residentData(
            path: "/v1/imdb-lite/title", method: "POST", body: try encodedBody(CargoIMDbLiteTitleRequest(key: key))
        )
        let title = try decoded(CargoIMDbLiteTitle.self, from: details)
        let isSeries = title.mediaType == CargoIMDbLiteMediaType.tv.rawValue
        if isSeries && season == nil {
            throw Failure(message: "\(title.title) is a series. Add --season <n>, and --episode <n> for one episode.")
        }
        let typedKey = "tmdb:\(title.mediaType):\(title.tmdbID)"
        let states = try await residentSnapshot()["titleStates"] as? [String: Any] ?? [:]
        let state = states[typedKey] ?? title.imdbID.flatMap { states[$0] }
        let libraryIDs = (state as? [String: Any])?["libraryItemIDs"] as? [String] ?? []

        let query = CargoReleaseRanking.query(title: title.title, year: isSeries ? nil : title.year, season: season, episode: episode)
        let search = try await residentData(
            path: "/v1/discover/search", method: "POST", body: try encodedBody(CargoAPISearchRequest(query: query)), timeout: 180
        )
        let searchState = try decoded(CargoRemoteSearchState.self, from: search)
        let hwProfile = (try? await residentData(path: "/v1/quality/profile", method: "GET"))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode(CargoHardwareQualityProfile.self, from: $0) }
        let ranked = CargoReleaseRanking.ranked(searchState.results, imdbID: title.imdbID, hardwareProfile: hwProfile)
        let releases = ranked.prefix(8).enumerated().map { index, release -> [String: Any] in
            ["pick": index + 1, "name": release.title, "summary": CargoReleaseRanking.summary(release), "seeders": release.seeders]
        }
        var result: [String: Any] = [
            "title": title.title, "year": title.year as Any, "key": typedKey, "imdbID": title.imdbID as Any,
            "query": query, "searchStatus": searchState.status, "releases": releases,
            "libraryItemIDs": libraryIDs
        ]
        if let season { result["season"] = season }
        if let episode { result["episode"] = episode }
        guard confirm else {
            result["next"] = ranked.isEmpty
                ? "No release found. Try another season or search with cargoctl search-releases."
                : "Run again with --confirm to send pick 1, or --pick <n> --confirm for another release."
            return result
        }
        guard pick <= ranked.count else { throw Failure(message: "No release with pick \(pick). The search found \(ranked.count).") }
        if !isSeries && !libraryIDs.isEmpty && !force {
            throw Failure(message: "\(title.title) is already in the Library (\(libraryIDs.joined(separator: ", "))). Add --force to get it again.")
        }
        let release = ranked[pick - 1]
        let watchlist = try await residentSnapshot()["watchlist"] as? [[String: Any]] ?? []
        if let imdbID = title.imdbID, watchlist.contains(where: { $0["id"] as? String == imdbID }) {
            _ = try await sendCommand(.sendWatchlistRelease(imdbID: imdbID, url: release.link, title: release.title, requestID: UUID()))
        } else {
            _ = try await sendCommand(.sendChillRelease(url: release.link, title: release.title))
        }
        result["sent"] = ["name": release.title, "summary": CargoReleaseRanking.summary(release)]
        result["next"] = "Follow it with cargoctl transfers and cargoctl activity."
        result.removeValue(forKey: "releases")
        return result
    }

    /// `library find <text>` and `library show <id>`.
    private static func handleLibrary(_ arguments: [String], options: ListOptions) async throws -> Any {
        let snapshot = try await residentSnapshot()
        let library = snapshot["library"] as? [[String: Any]] ?? []
        func summary(_ item: [String: Any]) -> [String: Any] {
            var entry: [String: Any] = [:]
            for key in ["id", "title", "year", "kind", "relativePath", "sizeBytes", "episodeCount", "seasonCount", "shelfID"] {
                if let value = item[key] { entry[key] = value }
            }
            if let metadata = item["metadata"] as? [String: Any] {
                if let tmdbID = metadata["tmdbID"], let type = metadata["mediaType"] { entry["key"] = "tmdb:\(type):\(tmdbID)" }
                if let imdbID = metadata["imdbID"] { entry["imdbID"] = imdbID }
            }
            return entry
        }
        switch arguments[0] {
        case "find":
            let text = CargoTitleMatch.normalize(arguments.dropFirst().joined(separator: " "))
            guard !text.isEmpty else { throw Failure(message: "Use cargoctl library find <text>.") }
            let pending = pendingTrashItemIDs(in: snapshot)
            let matches = library.filter {
                !pending.contains($0["id"] as? String ?? "")
                    && CargoTitleMatch.normalize($0["title"] as? String ?? "").contains(text)
            }
            return filtered(matches.map(summary), options: options) ?? []
        case "show":
            guard arguments.count == 2, let item = library.first(where: { $0["id"] as? String == arguments[1] }) else {
                throw Failure(message: "No library title has that ID. Run cargoctl library find <text>.")
            }
            var result = item
            if let entry = summary(item)["key"] as? String,
               let state = (snapshot["titleStates"] as? [String: Any])?[entry] {
                result["titleState"] = state
            }
            if let health = snapshot["fileHealth"] as? [String: Any],
               let findings = health["findings"] as? [[String: Any]] {
                result["fileHealth"] = findings.filter { $0["libraryItemID"] as? String == arguments[1] }
            }
            return result
        case "files":
            guard arguments.count == 2 else { throw Failure(message: "Use cargoctl library files <library-id>.") }
            let body = try JSONEncoder().encode(CargoLibraryFilesRequest(libraryItemID: arguments[1]))
            return try await residentData(path: "/v1/library/files", method: "POST", body: body)
        case "match":
            return try await libraryMatch(Array(arguments.dropFirst()), library: library)
        default:
            throw Failure(message: "Use cargoctl library find <text>, library show <library-id>, library files <library-id> or library match <library-id> <tmdb-id|imdb-id|link>.")
        }
    }

    /// `library match <library-id> <tmdb-id|imdb-id|link>` and `library match <library-id> --reset` (#496).
    private static func libraryMatch(_ arguments: [String], library: [[String: Any]]) async throws -> Any {
        let usage = "Use cargoctl library match <library-id> <tmdb-id|imdb-id|link> or library match <library-id> --reset."
        guard arguments.count == 2 else { throw Failure(message: usage) }
        let itemID = arguments[0]
        guard let raw = library.first(where: { $0["id"] as? String == itemID }) else {
            throw Failure(message: "No library title has that ID. Run cargoctl library find <text>.")
        }
        let item = try decoded(CargoRemoteLibraryItem.self, from: raw)
        guard let kindType = CargoFixMatch.mediaType(for: item.kind) else {
            throw Failure(message: CargoFixMatch.refusal(pick: .movie, kind: item.kind) ?? usage)
        }
        if arguments[1] == "--reset" {
            _ = try await sendCommand(.clearLibraryMatch(libraryItemID: itemID))
            return ["ok": true, "reset": itemID]
        }
        guard let reference = CargoFixMatch.reference(arguments[1]) else { throw Failure(message: usage) }
        let tmdbID: Int
        let mediaType: CargoIMDbLiteMediaType
        switch reference {
        case .tmdbID(let id):
            (tmdbID, mediaType) = (id, kindType)
        case .tmdb(let type, let id):
            (tmdbID, mediaType) = (id, type)
        case .imdb(let id):
            // TMDB finds the title by its IMDb ID through the same search the sheet uses.
            let body = try JSONEncoder().encode(CargoIMDbLiteSearchRequest(query: id, mediaType: kindType))
            let page = try decoded(
                CargoIMDbLiteSearchPage.self,
                from: try await residentData(path: "/v1/imdb-lite/search", method: "POST", body: body)
            )
            guard let hit = CargoFixMatch.candidates(page.results, for: item.kind).first else {
                throw Failure(message: CargoFixMatch.noResults)
            }
            (tmdbID, mediaType) = (hit.tmdbID, hit.mediaType)
        }
        if let reason = CargoFixMatch.refusal(pick: mediaType, kind: item.kind) { throw Failure(message: reason) }
        _ = try await sendCommand(.setLibraryMatch(libraryItemID: itemID, tmdbID: tmdbID, mediaType: mediaType))
        return ["ok": true, "libraryItemID": itemID, "key": "tmdb:\(mediaType.rawValue):\(tmdbID)"]
    }

    private static func pendingTrashItemIDs(in snapshot: [String: Any]) -> Set<String> {
        let requests = snapshot["pendingLibraryTrash"] as? [[String: Any]] ?? []
        return Set(requests.compactMap { $0["libraryItemID"] as? String })
    }

    /// The history feed since a time, newest first.
    private static func activity(_ arguments: [String], options: ListOptions) async throws -> Any {
        var since = Date().addingTimeInterval(-24 * 3600)
        var warningsOnly = false
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--since":
                guard let raw = rest.popFirst(), let date = parseSince(raw) else {
                    throw Failure(message: "--since takes an ISO date, or an age like 12h or 3d.")
                }
                since = date
            case "--warnings": warningsOnly = true
            default: throw Failure(message: "Unknown activity option \(flag).")
            }
        }
        let history = try await residentSnapshot()["history"] as? [[String: Any]] ?? []
        let formatter = ISO8601DateFormatter()
        let entries = history.filter { entry in
            guard let raw = entry["date"] as? String, let date = formatter.date(from: raw), date >= since else { return false }
            return !warningsOnly || entry["kind"] as? String != "success"
        }
        return filtered(entries, options: options) ?? []
    }

    static func parseSince(_ raw: String, now: Date = Date()) -> Date? {
        if let date = ISO8601DateFormatter().date(from: raw) { return date }
        let units: [Character: Double] = ["m": 60, "h": 3600, "d": 86_400]
        guard let unit = raw.last.flatMap({ units[$0] }), let value = Double(raw.dropLast()), value >= 0 else { return nil }
        return now.addingTimeInterval(-value * unit)
    }

    /// `playback check <id> [--season n --episode n]` and `playback errors`.
    private static func handlePlayback(_ arguments: [String], options: ListOptions) async throws -> Any {
        switch arguments.first {
        case "errors":
            return filtered(try await residentData(path: "/v1/playback/errors"), options: options) ?? []
        case "soak":
            return try await soak(Array(arguments.dropFirst()))
        case "report":
            var since = Date().addingTimeInterval(-7 * 86_400)
            var rest = arguments.dropFirst()
            while let flag = rest.popFirst() {
                guard flag == "--since", let raw = rest.popFirst(), let date = parseSince(raw) else {
                    throw Failure(message: "Use cargoctl playback report [--since <ISO date or age like 12h or 7d>].")
                }
                since = date
            }
            let records = try decoded(
                [CargoPlaybackRun].self, from: try await residentData(path: "/v1/playback/sessions/history")
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try JSONSerialization.jsonObject(with: encoder.encode(CargoPlaybackReport.make(records: records, since: since)))
        case "check":
            var rest = arguments.dropFirst()
            guard let itemID = rest.popFirst() else { throw Failure(message: "Use cargoctl playback check <library-id>.") }
            var season: Int?
            var episode: Int?
            // The check plays as a current iPhone or Apple TV (HEVC, Dolby Vision,
            // Dolby Digital). --legacy plays as an
            // older client that sends no decoder list (H.264 copy only).
            var capabilities: CargoPlaybackCapabilities? = .appleDevice
            var audioTrack: Int?
            while let flag = rest.popFirst() {
                if flag == "--legacy" {
                    capabilities = nil
                    continue
                }
                guard let value = rest.popFirst().flatMap(Int.init) else { throw Failure(message: "\(flag) needs a number.") }
                switch flag {
                case "--season": season = value
                case "--episode": episode = value
                case "--audio": audioTrack = value
                default: throw Failure(message: "Unknown playback option \(flag).")
                }
            }
            let body = try encodedBody(CargoRemotePlaybackSessionRequest(
                libraryItemID: itemID, season: season, episode: episode, capabilities: capabilities,
                audioTrack: audioTrack
            ))
            return try await residentData(path: "/v1/playback/check", method: "POST", body: body, timeout: 300)
        default:
            throw Failure(message: "Use cargoctl playback check <library-id>, playback soak, playback errors or playback report.")
        }
    }

    static let previewsUsage = "Use cargoctl previews make <library-id> [--season <n> --episode <n>], or cargoctl previews status."

    /// Parses `previews make <id> [--season n --episode n]`. Pure, so tests can call it.
    static func previewRequest(_ arguments: [String]) throws -> CargoSeekPreviewRequest {
        var rest = arguments[...]
        guard rest.popFirst() == "make", let itemID = rest.popFirst(), !itemID.hasPrefix("--") else {
            throw Failure(message: previewsUsage)
        }
        var season: Int?
        var episode: Int?
        while let flag = rest.popFirst() {
            guard flag == "--season" || flag == "--episode", let value = rest.popFirst().flatMap(Int.init) else {
                throw Failure(message: "Unknown or incomplete previews option \(flag).")
            }
            if flag == "--season" { season = value } else { episode = value }
        }
        guard (season == nil) == (episode == nil) else { throw Failure(message: "Give --season and --episode together.") }
        return CargoSeekPreviewRequest(libraryItemID: itemID, season: season, episode: episode)
    }

    /// `previews make <id> [--season n --episode n]` and `previews status`.
    private static func handlePreviews(_ arguments: [String]) async throws -> Any {
        switch arguments.first {
        case "status":
            return try await residentData(path: CargoSeekPreviewRequest.path)
        case "make":
            let body = try encodedBody(try previewRequest(arguments))
            return try await residentData(path: CargoSeekPreviewRequest.path, method: "POST", body: body)
        default:
            throw Failure(message: previewsUsage)
        }
    }

    /// `markers <id> [--season n --episode n] [--fresh]`.
    private static func handleMarkers(_ arguments: [String]) async throws -> Any {
        var rest = arguments[...]
        guard let itemID = rest.popFirst(), !itemID.hasPrefix("--") else {
            throw Failure(message: "Use cargoctl markers <library-id> [--season <n> --episode <n>] [--fresh].")
        }
        var season: Int?
        var episode: Int?
        var fresh = false
        while let flag = rest.popFirst() {
            if flag == "--fresh" { fresh = true; continue }
            guard flag == "--season" || flag == "--episode", let value = rest.popFirst().flatMap(Int.init) else {
                throw Failure(message: "Unknown or incomplete markers option \(flag).")
            }
            if flag == "--season" { season = value } else { episode = value }
        }
        guard (season == nil) == (episode == nil) else { throw Failure(message: "Give --season and --episode together.") }
        let body = try encodedBody(CargoMarkersRequest(libraryItemID: itemID, season: season, episode: episode, fresh: fresh ? true : nil))
        return try await residentData(path: "/v1/playback/markers", method: "POST", body: body, timeout: 60)
    }

    /// A parsed `subtitles search`, `subtitles get` or `subtitles best`. Pure, so tests can call it.
    enum SubtitleCommand: Equatable {
        case search(CargoSubtitleSearchRequest)
        case get(CargoSubtitleGetRequest)
        case best(CargoSubtitleBestRequest)
    }

    static let subtitlesUsage = "Use cargoctl subtitles search <library-id> [--season <n> --episode <n>] [--lang <code>], "
        + "cargoctl subtitles get <library-id> <file-id> [--season <n> --episode <n>] [--lang <code>], "
        + "or cargoctl subtitles best <library-id> [--season <n> --episode <n>] [--lang <code>]."

    /// `subtitles search <id> [...]`, `subtitles get <id> <file-id> [...]` and `subtitles best <id> [...]`.
    static func subtitleCommand(from arguments: [String]) throws -> SubtitleCommand {
        var rest = arguments[...]
        let action = rest.popFirst()
        guard action == "search" || action == "get" || action == "best",
              let itemID = rest.popFirst(), !itemID.hasPrefix("--") else {
            throw Failure(message: subtitlesUsage)
        }
        var fileID: Int?
        if action == "get" {
            guard let raw = rest.popFirst(), let value = Int(raw), value > 0 else { throw Failure(message: subtitlesUsage) }
            fileID = value
        }
        var season: Int?
        var episode: Int?
        var language: String?
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { throw Failure(message: "\(flag) needs a value.") }
            switch flag {
            case "--season": season = Int(value)
            case "--episode": episode = Int(value)
            case "--lang": language = value.lowercased()
            default: throw Failure(message: "Unknown subtitles option \(flag).")
            }
            if (flag == "--season" && season == nil) || (flag == "--episode" && episode == nil) {
                throw Failure(message: "\(flag) needs a number.")
            }
        }
        let target = CargoSubtitleTarget(libraryItemID: itemID, season: season, episode: episode)
        guard target.isValid else { throw Failure(message: "Give --season and --episode together.") }
        if let fileID { return .get(CargoSubtitleGetRequest(target: target, fileID: fileID, language: language)) }
        if action == "best" { return .best(CargoSubtitleBestRequest(target: target, language: language)) }
        return .search(CargoSubtitleSearchRequest(target: target, language: language))
    }

    private static func handleSubtitles(_ arguments: [String]) async throws -> Any {
        switch try subtitleCommand(from: arguments) {
        case .search(let request):
            return try await residentData(
                path: CargoSubtitleSearchRequest.path, method: "POST", body: try encodedBody(request), timeout: 60
            )
        case .get(let request):
            return try await residentData(
                path: CargoSubtitleGetRequest.path, method: "POST", body: try encodedBody(request), timeout: 60
            )
        case .best(let request):
            return try await residentData(
                path: CargoSubtitleBestRequest.path, method: "POST", body: try encodedBody(request), timeout: 60
            )
        }
    }

    /// `trash <id>`, `trash confirm <plan-id>` and `trash cancel <request-id>`.
    private static func handleTrash(_ arguments: [String]) async throws -> Any {
        switch (arguments.first, arguments.count) {
        case ("confirm", 2):
            guard let planID = UUID(uuidString: arguments[1]) else { throw Failure(message: "The plan ID is not valid.") }
            _ = try await sendCommand(.confirmLibraryTrash(planID: planID))
            return ["confirmed": planID.uuidString, "next": "Cargo moves the title after its undo wait. See cargoctl pending-trash."]
        case ("cancel", 2):
            guard let id = UUID(uuidString: arguments[1]) else { throw Failure(message: "The request ID is not valid.") }
            _ = try await sendCommand(.cancelLibraryTrash(id: id))
            return ["cancelled": id.uuidString]
        case (let itemID?, 1):
            let data = try encodedBody(CargoRemoteCommand.prepareLibraryTrash(id: itemID))
            let snapshot = try await residentData(path: "/v1/commands", method: "POST", body: data) as? [String: Any]
            guard let plan = snapshot?["libraryTrashPlan"] else {
                throw Failure(message: "Cargo returned no trash plan for \(itemID).")
            }
            return ["plan": plan, "next": "Run cargoctl trash confirm <plan id> to move it. Nothing moved yet."]
        default:
            throw Failure(message: "Use cargoctl trash <library-id>, trash confirm <plan-id> or trash cancel <request-id>.")
        }
    }

    /// `transfer retry|cancel <id>` and `transfer add <url>`.
    private static func handleTransfer(_ arguments: [String]) async throws -> Any {
        if arguments == ["clean"] {
            return try await sendCommand(.cleanFinishedTransfers)
        }
        if arguments.first == "add", arguments.count == 2 {
            let url = try transferLink(arguments[1])
            _ = try await sendCommand(.addTransfer(url: url))
            return ["added": url, "next": "Follow it with cargoctl transfers and cargoctl activity."]
        }
        guard arguments.count == 2, let id = Int(arguments[1]) else {
            throw Failure(message: "Use cargoctl transfer retry <id> or transfer cancel <id>. IDs come from cargoctl transfers.")
        }
        switch arguments[0] {
        case "retry": _ = try await sendCommand(.retryTransfer(id: id))
        case "cancel": _ = try await sendCommand(.cancelTransfer(id: id))
        default: throw Failure(message: "Use retry or cancel.")
        }
        return ["transfer": id, "action": arguments[0]]
    }
}
