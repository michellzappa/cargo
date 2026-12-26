#if canImport(UIKit)
import ImageIO
import SwiftUI
import UIKit
import CargoRemoteKit

/// Decoded artwork, kept in memory for the iPhone and the Apple TV (#232). A poster that
/// scrolls back shows at once, and no image decode runs on the main thread. The URL cache of
/// the app keeps the files on disk.
final class CargoArtworkStore: Sendable {
    static let shared = CargoArtworkStore()

    /// Rewrites a TMDB image URL to a smaller width (such as "w185" or "w342") so list rows
    /// and poster grids never download or decode full-resolution artwork unnecessarily.
    static func tmdbURL(_ raw: String?, width: String) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.contains("image.tmdb.org/t/p/"),
           let range = raw.range(of: #"/t/p/[^/]+/"#, options: .regularExpression) {
            var resized = raw
            resized.replaceSubrange(range, with: "/t/p/\(width)/")
            if let url = URL(string: resized) { return url }
        }
        return URL(string: raw)
    }

    /// `NSCache` is safe to use from every thread.
    private nonisolated(unsafe) let memory = NSCache<NSString, UIImage>()
    private let loads = Loads()

    private init() {
        // Decoded pixels: a w342 poster is ~0.7 MB. The system also empties this under pressure.
        memory.totalCostLimit = 160 << 20
    }

    private static func cacheKey(_ url: URL, maxPixelSize: Int?) -> String {
        maxPixelSize.map { "\(url.absoluteString)#\($0)" } ?? url.absoluteString
    }

    func cached(_ url: URL, maxPixelSize: Int? = nil) -> UIImage? {
        CargoNeutralizer.isOn ? Self.blob : memory.object(forKey: Self.cacheKey(url, maxPixelSize: maxPixelSize) as NSString)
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
    func image(for url: URL, maxPixelSize: Int? = nil) async -> UIImage? {
        if CargoNeutralizer.isOn { return Self.blob }
        if let image = cached(url, maxPixelSize: maxPixelSize) { return image }
        let key = Self.cacheKey(url, maxPixelSize: maxPixelSize)
        let image = await loads.value(for: url, key: key, maxPixelSize: maxPixelSize)
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
            memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    func image(for urlString: String?, maxPixelSize: Int? = nil) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return await image(for: url, maxPixelSize: maxPixelSize)
    }

    /// One download and one decode per URL/size, however many views ask at once.
    private actor Loads {
        private var running: [String: Task<UIImage?, Never>] = [:]

        func value(for url: URL, key: String, maxPixelSize: Int?) async -> UIImage? {
            if let task = running[key] { return await task.value }
            let task = Task.detached(priority: .userInitiated) { await Self.load(url, maxPixelSize: maxPixelSize) }
            running[key] = task
            let image = await task.value
            running[key] = nil
            return image
        }

        private static func load(_ url: URL, maxPixelSize: Int?) async -> UIImage? {
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? url.isFileURL else {
                return nil
            }
            if let maxPixelSize, maxPixelSize > 0, let downsampled = downsample(data: data, maxPixelSize: maxPixelSize) {
                return downsampled
            }
            guard let image = UIImage(data: data) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }

        private static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
    }
}

/// `AsyncImage` without the blank frame and the repeat decode on each scroll (#232).
struct CargoArtworkImage<Content: View>: View {
    let url: URL?
    var maxPixelSize: Int? = nil
    @ViewBuilder let content: (AsyncImagePhase) -> Content

    @State private var loaded: (url: URL, image: UIImage?)?

    var body: some View {
        content(phase)
            .task(id: url) {
                guard let url else { return }
                let image = await CargoArtworkStore.shared.image(for: url, maxPixelSize: maxPixelSize)
                if !Task.isCancelled { loaded = (url, image) }
            }
    }

    private var phase: AsyncImagePhase {
        guard let url else { return .empty }
        if let image = CargoArtworkStore.shared.cached(url, maxPixelSize: maxPixelSize) {
            return .success(Image(uiImage: image))
        }
        guard let loaded, loaded.url == url else { return .empty }
        if let image = loaded.image { return .success(Image(uiImage: image)) }
        return .failure(URLError(.badServerResponse))
    }
}
#endif
