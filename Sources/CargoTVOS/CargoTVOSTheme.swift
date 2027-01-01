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
    static let itemSpacing: CGFloat = 32
    /// The space at each side of the text of a tab. See `cargoTabButtonStyle(isSelected:)`.
    static let tabPadding: CGFloat = 24
    /// Between the rows of a grid. Tighter than the HIG asks, because the screen is large and
    /// the person wants more titles on it.
    static let rowSpacing: CGFloat = 56
    /// Between the titled rows of a screen.
    static let shelfSpacing: CGFloat = 40
    /// Posters are 2:3. Stills and Continue Watching cards are 16:9.
    static let posterAspect: CGFloat = 2.0 / 3.0
    static let landscapeAspect: CGFloat = 16.0 / 9.0

    /// The kinds of item that a row or grid sizes by column count.
    enum ColumnKind { case poster, card, still, tile }

    /// How many items fit across the screen. The count drops as the text
    /// size grows, so larger text gets larger items.
    static func columns(_ kind: ColumnKind, for size: DynamicTypeSize) -> Int {
        let level = size.isAccessibilitySize ? 2 : size >= .xLarge ? 1 : 0
        switch kind {
        case .poster: return [9, 7, 5][level]
        case .card: return [5, 4, 3][level]
        case .still: return [5, 4, 3][level]
        // A tile with a name inside it, such as a streaming service or a genre.
        case .tile: return [7, 6, 4][level]
        }
    }

    /// TMDB serves one image at many widths. The resident sends small
    /// posters; a TV needs larger ones.
    static func imageURL(_ value: String?, width: String) -> URL? {
        guard let value else { return nil }
        if let marker = value.range(of: "image.tmdb.org/t/p/"),
           let slash = value[marker.upperBound...].firstIndex(of: "/") {
            let rewritten = value[..<marker.upperBound] + width + value[slash...]
            return URL(string: String(rewritten))
        }
        return URL(string: value)
    }
}

/// The tvOS type scale. Nothing a person must read to act is smaller than
/// `metadata`.
extension Font {
    static let cargoHero = Font.largeTitle.weight(.bold)
    static let cargoSection = Font.headline
    static let cargoCardTitle = Font.body.weight(.semibold)
    static let cargoMetadata = Font.callout
    static let cargoBody = Font.body
    /// The two lines under or inside a tile. Smaller than the rest, to match the small tiles.
    static let cargoTileTitle = Font.caption.weight(.semibold)
    static let cargoTileMeta = Font.caption2
}

/// Sizes an item to its share of the container width, with the column count
/// of the current text size.
private struct CargoTVOSColumnWidth: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let kind: CargoTVOSTheme.ColumnKind
    var scale: CGFloat = 1

    func body(content: Content) -> some View {
        let count = CargoTVOSTheme.columns(kind, for: typeSize)
        // The same column width as `containerRelativeFrame(count:)`, times `scale` for a widened tile.
        content.containerRelativeFrame(.horizontal) { length, _ in
            let gaps = CGFloat(count - 1) * CargoTVOSTheme.itemSpacing
            return (length - gaps) / CGFloat(count) * scale
        }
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
    func cargoColumnWidth(_ kind: CargoTVOSTheme.ColumnKind, scale: CGFloat = 1) -> some View {
        modifier(CargoTVOSColumnWidth(kind: kind, scale: scale))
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

    /// The gold capsule for the one main action on a screen, using the unified gold focus outline and halo.
    func cargoPrimaryButtonStyle() -> some View {
        buttonStyle(CargoTVOSCapsuleButtonStyle(isPrimary: true))
    }

    /// The capsule for every other action, using the unified gold focus outline and halo.
    func cargoSecondaryButtonStyle() -> some View {
        buttonStyle(CargoTVOSCapsuleButtonStyle(isPrimary: false))
    }

    /// A tab that changes what the row below it shows. Plain text with a gold line under the
    /// selected one, so it does not look like an action.
    func cargoTabButtonStyle(isSelected: Bool) -> some View {
        buttonStyle(CargoTVOSTabButtonStyle(isSelected: isSelected))
    }

    /// The background behind a whole screen: the moving one, or near-black.
    func cargoScreenBackground() -> some View {
        background { CargoTVOSBackground().ignoresSafeArea() }
    }
}

/// A poster, backdrop or still. Callers set the frame. The artwork is flat
/// content: no glass, no platter.
struct CargoTVOSArtwork: View {
    @Environment(\.isFocused) private var isFocused
    let url: URL?
    var symbol: String = "film"

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .overlay {
                if let url {
                    CargoArtworkImage(url: url) { phase in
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
            .onChange(of: isFocused, initial: true) { _, focused in
                if focused { CargoTVOSAmbient.shared.focus(url) }
            }
    }

    private var placeholder: some View {
        Image(systemName: symbol)
            .font(.title.weight(.light))
            .foregroundStyle(.secondary)
    }
}

/// What marks the focused tile. A setting of this Apple TV.
enum CargoTVOSFocusStyle: String, CaseIterable {
    case outline, glow, both

    static let storageKey = "focusStyle"

    var title: String {
        switch self {
        case .outline: "Outline"
        case .glow: "Glow"
        case .both: "Both"
        }
    }
}

private struct CargoTVOSFocusGlow<Artwork: InsettableShape>: ViewModifier {
    let artwork: Artwork
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CargoTVOSFocusStyle.storageKey) private var style = CargoTVOSFocusStyle.both

    func body(content: Content) -> some View {
        let lineWidth: CGFloat = contrast == .increased ? 9 : 6
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.2)
        content
            .overlay {
                artwork
                    .strokeBorder(CargoTVOSTheme.accent, lineWidth: lineWidth)
                    .opacity(isFocused && style != .glow ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(animation, value: isFocused)
    }
}

/// The light around a focused outline. It goes outside the highlight effect, which clips to the artwork.
private struct CargoTVOSFocusHalo: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CargoTVOSFocusStyle.storageKey) private var style = CargoTVOSFocusStyle.both

    func body(content: Content) -> some View {
        let glows = isFocused && style != .outline
        content
            .shadow(color: CargoTVOSTheme.accent.opacity(glows ? 0.9 : 0), radius: glows ? 36 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isFocused)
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

private struct CargoTVOSCapsuleSurface: ViewModifier {
    let isPrimary: Bool
    let isPressed: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CargoTVOSFocusStyle.storageKey) private var style = CargoTVOSFocusStyle.both
    /// Taller than any one-line label or symbol in `.callout`, so a short symbol such as the
    /// ellipsis does not make a lower capsule than its neighbors. A two-line label still grows.
    @ScaledMetric(relativeTo: .callout) private var contentHeight: CGFloat = 42

    func body(content: Content) -> some View {
        let lineWidth: CGFloat = contrast == .increased ? 7 : 5
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.18)
        let showsOutline = isFocused && style != .glow
        let fill: Color = isPrimary
            ? CargoTVOSTheme.accent
            : Color.white.opacity(isFocused ? 0.20 : 0.12)
        let foreground: Color = isPrimary ? .black : .primary

        content
            .font(.callout.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(minHeight: contentHeight)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .background(fill, in: Capsule())
            .overlay {
                if isPrimary && showsOutline {
                    Capsule()
                        .strokeBorder(Color.black.opacity(0.65), lineWidth: 2)
                        .padding(lineWidth)
                        .allowsHitTesting(false)
                }
                Capsule()
                    .strokeBorder(
                        showsOutline ? CargoTVOSTheme.accent : Color.white.opacity(isPrimary ? 0 : 0.16),
                        lineWidth: showsOutline ? lineWidth : 1
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(.hoverEffect, Capsule())
            .modifier(CargoTVOSFocusHalo())
            .scaleEffect(isPressed ? 0.97 : (isFocused && !reduceMotion ? 1.04 : 1))
            .opacity(isEnabled ? 1 : 0.45)
            .animation(animation, value: isFocused)
            .animation(animation, value: isPressed)
    }
}

private struct CargoTVOSCapsuleButtonStyle: ButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(CargoTVOSCapsuleSurface(isPrimary: isPrimary, isPressed: configuration.isPressed))
    }
}

private struct CargoTVOSTabSurface: ViewModifier {
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content
            .font(.cargoSection)
            .foregroundStyle(isSelected || isFocused ? .primary : .secondary)
            .padding(.horizontal, CargoTVOSTheme.tabPadding)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(CargoTVOSTheme.accent)
                    .frame(height: 4)
                    .padding(.horizontal, CargoTVOSTheme.tabPadding)
                    .opacity(isSelected && !isFocused ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .background(.white.opacity(isFocused ? 0.20 : 0), in: Capsule())
            .contentShape(.hoverEffect, Capsule())
            .cargoFocusGlow(Capsule())
    }
}

private struct CargoTVOSTabButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(CargoTVOSTabSurface(isSelected: isSelected))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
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
        modifier(CargoTVOSFocusGlow(artwork: artwork)).modifier(CargoTVOSFocusHalo())
    }

    func cargoFocusedArtwork() -> some View {
        modifier(CargoTVOSFocusGlow(artwork: CargoTVOSTheme.artworkShape))
            .hoverEffect(.highlight)
            .modifier(CargoTVOSFocusHalo())
    }

    /// Circular artwork (cast portraits) with the same unified gold outline and halo as posters.
    func cargoFocusedCircle() -> some View {
        modifier(CargoTVOSFocusGlow(artwork: Circle()))
            .hoverEffect(.highlight)
            .modifier(CargoTVOSFocusHalo())
    }

    /// A focusable text tile for title subpages (Trivia, Connections, Production Companies)
    /// using the shared accent yellow outline and glow without a gray platter (cargo#542).
    func cargoFocusTileButtonStyle() -> some View {
        buttonStyle(CargoTVOSFocusTileButtonStyle())
    }
}

extension View {
    /// Shows a spinner over the label of a button while its action starts. The label stays in the
    /// layout, so the button keeps its size.
    func cargoBusyLabel(_ busy: Bool) -> some View {
        opacity(busy ? 0 : 1)
            .overlay {
                if busy { ProgressView() }
            }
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
}

extension CargoRemoteLibraryItem {
    /// A downloaded video has a thumbnail, not a poster.
    var posterImageURL: URL? { kind == .video ? videoThumbnailURL : CargoTVOSTheme.imageURL(metadata?.posterURL, width: "w500") }
    var fallbackSymbol: String { kind == .video ? "play.rectangle" : kind == .movie ? "film" : "tv" }
}

/// The round mark icon on a watched episode still. Posters carry no icons.
struct CargoTVOSMarkIcons: View {
    let marks: [CargoTitleMark]
    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 36

    var body: some View {
        VStack(spacing: 6) {
            ForEach(marks) { mark in
                Image(systemName: mark.symbolName)
                    .font(.system(size: side * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: side, height: side)
                    .background(.black.opacity(0.72), in: Circle())
                    .accessibilityLabel(mark.label)
            }
        }
        .padding(8)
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
