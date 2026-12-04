import CargoRemoteKit
import SwiftUI
import WebKit

struct CargoTheaterShareSelection: Identifiable {
    let item: CargoRemoteLibraryItem
    let singleEpisode: Bool

    var id: String { "\(item.id):\(singleEpisode)" }
}

struct CargoTheaterShareMenuAction: View {
    @Environment(CargoClientModel.self) private var model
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
        .disabled(!model.isConnected)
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
    @State private var showingPreview = false

    let selection: CargoTheaterShareSelection

    var body: some View {
        NavigationStack {
            Form {
                if let link = createdLink {
                    Section(link.title) {
                        ShareLink(item: link.url)
                        CargoCopyAction(title: "Copy Link", value: link.url.absoluteString)
                        Button("Preview in Cargo", systemImage: "play.rectangle") { showingPreview = true }
                    }
                } else {
                    Section {
                        TextField("Screening title", text: $title, prompt: Text(selection.item.title))
                        if selection.singleEpisode {
                            Picker("Episode", selection: $episode) {
                                Text("Select an episode").tag(nil as Episode?)
                                ForEach(episodes, id: \.self) { episode in Text(episode.label).tag(Optional(episode)) }
                            }
                        }
                        limitPicker("Expires After", unit: "days", zero: "Never", options: [1, 3, 7, 14, 30], selection: $days)
                        limitPicker("Full Views", unit: "", zero: "Unlimited", options: [1, 2, 3, 5, 10, 20], selection: $fullViews)
                        limitPicker("Unique Viewers", unit: "", zero: "Unlimited", options: [2, 5, 10, 20], selection: $viewers)
                        Picker("Downloads", selection: $download) {
                            Text("Resident Default").tag(-1)
                            Text("Allow").tag(1)
                            Text("Disable").tag(0)
                        }
                    }
                    .disabled(submitting)
                    if let error { Text(error).foregroundStyle(.secondary) }
                    Button(submitting ? "Creating Link…" : "Create Link") { Task { await create() } }
                        .disabled(submitting || (selection.singleEpisode && episode == nil) || !model.isConnected)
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

    private func limitPicker(_ title: String, unit: String, zero: String, options: [Int], selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            Text("Resident Default").tag(-1)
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
        let customTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            createdLink = try await model.createTheaterLink(.createTheaterShare(filePath: nil,
                libraryItemID: selection.item.id, season: episode?.season, episode: episode?.number,
                title: customTitle.isEmpty ? nil : customTitle, expiresAfterDays: days < 0 ? nil : days,
                maxFullViews: fullViews < 0 ? nil : fullViews, maxUniqueViewers: viewers < 0 ? nil : viewers,
                allowDownload: download < 0 ? nil : download == 1
            ))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private struct Episode: Hashable {
        let season: Int
        let number: Int
        var label: String { String(format: "S%02dE%02d", season, number) }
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
                        Button("Retry") {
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
