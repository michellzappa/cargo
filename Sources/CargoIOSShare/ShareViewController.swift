import CargoRemoteKit
import SwiftUI
import ObjectiveC
import UIKit
import UniformTypeIdentifiers

/// What Safari or another app shared: the link, and from Safari the page as the
/// person sees it (`CargoShareCapture.js`).
struct CargoSharedPage: Sendable {
    let link: String
    let pageHTML: String?
}

/// The Share extension for Import from Link. It reads the shared link, finds the
/// resident address and token in the shared Keychain group, and shows the same
/// review sheet as the app. A YouTube link opens the video page in the Cargo app
/// (`cargo://youtube/video/<id>`). When the app cannot open, a Get sheet shows instead.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        Task { @MainActor in
            let page = await Self.sharedPage(from: extensionContext?.inputItems)
            if let link = page?.link, let videoID = CargoYouTubeLink.videoID(from: link),
               let deepLink = CargoYouTubeDeepLink.url(forVideo: videoID), await openInApp(deepLink) {
                extensionContext?.completeRequest(returningItems: nil)
                return
            }
            show(page: page)
        }
    }

    /// Opens the Cargo app. An extension has no public call for this, so it asks the
    /// host `UIApplication` through the responder chain. Returns false when no
    /// application answers or the system refuses.
    private func openInApp(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication {
                typealias OpenFunction = @convention(c) (
                    AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any], (@convention(block) (Bool) -> Void)?
                ) -> Void
                let selector = NSSelectorFromString("openURL:options:completionHandler:")
                guard current.responds(to: selector), let method = class_getMethodImplementation(type(of: current), selector) else {
                    return false
                }
                let open = unsafeBitCast(method, to: OpenFunction.self)
                return await withCheckedContinuation { continuation in
                    open(current, selector, url, [:]) { continuation.resume(returning: $0) }
                }
            }
            responder = current.next
        }
        return false
    }

    private func show(page: CargoSharedPage?) {
        let link = page?.link
        let close: () -> Void = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let root: AnyView
        if let link, let videoID = CargoYouTubeLink.videoID(from: link) {
            if let api = Self.api() {
                root = AnyView(CargoShareYouTubeGetView(link: link, videoID: videoID, api: api, onClose: close))
            } else {
                root = AnyView(CargoShareMessageView(title: "Get from YouTube", message: "Open Cargo and pair it first.", onClose: close))
            }
        } else if let link, let service = Self.service() {
            root = AnyView(CargoListImportView(service: service, initialLink: link, initialPageHTML: page?.pageHTML, onClose: close))
        } else {
            let message = link == nil ? "Share a link to a page that lists movies or TV shows." : "Open Cargo and pair it first."
            root = AnyView(CargoShareMessageView(title: "Import from Link", message: message, onClose: close))
        }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }

    /// The client of the paired resident, or nil when the app never paired.
    private static func api() -> CargoRemoteAPIClient? {
        guard let credentials = CargoSharedCredentialStore().read(),
              let baseURL = URL(string: credentials.address), baseURL.host != nil, !credentials.token.isEmpty else { return nil }
        return CargoRemoteAPIClient(baseURL: baseURL, token: credentials.token, clientID: credentials.clientID)
    }

    private static func service() -> CargoListImportService? {
        guard let api = api() else { return nil }
        return CargoListImportService(
            extract: { try await api.listImportExtract($0) },
            confirm: { try await api.listImportConfirm($0) },
            progress: { try await api.listImportProgress(id: $0) },
            cancel: { try await api.listImportCancel(id: $0) }
        )
    }

    /// The shared page. From Safari it holds the capture of `CargoShareCapture.js`.
    /// Else the first web link in the shared items: a URL item, or a URL inside plain text.
    private static func sharedPage(from items: [Any]?) async -> CargoSharedPage? {
        let providers = (items as? [NSExtensionItem])?.flatMap { $0.attachments ?? [] } ?? []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            if let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) as? NSDictionary,
               let results = item[NSExtensionJavaScriptPreprocessingResultsKey] as? NSDictionary,
               let page = capturedPage(results) {
                return page
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               ["http", "https"].contains(url.scheme?.lowercased()) {
                return CargoSharedPage(link: url.absoluteString, pageHTML: nil)
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
               let link = link(inText: text) {
                return CargoSharedPage(link: link, pageHTML: nil)
            }
        }
        return nil
    }

    /// The link and page from the Safari capture. An empty capture keeps only the link.
    static func capturedPage(_ results: NSDictionary) -> CargoSharedPage? {
        guard let link = results["url"] as? String, let url = URL(string: link),
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        let html = (results["html"] as? String).map(CargoListImportExtractRequest.trimmedPage)
        return CargoSharedPage(link: url.absoluteString, pageHTML: html?.isEmpty == false ? html : nil)
    }

    static func link(inText text: String) -> String? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.matches(in: text, range: range)
            .compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased()) }?
            .absoluteString
    }
}

/// A short notice with a Close button, for a missing pairing or a shared item with no link.
private struct CargoShareMessageView: View {
    let title: String
    let message: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Close", action: onClose)
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Get sheet for a shared YouTube link. Get sends `youtubeGet` to the resident. Cancel closes.
private struct CargoShareYouTubeGetView: View {
    private enum Phase: Equatable {
        case idle
        case sending
        case started
        case failed(String)
    }

    let link: String
    let videoID: String
    let api: CargoRemoteAPIClient
    let onClose: () -> Void
    @State private var phase: Phase = .idle

    var body: some View {
        VStack(spacing: 16) {
            Text("Get from YouTube")
                .font(.title2.weight(.semibold))
            Text(link)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            switch phase {
            case .idle, .sending:
                Text("Cargo downloads this video to the YouTube shelf.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            case .started:
                Text("The download started. Follow it in Transfers.")
                    .multilineTextAlignment(.center)
            case .failed(let message):
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 12) {
                if phase == .started {
                    Button("Done", action: onClose)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Cancel", action: onClose)
                        .buttonStyle(.bordered)
                        .disabled(phase == .sending)
                    Button(phase == .sending ? "Getting…" : "Get") { get() }
                        .buttonStyle(.borderedProminent)
                        .disabled(phase == .sending)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func get() {
        phase = .sending
        Task { @MainActor in
            do {
                _ = try await api.execute(.youtubeGet(videoID: videoID))
                phase = .started
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
