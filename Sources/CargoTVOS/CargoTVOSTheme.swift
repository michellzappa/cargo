import CargoRemoteKit
import SwiftUI
import UIKit

extension CargoStatusTone {
    /// The one tone to colour map of Apple TV. Words and tones come from the status registry in CargoRemoteKit.
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .warning: .orange
        case .info, .success, .failure, .highlight: CargoTVOSTheme.accent
        }
    }
}

/// The one place for the Apple TV look: background, accent, sizes, type and
/// button shapes. Views use these tokens and never their own values.
enum CargoTVOSTheme {
    /// Every screen sits on this near-black background. The launch screen uses
    /// the same color asset, so a launch shows no black frame before Home.
    static let background = Color("CargoTVBackground")
    /// The Cargo gold from `Theme.xcassets`, shared with Mac and iPhone.
    static let accent = Color("CargoAccent")

    /// Posters and stills use one corner radius. Buttons are capsules.
    static let artworkRadius: CGFloat = 16
    static var artworkShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: artworkRadius, style: .continuous)
    }

    /// The fixed poster size of a title page header. Shelves and grids size
    /// their items by column count instead (`cargoColumnWidth`).
    static let posterWidth: CGFloat = 260
    static let posterHeight: CGFloat = 390
    static let itemSpacing: CGFloat = 40
    /// The HIG asks for at least 100 pt between rows of titled items.
    static let rowSpacing: CGFloat = 100
    /// Posters are 2:3. Stills and Continue Watching cards are 16:9.
    static let posterAspect: CGFloat = 2.0 / 3.0
    static let landscapeAspect: CGFloat = 16.0 / 9.0

    /// The kinds of item that a row or grid sizes by column count.
    enum ColumnKind { case poster, card, still }

    /// How many items fit across the screen. The count drops as the text
    /// size grows, so larger text gets larger items.
    static func columns(_ kind: ColumnKind, for size: DynamicTypeSize) -> Int {
        let level = size.isAccessibilitySize ? 2 : size >= .xLarge ? 1 : 0
        switch kind {
        case .poster: return [6, 5, 4][level]
        case .card: return [3, 2, 2][level]
        case .still: return [4, 3, 3][level]
        }
    }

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

/// Sizes an item to its share of the container width, with the column count
/// of the current text size.
private struct CargoTVOSColumnWidth: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let kind: CargoTVOSTheme.ColumnKind

    func body(content: Content) -> some View {
        content.containerRelativeFrame(
            .horizontal,
            count: CargoTVOSTheme.columns(kind, for: typeSize),
            spacing: CargoTVOSTheme.itemSpacing
        )
    }
}

/// Lets a title use two lines at accessibility text sizes.
private struct CargoTVOSTitleLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }
}

/// A solid dark fill for panels that use glass, when Reduce Transparency is on.
private struct CargoTVOSPanel<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(white: 0.12), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.3), lineWidth: 1))
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    /// Sizes the item as one of N columns across its container.
    func cargoColumnWidth(_ kind: CargoTVOSTheme.ColumnKind) -> some View {
        modifier(CargoTVOSColumnWidth(kind: kind))
    }

    /// One title line, two at accessibility text sizes.
    func cargoTitleLines() -> some View {
        modifier(CargoTVOSTitleLines())
    }

    /// A glass banner or panel. A solid fill replaces the glass when the
    /// person turns on Reduce Transparency.
    func cargoPanel<S: InsettableShape>(in shape: S) -> some View {
        modifier(CargoTVOSPanel(shape: shape))
    }

    /// The gold capsule for the one main action on a screen.
    func cargoPrimaryButtonStyle() -> some View {
        buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(CargoTVOSTheme.accent)
    }

    /// The capsule for every other action. Uses a neutral tint so only the primary
    /// button takes the app accent yellow.
    func cargoSecondaryButtonStyle() -> some View {
        buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .tint(.primary)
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
            .font(.title.weight(.light))
            .foregroundStyle(.secondary)
    }
}

private struct CargoTVOSFocusGlow<Artwork: InsettableShape>: ViewModifier {
    let artwork: Artwork
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let lineWidth: CGFloat = contrast == .increased ? 6 : 4
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.2)
        content
            .overlay {
                artwork
                    .strokeBorder(CargoTVOSTheme.accent, lineWidth: lineWidth)
                    .opacity(isFocused ? 1 : 0)
                    .animation(animation, value: isFocused)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .background {
                artwork
                    .fill(CargoTVOSTheme.accent)
                    .blur(radius: contrast == .increased ? 14 : 22)
                    .opacity(isFocused ? (contrast == .increased ? 0.95 : 0.7) : 0)
                    .animation(animation, value: isFocused)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct CargoTVOSFocusTileSurface: ViewModifier {
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content
            .background(Color.white.opacity(0.06), in: CargoTVOSTheme.artworkShape)
            .overlay {
                CargoTVOSTheme.artworkShape
                    .strokeBorder(.white.opacity(isFocused ? 0 : 0.12), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(.hoverEffect, CargoTVOSTheme.artworkShape)
            .cargoFocusedArtwork()
    }
}

private struct CargoTVOSFocusTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(CargoTVOSFocusTileSurface())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

extension View {
    func cargoFocusGlow<Artwork: InsettableShape>(_ artwork: Artwork) -> some View {
        modifier(CargoTVOSFocusGlow(artwork: artwork))
    }

    func cargoFocusedArtwork() -> some View {
        cargoFocusGlow(CargoTVOSTheme.artworkShape).hoverEffect(.highlight)
    }

    /// A focusable text tile for title subpages (Trivia, Connections, Production Companies)
    /// using the shared accent yellow outline and glow without a gray platter (cargo#542).
    func cargoFocusTileButtonStyle() -> some View {
        buttonStyle(CargoTVOSFocusTileButtonStyle())
    }
}

struct CargoTVOSLoadingState: View {
    let title: String
    var minHeight: CGFloat = 300
    /// True on a pushed page that has nothing else to focus while it loads. See `cargoHoldsFocus()`.
    var holdsFocus = false

    var body: some View {
        let state = VStack(spacing: 16) {
            ProgressView().accessibilityHidden(true)
            Text(title)
                .font(.cargoMetadata)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        if holdsFocus {
            state.cargoHoldsFocus()
        } else {
            state
        }
    }
}

// MARK: Back (the Menu button of the remote)

extension View {
    /// Lets a state with no button take the focus, for example a pushed page while it loads.
    /// The remote sends Back to the focused item. With no focused item on the page, Back can
    /// leave Cargo in place of closing the page.
    func cargoHoldsFocus() -> some View {
        focusable()
    }

    /// Back at the root of a sidebar tab other than Home goes to Home. Back at the root of Home
    /// is left to the system, so it still leaves Cargo. `atRoot` is false while the tab has a
    /// pushed page: the navigation stack closes that page.
    func cargoBackToHome(atRoot: Bool) -> some View {
        modifier(CargoTVOSBackToHome(atRoot: atRoot))
    }
}

private struct CargoTVOSBackToHomeKey: EnvironmentKey {
    nonisolated(unsafe) static var defaultValue: (() -> Void)?
}

extension EnvironmentValues {
    /// Set by the sidebar while a tab other than Home is selected. Nil on Home.
    var cargoBackToHome: (() -> Void)? {
        get { self[CargoTVOSBackToHomeKey.self] }
        set { self[CargoTVOSBackToHomeKey.self] = newValue }
    }
}

private struct CargoTVOSBackToHome: ViewModifier {
    @Environment(\.cargoBackToHome) private var backToHome
    let atRoot: Bool

    func body(content: Content) -> some View {
        content.onExitCommand(perform: atRoot ? backToHome : nil)
    }
}

extension CargoRemoteLibraryItem {
    /// A downloaded video has a thumbnail, not a poster.
    var posterImageURL: URL? { kind == .video ? videoThumbnailURL : CargoTVOSTheme.imageURL(metadata?.posterURL, width: "w500") }
    var fallbackSymbol: String { kind == .video ? "play.rectangle" : kind == .movie ? "film" : "tv" }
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
    @ScaledMetric(relativeTo: .callout) private var side: CGFloat = 46

    var body: some View {
        VStack(spacing: 8) {
            ForEach(marks) { mark in
                Image(systemName: mark.symbolName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: side, height: side)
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

enum CargoTVOSFormat {
    /// "1:02:13" or "4:05".
    static func clock(_ value: Double) -> String {
        let seconds = max(Int(value), 0)
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }

    /// "23 min left", from a saved position.
    static func remaining(_ progress: CargoRemotePlaybackProgress) -> String? {
        guard let duration = progress.durationSeconds, duration > 0 else { return nil }
        let minutes = max(Int(((duration - progress.positionSeconds) / 60).rounded()), 1)
        return "\(CargoTitleFacts.runtime(minutes: minutes)) left"
    }

    static func fraction(_ progress: CargoRemotePlaybackProgress?) -> Double? {
        guard let progress, let duration = progress.durationSeconds, duration > 0 else { return nil }
        return progress.positionSeconds / duration
    }

}
