import Foundation

// What the apps show of the cargo.ext.v1 extensions (ADR 0004, #398). The apps only render these
// values. Zero-extension rule: with no extension on the resident, every helper here returns nothing,
// so no screen shows an extension catalog, an extension action or the Activity page.

/// One extension title action as an entry of the title menu: the extension that runs it and what it declares.
public struct CargoTitleExtensionAction: Equatable, Identifiable, Sendable {
    public let extensionID: String
    public let extensionName: String
    public let action: CargoExtensionTitleAction

    public init(extensionID: String, extensionName: String, action: CargoExtensionTitleAction) {
        self.extensionID = extensionID
        self.extensionName = extensionName
        self.action = action
    }

    public var id: String { "\(extensionID):\(action.id)" }

    /// The menu name: the label the extension declares.
    public var title: String { action.label }

    /// The SF Symbol the extension declares, else a plain extension symbol.
    public var symbolName: String { action.symbol ?? "puzzlepiece.extension" }

    /// A picker asks the extension for options first. An immediate action runs at once.
    public var needsOptions: Bool { action.mode == .picker }

    /// The extensions' actions for a title. An action shows only for a title outside the Library, only when
    /// its extension is on and answers, and only for the kinds it declares.
    public static func matching(
        _ extensions: [CargoRemoteExtensionSummary], mediaType: CargoIMDbLiteMediaType
    ) -> [CargoTitleExtensionAction] {
        extensions.filter { $0.enabled && $0.online }.flatMap { summary in
            summary.titleActions
                .filter { $0.kinds.isEmpty || $0.kinds.contains(mediaType) }
                .map { CargoTitleExtensionAction(extensionID: summary.id, extensionName: summary.name, action: $0) }
        }
    }
}

/// The tone of a job state badge. Each app maps a tone to a colour once. The names follow the shared
/// status tones (cargo#439), so the job words can move into that registry unchanged.
public enum CargoExternalJobTone: String, Equatable, Sendable {
    case neutral
    case info
    case success
    case warning
    case failure
}

extension CargoExtensionJobState {
    /// The badge word of a job state, from the status registry (`badge`).
    public var label: String { badge.text }

    public var tone: CargoExternalJobTone {
        switch badge.tone {
        case .neutral: .neutral
        case .info: .info
        case .success: .success
        case .warning, .highlight: .warning
        case .failure: .failure
        }
    }

    /// An SF Symbol for the state.
    public var symbolName: String {
        switch self {
        case .queued: "clock"
        case .running: "arrow.down.circle"
        case .waiting: "pause.circle"
        case .attention: "exclamationmark.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
}

extension CargoExtensionJobAction {
    /// The button name of a job action.
    public var label: String {
        switch self {
        case .retry: "Retry"
        case .cancel: "Cancel"
        case .remove: "Remove"
        }
    }

    public var symbolName: String {
        switch self {
        case .retry: "arrow.clockwise"
        case .cancel: "xmark.circle"
        case .remove: "trash"
        }
    }

    public var isDestructive: Bool { self != .retry }
}

extension CargoExtensionRunOutcome {
    /// The words a screen shows after a run when the extension sends no message.
    public var defaultMessage: String {
        switch self {
        case .accepted: "Started. Activity shows the progress."
        case .completed: "Done."
        case .alreadyAvailable: "Cargo already has this title."
        case .unavailable: "The extension cannot do this now."
        case .failed: "The extension could not do this."
        }
    }

    public var isSuccess: Bool {
        switch self {
        case .accepted, .completed, .alreadyAvailable: true
        case .unavailable, .failed: false
        }
    }
}

extension CargoExtensionRunResponse {
    /// The message a screen shows after a run.
    public var displayMessage: String {
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? outcome.defaultMessage : text
    }
}

extension CargoRemoteExternalJob {
    /// The stage line under a job title: the extension's own stage label, else the state word with the percent.
    public var stageText: String {
        state.badge(stageLabel: stageLabel, progress: progress).text
    }

    /// True when the job is about this title: by TMDB ID or IMDb ID, else by kind, words of the name and year.
    func isAbout(tmdbID: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, words: [String], year: Int?) -> Bool {
        guard let ref = titleRef else { return false }
        if ref.mediaType != mediaType, mediaType == .movie || mediaType == .tv { return false }
        if let tmdbID, let jobID = ref.tmdbID { return tmdbID == jobID }
        if let imdbID, let jobID = ref.imdbID { return imdbID == jobID }
        guard let name = ref.title, !words.isEmpty, CargoTitleStageMatcher.words(name) == words else { return false }
        if let year, let jobYear = ref.year, year != jobYear { return false }
        return true
    }
}

extension CargoRemoteSnapshot {
    /// True when the resident has at least one extension. False hides all extension UI.
    public var hasExtensions: Bool { !(extensions ?? []).isEmpty }

    /// The Activity page shows only while an extension declares jobs or a job exists.
    public var showsActivity: Bool {
        Self.showsActivity(extensions: extensions ?? [], jobs: externalJobs ?? [])
    }

    /// The same rule on plain lists, for the Mac resident's own registry.
    public static func showsActivity(extensions: [CargoRemoteExtensionSummary], jobs: [CargoRemoteExternalJob]) -> Bool {
        extensions.contains { $0.enabled && $0.supportsJobs } || !jobs.isEmpty
    }

    /// The jobs of the extensions, active first.
    public var activityJobs: [CargoRemoteExternalJob] { externalJobs ?? [] }

    /// The active jobs, for a badge count.
    public var activeExternalJobCount: Int { activityJobs.filter { $0.state.isActive }.count }

    /// The extension catalogs Discover offers for a kind, as Discover sources.
    public func extensionCatalogSources(for kind: CargoDiscoverKind) -> [CargoDiscoverQuerySource] {
        Self.extensionCatalogSources(extensions ?? [], kind: kind)
    }

    public static func extensionCatalogSources(
        _ extensions: [CargoRemoteExtensionSummary], kind: CargoDiscoverKind
    ) -> [CargoDiscoverQuerySource] {
        extensions.filter { $0.enabled && $0.online }.flatMap { summary in
            summary.catalogs
                .filter { $0.kinds.isEmpty || $0.kinds.contains(kind.mediaType) }
                .map { CargoDiscoverQuerySource.extensionCatalog(extensionID: summary.id, catalogID: $0.id, name: $0.name) }
        }
    }

    /// Extension catalogs grouped by declared `group` (falling back to the extension name).
    public static func groupedExtensionCatalogSources(
        _ extensions: [CargoRemoteExtensionSummary], kind: CargoDiscoverKind
    ) -> [(title: String, sources: [CargoDiscoverQuerySource])] {
        var order: [String] = []
        var grouped: [String: [CargoDiscoverQuerySource]] = [:]
        for summary in extensions where summary.enabled && summary.online {
            for catalog in summary.catalogs where catalog.kinds.isEmpty || catalog.kinds.contains(kind.mediaType) {
                let groupTitle = catalog.group.flatMap {
                    let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                } ?? summary.name
                if grouped[groupTitle] == nil { order.append(groupTitle) }
                grouped[groupTitle, default: []].append(
                    .extensionCatalog(extensionID: summary.id, catalogID: catalog.id, name: catalog.name)
                )
            }
        }
        return order.compactMap { title in
            guard let sources = grouped[title], !sources.isEmpty else { return nil }
            return (title: title, sources: sources)
        }
    }

    /// Looks up the extension catalog metadata for a Discover source when available.
    public static func extensionCatalog(
        for source: CargoDiscoverQuerySource, in extensions: [CargoRemoteExtensionSummary]
    ) -> CargoExtensionCatalog? {
        guard case .extensionCatalog(let extensionID, let catalogID, _) = source else { return nil }
        return extensions.first { $0.id == extensionID }?.catalogs.first { $0.id == catalogID }
    }

    /// The extension actions the title menu lists for a title.
    public func titleExtensionActions(for state: CargoTitleState) -> [CargoTitleExtensionAction] {
        CargoTitleExtensionAction.matching(extensions ?? [], mediaType: state.ref.mediaType)
    }
}
