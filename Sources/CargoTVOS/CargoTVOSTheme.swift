import CargoRemoteKit
import SwiftUI
import UIKit

/// The one place for the Apple TV look: background, accent, sizes, type and
/// button shapes. Views use these tokens and never their own values.
enum CargoTVOSTheme {
    /// Every screen sits on this near-black background.
    static let background = Color(red: 0.035, green: 0.035, blue: 0.043)
    /// The Cargo gold from `Theme.xcassets`, shared with Mac and iPhone.
    static let accent = Color("CargoAccent")

    /// Posters and stills use one corner radius. Buttons are capsules.
    static let artworkRadius: CGFloat = 16
    static var artworkShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: artworkRadius, style: .continuous)
    }

    // The HIG 6-column grid: 6 x 260 pt with 40 pt gaps fills the 1760 pt
    // between the 80 pt safe-area edges.
    static let posterWidth: CGFloat = 260
    static let posterHeight: CGFloat = 390
    static let itemSpacing: CGFloat = 40
    /// The HIG asks for at least 100 pt between rows of titled items.
    static let rowSpacing: CGFloat = 100
    /// Four episode stills per screen width.
    static let stillSize = CGSize(width: 410, height: 231)
    /// Three Continue Watching cards per screen width.
    static let landscapeSize = CGSize(width: 560, height: 315)

    /// TMDB serves one image at many widths. The resident sends small
    /// posters; a TV needs larger ones.
    static func imageURL(_ value: String?, width: String) -> URL? {
        guard let value, var components = URLComponents(string: value) else { return nil }
        if components.host == "image.tmdb.org" {
            var parts = components.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.count > 3, parts[1] == "t", parts[2] == "p" {
                parts[3] = width
                components.path = parts.joined(separator: "/")
            }
        }
        return components.url
    }
}

/// The tvOS type scale. Nothing a person must read to act is smaller than
/// `metadata`.
extension Font {
    static let cargoHero = Font.largeTitle.weight(.bold)
    static let cargoSection = Font.title3.weight(.semibold)
    static let cargoCardTitle = Font.body.weight(.semibold)
    static let cargoMetadata = Font.callout
    static let cargoBody = Font.body
}

extension View {
    /// The gold capsule for the one main action on a screen.
    func cargoPrimaryButtonStyle() -> some View {
        buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(CargoTVOSTheme.accent)
    }

    /// The capsule for every other action.
    func cargoSecondaryButtonStyle() -> some View {
        buttonStyle(.glass)
            .buttonBorderShape(.capsule)
    }

    /// The near-black background behind a whole screen.
    func cargoScreenBackground() -> some View {
        background(CargoTVOSTheme.background.ignoresSafeArea())
    }
}

/// A poster, backdrop or still. Callers set the frame. The artwork is flat
/// content: no glass, no platter.
struct CargoTVOSArtwork: View {
    let url: URL?
    var symbol: String = "film"

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .overlay {
                if let url {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        case .failure:
                            placeholder
                        default:
                            Color.clear
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(CargoTVOSTheme.artworkShape)
            .contentShape(.hoverEffect, CargoTVOSTheme.artworkShape)
    }

    private var placeholder: some View {
        Image(systemName: symbol)
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(.secondary)
    }
}

extension CargoRemoteLibraryItem {
    var posterImageURL: URL? { CargoTVOSTheme.imageURL(metadata?.posterURL, width: "w500") }
    var fallbackSymbol: String { kind == .movie ? "film" : "tv" }
}

/// Watched or On Watchlist, in the top right corner of a poster. The marks
/// come from `CargoTitleMark`, the registry Mac and iPhone use.
struct CargoTVOSTitleMarks: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    var body: some View {
        CargoTVOSMarkIcons(marks: model.snapshot?.titleMarks(for: item.personalTitle) ?? [])
    }
}

/// The round mark icons on a poster corner.
struct CargoTVOSMarkIcons: View {
    let marks: [CargoTitleMark]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(marks) { mark in
                Image(systemName: mark.symbolName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(.black.opacity(0.72), in: Circle())
                    .accessibilityLabel(mark.label)
            }
        }
        .padding(12)
    }
}

/// A gold bar on artwork. Hidden when Cargo does not know the duration.
struct CargoTVOSProgressBar: View {
    let fraction: Double?

    var body: some View {
        if let fraction {
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(CargoTVOSTheme.accent)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
    }
}

/// The Cargo play mark from `CargoBrand`: a gold disc with a dark triangle.
struct CargoTVOSBrandMark: View {
    var side: CGFloat = 120

    var body: some View {
        Image(uiImage: Self.image(side: side))
            .resizable()
            .frame(width: side, height: side)
            .accessibilityLabel("Cargo")
    }

    private static func image(side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { context in
            CargoBrand.drawPlayMark(
                in: context.cgContext,
                rect: CGRect(origin: .zero, size: size),
                color: CargoBrand.yellow,
                playColor: CGColor(srgbRed: 19 / 255, green: 19 / 255, blue: 24 / 255, alpha: 1)
            )
        }
    }
}

enum CargoTVOSFormat {
    /// "1:02:13" or "4:05".
    static func clock(_ value: Double) -> String {
        let seconds = max(Int(value), 0)
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }

    /// "1 hr 52 min" or "48 min".
    static func runtime(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// "23 min left", from a saved position.
    static func remaining(_ progress: CargoRemotePlaybackProgress) -> String? {
        guard let duration = progress.durationSeconds, duration > 0 else { return nil }
        let minutes = max(Int(((duration - progress.positionSeconds) / 60).rounded()), 1)
        return "\(runtime(minutes: minutes)) left"
    }

    static func fraction(_ progress: CargoRemotePlaybackProgress?) -> Double? {
        guard let progress, let duration = progress.durationSeconds, duration > 0 else { return nil }
        return progress.positionSeconds / duration
    }

    /// "S2 E4".
    static func episode(season: Int, episode: Int) -> String { "S\(season) E\(episode)" }
}
