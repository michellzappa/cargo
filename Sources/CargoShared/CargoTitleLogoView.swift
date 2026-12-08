import CargoRemoteKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Loads a title's clear logo and measures it (cargo#499). The rule is `CargoTitleLogo` in CargoRemoteKit.
actor CargoTitleLogoLoader {
    static let shared = CargoTitleLogoLoader()

    struct Logo: @unchecked Sendable {
        let image: CGImage
        let luminance: Double
        let coverage: Double

        func isLegible(onDarkBackground: Bool) -> Bool {
            CargoTitleLogo.isLegible(luminance: luminance, coverage: coverage, onDarkBackground: onDarkBackground)
        }
    }

    private var cache: [URL: Logo] = [:]
    private var failed: Set<URL> = []

    /// The logo, or nil when it does not load or decode. A failure is not tried again in this process.
    func logo(at url: URL) async -> Logo? {
        if let logo = cache[url] { return logo }
        if failed.contains(url) { return nil }
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
                failed.insert(url)
                return nil
            }
            data = body
        } catch {
            // A cancelled load (the page closed) may succeed next time.
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled { failed.insert(url) }
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let measure = Self.measure(image) else {
            failed.insert(url)
            return nil
        }
        let logo = Logo(image: image, luminance: measure.luminance, coverage: measure.coverage)
        cache[url] = logo
        return logo
    }

    /// Mean luminance weighted by alpha, and the share of opaque pixels, from a 32 x 32 copy.
    static func measure(_ image: CGImage) -> (luminance: Double, coverage: Double)? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var weightedLuminance = 0.0, alphaSum = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            // Premultiplied: each channel already carries its alpha.
            let red = Double(pixels[index]) / 255, green = Double(pixels[index + 1]) / 255
            let blue = Double(pixels[index + 2]) / 255, alpha = Double(pixels[index + 3]) / 255
            weightedLuminance += 0.2126 * red + 0.7152 * green + 0.0722 * blue
            alphaSum += alpha
        }
        guard alphaSum > 0 else { return (0, 0) }
        return (weightedLuminance / alphaSum, alphaSum / Double(side * side))
    }
}

/// The heading of a title page: the clear logo when it reads on the page, else `fallback` (the title text).
/// VoiceOver reads the title either way.
public struct CargoTitleHeading<Fallback: View>: View {
    private let logoURL: URL?
    private let title: String
    private let maxWidth: CGFloat
    private let maxHeight: CGFloat
    private let onDarkBackground: Bool?
    private let fallback: Fallback

    @Environment(\.colorScheme) private var colorScheme
    @State private var logo: CargoTitleLogoLoader.Logo?

    /// `onDarkBackground` nil follows the color scheme. Apple TV pages pass true.
    public init(
        logoURL: String?,
        title: String,
        maxWidth: CGFloat,
        maxHeight: CGFloat,
        onDarkBackground: Bool? = nil,
        @ViewBuilder fallback: () -> Fallback
    ) {
        self.logoURL = logoURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        self.title = title
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.onDarkBackground = onDarkBackground
        self.fallback = fallback()
    }

    private var isDark: Bool { onDarkBackground ?? (colorScheme == .dark) }

    public var body: some View {
        Group {
            if let logo, logo.isLegible(onDarkBackground: isDark) {
                Image(logo.image, scale: 1, label: Text(title))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            } else {
                fallback
            }
        }
        .task(id: logoURL) {
            guard let logoURL else {
                logo = nil
                return
            }
            let loaded = await CargoTitleLogoLoader.shared.logo(at: logoURL)
            guard !Task.isCancelled else { return }
            logo = loaded
        }
    }
}
