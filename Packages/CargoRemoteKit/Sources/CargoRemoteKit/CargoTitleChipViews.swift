import SwiftUI

/// The size of the title page chips: Mac and iPhone, or Apple TV.
public enum CargoChipStyle: Sendable {
    case standard, tv

    var font: Font { self == .tv ? .callout : .caption }
    var spacing: CGFloat { self == .tv ? 20 : 8 }
    var logoSide: CGFloat { self == .tv ? 56 : 28 }
}

/// Borderless Infuse-style ratings and high-signal highlights strip for title heroes.
/// Primary ratings sit inline without heavy capsule borders; secondary signals (awards,
/// post-credits, severe advisory) appear as quiet highlights; full Bechdel & advisory
/// details belong in `CargoTitleSignalsDetailView` below the fold.
public struct CargoRatingChipsView: View {
    let ratings: [CargoRating]
    let histogram: CargoRatingHistogram?
    let assessments: [CargoTitleAssessment]
    let awards: [CargoTitleAward]
    let contentAdvisory: CargoContentAdvisory?
    let postCreditsScene: CargoPostCreditsScene?
    let includeDetailSignals: Bool
    let style: CargoChipStyle

    public init(
        ratings: [CargoRating],
        histogram: CargoRatingHistogram? = nil,
        assessments: [CargoTitleAssessment] = [],
        awards: [CargoTitleAward] = [],
        contentAdvisory: CargoContentAdvisory? = nil,
        postCreditsScene: CargoPostCreditsScene? = nil,
        includeDetailSignals: Bool = false,
        style: CargoChipStyle = .standard
    ) {
        self.ratings = ratings
        self.histogram = histogram
        self.assessments = assessments
        self.awards = awards
        self.contentAdvisory = contentAdvisory
        self.postCreditsScene = postCreditsScene
        self.includeDetailSignals = includeDetailSignals
        self.style = style
    }

    public var body: some View {
        let tv = style == .tv
        VStack(alignment: .leading, spacing: tv ? 12 : 6) {
            if !ratings.isEmpty || histogram != nil {
                CargoFlowLayout(spacing: tv ? 24 : 12) {
                    if let histogram, !ratings.contains(where: { $0.source == .imdb }) {
                        CargoRatingHistogramChip(histogram: histogram, style: style)
                    }
                    ForEach(ratings) { rating in
                        CargoRatingChip(
                            rating: rating,
                            histogram: rating.source == .imdb ? histogram : nil,
                            style: style
                        )
                    }
                }
            }
            if hasQuietHighlights {
                CargoFlowLayout(spacing: tv ? 20 : 10) {
                    if let summary = CargoTitleAward.summary(awards) {
                        CargoAwardsChip(summary: summary, style: style)
                    }
                    if let postCreditsScene {
                        CargoPostCreditsChip(scene: postCreditsScene, style: style)
                    }
                    if let contentAdvisory, contentAdvisory.pillLabel != nil,
                       includeDetailSignals || contentAdvisory.highestSeverity == .severe {
                        CargoContentAdvisoryChip(advisory: contentAdvisory, style: style)
                    }
                    if includeDetailSignals {
                        ForEach(assessments) { assessment in
                            CargoAssessmentChip(assessment: assessment, style: style)
                        }
                    }
                }
            }
        }
    }

    private var hasQuietHighlights: Bool {
        CargoTitleAward.summary(awards) != nil
            || postCreditsScene != nil
            || (contentAdvisory?.pillLabel != nil && (includeDetailSignals || contentAdvisory?.highestSeverity == .severe))
            || (includeDetailSignals && !assessments.isEmpty)
    }
}

/// Infuse-style hairline technical format micro-tags (`4K`, `DV`, `HDR10`, `Atmos`, `5.1`)
/// designed to sit inline beside the plain metadata line without heavy pills or raw filenames.
public struct CargoFormatTagsView: View {
    let format: CargoMediaFormat?
    let style: CargoChipStyle

    public init(format: CargoMediaFormat?, style: CargoChipStyle = .standard) {
        self.format = format
        self.style = style
    }

    public var body: some View {
        let badges = format?.badges ?? []
        let tv = style == .tv
        if !badges.isEmpty {
            HStack(spacing: tv ? 10 : 5) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font((tv ? Font.caption2 : Font.caption2).weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, tv ? 9 : 5)
                        .padding(.vertical, tv ? 3 : 1.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: tv ? 5 : 3, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
                        )
                }
            }
        }
    }
}

/// The ten bars of an IMDb vote histogram, 1 on the left and 10 on the right.
public struct CargoHistogramBars: View {
    let histogram: CargoRatingHistogram
    let style: CargoChipStyle

    public init(histogram: CargoRatingHistogram, style: CargoChipStyle = .standard) {
        self.histogram = histogram
        self.style = style
    }

    public var body: some View {
        let tv = style == .tv
        HStack(alignment: .bottom, spacing: tv ? 4 : 2) {
            ForEach(Array(histogram.heights.enumerated()), id: \.offset) { index, height in
                RoundedRectangle(cornerRadius: tv ? 1.5 : 0.75)
                    .fill(index + 1 == histogram.peakScore ? Color.primary : Color.secondary)
                    .frame(width: tv ? 7 : 3, height: max(tv ? 2 : 1, height * (tv ? 28 : 14)))
            }
        }
        .frame(height: tv ? 28 : 14, alignment: .bottom)
    }
}

/// Standalone fallback when a title has an IMDb histogram without an IMDb rating chip.
private struct CargoRatingHistogramChip: View {
    let histogram: CargoRatingHistogram
    let style: CargoChipStyle
    #if os(iOS)
    @State private var showsBreakdown = false
    #endif

    var body: some View {
        #if os(iOS)
        Button { showsBreakdown = true } label: { chip }
            .buttonStyle(.plain)
            .popover(isPresented: $showsBreakdown) {
                Text(histogram.helpText)
                    .font(.callout.monospacedDigit())
                    .padding()
                    .presentationCompactAdaptation(.popover)
            }
        #else
        chip
        #endif
    }

    private var chip: some View {
        CargoHistogramBars(histogram: histogram, style: style)
            .help(histogram.helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(histogram.accessibilityLabel)
    }
}

private struct CargoAssessmentChip: View {
    let assessment: CargoTitleAssessment
    let style: CargoChipStyle

    var body: some View {
        HStack(spacing: style == .tv ? 8 : 4) {
            Image(systemName: assessment.outcome.symbol)
                .foregroundStyle(.secondary)
            Text(assessment.kind.name)
                .foregroundStyle(.secondary)
        }
        .font(style.font)
        .help(assessment.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(assessment.accessibilityLabel)
        #if os(iOS)
        .contextMenu { Text(assessment.helpText) }
        #endif
    }
}

private struct CargoAwardsChip: View {
    let summary: CargoTitleAward.Summary
    let style: CargoChipStyle
    #if os(iOS)
    @State private var showsBreakdown = false
    #endif

    var body: some View {
        #if os(iOS)
        Button { showsBreakdown = true } label: { chip }
            .buttonStyle(.plain)
            .popover(isPresented: $showsBreakdown) {
                Text(summary.helpText)
                    .font(.callout)
                    .padding()
                    .presentationCompactAdaptation(.popover)
            }
        #else
        chip
        #endif
    }

    private var chip: some View {
        HStack(spacing: style == .tv ? 8 : 4) {
            Image(systemName: "trophy.fill")
                .foregroundStyle(.yellow)
            Text(summary.label)
                .font(style.font.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .font(style.font)
        .help(summary.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.accessibilityLabel)
    }
}

private struct CargoContentAdvisoryChip: View {
    let advisory: CargoContentAdvisory
    let style: CargoChipStyle
    #if os(iOS)
    @State private var showsBreakdown = false
    #endif

    private var tint: Color {
        advisory.highestSeverity == .severe ? .red : .orange
    }

    var body: some View {
        #if os(iOS)
        Button { showsBreakdown = true } label: { chip }
            .buttonStyle(.plain)
            .popover(isPresented: $showsBreakdown) {
                Text(advisory.helpText)
                    .font(.callout)
                    .padding()
                    .presentationCompactAdaptation(.popover)
            }
        #else
        chip
        #endif
    }

    private var chip: some View {
        HStack(spacing: style == .tv ? 8 : 4) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(tint)
            Text(advisory.pillLabel ?? "")
                .foregroundStyle(.secondary)
        }
        .font(style.font)
        .help(advisory.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(advisory.accessibilityLabel)
    }
}

private struct CargoPostCreditsChip: View {
    let scene: CargoPostCreditsScene
    let style: CargoChipStyle

    var body: some View {
        HStack(spacing: style == .tv ? 8 : 4) {
            Image(systemName: "forward.end.fill")
                .foregroundStyle(.secondary)
            Text(scene.label)
                .foregroundStyle(.secondary)
        }
        .font(style.font)
        .help(scene.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scene.helpText)
        #if os(iOS)
        .contextMenu { Text(scene.helpText) }
        #endif
    }
}

/// The file name and media format badges of a Library title in one pill row.
public struct CargoFileFormatChipsView: View {
    let fileName: String?
    let format: CargoMediaFormat?
    let style: CargoChipStyle

    public init(fileName: String?, format: CargoMediaFormat?, style: CargoChipStyle = .standard) {
        self.fileName = fileName
        self.format = format
        self.style = style
    }

    public var body: some View {
        let badges = format?.badges ?? []
        let tv = style == .tv
        if !badges.isEmpty || fileName != nil {
            CargoFlowLayout(spacing: style.spacing) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font(style.font.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .modifier(CargoSignalChipFrame(style: style))
                }
                if let fileName {
                    HStack(spacing: tv ? 8 : 4) {
                        Image(systemName: "film")
                            .foregroundStyle(.secondary)
                        Text(fileName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .modifier(CargoSignalChipFrame(style: style))
                    .help(fileName)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(CargoLibraryFiles.line(fileName))
                }
            }
        }
    }
}

/// The capsule that a rating chip has.
private struct CargoSignalChipFrame: ViewModifier {
    let style: CargoChipStyle

    func body(content: Content) -> some View {
        let tv = style == .tv
        content
            .font(style.font)
            .padding(.horizontal, tv ? 16 : 8)
            .padding(.vertical, tv ? 8 : 4)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
    }
}

private struct CargoRatingChip: View {
    let rating: CargoRating
    let histogram: CargoRatingHistogram?
    let style: CargoChipStyle
    #if os(iOS)
    @State private var showsBreakdown = false
    #endif

    private var tint: Color {
        switch rating.band {
        case .good: .green
        case .mixed: .orange
        case .poor: .red
        }
    }

    private var combinedHelpText: String {
        guard let histogram else { return rating.helpText }
        return "\(rating.helpText)\n\n\(histogram.helpText)"
    }

    private var combinedAccessibilityLabel: String {
        guard let histogram else { return rating.accessibilityLabel }
        return "\(rating.accessibilityLabel). \(histogram.accessibilityLabel)"
    }

    var body: some View {
        #if os(iOS)
        if let histogram {
            Button { showsBreakdown = true } label: { chip }
                .buttonStyle(.plain)
                .popover(isPresented: $showsBreakdown) {
                    Text(histogram.helpText)
                        .font(.callout.monospacedDigit())
                        .padding()
                        .presentationCompactAdaptation(.popover)
                }
        } else {
            chip
        }
        #else
        chip
        #endif
    }

    private var chip: some View {
        let tv = style == .tv
        return HStack(spacing: tv ? 8 : 4) {
            Text(rating.source.mark)
                .font(style.font.weight(.semibold))
                .foregroundStyle(.secondary)
            Image(systemName: rating.band.symbol)
                .font(tv ? .caption : .caption2)
                .foregroundStyle(tint)
            Text(rating.value)
                .font(style.font.weight(.bold).monospacedDigit())
            if rating.isLowConfidence, let votes = rating.votesText {
                Text(votes)
                    .foregroundStyle(.secondary)
            }
            if let histogram {
                CargoHistogramBars(histogram: histogram, style: style)
                    .padding(.leading, tv ? 4 : 2)
            }
        }
        .font(style.font)
        .opacity(rating.isLowConfidence ? 0.6 : 1)
        .help(combinedHelpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combinedAccessibilityLabel)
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

/// Compact monochrome season-by-episode micro-heatmap for TV series rows in Library tables.
public struct CargoEpisodeMicroHeatmap: View {
    let heatmap: CargoEpisodeHeatmap
    let style: CargoChipStyle

    public init(heatmap: CargoEpisodeHeatmap, style: CargoChipStyle = .standard) {
        self.heatmap = heatmap
        self.style = style
    }

    public var body: some View {
        let tv = style == .tv
        let width: CGFloat = tv ? 110 : 52
        let height: CGFloat = tv ? 26 : 14
        let seasons = heatmap.seasons
        let lookup = heatmap.byCoordinate
        let maxEp = max(1, heatmap.maxEpisodeNumber)

        Canvas { context, size in
            guard !seasons.isEmpty else { return }
            let colGap: CGFloat = seasons.count > 10 ? 1 : (tv ? 2 : 1.5)
            let rowGap: CGFloat = maxEp > 14 ? 0.5 : (tv ? 1.5 : 1)
            let totalColGaps = colGap * CGFloat(max(0, seasons.count - 1))
            let colW = max(1.5, (size.width - totalColGaps) / CGFloat(seasons.count))
            let totalRowGaps = rowGap * CGFloat(max(0, maxEp - 1))
            let rowH = max(1, (size.height - totalRowGaps) / CGFloat(maxEp))
            let radius = min(colW, rowH) * 0.25

            for (sIdx, season) in seasons.enumerated() {
                let x = CGFloat(sIdx) * (colW + colGap)
                for ep in 1...maxEp {
                    guard let item = lookup["\(season)-\(ep)"] else { continue }
                    let y = CGFloat(ep - 1) * (rowH + rowGap)
                    let rect = CGRect(x: x, y: y, width: colW, height: rowH)
                    let path = Path(roundedRect: rect, cornerRadius: radius)
                    context.fill(path, with: .color(Color.primary.opacity(Self.opacity(for: item.rating))))
                }
            }
        }
        .frame(width: width, height: height)
        .accessibilityLabel("Episode ratings across \(seasons.count) \(seasons.count == 1 ? "season" : "seasons")")
    }

    private static func opacity(for rating: Double) -> Double {
        let clamped = min(10.0, max(5.0, rating))
        // 5.0 -> 0.12, 7.5 -> 0.50, 9.0+ -> 0.85..1.0
        return 0.12 + ((clamped - 5.0) / 5.0) * 0.88
    }
}

/// Season-by-episode IMDb ratings heatmap for TV series pages. Columns are seasons, rows are episodes.
public struct CargoEpisodeHeatmapView: View {
    let heatmap: CargoEpisodeHeatmap
    let seasonYears: [Int: String]
    let style: CargoChipStyle
    #if os(iOS)
    @State private var selectedEpisode: CargoEpisodeHeatmap.Episode?
    #endif

    public init(
        heatmap: CargoEpisodeHeatmap,
        seasonYears: [Int: String] = [:],
        style: CargoChipStyle = .standard
    ) {
        self.heatmap = heatmap
        self.seasonYears = seasonYears
        self.style = style
    }

    public var body: some View {
        let tv = style == .tv
        let seasons = heatmap.seasons
        let maxEp = heatmap.maxEpisodeNumber
        let lookup = heatmap.byCoordinate
        let cellW: CGFloat = tv ? 38 : 26
        let cellH: CGFloat = tv ? 22 : 12
        let labelW: CGFloat = tv ? 46 : 24
        let gap: CGFloat = tv ? 6 : 3

        VStack(alignment: .leading, spacing: tv ? 16 : 8) {
            HStack(spacing: tv ? 16 : 8) {
                Text("Episode Ratings")
                    .font(tv ? .headline : .subheadline.weight(.semibold))
                Text("IMDb")
                    .font((tv ? Font.caption : Font.caption2).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, tv ? 8 : 5)
                    .padding(.vertical, tv ? 3 : 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
                Spacer(minLength: 8)
                legend(tv: tv)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: gap) {
                    // Season column headers (with premiere year when available)
                    HStack(alignment: .bottom, spacing: gap) {
                        Color.clear.frame(width: labelW, height: 1)
                        ForEach(seasons, id: \.self) { season in
                            VStack(spacing: tv ? 2 : 1) {
                                Text("S\(season)")
                                    .font((tv ? Font.caption : Font.caption2).weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if let year = seasonYears[season] {
                                    Text(year)
                                        .font(.system(size: tv ? 15 : 9).monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(width: cellW)
                        }
                    }

                    // Episode rows
                    ForEach(1...maxEp, id: \.self) { ep in
                        HStack(spacing: gap) {
                            Text("E\(ep)")
                                .font((tv ? Font.caption2 : Font.caption2).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: labelW, alignment: .trailing)
                            ForEach(seasons, id: \.self) { season in
                                if let item = lookup["\(season)-\(ep)"] {
                                    #if os(iOS)
                                    Button {
                                        selectedEpisode = item
                                    } label: {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .fill(background(for: item.band))
                                            .frame(width: cellW, height: cellH)
                                    }
                                    .buttonStyle(.plain)
                                    .popover(isPresented: Binding(
                                        get: { selectedEpisode?.id == item.id },
                                        set: { if !$0 && selectedEpisode?.id == item.id { selectedEpisode = nil } }
                                    )) {
                                        Text(item.helpText)
                                            .font(.callout)
                                            .padding()
                                            .presentationCompactAdaptation(.popover)
                                    }
                                    .accessibilityLabel(item.helpText)
                                    #else
                                    RoundedRectangle(cornerRadius: tv ? 5 : 3, style: .continuous)
                                        .fill(background(for: item.band))
                                        .frame(width: cellW, height: cellH)
                                        .help(item.helpText)
                                        .accessibilityLabel(item.helpText)
                                    #endif
                                } else {
                                    Color.clear.frame(width: cellW, height: cellH)
                                }
                            }
                        }
                    }

                    // Season averages row
                    HStack(spacing: gap) {
                        Text("Avg")
                            .font((tv ? Font.caption2 : Font.caption2).weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: labelW, alignment: .trailing)
                        ForEach(seasons, id: \.self) { season in
                            Text(heatmap.seasonAverageText(season) ?? "-")
                                .font((tv ? Font.caption2 : Font.caption2).weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: cellW)
                        }
                    }
                    .padding(.top, tv ? 4 : 2)
                }
            }
        }
    }

    private func legend(tv: Bool) -> some View {
        let items: [(String, CargoEpisodeHeatmap.Band)] = [
            ("9+", .awesome), ("8+", .great), ("7+", .good), ("6+", .mixed), ("<6", .poor),
        ]
        return HStack(spacing: tv ? 12 : 6) {
            ForEach(items, id: \.0) { label, band in
                HStack(spacing: tv ? 5 : 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(background(for: band))
                        .frame(width: tv ? 12 : 8, height: tv ? 12 : 8)
                    Text(label)
                        .font((tv ? Font.caption : Font.caption2).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func background(for band: CargoEpisodeHeatmap.Band) -> Color {
        Self.color(for: band)
    }

    static func color(for band: CargoEpisodeHeatmap.Band) -> Color {
        switch band {
        case .awesome: Color(red: 0.08, green: 0.62, blue: 0.45)
        case .great: Color(red: 0.24, green: 0.72, blue: 0.34)
        case .good: Color(red: 0.88, green: 0.72, blue: 0.16)
        case .mixed: Color(red: 0.90, green: 0.48, blue: 0.18)
        case .poor: Color(red: 0.80, green: 0.24, blue: 0.24)
        }
    }
}

/// Compact frosted episode-ratings heatmap designed for the top-right hero slot beside a TV title.
/// Auto-scales to fit cleanly in a fixed footprint on Apple TV and wide Mac panes without legend clutter.
public struct CargoHeroEpisodeHeatmapView: View {
    let heatmap: CargoEpisodeHeatmap
    let seasonYears: [Int: String]
    let style: CargoChipStyle

    public init(
        heatmap: CargoEpisodeHeatmap,
        seasonYears: [Int: String] = [:],
        style: CargoChipStyle = .standard
    ) {
        self.heatmap = heatmap
        self.seasonYears = seasonYears
        self.style = style
    }

    public var body: some View {
        let tv = style == .tv
        let seasons = heatmap.seasons
        let maxEp = max(1, heatmap.maxEpisodeNumber)
        let lookup = heatmap.byCoordinate
        let isDense = seasons.count > 8 || maxEp > 14
        let cardWidth: CGFloat = tv ? 420 : 300
        let gridHeight: CGFloat = tv
            ? min(210, max(76, CGFloat(maxEp) * (isDense ? 11 : 18)))
            : min(140, max(54, CGFloat(maxEp) * (isDense ? 7 : 11)))

        VStack(alignment: .leading, spacing: tv ? 10 : 6) {
            HStack(spacing: tv ? 8 : 5) {
                Text("EPISODE RATINGS")
                    .font((tv ? Font.caption2 : Font.system(size: 10)).weight(.semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("IMDb")
                    .font((tv ? Font.caption2 : Font.system(size: 10)).weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            if !isDense {
                HStack(spacing: tv ? 6 : 3) {
                    ForEach(seasons, id: \.self) { season in
                        VStack(spacing: 1) {
                            Text("S\(season)")
                                .font((tv ? Font.caption2 : Font.system(size: 10)).weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                            if let year = seasonYears[season], seasons.count <= 6 {
                                Text(year)
                                    .font(.system(size: tv ? 13 : 8).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            Canvas { context, size in
                guard !seasons.isEmpty else { return }
                let colGap: CGFloat = seasons.count > 12 ? 2 : (tv ? 6 : 3)
                let rowGap: CGFloat = maxEp > 16 ? 2 : (tv ? 5 : 2.5)
                let totalColGaps = colGap * CGFloat(max(0, seasons.count - 1))
                let colW = max(3, (size.width - totalColGaps) / CGFloat(seasons.count))
                let totalRowGaps = rowGap * CGFloat(max(0, maxEp - 1))
                let rowH = max(3, (size.height - totalRowGaps) / CGFloat(maxEp))
                let radius = min(tv ? 5 : 3, min(colW, rowH) * 0.3)

                for (sIdx, season) in seasons.enumerated() {
                    let x = CGFloat(sIdx) * (colW + colGap)
                    for ep in 1...maxEp {
                        guard let item = lookup["\(season)-\(ep)"] else { continue }
                        let y = CGFloat(ep - 1) * (rowH + rowGap)
                        let rect = CGRect(x: x, y: y, width: colW, height: rowH)
                        let path = Path(roundedRect: rect, cornerRadius: radius)
                        context.fill(path, with: .color(CargoEpisodeHeatmapView.color(for: item.band)))
                    }
                }
            }
            .frame(height: gridHeight)

            if !isDense {
                HStack(spacing: tv ? 6 : 3) {
                    ForEach(seasons, id: \.self) { season in
                        Text(heatmap.seasonAverageText(season) ?? "-")
                            .font((tv ? Font.caption2 : Font.system(size: 10)).weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(tv ? 20 : 12)
        .frame(width: cardWidth)
        .background(Color.black.opacity(tv ? 0.34 : 0.22), in: RoundedRectangle(cornerRadius: tv ? 18 : 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tv ? 18 : 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("IMDb episode ratings across \(seasons.count) \(seasons.count == 1 ? "season" : "seasons")")
    }
}
