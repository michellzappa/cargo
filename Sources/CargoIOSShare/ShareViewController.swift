import CargoRemoteKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Share extension for Import from Link. It reads the shared link, finds the
/// resident address and token in the shared Keychain group, and shows the same
/// review sheet as the app.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        Task { @MainActor in
            let link = await Self.sharedLink(from: extensionContext?.inputItems)
            show(link: link)
        }
    }

    private func show(link: String?) {
        let close: () -> Void = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let root: AnyView
        if let link, let service = Self.service() {
            root = AnyView(CargoListImportView(service: service, initialLink: link, onClose: close))
        } else {
            let message = link == nil ? "Share a link to a page that lists movies or TV shows." : "Open Cargo and pair it first."
            root = AnyView(CargoShareMessageView(message: message, onClose: close))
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

    /// The paired resident, or nil when the app never paired.
    private static func service() -> CargoListImportService? {
        guard let credentials = CargoSharedCredentialStore().read(),
              let baseURL = URL(string: credentials.address), baseURL.host != nil, !credentials.token.isEmpty else { return nil }
        let api = CargoRemoteAPIClient(baseURL: baseURL, token: credentials.token, clientID: credentials.clientID)
        return CargoListImportService(
            extract: { try await api.listImportExtract(url: $0) },
            confirm: { try await api.listImportConfirm($0) }
        )
    }

    /// The first web link in the shared items: a URL item, or a URL inside plain text.
    private static func sharedLink(from items: [Any]?) async -> String? {
        let providers = (items as? [NSExtensionItem])?.flatMap { $0.attachments ?? [] } ?? []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               ["http", "https"].contains(url.scheme?.lowercased()) {
                return url.absoluteString
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
               let link = link(inText: text) {
                return link
            }
        }
        return nil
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
    let message: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Import from Link")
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
