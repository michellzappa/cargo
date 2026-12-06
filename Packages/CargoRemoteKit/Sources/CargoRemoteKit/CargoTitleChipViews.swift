import SwiftUI

/// The size of the title page chips: Mac and iPhone, or Apple TV.
public enum CargoChipStyle: Sendable {
    case standard, tv

    var font: Font { self == .tv ? .callout : .caption }
    var spacing: CGFloat { self == .tv ? 20 : 8 }
    var logoSide: CGFloat { self == .tv ? 56 : 28 }
}

/// One rating chip per source, from `CargoTitleRatings`. Mac (in an `NSHostingView`),
/// iPhone and Apple TV draw the same chips.
public struct CargoRatingChipsView: View {
    let ratings: [CargoRating]
    let style: CargoChipStyle

    public init(ratings: [CargoRating], style: CargoChipStyle = .standard) {
        self.ratings = ratings
        self.style = style
    }

    public var body: some View {
        CargoFlowLayout(spacing: style.spacing) {
            ForEach(ratings) { rating in
                CargoRatingChip(rating: rating, style: style)
            }
        }
    }
}

private struct CargoRatingChip: View {
    let rating: CargoRating
    let style: CargoChipStyle

    private var tint: Color {
        switch rating.band {
        case .good: .green
        case .mixed: .orange
        case .poor: .red
        }
    }

    var body: some View {
        let tv = style == .tv
        HStack(spacing: tv ? 10 : 5) {
            Text(rating.source.mark)
                .font(style.font.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, tv ? 8 : 4)
                .padding(.vertical, tv ? 2 : 1)
                .overlay(RoundedRectangle(cornerRadius: tv ? 6 : 3).strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
            Image(systemName: rating.band.symbol)
                .foregroundStyle(tint)
            Text(rating.value)
                .font(style.font.weight(.bold).monospacedDigit())
            if rating.isLowConfidence, let votes = rating.votesText {
                Text(votes)
                    .foregroundStyle(.secondary)
            }
        }
        .font(style.font)
        .padding(.horizontal, tv ? 16 : 8)
        .padding(.vertical, tv ? 8 : 4)
        .background(Color.secondary.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
        .opacity(rating.isLowConfidence ? 0.6 : 1)
        .help(rating.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rating.accessibilityLabel)
    }
}

/// The streaming services of a title, from `CargoTitleAvailability.chips()`. A chip opens TMDB's
/// watch page where `opensLinks` is true. Apple TV has no browser, so its chips are info only.
public struct CargoProviderChipsView: View {
    let chips: CargoProviderChips
    let style: CargoChipStyle
    let opensLinks: Bool

    public init(chips: CargoProviderChips, style: CargoChipStyle = .standard, opensLinks: Bool = true) {
        self.chips = chips
        self.style = style
        self.opensLinks = opensLinks
    }

    public var body: some View {
        if let empty = chips.emptyText {
            Label(empty, systemImage: "tv")
                .font(style.font)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: style.spacing) {
                ForEach(chips.shown) { chip in
                    link(for: chip)
                }
                if let overflow = chips.overflowText {
                    Text(overflow)
                        .font(style.font.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .help(chips.overflowLabel ?? "")
                        .accessibilityLabel(chips.overflowLabel ?? "")
                }
            }
        }
    }

    @ViewBuilder
    private func link(for chip: CargoProviderChip) -> some View {
        let label = CargoProviderChipLabel(chip: chip, style: style)
            .help(chip.helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chip.accessibilityLabel(opensLink: opensLinks))
        if opensLinks, let url = chip.link {
            Link(destination: url) { label }
                .buttonStyle(.plain)
                #if os(iOS)
                .contextMenu { Text(chip.helpText) }
                #endif
        } else {
            label
                #if os(iOS)
                .contextMenu { Text(chip.helpText) }
                #endif
        }
    }
}

private struct CargoProviderChipLabel: View {
    let chip: CargoProviderChip
    let style: CargoChipStyle

    var body: some View {
        let side = style.logoSide
        let shape = RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
        ZStack {
            shape.fill(Color.secondary.opacity(0.15))
            Text(String(chip.name.prefix(1)))
                .font(style.font.weight(.bold))
                .foregroundStyle(.secondary)
            if let url = chip.logoURL {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if chip.isMine {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: side * 0.4, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .background(Circle().fill(.background).padding(1))
                    .offset(x: side * 0.15, y: side * 0.15)
            }
        }
        .padding(.trailing, chip.isMine ? side * 0.15 : 0)
        .padding(.bottom, chip.isMine ? side * 0.15 : 0)
    }
}
