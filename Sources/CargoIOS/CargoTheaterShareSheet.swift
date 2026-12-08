import CargoRemoteKit
import SwiftUI
import WebKit

struct CargoTheaterShareSelection: Identifiable {
    let item: CargoRemoteLibraryItem
    let singleEpisode: Bool

    var id: String { "\(item.id):\(singleEpisode)" }
}

struct CargoTheaterShareMenuAction: View {
    let item: CargoRemoteLibraryItem
    let action: CargoTitleMenuItem
    let onShare: (CargoTheaterShareSelection) -> Void

    var body: some View {
        Group {
            if item.kind == .show, item.episodeCount > 0 {
                Menu(action.title, systemImage: action.symbolName) {
                    Button("Entire Series", systemImage: "tv") { share(singleEpisode: false) }
                    Button("One Episode", systemImage: "play.rectangle") { share(singleEpisode: true) }
                }
            } else {
                Button(action.title, systemImage: action.symbolName) { share(singleEpisode: false) }
            }
        }
    }

    private func share(singleEpisode: Bool) {
        onShare(CargoTheaterShareSelection(item: item, singleEpisode: singleEpisode))
    }
}

struct CargoTheaterShareSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var episode: Episode?
    @State private var days = -1
    @State private var fullViews = -1
    @State private var viewers = -1
    @State private var download = -1
    @State private var submitting = false
    @State private var createdLink: CargoRemoteTheaterLink?
    @State private var error: String?
    @State private var notice: String?
    @State private var showingPreview = false
    /// The tokens that existed when a request with an unclear outcome started. While set, the next
    /// Create Link looks in the resident for the link that request made before it sends a new one.
    @State private var unconfirmedKnownTokens: Set<String>?

    let selection: CargoTheaterShareSelection

    var body: some View {
        NavigationStack {
            Form {
                if let link = createdLink {
                    Section {
                        ShareLink(item: link.url)
                        CargoCopyAction(title: "Copy Link", value: link.url.absoluteString)
                        Button("Preview in Cargo", systemImage: "play.rectangle") { showingPreview = true }
                    } header: {
                        Text(link.title)
                    } footer: {
                        if let reach = reachText { Text(reach) }
                    }
                    if let share = createdShare {
                        Section("Limits") {
                            LabeledContent("Expires", value: share.expiresAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
                            LabeledContent("Full Views", value: share.maxFullViews.map(String.init) ?? "Unlimited")
                            LabeledContent("Unique Viewers", value: share.maxUniqueViewers.map(String.init) ?? "Unlimited")
                            LabeledContent("Downloads", value: share.allowDownload ? "Allowed" : "Off")
                        }
                    }
                    if let notice { Section { Text(notice).foregroundStyle(.secondary) } }
                } else {
                    Section {
                        TextField("Screening title", text: $title, prompt: Text(selection.item.title))
                        if selection.singleEpisode {
                            Picker("Episode", selection: $episode) {
                                Text("Select an episode").tag(nil as Episode?)
                                ForEach(episodes, id: \.self) { episode in Text(episode.label).tag(Optional(episode)) }
                            }
                        }
                        limitPicker("Expires After", unit: "days", zero: "Never", options: [1, 3, 7, 14, 30], selection: $days,
                                    defaultText: defaults?.expiryText)
                        limitPicker("Full Views", unit: "", zero: "Unlimited", options: [1, 2, 3, 5, 10, 20], selection: $fullViews,
                                    defaultText: defaults?.fullViewsText)
                        limitPicker("Unique Viewers", unit: "", zero: "Unlimited", options: [2, 5, 10, 20], selection: $viewers,
                                    defaultText: defaults?.viewersText)
                        Picker("Downloads", selection: $download) {
                            Text(defaults.map { "Resident Default (\($0.downloadText))" } ?? "Resident Default").tag(-1)
                            Text("Allow").tag(1)
                            Text("Disable").tag(0)
                        }
                    } footer: {
                        Text("Resident Default uses the limits set in Cargo Settings on your Mac.")
                    }
                    .disabled(submitting)
                    if let blocker {
                        Section { Label(blocker, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    }
                    if let error { Section { Text(error).foregroundStyle(.secondary) } }
                    Section {
                        Button(submitting ? "Creating Link…" : "Create Link") { Task { await create() } }
                            .disabled(submitting || blocker != nil || (selection.singleEpisode && episode == nil))
                    } footer: {
                        if blocker == nil, let reach = reachText { Text(reach) }
                    }
                }
            }
            .navigationTitle("Share in Theater")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(submitting) }
            }
            .interactiveDismissDisabled(submitting)
            .sheet(isPresented: $showingPreview) {
                if let createdLink { CargoTheaterPreview(link: createdLink) }
            }
        }
    }

    private var episodes: [Episode] {
        selection.item.episodes.keys.sorted().flatMap { season in
            selection.item.episodes[season, default: []].sorted().map { Episode(season: season, number: $0) }
        }
    }

    private var defaults: CargoRemoteTheaterDefaults? { model.snapshot?.theaterDefaults }

    private var reachText: String? {
        switch model.snapshot?.theaterReach {
        case .publicInternet: "Public link: anyone who has it can open it."
        case .privateNetwork: "Private link: it opens only on your private network or Tailscale."
        case nil: nil
        }
    }

    /// Why a link cannot be made now. Nil when the resident can make it.
    private var blocker: String? {
        if !model.isConnected { return "Your phone cannot reach the Cargo resident. Connect, then try again." }
        if model.snapshot?.theaterSharingEnabled == false {
            return "Theater is off. Turn it on in Cargo Settings on your Mac."
        }
        if !(model.snapshot?.library.contains { $0.id == selection.item.id } ?? true) {
            return "This file is no longer in your Library."
        }
        return nil
    }

    private var createdShare: CargoRemoteTheaterShare? {
        guard let createdLink else { return nil }
        return model.snapshot?.theaterShares.first { $0.shareURL == createdLink.url.absoluteString }
    }

    private func limitPicker(_ title: String, unit: String, zero: String, options: [Int], selection: Binding<Int>, defaultText: String?) -> some View {
        Picker(title, selection: selection) {
            Text(defaultText.map { "Resident Default (\($0))" } ?? "Resident Default").tag(-1)
            ForEach(options, id: \.self) { value in
                Text(unit.isEmpty ? "\(value)" : "\(value) \(value == 1 ? "day" : unit)").tag(value)
            }
            Text(zero).tag(0)
        }
    }

    private func create() async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        error = nil
        notice = nil
        if let earlier = unconfirmedKnownTokens {
            // An earlier request had an unclear outcome. Look for its link before a new request.
            await model.refresh()
            if let found = newLink(excluding: earlier) {
                unconfirmedKnownTokens = nil
                createdLink = found
                notice = "The first request went through. This is the link it made."
                return
            }
            guard model.isConnected else {
                error = "Cargo still cannot reach the resident, so it cannot check the earlier request. Connect, then try again."
                return
            }
        }
        let known = unconfirmedKnownTokens ?? Set(model.snapshot?.theaterShares.map(\.token) ?? [])
        let customTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            createdLink = try await model.createTheaterLink(.createTheaterShare(filePath: nil,
                libraryItemID: selection.item.id, season: episode?.season, episode: episode?.number,
                title: customTitle.isEmpty ? nil : customTitle, expiresAfterDays: days < 0 ? nil : days,
                maxFullViews: fullViews < 0 ? nil : fullViews, maxUniqueViewers: viewers < 0 ? nil : viewers,
                allowDownload: download < 0 ? nil : download == 1
            ))
            unconfirmedKnownTokens = nil
            await model.refresh()
        } catch let failure {
            if isUnclear(failure) {
                unconfirmedKnownTokens = known
                await model.refresh()
                if let found = newLink(excluding: known) {
                    unconfirmedKnownTokens = nil
                    createdLink = found
                    notice = "The reply was lost, but the link was made. This is that link."
                } else {
                    error = "Cargo could not confirm the link. Tap Create Link to check again. Cargo looks for the earlier link first, so you do not get two."
                }
            } else {
                unconfirmedKnownTokens = nil
                error = message(for: failure)
            }
        }
    }

    /// A lost connection, a timeout or an unreadable reply: the resident may have made the link.
    private func isUnclear(_ failure: Error) -> Bool {
        if failure is URLError { return true }
        if let client = failure as? CargoRemoteAPIClient.ClientError {
            return client == .malformedResponse || client == .invalidResponse
        }
        return false
    }

    private func message(for failure: Error) -> String {
        if let client = failure as? CargoRemoteAPIClient.ClientError, case .api(let api) = client {
            return api.code == "command_target_not_found" ? "This file is no longer in your Library. Refresh and try again." : api.message
        }
        return failure.localizedDescription
    }

    /// The one link the resident made since the request started, matched by title.
    private func newLink(excluding known: Set<String>) -> CargoRemoteTheaterLink? {
        let custom = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let made = (model.snapshot?.theaterShares ?? []).filter { share in
            !known.contains(share.token)
                && (custom.isEmpty ? share.title.localizedCaseInsensitiveContains(selection.item.title) : share.title == custom)
        }
        guard made.count == 1, let share = made.first, let url = URL(string: share.shareURL) else { return nil }
        return CargoRemoteTheaterLink(title: share.title, url: url)
    }

    private struct Episode: Hashable {
        let season: Int
        let number: Int
        var label: String { CargoEpisodeCode.text(season: season, episode: number) }
    }
}

private struct CargoTheaterPreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var loadID = UUID()
    let link: CargoRemoteTheaterLink

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t preview this screening", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button(CargoErrorCopy.retry) {
                            self.error = nil
                            loadID = UUID()
                        }
                    }
                } else {
                    CargoTheaterWebView(url: link.url, error: $error).id(loadID)
                }
            }
            .navigationTitle(link.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct CargoTheaterWebView: UIViewRepresentable {
    let url: URL
    @Binding var error: String?

    func makeCoordinator() -> Coordinator { Coordinator(url: url, error: $error) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let url: URL
        @Binding var error: String?

        init(url: URL, error: Binding<String?>) {
            self.url = url
            self._error = error
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame != nil, let target = action.request.url,
                  let scheme = target.scheme, ["http", "https"].contains(scheme),
                  scheme == url.scheme || (url.scheme == "http" && scheme == "https"),
                  target.host == url.host, target.port == url.port else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }
    }
}

private extension CargoRemoteTheaterDefaults {
    var expiryText: String { expiresAfterDays.map { "\($0) \($0 == 1 ? "day" : "days")" } ?? "Never" }
    var fullViewsText: String { maxFullViews.map(String.init) ?? "Unlimited" }
    var viewersText: String { maxUniqueViewers.map(String.init) ?? "Unlimited" }
    var downloadText: String { allowDownload ? "Allowed" : "Off" }
}
