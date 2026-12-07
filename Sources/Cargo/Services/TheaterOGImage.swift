import AppKit
import Foundation

/// Renders a crisp 1200x630 dark-mode Open Graph preview card (`og.png`)
/// with the movie or series poster, title, year/rating, and short overview
/// so shared Theater links look great in iMessage, WhatsApp, Slack, and Signal.
enum TheaterOGImage {
    struct CardInput: Sendable {
        let title: String
        let eyebrow: String
        let metaLine: String
        let overview: String?
        let posterData: Data?
    }

    static let width = 1200
    static let height = 630

    /// Loads the poster image bytes (using Cargo's disk cache when possible) and renders a PNG.
    static func renderPNG(
        title: String,
        eyebrow: String,
        metaLine: String,
        overview: String?,
        posterURLString: String?,
        posterData localPosterData: Data? = nil
    ) async -> Data? {
        let posterData: Data?
        if let localPosterData {
            posterData = localPosterData
        } else {
            posterData = await fetchPosterData(urlString: posterURLString)
        }
        let input = CardInput(
            title: title,
            eyebrow: eyebrow,
            metaLine: metaLine,
            overview: overview,
            posterData: posterData
        )
        return await Task.detached(priority: .userInitiated) {
            renderCardPNG(input)
        }.value
    }

    private static func fetchPosterData(urlString: String?) async -> Data? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let cacheDir = caches.appendingPathComponent("Cargo/theater-posters", isDirectory: true)
        let cachedFile = cacheDir.appendingPathComponent(PosterCache.fileName(for: url))
        if let existing = try? Data(contentsOf: cachedFile), !existing.isEmpty {
            return existing
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? data.write(to: cachedFile, options: .atomic)
        return data
    }

    nonisolated static func renderCardPNG(_ input: CardInput) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: width, height: height)

        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = graphics.cgContext
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)

        // 1. Deep obsidian cinema base.
        NSColor(srgbRed: 0.031, green: 0.035, blue: 0.047, alpha: 1).setFill()
        fullRect.fill()

        // 2. Subtle blurred poster ambiance across the background if poster is present.
        let posterImage = input.posterData.flatMap(NSImage.init(data:))
        if let posterImage {
            cg.saveGState()
            let drawRect = CGRect(x: -60, y: -120, width: width + 120, height: height + 240)
            posterImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.16)
            cg.restoreGState()
        }

        // 3. Dark directional gradient scrim for crisp typography.
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                NSColor(srgbRed: 0.031, green: 0.035, blue: 0.047, alpha: 0.72).cgColor,
                NSColor(srgbRed: 0.031, green: 0.035, blue: 0.047, alpha: 0.96).cgColor
            ] as CFArray,
            locations: [0.0, 0.75]
        ) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }

        // Subtle warm amber top-right ambient glow.
        if let glow = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                NSColor(srgbRed: 0.96, green: 0.725, blue: 0.258, alpha: 0.12).cgColor,
                NSColor(srgbRed: 0.96, green: 0.725, blue: 0.258, alpha: 0.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            cg.drawRadialGradient(
                glow,
                startCenter: CGPoint(x: 980, y: 520),
                startRadius: 0,
                endCenter: CGPoint(x: 980, y: 520),
                endRadius: 360,
                options: []
            )
        }

        // 4. Poster card on the left (316 x 474, centered vertically).
        let posterRect = CGRect(x: 72, y: 78, width: 316, height: 474)
        let posterPath = NSBezierPath(roundedRect: posterRect, xRadius: 16, yRadius: 16)

        cg.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.shadowBlurRadius = 28
        shadow.set()
        NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 1).setFill()
        posterPath.fill()
        cg.restoreGState()

        cg.saveGState()
        posterPath.addClip()
        if let posterImage {
            drawAspectFill(posterImage, in: posterRect)
        } else {
            NSColor(srgbRed: 0.11, green: 0.12, blue: 0.16, alpha: 1).setFill()
            posterRect.fill()
            if let symbol = NSImage(systemSymbolName: "film", accessibilityDescription: nil) {
                let tinted = symbol.withSymbolConfiguration(.init(pointSize: 72, weight: .light)) ?? symbol
                let iconRect = CGRect(
                    x: posterRect.midX - 48,
                    y: posterRect.midY - 48,
                    width: 96,
                    height: 96
                )
                tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.35)
            }
        }
        cg.restoreGState()

        NSColor.white.withAlphaComponent(0.14).setStroke()
        posterPath.lineWidth = 1.5
        posterPath.stroke()

        // 5. Right-column typography (AppKit coordinate origin is bottom-left).
        let textX: CGFloat = 440
        let textWidth: CGFloat = 688

        // Eyebrow
        let eyebrowAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .bold),
            .foregroundColor: NSColor(srgbRed: 0.961, green: 0.725, blue: 0.259, alpha: 1),
            .kern: 2.2
        ]
        let eyebrowStr = NSAttributedString(string: input.eyebrow.uppercased(), attributes: eyebrowAttrs)
        eyebrowStr.draw(in: CGRect(x: textX, y: 498, width: textWidth, height: 28))

        // Title (up to 2 lines)
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byWordWrapping
        titleParagraph.lineHeightMultiple = 1.08
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 48, weight: .bold),
            .foregroundColor: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1),
            .paragraphStyle: titleParagraph
        ]
        let titleStr = NSAttributedString(string: input.title, attributes: titleAttrs)
        let titleBounds = titleStr.boundingRect(
            with: CGSize(width: textWidth, height: 124),
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
        )
        let titleHeight = min(ceil(titleBounds.height), 124)
        let titleY = 482 - titleHeight
        titleStr.draw(
            with: CGRect(x: textX, y: titleY, width: textWidth, height: titleHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
        )

        // Metadata line (year · rating · resolution · duration)
        var cursorY = titleY - 16
        if !input.metaLine.isEmpty {
            let metaAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 23, weight: .medium),
                .foregroundColor: NSColor(srgbRed: 0.64, green: 0.66, blue: 0.72, alpha: 1)
            ]
            let metaHeight: CGFloat = 32
            cursorY -= metaHeight
            NSAttributedString(string: input.metaLine, attributes: metaAttrs)
                .draw(in: CGRect(x: textX, y: cursorY, width: textWidth, height: metaHeight))
            cursorY -= 20
        }

        // Short overview snippet (up to 4 wrapped lines)
        if let overview = input.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            let overviewParagraph = NSMutableParagraphStyle()
            overviewParagraph.lineBreakMode = .byWordWrapping
            overviewParagraph.lineSpacing = 5
            let overviewAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 21, weight: .regular),
                .foregroundColor: NSColor(srgbRed: 0.78, green: 0.80, blue: 0.85, alpha: 1),
                .paragraphStyle: overviewParagraph
            ]
            let boxHeight = min(max(0, cursorY - 132), 144)
            if boxHeight >= 30 {
                let overviewStr = NSAttributedString(string: overview, attributes: overviewAttrs)
                let rect = CGRect(x: textX, y: cursorY - boxHeight, width: textWidth, height: boxHeight)
                overviewStr.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
            }
        }

        // Bottom subtle footer badge
        let footerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.50, green: 0.52, blue: 0.58, alpha: 1)
        ]
        NSAttributedString(string: "Stream with subtitles · Cargo Theater", attributes: footerAttrs)
            .draw(in: CGRect(x: textX, y: 78, width: textWidth, height: 26))

        return rep.representation(using: .png, properties: [:])
    }

    private nonisolated static func drawAspectFill(_ image: NSImage, in target: CGRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = max(target.width / size.width, target.height / size.height)
        let drawW = size.width * scale
        let drawH = size.height * scale
        let drawRect = CGRect(
            x: target.midX - drawW / 2,
            y: target.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
}
