import AppIntents
import CargoRemoteKit
import Foundation

// Siri and Shortcuts (#498). Each intent runs without opening the app and answers with one short
// line. The rules are the same ones `cargoctl` uses: `CargoPlayTitle` picks the episode and the
// resume point, and `/v1/tonight` picks the titles.

struct PlayTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Title"
    static let description = IntentDescription("Plays a Library title on one of your screens.")
    static let openAppWhenRun = false

    @Parameter(title: "Title") var title: CargoTitleEntity
    @Parameter(title: "Screen") var screen: CargoScreenEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$title) on \(\.$screen)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = try CargoIntentSession.open()
        let snapshot = try await session.snapshot()
        guard let target = UUID(uuidString: screen.id),
              let item = snapshot.visibleLibrary.first(where: { $0.id == title.id }) else {
            throw CargoIntentSession.Failure(message: CargoErrorCopy.couldntFind(title.name))
        }
        let action: CargoRemotePlayerAction
        do {
            action = try CargoPlayTitle.action(
                for: item, season: nil, episode: nil, startAt: nil,
                playbackProgress: snapshot.playbackProgress, personalCatalog: snapshot.personalCatalog
            )
        } catch let failure as CargoPlayTitle.Failure {
            throw CargoIntentSession.Failure(message: failure.message)
        }
        let name = session.clientName
        _ = try await session.run {
            try await $0.sendPlayerCommand(target: target, action: action, issuedByName: name)
        }
        return .result(dialog: "Playing \(item.title) on \(screen.name).")
    }
}

struct ResumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume"
    static let description = IntentDescription("Resumes what a screen has paused.")
    static let openAppWhenRun = false

    @Parameter(title: "Screen") var screen: CargoScreenEntity

    static var parameterSummary: some ParameterSummary { Summary("Resume \(\.$screen)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CargoPlayerControl.send(.resume, to: screen)
        return .result(dialog: "Resumed \(screen.name).")
    }
}

struct PauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause"
    static let description = IntentDescription("Pauses what a screen plays.")
    static let openAppWhenRun = false

    @Parameter(title: "Screen") var screen: CargoScreenEntity

    static var parameterSummary: some ParameterSummary { Summary("Pause \(\.$screen)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CargoPlayerControl.send(.pause, to: screen)
        return .result(dialog: "Paused \(screen.name).")
    }
}

private enum CargoPlayerControl {
    static func send(_ action: CargoRemotePlayerAction, to screen: CargoScreenEntity) async throws {
        let session = try CargoIntentSession.open()
        guard let target = UUID(uuidString: screen.id) else {
            throw CargoIntentSession.Failure(message: CargoErrorCopy.couldntFind(screen.name))
        }
        let name = session.clientName
        _ = try await session.run {
            try await $0.sendPlayerCommand(target: target, action: action, issuedByName: name)
        }
    }
}

struct TonightIntent: AppIntent {
    static let title: LocalizedStringResource = "What to Watch Tonight"
    static let description = IntentDescription("Suggests unwatched titles from your Library that fit the time.")
    static let openAppWhenRun = false

    @Parameter(title: "Minutes", default: 120, inclusiveRange: (10, 600)) var minutes: Int

    static var parameterSummary: some ParameterSummary { Summary("What to watch tonight in \(\.$minutes) minutes") }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let session = try CargoIntentSession.open()
        let request = CargoTonightRequest(minutes: minutes)
        let result = try await session.run { try await $0.tonight(request) }
        let lines = result.picks.map { pick in
            [pick.year.map { "\(pick.title) (\($0))" } ?? pick.title, pick.episode].compactMap { $0 }.joined(separator: ", ")
        }
        guard !lines.isEmpty else { return .result(value: [], dialog: "\(result.summary)") }
        return .result(value: lines, dialog: "Tonight: \(lines.joined(separator: "; ")).")
    }
}

struct AddToWatchlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Watchlist"
    static let description = IntentDescription("Finds a title by name and saves it to your Watchlist.")
    static let openAppWhenRun = false

    @Parameter(title: "Title") var query: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$query) to Watchlist") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = try CargoIntentSession.open()
        let request = CargoIMDbLiteSearchRequest(query: query)
        let page = try await session.run { try await $0.searchIMDbLite(request) }
        guard let hit = page.results.first else {
            throw CargoIntentSession.Failure(message: CargoErrorCopy.couldntFind(query))
        }
        let name = hit.year.map { "\(hit.title) (\($0))" } ?? hit.title
        if hit.isWatchlisted { return .result(dialog: "\(name) is already on your Watchlist.") }
        let save = CargoIMDbLiteBookmarkRequest(key: hit.id, title: hit, isSaved: true)
        _ = try await session.run { try await $0.setIMDbLiteBookmark(save) }
        return .result(dialog: "Added \(name) to your Watchlist.")
    }
}

struct CargoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayTitleIntent(),
            phrases: [
                "Play \(\.$title) in \(.applicationName)",
                "Play \(\.$title) with \(.applicationName)",
                "Play a title in \(.applicationName)"
            ],
            shortTitle: "Play Title", systemImageName: "play.fill"
        )
        AppShortcut(
            intent: ResumeIntent(),
            phrases: ["Resume \(\.$screen) in \(.applicationName)", "Resume \(.applicationName)"],
            shortTitle: "Resume", systemImageName: "play.circle"
        )
        AppShortcut(
            intent: PauseIntent(),
            phrases: ["Pause \(\.$screen) in \(.applicationName)", "Pause \(.applicationName)"],
            shortTitle: "Pause", systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: TonightIntent(),
            phrases: ["What\u{2019}s on tonight in \(.applicationName)", "What to watch in \(.applicationName)"],
            shortTitle: "Tonight", systemImageName: "moon.stars"
        )
        AppShortcut(
            intent: AddToWatchlistIntent(),
            phrases: ["Add to Watchlist in \(.applicationName)"],
            shortTitle: "Add to Watchlist", systemImageName: "bookmark"
        )
    }
}
