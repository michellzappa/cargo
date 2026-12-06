import CargoRemoteKit
import CryptoKit
import Foundation

enum CargoLibraryTrashError: LocalizedError {
    case unavailable, targetChanged, invalidPlan, alreadyPending, protectedByTheater

    var errorDescription: String? {
        switch self {
        case .unavailable: "The SSD library is unavailable."
        case .targetChanged: "This library item changed. Open Library and review it again."
        case .invalidPlan: "This Trash confirmation expired. Choose Trash again."
        case .alreadyPending: "This title already has a pending Trash request."
        case .protectedByTheater: "A Theater link now needs this file. Choose Trash again to schedule it."
        }
    }
}

struct CargoQueuedLibraryTrash: Codable, Equatable, Sendable {
    var display: CargoLibraryTrashRequest
    let relativePath: String
    let fingerprint: Data
}

struct CargoPreparedLibraryTrash {
    let queued: CargoQueuedLibraryTrash
    let expiresAt: Date
    let clientID: UUID?
    let allowsDeferral: Bool
}

extension CargoCoordinator {
    var dashboardPendingLibraryTrash: [CargoLibraryTrashRequest] {
        remoteClientSession.snapshot?.pendingLibraryTrash ?? state.libraryTrashQueue.map(\.display)
    }

    func isPendingLibraryTrash(itemID: String) -> Bool {
        !CargoTitleVisibility.isVisibleInLibrary(itemID: itemID, pendingLibraryTrash: dashboardPendingLibraryTrash)
    }

    /// Library items visible in the dashboard Library (excludes pending Trash items, even if held by Theater).
    var visibleDashboardLibraryItems: [LibraryItem] {
        let pending = dashboardPendingLibraryTrash
        return dashboardState.libraryItems.filter {
            CargoTitleVisibility.isVisibleInLibrary(itemID: $0.id, pendingLibraryTrash: pending)
        }
    }

    func prepareLibraryTrash(itemID: String) async throws -> CargoLibraryTrashPlan {
        if isRemoteClientMode {
            guard let plan = try await remoteClientSession.execute(.prepareLibraryTrash(id: itemID)).libraryTrashPlan else {
                throw CargoLibraryTrashError.invalidPlan
            }
            return plan
        }
        return try prepareLocalLibraryTrash(itemID: itemID, clientID: nil)
    }

    func confirmLibraryTrash(planID: UUID) async throws {
        if try await executeRemoteIfNeeded(.confirmLibraryTrash(planID: planID)) { return }
        try confirmLocalLibraryTrash(planID: planID, clientID: nil)
    }

    func cancelLibraryTrash(id: UUID) async throws {
        if try await executeRemoteIfNeeded(.cancelLibraryTrash(id: id)) { return }
        try cancelLocalLibraryTrash(id: id)
    }

    func prepareLocalLibraryTrash(itemID: String, clientID: UUID?, now: Date = Date()) throws -> CargoLibraryTrashPlan {
        guard let item = state.libraryItems.first(where: { $0.id == itemID }) else {
            throw CargoLibraryTrashError.targetChanged
        }
        guard !state.libraryTrashQueue.contains(where: { $0.display.libraryItemID == itemID }) else {
            throw CargoLibraryTrashError.alreadyPending
        }
        let id = UUID()
        let (fingerprint, shareCount) = try withTrashTarget(relativePath: item.relativePath) { root, url in
            (try Self.trashFingerprint(root: root, target: url), protectingShares(for: url, now: now).count)
        }
        let display = CargoLibraryTrashRequest(
            id: id, libraryItemID: item.id, title: item.displayTitle, requestedAt: now, status: .waitingForShares
        )
        let queued = CargoQueuedLibraryTrash(display: display, relativePath: item.relativePath, fingerprint: fingerprint)
        libraryTrashPlans = libraryTrashPlans.filter { $0.value.expiresAt > now }
        if libraryTrashPlans.count >= 32, let oldest = libraryTrashPlans.min(by: { $0.value.expiresAt < $1.value.expiresAt }) {
            libraryTrashPlans.removeValue(forKey: oldest.key)
        }
        libraryTrashPlans[id] = CargoPreparedLibraryTrash(
            queued: queued, expiresAt: now.addingTimeInterval(600), clientID: clientID, allowsDeferral: shareCount > 0
        )
        return CargoLibraryTrashPlan(id: id, title: item.displayTitle, isSeries: item.kind == .show, protectingShares: shareCount)
    }

    func confirmLocalLibraryTrash(
        planID: UUID, clientID: UUID?, now: Date = Date(), trash: (URL) throws -> Void = CargoCoordinator.systemTrash
    ) throws {
        guard let plan = libraryTrashPlans[planID], plan.clientID == clientID, plan.expiresAt > now else {
            throw CargoLibraryTrashError.invalidPlan
        }
        libraryTrashPlans.removeValue(forKey: planID)
        let entry = plan.queued
        guard !state.libraryTrashQueue.contains(where: { $0.display.libraryItemID == entry.display.libraryItemID }) else {
            throw CargoLibraryTrashError.alreadyPending
        }
        try withTrashTarget(relativePath: entry.relativePath) { root, url in
            guard try Self.trashFingerprint(root: root, target: url) == entry.fingerprint else {
                throw CargoLibraryTrashError.targetChanged
            }
            let holding = holdingLinks(for: url, now: now)
            if !holding.isEmpty {
                guard plan.allowsDeferral else { throw CargoLibraryTrashError.protectedByTheater }
                var held = entry
                held.display.hold = CargoTheaterHold.summary(of: holding)
                var next = state
                next.libraryTrashQueue.append(held)
                try saveLibraryTrashState(next)
            } else {
                try trash(url)
                try finishLibraryTrash(entry)
            }
        }
        scheduleLibraryTrashCheck(now: now)
    }

    func cancelLocalLibraryTrash(id: UUID, now: Date = Date()) throws {
        var next = state
        next.libraryTrashQueue.removeAll { $0.display.id == id }
        guard next.libraryTrashQueue != state.libraryTrashQueue else { return }
        try saveLibraryTrashState(next)
        scheduleLibraryTrashCheck(now: now)
    }

    func recheckPendingLibraryTrash(
        now: Date = Date(), trash: (URL) throws -> Void = CargoCoordinator.systemTrash
    ) {
        guard !isRemoteClientMode else { return }
        for entry in state.libraryTrashQueue where entry.display.status == .waitingForShares
            || entry.display.status == .libraryUnavailable {
            do {
                try withTrashTarget(relativePath: entry.relativePath) { root, url in
                    let holding = holdingLinks(for: url, now: now)
                    if !holding.isEmpty {
                        updateLibraryTrashStatus(
                            id: entry.display.id, status: .waitingForShares, hold: CargoTheaterHold.summary(of: holding)
                        )
                        return
                    }
                    guard try Self.trashFingerprint(root: root, target: url) == entry.fingerprint else {
                        throw CargoLibraryTrashError.targetChanged
                    }
                    try trash(url)
                    try finishLibraryTrash(entry)
                }
            } catch CargoLibraryTrashError.unavailable {
                updateLibraryTrashStatus(id: entry.display.id, status: .libraryUnavailable)
            } catch CargoLibraryTrashError.targetChanged {
                updateLibraryTrashStatus(id: entry.display.id, status: .targetChanged)
            } catch {
                updateLibraryTrashStatus(id: entry.display.id, status: .failed)
            }
        }
        scheduleLibraryTrashCheck(now: now)
    }

    private func scheduleLibraryTrashCheck(now: Date) {
        libraryTrashTask?.cancel()
        libraryTrashTask = nil
        guard !state.libraryTrashQueue.isEmpty, let root = libraryRootURL() else { return }
        let checks = state.libraryTrashQueue.filter { $0.display.status == .waitingForShares }.compactMap { entry in
            let url = root.appendingPathComponent(entry.relativePath).resolvingSymlinksInPath()
            return CargoTheaterHold.nextCheck(of: holdingLinks(for: url, now: now))
        }
        // A link with no end date sets no timer. Only a change to the link (revoke, extend, edit) releases it.
        guard let next = checks.min() else { return }
        libraryTrashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.25, next.timeIntervalSince(now))))
            guard !Task.isCancelled else { return }
            self?.recheckPendingLibraryTrash()
        }
    }

    /// The Theater links that keep `url` on the SSD. The rules live in `CargoTheaterHold`.
    func protectingShares(for url: URL, now: Date) -> [TheaterShare] {
        let target = url.standardizedFileURL.pathComponents
        return state.theaterShares.filter { share in
            theaterHoldLink(for: share).map { CargoTheaterHold.holds($0, target: target, now: now) } ?? false
        }
    }

    private func holdingLinks(for url: URL, now: Date) -> [CargoTheaterHold.Link] {
        let target = url.standardizedFileURL.pathComponents
        return state.theaterShares.compactMap { theaterHoldLink(for: $0) }.filter {
            CargoTheaterHold.holds($0, target: target, now: now)
        }
    }

    private func theaterHoldLink(for share: TheaterShare) -> CargoTheaterHold.Link? {
        guard let shareURL = resolveFileURL(for: share) else { return nil }
        return CargoTheaterHold.Link(
            pathComponents: shareURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents,
            isCollection: share.isCollection, expiresAt: share.expiresAt, revokedAt: share.revokedAt
        )
    }

    private func withTrashTarget<T>(relativePath: String, _ action: (URL, URL) throws -> T) throws -> T {
        guard let configuredRoot = libraryRootURL() else { throw CargoLibraryTrashError.unavailable }
        let accessing = configuredRoot.startAccessingSecurityScopedResource()
        defer { if accessing { configuredRoot.stopAccessingSecurityScopedResource() } }
        let root = configuredRoot.resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &directory),
              directory.boolValue else { throw CargoLibraryTrashError.unavailable }
        let path = root.appendingPathComponent(relativePath).standardizedFileURL
        guard path.pathComponents.starts(with: root.pathComponents), path.pathComponents.count > root.pathComponents.count,
              path.resolvingSymlinksInPath().path == path.path,
              FileManager.default.fileExists(atPath: path.path) else { throw CargoLibraryTrashError.targetChanged }
        return try action(root, path)
    }

    private func updateLibraryTrashStatus(
        id: UUID, status: CargoLibraryTrashRequest.Status, hold: CargoTheaterHold.Summary? = nil
    ) {
        guard let index = state.libraryTrashQueue.firstIndex(where: { $0.display.id == id }) else { return }
        let current = state.libraryTrashQueue[index].display
        guard current.status != status || current.hold != hold else { return }
        state.libraryTrashQueue[index].display.status = status
        state.libraryTrashQueue[index].display.hold = hold
        persistQuietly()
    }

    private func saveLibraryTrashState(_ updated: CargoState) throws {
        var next = updated
        next.lastUpdated = Date()
        try store.replace(with: next)
        state = next
    }

    private func finishLibraryTrash(_ entry: CargoQueuedLibraryTrash) throws {
        state.libraryTrashQueue.removeAll { $0.display.id == entry.display.id }
        // A downloaded video has a sidecar and a thumbnail beside it. They go to the Trash with it.
        if let item = state.libraryItems.first(where: { $0.id == entry.display.libraryItemID }), item.kind == .video,
           let root = libraryRootURL() {
            Self.trashVideoCompanions(of: root.appendingPathComponent(entry.relativePath))
        }
        // The title leaves the Watchlist and stays out until the person saves it again. Watched stays.
        if let item = state.libraryItems.first(where: { $0.id == entry.display.libraryItemID }),
           let title = item.personalTitle(metadata: state.metadata[item.id]) {
            state.personalCatalog.setTrashed(title, at: Date())
            state.imdbLiteBookmarks.removeAll { $0.title.personalTitle.matches(title) }
        }
        state.libraryItems.removeAll { $0.id == entry.display.libraryItemID && $0.relativePath == entry.relativePath }
        try persist()
        recordHistory(kind: .success, title: "Moved to Trash", detail: entry.display.title)
        Task { await scanLibrary() }
    }

    private static func trashFingerprint(root: URL, target: URL) throws -> Data {
        let manager = FileManager.default
        func identity(_ url: URL, includeContents: Bool) throws -> [String] {
            let attrs = try manager.attributesOfItem(atPath: url.path)
            guard let number = attrs[.systemFileNumber] as? NSNumber,
                  let device = attrs[.systemNumber] as? NSNumber,
                  let created = attrs[.creationDate] as? Date,
                  let type = attrs[.type] as? FileAttributeType,
                  type == .typeRegular || type == .typeDirectory else {
                throw CargoLibraryTrashError.targetChanged
            }
            var values = [url.path, device.stringValue, number.stringValue, String(created.timeIntervalSince1970), type.rawValue]
            if includeContents, type == .typeRegular,
               let size = attrs[.size] as? NSNumber, let modified = attrs[.modificationDate] as? Date {
                values += [size.stringValue, String(modified.timeIntervalSince1970)]
            }
            return values
        }

        var rows = [try identity(root, includeContents: false), try identity(target, includeContents: true)]
        if rows[1].last == FileAttributeType.typeDirectory.rawValue {
            var traversalError: Error?
            guard let children = manager.enumerator(at: target, includingPropertiesForKeys: [], errorHandler: { _, error in
                traversalError = error
                return false
            }) else { throw CargoLibraryTrashError.unavailable }
            for case let child as URL in children {
                rows.append(try identity(child, includeContents: true))
            }
            if let traversalError { throw traversalError }
        }
        let values = try JSONEncoder().encode(rows.sorted { $0[0] < $1[0] })
        return Data(SHA256.hash(data: values))
    }

    /// Moves the sidecar file and the thumbnail of a video file to the Trash. A missing file is fine.
    nonisolated static func trashVideoCompanions(of video: URL) {
        let stem = video.deletingPathExtension()
        var companions = [
            CargoVideoSidecar.url(forVideoAt: video), CargoSponsorSidecar.url(forVideoAt: video),
            stem.appendingPathExtension("jpg")
        ]
        // Captions that the downloader wrote: `<name>.<language>.srt`.
        let folder = video.deletingLastPathComponent()
        let prefix = stem.lastPathComponent + "."
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(prefix) && name.hasSuffix(".srt") {
            companions.append(folder.appendingPathComponent(name))
        }
        for url in companions where FileManager.default.fileExists(atPath: url.path) {
            try? systemTrash(url)
        }
    }

    nonisolated private static func systemTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}
