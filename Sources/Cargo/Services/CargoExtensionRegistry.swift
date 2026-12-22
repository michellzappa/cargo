import CargoRemoteKit
import Foundation
import os

/// One registered extension, as state.json keeps it. The URL stays on the resident Mac. The
/// token lives in the Keychain (`extension-token-<id>`), and `hasToken` only says that one exists.
struct CargoRegisteredExtension: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var baseURL: String
    var name: String
    var enabled: Bool
    var allowNonLoopback: Bool
    let addedAt: Date
    var hasToken: Bool

    init(
        id: String, baseURL: String, name: String, enabled: Bool = true, allowNonLoopback: Bool = false,
        addedAt: Date = Date(), hasToken: Bool = false
    ) {
        self.id = id
        self.baseURL = baseURL
        self.name = name
        self.enabled = enabled
        self.allowNonLoopback = allowNonLoopback
        self.addedAt = addedAt
        self.hasToken = hasToken
    }
}

enum CargoExtensionRegistryError: LocalizedError, Equatable, Sendable {
    case extensionNotFound(String)
    case extensionDisabled(String)
    case catalogNotFound(String)
    case videoSourceNotFound(String)
    case destinationNotFound(String)
    case actionNotFound(String)
    case capabilityUnsupported(String)
    case invalidRequest(String)
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .extensionNotFound(let id): "Cargo has no extension with the ID \(id). Run cargoctl extensions."
        case .extensionDisabled(let id): "The extension \(id) is off."
        case .catalogNotFound(let id): "The extension has no catalog \(id)."
        case .videoSourceNotFound(let id): "The extension has no video source \(id)."
        case .destinationNotFound(let id): "The extension has no destination \(id)."
        case .actionNotFound(let id): "The extension has no title action \(id)."
        case .capabilityUnsupported(let detail), .invalidRequest(let detail): detail
        case .persistenceFailed(let detail): "Cargo could not save the extensions: \(detail)"
        }
    }
}

/// The resident's extensions: registration, the live manifest and job lists, capability calls
/// and hook delivery. state.json keeps the registrations (`readRegistered`, `saveRegistered`).
/// The manifests and jobs live in memory and come back at the next poll after a restart.
@MainActor
final class CargoExtensionRegistry {
    private struct RuntimeState: Equatable {
        var manifest: CargoExtensionManifest?
        var online = false
        var lastCheckedAt: Date?
        var lastError: String?
        var jobs: [CargoExtensionJob] = []
        var lastJobsPolledAt: Date?
        var setupStatus: CargoExtensionSetupStatus?
        /// Non-secret field values the extension reported. They stay in memory on the resident.
        var setupFieldValues: [String: String] = [:]
        /// The line under the Test step: the extension's answer to the last test.
        var setupResultLine = ""
    }

    /// What the Settings card needs of one extension setup: the steps and the progress. It holds no secret.
    struct SetupCardState: Equatable {
        let setup: CargoExtensionSetup
        let name: String
        let completedSteps: Int
        let testFailed: Bool
        let fieldValues: [String: String]
        let resultLine: String
    }

    private struct ReadyContext {
        let entry: CargoRegisteredExtension
        let baseURL: URL
        let token: String?
        let manifest: CargoExtensionManifest
    }

    /// An extension that does not answer is asked again after this many seconds.
    static let offlineRetrySeconds: TimeInterval = 30
    private static let logger = Logger(subsystem: "app.cargo.Cargo", category: "extensions")

    private let client: CargoExtensionClient
    private let tokenStore: CargoExtensionTokenStore
    private let readRegistered: () -> [CargoRegisteredExtension]
    private let saveRegistered: ([CargoRegisteredExtension]) throws -> Void
    private var runtime: [String: RuntimeState] = [:]
    private var loop: Task<Void, Never>?

    /// Called when a summary or a job list changes, so the snapshot can publish.
    var onChange: (() -> Void)?

    init(
        client: CargoExtensionClient = CargoExtensionClient(),
        tokenStore: CargoExtensionTokenStore,
        readRegistered: @escaping () -> [CargoRegisteredExtension],
        saveRegistered: @escaping ([CargoRegisteredExtension]) throws -> Void
    ) {
        self.client = client
        self.tokenStore = tokenStore
        self.readRegistered = readRegistered
        self.saveRegistered = saveRegistered
    }

    var hasExtensions: Bool { !readRegistered().isEmpty }

    // MARK: - Snapshot

    /// The summaries clients get: ID, name, state and capabilities. Never the URL or the token.
    func summaries() -> [CargoRemoteExtensionSummary] {
        readRegistered().map(summary(for:)).sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Every job of every enabled extension: active jobs first, then the newest.
    func externalJobs() -> [CargoRemoteExternalJob] {
        var jobs: [CargoRemoteExternalJob] = []
        for entry in readRegistered() where entry.enabled {
            let state = runtime[entry.id]
            let name = state?.manifest?.name ?? entry.name
            for job in state?.jobs ?? [] {
                jobs.append(CargoRemoteExternalJob(extensionID: entry.id, extensionName: name, job: job))
            }
        }
        return Self.ordered(jobs)
    }

    nonisolated static func ordered(_ jobs: [CargoRemoteExternalJob]) -> [CargoRemoteExternalJob] {
        jobs.sorted { lhs, rhs in
            if lhs.state.isActive != rhs.state.isActive { return lhs.state.isActive }
            let lhsDate = lhs.updatedAt ?? .distantPast
            let rhsDate = rhs.updatedAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Registration

    /// Reads the manifest at `urlString`, then saves the registration and the token. A failed
    /// manifest read saves nothing. The same manifest ID again replaces the old registration.
    func register(urlString: String, token: String?, allowNonLoopback: Bool) async throws -> CargoRemoteExtensionSummary {
        let baseURL = try CargoExtensionClient.validatedBaseURL(urlString, allowNonLoopback: allowNonLoopback)
        let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveToken = cleanToken?.isEmpty == false ? cleanToken : nil
        let manifest = try await client.fetchManifest(baseURL: baseURL, token: effectiveToken)

        do {
            try tokenStore.saveExtensionToken(effectiveToken ?? "", id: manifest.id)
        } catch {
            throw CargoExtensionRegistryError.persistenceFailed(error.localizedDescription)
        }
        let now = Date()
        var registered = readRegistered()
        let record = CargoRegisteredExtension(
            id: manifest.id,
            baseURL: baseURL.absoluteString,
            name: manifest.name,
            allowNonLoopback: allowNonLoopback,
            addedAt: registered.first { $0.id == manifest.id }?.addedAt ?? now,
            hasToken: effectiveToken != nil
        )
        registered.removeAll { $0.id == manifest.id }
        registered.append(record)
        do {
            try saveRegistered(registered)
        } catch {
            throw CargoExtensionRegistryError.persistenceFailed(error.localizedDescription)
        }

        var state = RuntimeState(manifest: manifest, online: true, lastCheckedAt: now)
        if manifest.capabilities.jobs?.enabled == true {
            do {
                state.jobs = try await client.fetchJobs(baseURL: baseURL, token: effectiveToken)
                state.lastJobsPolledAt = now
            } catch {
                state.lastError = Self.publicMessage(error)
            }
        }
        runtime[manifest.id] = state
        Self.logger.notice("extension \(manifest.id, privacy: .public) registered")
        onChange?()
        return summary(for: record)
    }

    /// Removes the registration and deletes its token.
    func remove(id: String) throws -> CargoRemoteExtensionSummary {
        let entry = try registeredEntry(id: id)
        var registered = readRegistered()
        registered.removeAll { $0.id == entry.id }
        do {
            try saveRegistered(registered)
        } catch {
            throw CargoExtensionRegistryError.persistenceFailed(error.localizedDescription)
        }
        try? tokenStore.deleteExtensionToken(id: entry.id)
        let removed = summary(for: entry)
        runtime.removeValue(forKey: entry.id)
        Self.logger.notice("extension \(entry.id, privacy: .public) removed")
        onChange?()
        return removed
    }

    /// Reads the manifest (and the jobs) again: of one extension, or of every enabled one.
    func refresh(id: String? = nil) async throws -> [CargoRemoteExtensionSummary] {
        if let id {
            let entry = try registeredEntry(id: id)
            guard entry.enabled else { throw CargoExtensionRegistryError.extensionDisabled(entry.id) }
            await refreshEntry(entry, now: Date())
        } else {
            for entry in readRegistered() where entry.enabled {
                await refreshEntry(entry, now: Date())
            }
        }
        return summaries()
    }

    // MARK: - Polling

    /// Every 5 s: reads a missing manifest (30 s after a failure) and the jobs that are due.
    func startLoop() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.hasExtensions { await self.pollDue() }
                try? await Task.sleep(for: .seconds(CargoExtensionProtocol.minPollIntervalSeconds))
            }
        }
    }

    func stopLoop() {
        loop?.cancel()
        loop = nil
    }

    func pollDue(now: Date = Date()) async {
        for entry in readRegistered() where entry.enabled {
            let state = runtime[entry.id]
            if let manifest = state?.manifest, state?.online == true {
                guard let jobs = manifest.capabilities.jobs, jobs.enabled else { continue }
                if let last = state?.lastJobsPolledAt, now.timeIntervalSince(last) < TimeInterval(jobs.pollIntervalSeconds) {
                    continue
                }
                await pollJobs(entry: entry, now: now)
            } else {
                if let last = state?.lastCheckedAt, now.timeIntervalSince(last) < Self.offlineRetrySeconds { continue }
                await refreshEntry(entry, now: now)
            }
        }
    }

    // MARK: - Capabilities

    /// Enabled online video sources declared by extensions.
    func enabledVideoSources() -> [CargoRemoteVideoSourceSummary] {
        CargoRemoteSnapshot.extensionVideoSources(summaries())
    }

    func fetchVideoFeed(
        extensionID: String, sourceID: String, request: CargoExtensionVideoFeedRequest
    ) async throws -> CargoExtensionVideoFeedResponse {
        let (context, source) = try await readyVideoSource(extensionID: extensionID, sourceID: sourceID)
        return try await client.fetchVideoFeed(
            baseURL: context.baseURL, token: context.token, sourceID: source.id, request: request
        )
    }

    func searchVideo(
        extensionID: String, sourceID: String, request: CargoExtensionVideoSearchRequest
    ) async throws -> CargoExtensionVideoFeedResponse {
        let (context, source) = try await readyVideoSource(extensionID: extensionID, sourceID: sourceID)
        guard source.supportsSearch else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(source.name) does not support search.")
        }
        guard !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CargoExtensionRegistryError.invalidRequest("Enter a search query first.")
        }
        return try await client.searchVideo(
            baseURL: context.baseURL, token: context.token, sourceID: source.id, request: request
        )
    }

    func fetchVideoChannel(
        extensionID: String, sourceID: String, request: CargoExtensionVideoChannelRequest
    ) async throws -> CargoExtensionVideoChannelResponse {
        let (context, source) = try await readyVideoSource(extensionID: extensionID, sourceID: sourceID)
        guard source.supportsChannels else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(source.name) does not offer channel pages.")
        }
        guard CargoExtensionProtocol.isValidIdentifier(request.channelID) else {
            throw CargoExtensionRegistryError.invalidRequest("Choose a valid channel first.")
        }
        return try await client.fetchVideoChannel(
            baseURL: context.baseURL, token: context.token, sourceID: source.id, request: request
        )
    }

    func resolveVideo(
        extensionID: String, sourceID: String, videoID: String
    ) async throws -> (source: CargoExtensionVideoSource, response: CargoExtensionVideoResolveResponse) {
        let (context, source) = try await readyVideoSource(extensionID: extensionID, sourceID: sourceID)
        guard source.supportsStream else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(source.name) does not support streaming.")
        }
        guard CargoExtensionProtocol.isValidIdentifier(videoID) else {
            throw CargoExtensionRegistryError.invalidRequest("The video ID is not valid.")
        }
        let resolved = try await client.resolveVideo(
            baseURL: context.baseURL, token: context.token, sourceID: source.id, videoID: videoID
        )
        return (source: source, response: resolved)
    }

    private func readyVideoSource(
        extensionID: String, sourceID: String
    ) async throws -> (ReadyContext, CargoExtensionVideoSource) {
        let context = try await readyExtension(id: extensionID)
        guard CargoExtensionProtocol.isValidIdentifier(sourceID) else {
            throw CargoExtensionRegistryError.invalidRequest("\(sourceID) is not a valid video source ID.")
        }
        guard let source = context.manifest.capabilities.videoSources.first(where: { $0.id == sourceID }) else {
            throw CargoExtensionRegistryError.videoSourceNotFound(sourceID)
        }
        return (context, source)
    }

    func fetchDestination(
        extensionID: String, destinationID: String, request: CargoDestinationPageRequest
    ) async throws -> CargoDestinationPage {
        let context = try await readyExtension(id: extensionID)
        guard CargoExtensionProtocol.isValidIdentifier(destinationID) else {
            throw CargoExtensionRegistryError.invalidRequest("\(destinationID) is not a valid destination ID.")
        }
        guard let destination = context.manifest.capabilities.destinations.first(where: { $0.id == destinationID }) else {
            throw CargoExtensionRegistryError.destinationNotFound(destinationID)
        }
        var page = try await client.fetchDestination(
            baseURL: context.baseURL, token: context.token, destinationID: destination.id, request: request
        )
        page.destination = CargoDestinationSummary(
            extensionID: context.entry.id,
            extensionName: context.manifest.name,
            destination: destination
        )
        return page
    }

    func fetchCatalog(
        extensionID: String, catalogID: String, request: CargoExtensionCatalogRequest
    ) async throws -> CargoExtensionCatalogResponse {
        let context = try await readyExtension(id: extensionID)
        guard let catalog = context.manifest.capabilities.catalogs.first(where: { $0.id == catalogID }) else {
            throw CargoExtensionRegistryError.catalogNotFound(catalogID)
        }
        guard catalog.kinds.contains(request.kind) else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(catalog.name) has no \(request.kind.rawValue) titles.")
        }
        return try await client.fetchCatalog(
            baseURL: context.baseURL, token: context.token, catalogID: catalog.id, request: request
        )
    }

    func fetchActionOptions(
        extensionID: String, actionID: String, title: CargoExtensionTitleRef
    ) async throws -> CargoExtensionOptionsResponse {
        let context = try await readyExtension(id: extensionID)
        let action = try Self.validatedAction(actionID: actionID, title: title, in: context.manifest)
        guard action.mode == .picker else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(action.label) runs at once and has no options.")
        }
        return try await client.fetchActionOptions(
            baseURL: context.baseURL, token: context.token, actionID: action.id,
            request: CargoExtensionOptionsRequest(title: title)
        )
    }

    func runAction(
        extensionID: String, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse {
        let context = try await readyExtension(id: extensionID)
        let action = try Self.validatedAction(actionID: actionID, title: request.title, in: context.manifest)
        if action.mode == .picker, request.optionID == nil {
            throw CargoExtensionRegistryError.invalidRequest("Choose an option for \(action.label) first.")
        }
        let result = try await client.runAction(
            baseURL: context.baseURL, token: context.token, actionID: action.id, request: request
        )
        if result.jobID != nil, context.manifest.capabilities.jobs?.enabled == true {
            await pollJobs(entry: context.entry, now: Date())
        }
        return result
    }

    func performJobAction(
        extensionID: String, jobID: String, action: CargoExtensionJobAction
    ) async throws -> CargoExtensionJobActionResponse {
        let context = try await readyExtension(id: extensionID)
        guard context.manifest.capabilities.jobs?.enabled == true else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(context.manifest.name) reports no jobs.")
        }
        let result = try await client.performJobAction(
            baseURL: context.baseURL, token: context.token, jobID: jobID, action: action
        )
        await pollJobs(entry: context.entry, now: Date())
        return result
    }

    // MARK: - Setup (ADR 0005)

    /// The setup card state of an enabled extension that declares `setup`, else nil.
    func setupCard(for id: String) -> SetupCardState? {
        guard let entry = readRegistered().first(where: { $0.id == id }), entry.enabled,
              let state = runtime[id], let setup = state.manifest?.setup else { return nil }
        return SetupCardState(
            setup: setup,
            name: state.manifest?.name ?? entry.name,
            completedSteps: state.setupStatus?.completedSteps ?? 0,
            testFailed: state.setupStatus?.testFailed ?? false,
            fieldValues: state.setupFieldValues,
            resultLine: state.setupResultLine
        )
    }

    /// Sends the values of one `enter` step to the extension. Cargo keeps no value: the extension stores
    /// them, and its reply gives the progress and the non-secret values.
    func configureSetup(extensionID: String, stepID: String, values: [String: String]) async throws {
        let context = try await readyExtension(id: extensionID)
        guard let setup = context.manifest.setup,
              let step = setup.steps.first(where: { $0.id == stepID }), step.kind == .enter else {
            throw CargoExtensionRegistryError.invalidRequest("\(context.manifest.name) has no setup step \(stepID) to fill in.")
        }
        let allowed = Set(step.fields.map(\.id))
        let sent = values.filter { allowed.contains($0.key) }
        if let missing = step.fields.first(where: { $0.required && (sent[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw CargoExtensionRegistryError.invalidRequest("Enter \(missing.label).")
        }
        let reply = try await client.configureSetup(
            baseURL: context.baseURL, token: context.token,
            request: CargoExtensionSetupConfigureRequest(stepId: stepID, values: sent)
        )
        applySetupReply(
            id: context.entry.id, totalSteps: setup.steps.count, completedSteps: reply.completedSteps,
            testFailed: reply.testFailed, fieldValues: reply.fieldValues, resultLine: ""
        )
    }

    /// Asks the extension to run its one real check and returns its answer line.
    @discardableResult
    func testSetup(extensionID: String) async throws -> CargoExtensionSetupTestResponse {
        let context = try await readyExtension(id: extensionID)
        guard let setup = context.manifest.setup else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(context.manifest.name) has no setup.")
        }
        let reply = try await client.testSetup(baseURL: context.baseURL, token: context.token)
        applySetupReply(
            id: context.entry.id, totalSteps: setup.steps.count, completedSteps: reply.completedSteps,
            testFailed: !reply.ok, fieldValues: nil, resultLine: reply.message ?? ""
        )
        return reply
    }

    private func applySetupReply(
        id: String, totalSteps: Int, completedSteps: Int, testFailed: Bool,
        fieldValues: [String: String]?, resultLine: String
    ) {
        let previous = runtime[id]
        var next = previous ?? RuntimeState()
        next.setupStatus = CargoExtensionSetupStatus(
            completedSteps: completedSteps, totalSteps: totalSteps, testFailed: testFailed
        )
        if let fieldValues { next.setupFieldValues = fieldValues }
        next.setupResultLine = resultLine
        store(next, for: id, previous: previous)
    }

    // MARK: - Hooks

    /// Sends one event to every enabled extension that declares it, in the background.
    func dispatchHook(
        event: CargoExtensionHookEvent, title: CargoExtensionTitleRef? = nil,
        episode: CargoExtensionHookEpisode? = nil, libraryItemID: String? = nil
    ) {
        guard hasExtensions else { return }
        Task { @MainActor [weak self] in
            _ = await self?.deliverHook(event: event, title: title, episode: episode, libraryItemID: libraryItemID)
        }
    }

    /// Sends one event now. The answer maps each extension ID that declares the event to the result.
    @discardableResult
    func deliverHook(
        event: CargoExtensionHookEvent, title: CargoExtensionTitleRef? = nil,
        episode: CargoExtensionHookEpisode? = nil, libraryItemID: String? = nil
    ) async -> [String: Bool] {
        let payload = CargoExtensionHookPayload(
            event: event, title: title, episode: episode, libraryItemID: libraryItemID
        )
        var outcomes: [String: Bool] = [:]
        for entry in readRegistered() where entry.enabled {
            if runtime[entry.id]?.manifest == nil { await refreshEntry(entry, now: Date()) }
            guard let manifest = runtime[entry.id]?.manifest, manifest.capabilities.hooks.contains(event),
                  let baseURL = try? CargoExtensionClient.validatedBaseURL(entry.baseURL, allowNonLoopback: entry.allowNonLoopback)
            else { continue }
            outcomes[entry.id] = await client.deliverHook(baseURL: baseURL, token: token(for: entry), payload: payload)
        }
        return outcomes
    }

    // MARK: - Rules

    /// The action must exist, take the title's media type and allow its season or episode scope.
    nonisolated static func validatedAction(
        actionID: String, title: CargoExtensionTitleRef, in manifest: CargoExtensionManifest
    ) throws -> CargoExtensionTitleAction {
        guard let action = manifest.capabilities.titleActions.first(where: { $0.id == actionID }) else {
            throw CargoExtensionRegistryError.actionNotFound(actionID)
        }
        guard action.kinds.contains(title.mediaType) else {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(action.label) does not take \(title.mediaType.rawValue) titles.")
        }
        if title.episode != nil, !action.supportsEpisodeScope {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(action.label) does not take one episode.")
        }
        if title.season != nil, title.episode == nil, !action.supportsSeasonScope {
            throw CargoExtensionRegistryError.capabilityUnsupported("\(action.label) does not take one season.")
        }
        return action
    }

    /// The error text for the snapshot. It never names a host or a URL.
    nonisolated static func publicMessage(_ error: Error) -> String {
        if let error = error as? CargoExtensionClientError { return error.publicDescription }
        if let error = error as? CargoExtensionRegistryError { return error.errorDescription ?? "The extension failed." }
        return "The extension failed."
    }

    // MARK: - Internals

    private func registeredEntry(id: String) throws -> CargoRegisteredExtension {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(trimmed) else {
            throw CargoExtensionRegistryError.invalidRequest("\(trimmed) is not a valid extension ID.")
        }
        guard let entry = readRegistered().first(where: { $0.id == trimmed }) else {
            throw CargoExtensionRegistryError.extensionNotFound(trimmed)
        }
        return entry
    }

    private func token(for entry: CargoRegisteredExtension) -> String? {
        entry.hasToken ? tokenStore.readExtensionToken(id: entry.id) : nil
    }

    private func readyExtension(id: String) async throws -> ReadyContext {
        let entry = try registeredEntry(id: id)
        guard entry.enabled else { throw CargoExtensionRegistryError.extensionDisabled(entry.id) }
        let baseURL = try CargoExtensionClient.validatedBaseURL(entry.baseURL, allowNonLoopback: entry.allowNonLoopback)
        let token = token(for: entry)
        if let manifest = runtime[entry.id]?.manifest {
            return ReadyContext(entry: entry, baseURL: baseURL, token: token, manifest: manifest)
        }
        await refreshEntry(entry, now: Date())
        guard let manifest = runtime[entry.id]?.manifest else {
            throw CargoExtensionClientError.transport("the extension did not send its manifest.")
        }
        return ReadyContext(entry: entry, baseURL: baseURL, token: token, manifest: manifest)
    }

    private func refreshEntry(_ entry: CargoRegisteredExtension, now: Date) async {
        let previous = runtime[entry.id]
        var next = previous ?? RuntimeState()
        next.lastCheckedAt = now
        do {
            let baseURL = try CargoExtensionClient.validatedBaseURL(entry.baseURL, allowNonLoopback: entry.allowNonLoopback)
            let token = token(for: entry)
            let manifest = try await client.fetchManifest(baseURL: baseURL, token: token)
            guard manifest.id == entry.id else {
                throw CargoExtensionClientError.invalidManifest("its id changed to \(manifest.id). Add it again.")
            }
            next.manifest = manifest
            next.online = true
            next.lastError = nil
            if entry.name != manifest.name {
                var registered = readRegistered()
                if let index = registered.firstIndex(where: { $0.id == entry.id }) {
                    registered[index].name = manifest.name
                    try? saveRegistered(registered)
                }
            }
            if manifest.capabilities.jobs?.enabled == true {
                do {
                    next.jobs = try await client.fetchJobs(baseURL: baseURL, token: token)
                    next.lastJobsPolledAt = now
                } catch {
                    next.lastError = Self.publicMessage(error)
                }
            } else {
                next.jobs = []
                next.lastJobsPolledAt = nil
            }
            if let setup = manifest.setup {
                if let reply = try? await client.fetchSetupStatus(baseURL: baseURL, token: token) {
                    next.setupFieldValues = reply.fieldValues
                    next.setupStatus = CargoExtensionSetupStatus(
                        completedSteps: reply.completedSteps,
                        totalSteps: setup.steps.count,
                        testFailed: reply.testFailed
                    )
                } else if next.setupStatus == nil {
                    next.setupStatus = CargoExtensionSetupStatus(
                        completedSteps: 0,
                        totalSteps: setup.steps.count,
                        testFailed: false
                    )
                }
            } else {
                next.setupStatus = nil
            }
        } catch {
            next.online = false
            next.lastError = Self.publicMessage(error)
            Self.logger.warning("extension \(entry.id, privacy: .public) offline: \(error.localizedDescription, privacy: .public)")
        }
        store(next, for: entry.id, previous: previous)
    }

    private func pollJobs(entry: CargoRegisteredExtension, now: Date) async {
        let previous = runtime[entry.id]
        var next = previous ?? RuntimeState()
        next.lastCheckedAt = now
        next.lastJobsPolledAt = now
        do {
            let baseURL = try CargoExtensionClient.validatedBaseURL(entry.baseURL, allowNonLoopback: entry.allowNonLoopback)
            next.jobs = try await client.fetchJobs(baseURL: baseURL, token: token(for: entry))
            next.online = true
            next.lastError = nil
        } catch {
            // The jobs stay as they were, so a short outage does not empty Activity.
            next.online = false
            next.lastError = Self.publicMessage(error)
        }
        store(next, for: entry.id, previous: previous)
    }

    private func store(_ next: RuntimeState, for id: String, previous: RuntimeState?) {
        // A removal during the request wins.
        guard readRegistered().contains(where: { $0.id == id }) else { return }
        runtime[id] = next
        if previous?.manifest != next.manifest || previous?.online != next.online
            || previous?.lastError != next.lastError || previous?.jobs != next.jobs
            || previous?.setupStatus != next.setupStatus || previous?.setupFieldValues != next.setupFieldValues
            || previous?.setupResultLine != next.setupResultLine {
            onChange?()
        }
    }

    private func summary(for entry: CargoRegisteredExtension) -> CargoRemoteExtensionSummary {
        let state = runtime[entry.id]
        let manifest = state?.manifest
        return CargoRemoteExtensionSummary(
            id: entry.id,
            name: manifest?.name ?? entry.name,
            version: manifest?.version,
            description: manifest?.description,
            enabled: entry.enabled,
            online: state?.online ?? false,
            lastCheckedAt: state?.lastCheckedAt,
            lastError: state?.lastError,
            catalogs: manifest?.capabilities.catalogs ?? [],
            videoSources: manifest?.capabilities.videoSources ?? [],
            destinations: manifest?.capabilities.destinations ?? [],
            titleActions: manifest?.capabilities.titleActions ?? [],
            supportsJobs: manifest?.capabilities.jobs?.enabled ?? false,
            hooks: manifest?.capabilities.hooks ?? [],
            setupStatus: state?.setupStatus
        )
    }
}
