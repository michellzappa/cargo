import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The cargoctl commands for transfer links, send-release, Inbox and settings (#215, #216).
final class CLICommandTests: XCTestCase {
    func testTransferLinksAreChecked() throws {
        XCTAssertEqual(try CargoCLI.transferLink(" magnet:?xt=urn:btih:abc\n"), "magnet:?xt=urn:btih:abc")
        XCTAssertEqual(try CargoCLI.transferLink("https://example.com/a.torrent"), "https://example.com/a.torrent")
        XCTAssertThrowsError(try CargoCLI.transferLink("ftp://example.com/a"))
        XCTAssertThrowsError(try CargoCLI.transferLink("not a link"))
        XCTAssertThrowsError(try CargoCLI.transferLink("file:///etc/passwd"))
        XCTAssertThrowsError(try CargoCLI.transferLink("https://"))
    }

    func testSendReleaseUsesTheWatchlistPathOnlyWithAnIMDbID() throws {
        XCTAssertEqual(
            try CargoCLI.parseSendRelease(["magnet:?xt=urn:btih:abc", "--title", "Show S02"]),
            .sendChillRelease(url: "magnet:?xt=urn:btih:abc", title: "Show S02")
        )
        guard case .sendWatchlistRelease(let imdbID, let url, let title, _) = try CargoCLI.parseSendRelease(
            ["https://example.com/a.torrent", "--watchlist", "tt0133093"]
        ) else {
            return XCTFail("Expected a Watchlist release.")
        }
        XCTAssertEqual(imdbID, "tt0133093")
        XCTAssertEqual(url, "https://example.com/a.torrent")
        XCTAssertEqual(title, url)
        XCTAssertThrowsError(try CargoCLI.parseSendRelease([]))
        XCTAssertThrowsError(try CargoCLI.parseSendRelease(["magnet:?xt=a", "magnet:?xt=b"]))
        XCTAssertThrowsError(try CargoCLI.parseSendRelease(["magnet:?xt=a", "--watchlist", "nope"]))
    }

    func testSettingKeysReadAndChangeSettings() throws {
        var settings = CargoSettings()
        for (key, raw) in [
            (CargoSettingKey.cleanupWaitDays, "14"), (.cleanupEnabled, "off"), (.notificationsEnabled, "no"),
            (.theaterPort, "40000"), (.theaterDefaultViews, "0"), (.refreshMinutes, "5"), (.subtitleLanguage, "NL")
        ] {
            guard case .settings(let mutate) = try key.change(from: raw) else { return XCTFail("\(key) is a plain setting.") }
            mutate(&settings)
        }
        XCTAssertEqual(CargoSettingKey.cleanupWaitDays.value(in: settings), .int(14))
        XCTAssertEqual(CargoSettingKey.cleanupEnabled.value(in: settings), .bool(false))
        XCTAssertEqual(CargoSettingKey.notificationsEnabled.value(in: settings), .bool(false))
        XCTAssertEqual(CargoSettingKey.theaterPort.value(in: settings), .int(40000))
        XCTAssertEqual(CargoSettingKey.theaterDefaultViews.value(in: settings), .int(0))
        XCTAssertEqual(CargoSettingKey.refreshMinutes.value(in: settings), .int(5))
        XCTAssertEqual(CargoSettingKey.subtitleLanguage.value(in: settings), .text("nl"))
    }

    func testSettingKeysRefuseBadValues() {
        XCTAssertThrowsError(try CargoSettingKey.cleanupWaitDays.change(from: "0"))
        XCTAssertThrowsError(try CargoSettingKey.cleanupWaitDays.change(from: "366"))
        XCTAssertThrowsError(try CargoSettingKey.cleanupEnabled.change(from: "maybe"))
        XCTAssertThrowsError(try CargoSettingKey.theaterPort.change(from: "80"))
        XCTAssertThrowsError(try CargoSettingKey.theaterPublicURL.change(from: "ftp://example.com"))
        XCTAssertThrowsError(try CargoSettingKey.refreshMinutes.change(from: "2"))
        XCTAssertThrowsError(try CargoSettingKey.subtitleLanguage.change(from: "xx"))
        XCTAssertThrowsError(try CargoSettingKey.theaterDefaultDays.change(from: "-1"))
        XCTAssertThrowsError(try CargoSettingKey.inboxFolder.change(from: "../Inbox"))
        XCTAssertThrowsError(try CargoSettingKey.libraryFolder.change(from: "relative/path"))
        XCTAssertThrowsError(try CargoSettingKey.libraryFolder.change(from: "/no/such/folder/for/cargo"))
        XCTAssertThrowsError(try CargoSettingKey.openSubtitlesUsername.change(from: "a\u{7}b"))
    }

    func testTheaterURLRuleClearsAndNormalizes() throws {
        XCTAssertEqual(try CargoSettingKey.theaterPublicURL(""), "")
        XCTAssertEqual(try CargoSettingKey.theaterPublicURL("https://watch.example.com"), "https://watch.example.com")
    }

    func testSecretsAreCheckedAndNeverPartOfTheSettingNames() throws {
        XCTAssertEqual(try CargoSecretName.chillToken.validated("  abc123\n"), "abc123")
        XCTAssertThrowsError(try CargoSecretName.chillToken.validated(""))
        XCTAssertThrowsError(try CargoSecretName.tmdbKey.validated("two words"))
        XCTAssertEqual(try CargoSecretName.openSubtitlesPassword.validated("pass word\n"), "pass word")
        XCTAssertThrowsError(try CargoSecretName.openSubtitlesPassword.validated("a\u{0}b"))
        let settingNames = Set(CargoSettingKey.allCases.map(\.rawValue))
        XCTAssertTrue(settingNames.isDisjoint(with: CargoSecretName.allCases.map(\.rawValue)))
    }

    func testSettingsViewEncodesNoSecretValue() throws {
        let view = CargoLocalSettingsView(
            settings: ["cleanup.wait-days": .int(30), "cleanup.enabled": .bool(true), "imdb.watchlist-url": .text("")],
            secrets: ["chill-token": "set"]
        )
        let json = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        XCTAssertTrue(json.contains("\"cleanup.wait-days\":30"))
        XCTAssertTrue(json.contains("\"cleanup.enabled\":true"))
        XCTAssertTrue(json.contains("\"chill-token\":\"set\""))
    }

    func testMCPToolsMapToCLICommandsAndNeverToSecrets() throws {
        for name in ["cargo_transfer", "cargo_send_release", "cargo_inbox", "cargo_settings"] {
            XCTAssertTrue(CargoMCP.toolNames.contains(name), name)
        }
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "clean"]),
            ["transfer", "clean"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_send_release", input: ["link": "magnet:?xt=a", "watchlist_imdb_id": "tt1"]),
            ["send-release", "magnet:?xt=a", "--watchlist", "tt1"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_inbox", input: ["action": "organize", "id": "x"]),
            ["inbox", "organize", "x"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_inbox", input: ["action": "scan"]),
            ["inbox", "scan"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_settings", input: ["action": "set", "key": "cleanup.enabled", "value": false]),
            ["settings", "set", "cleanup.enabled", "off"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_settings", input: ["action": "secret"]))
    }

    func testSubtitlesCommandParsesSearchAndGet() throws {
        XCTAssertEqual(
            try CargoCLI.subtitleCommand(from: ["search", "movie:1"]),
            .search(CargoSubtitleSearchRequest(target: CargoSubtitleTarget(libraryItemID: "movie:1")))
        )
        XCTAssertEqual(
            try CargoCLI.subtitleCommand(from: ["search", "show:2", "--season", "1", "--episode", "3", "--lang", "NL"]),
            .search(CargoSubtitleSearchRequest(
                target: CargoSubtitleTarget(libraryItemID: "show:2", season: 1, episode: 3), language: "nl"
            ))
        )
        XCTAssertEqual(
            try CargoCLI.subtitleCommand(from: ["get", "movie:1", "42", "--lang", "en"]),
            .get(CargoSubtitleGetRequest(target: CargoSubtitleTarget(libraryItemID: "movie:1"), fileID: 42, language: "en"))
        )
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: []))
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["get", "movie:1"]))
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["get", "movie:1", "x"]))
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["search", "show:2", "--season", "1"]))
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["search", "movie:1", "--lang"]))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_subtitles", input: [
                "action": "get", "id": "show:2", "fileID": 42, "season": 1, "episode": 3, "language": "en"
            ]),
            ["subtitles", "get", "show:2", "42", "--season", "1", "--episode", "3", "--lang", "en"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_subtitles", input: ["action": "get", "id": "movie:1"]))
        XCTAssertEqual(
            try CargoCLI.subtitleCommand(from: ["best", "movie:1"]),
            .best(CargoSubtitleBestRequest(target: CargoSubtitleTarget(libraryItemID: "movie:1")))
        )
        XCTAssertEqual(
            try CargoCLI.subtitleCommand(from: ["best", "show:2", "--season", "1", "--episode", "3", "--lang", "PT-BR"]),
            .best(CargoSubtitleBestRequest(
                target: CargoSubtitleTarget(libraryItemID: "show:2", season: 1, episode: 3), language: "pt-br"
            ))
        )
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["best"]))
        XCTAssertThrowsError(try CargoCLI.subtitleCommand(from: ["best", "show:2", "--episode", "3"]))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_subtitles", input: ["action": "best", "id": "movie:1", "language": "en"]),
            ["subtitles", "best", "movie:1", "--lang", "en"]
        )
    }

    func testTriviaCommandTakesOneIMDbIDAndRefresh() throws {
        XCTAssertEqual(try CargoCLI.triviaRequest(from: ["TT0111161"]), CargoTitleTriviaRequest(imdbID: "tt0111161"))
        XCTAssertEqual(
            try CargoCLI.triviaRequest(from: ["--refresh", "tt0111161"]), CargoTitleTriviaRequest(imdbID: "tt0111161", refresh: true)
        )
        XCTAssertThrowsError(try CargoCLI.triviaRequest(from: []))
        XCTAssertThrowsError(try CargoCLI.triviaRequest(from: ["tmdb:movie:603"]))
        XCTAssertThrowsError(try CargoCLI.triviaRequest(from: ["tt1", "tt2"]))
        XCTAssertTrue(CargoMCP.toolNames.contains("cargo_title_trivia"))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_title_trivia", input: ["imdbID": "tt0111161", "refresh": true]),
            ["trivia", "tt0111161", "--refresh"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_title_trivia", input: ["imdbID": "tt0111161"]), ["trivia", "tt0111161"])
    }

    func testConnectionsCommandTakesOneIMDbIDAndRefresh() throws {
        XCTAssertEqual(try CargoCLI.connectionsRequest(from: ["TT0080684"]), CargoTitleConnectionsRequest(imdbID: "tt0080684"))
        XCTAssertEqual(
            try CargoCLI.connectionsRequest(from: ["--refresh", "tt0080684"]),
            CargoTitleConnectionsRequest(imdbID: "tt0080684", refresh: true)
        )
        XCTAssertThrowsError(try CargoCLI.connectionsRequest(from: []))
        XCTAssertThrowsError(try CargoCLI.connectionsRequest(from: ["tmdb:movie:603"]))
        XCTAssertThrowsError(try CargoCLI.connectionsRequest(from: ["tt1", "tt2"]))
        XCTAssertTrue(CargoMCP.toolNames.contains("cargo_title_connections"))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_title_connections", input: ["imdbID": "tt0080684", "refresh": true]),
            ["connections", "tt0080684", "--refresh"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_title_connections", input: ["imdbID": "tt0080684"]), ["connections", "tt0080684"]
        )
    }

    func testDiscoverMCPToolsMapToCLICommands() throws {
        for name in [
            "cargo_discover", "cargo_discover_networks", "cargo_discover_views",
            "cargo_discover_recommendations", "cargo_discover_lookup"
        ] {
            XCTAssertTrue(CargoMCP.toolNames.contains(name), name)
        }
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover", input: [
                "kind": "movie", "source": "my-services", "keyword": 42, "country": "fr",
                "language": "fr", "min_runtime": 80, "max_runtime": 120, "free": true, "sort": "rating"
            ]),
            [
                "discover", "--kind", "movie", "--source", "my-services", "--country", "fr",
                "--language", "fr", "--sort", "rating", "--keyword", "42",
                "--min-runtime", "80", "--max-runtime", "120", "--free"
            ]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_networks", input: ["search": "PBS"]),
            ["discover", "networks", "--search", "PBS"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_networks", input: ["action": "add", "id": 14, "name": "PBS"]),
            ["discover", "network", "add", "14", "--name", "PBS"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_networks", input: ["action": "remove", "id": 14]),
            ["discover", "network", "remove", "14"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_views", input: [:]),
            ["discover", "views"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_views", input: [
                "action": "save", "name": "Night", "id": "night", "pin": true, "source": "free"
            ]),
            ["discover", "view", "save", "Night", "--id", "night", "--pin", "--source", "free"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_views", input: ["action": "remove", "id": "night"]),
            ["discover", "view", "remove", "night"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_recommendations", input: ["kind": "tv", "show_watched": true]),
            ["discover", "recommendations", "--kind", "tv", "--show-watched"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_discover_lookup", input: ["kind": "collections", "query": "Alien"]),
            ["discover", "collections", "Alien"]
        )
    }
}
