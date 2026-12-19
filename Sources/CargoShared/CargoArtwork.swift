#if canImport(UIKit)
import SwiftUI
import UIKit
import CargoRemoteKit

/// Decoded artwork, kept in memory for the iPhone and the Apple TV (#232). A poster that
/// scrolls back shows at once, and no image decode runs on the main thread. The URL cache of
/// the app keeps the files on disk.
final class CargoArtworkStore: Sendable {
    static let shared = CargoArtworkStore()

    /// `NSCache` is safe to use from every thread.
    private nonisolated(unsafe) let memory = NSCache<NSURL, UIImage>()
    private let loads = Loads()

    private init() {
        // Decoded pixels: a w500 poster is 1.5 MB. The system also empties this under pressure.
        memory.totalCostLimit = 160 << 20
    }

    func cached(_ url: URL) -> UIImage? {
        CargoNeutralizer.isOn ? Self.blob : memory.object(forKey: url as NSURL)
    }

    /// The neutral poster of the title neutralizer (cargo#240): a soft blob on flat grey.
    private static let blob: UIImage = {
        let size = CGSize(width: 200, height: 300)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: 0.18, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.30, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 40, y: 90, width: 120, height: 120))
        }
    }()

    /// Nil when the server or the file fails. A failure is not kept, so the next look tries again.
    func image(for url: URL) async -> UIImage? {
        if CargoNeutralizer.isOn { return Self.blob }
        if let image = cached(url) { return image }
        let image = await loads.value(for: url)
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
            memory.setObject(image, forKey: url as NSURL, cost: cost)
        }
        return image
    }

    func image(for urlString: String?) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return await image(for: url)
    }

    /// One download and one decode per URL, however many views ask at once.
    private actor Loads {
        private var running: [URL: Task<UIImage?, Never>] = [:]

        func value(for url: URL) async -> UIImage? {
            if let task = running[url] { return await task.value }
            let task = Task.detached(priority: .userInitiated) { await Self.load(url) }
            running[url] = task
            let image = await task.value
            running[url] = nil
            return image
        }

        private static func load(_ url: URL) async -> UIImage? {
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? url.isFileURL,
                  let image = UIImage(data: data) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }
    }
}

/// `AsyncImage` without the blank frame and the repeat decode on each scroll (#232).
struct CargoArtworkImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (AsyncImagePhase) -> Content

    @State private var loaded: (url: URL, image: UIImage?)?

    var body: some View {
        content(phase)
            .task(id: url) {
                guard let url else { return }
                let image = await CargoArtworkStore.shared.image(for: url)
                if !Task.isCancelled { loaded = (url, image) }
            }
    }

    private var phase: AsyncImagePhase {
        guard let url else { return .empty }
        if let image = CargoArtworkStore.shared.cached(url) { return .success(Image(uiImage: image)) }
        guard let loaded, loaded.url == url else { return .empty }
        if let image = loaded.image { return .success(Image(uiImage: image)) }
        return .failure(URLError(.badServerResponse))
    }
}
#endif
