import CargoRemoteKit
import SwiftUI

/// One release in a Find Releases list: the name, chips for every known
/// field, the numbers in fixed columns, and the send button at the right.
/// The chips, the numbers and the send state come from `CargoReleaseDisplay` and
/// `CargoReleaseSendState`, as on Apple TV and the Mac.
struct CargoReleaseRowView: View {
    let release: CargoRemoteSearchResult
    let state: CargoReleaseSendState
    let onSend: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(release.title)
                .font(.headline)
                .lineLimit(3)
            let chips = CargoReleaseDisplay.chips(release)
            if !chips.isEmpty {
                CargoFlowLayout(spacing: 6) {
                    ForEach(chips) { chip in
                        Text(chip.text)
                            .font(.caption2.weight(chip.kind == .plain ? .medium : .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .foregroundStyle(foreground(chip.kind))
                            .background(background(chip.kind), in: Capsule())
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                stat("arrow.up", String(release.seeders), width: 46, strong: true)
                if release.peers > 0 { stat("arrow.down", String(release.peers), width: 46) }
                if let size = CargoReleaseDisplay.sizeText(release) { stat(nil, size, width: 70) }
                if let age = CargoReleaseDisplay.ageText(release.uploadedAt) { stat(nil, age, width: 36) }
                Spacer(minLength: 8)
                // A finger-sized gold button. The text is black on gold in every state.
                Button(action: onSend) {
                    Group {
                        if let symbol = state.symbolName {
                            Label(state.title, systemImage: symbol)
                        } else {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).tint(.black)
                                Text(state.title)
                            }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(minWidth: 72, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cargoAccent)
                .controlSize(.large)
                .disabled(!state.canSend)
                .accessibilityValue(state.accessibilityValue)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    /// The resolution chip is neutral, in bold. Only HDR or Dolby Vision has a colour.
    private func background(_ kind: CargoReleaseDisplay.ChipKind) -> Color {
        switch kind {
        case .highlight: .orange
        case .resolution, .plain: Color.secondary.opacity(0.15)
        }
    }

    private func foreground(_ kind: CargoReleaseDisplay.ChipKind) -> Color {
        switch kind {
        case .resolution: .primary
        case .highlight: .black
        case .plain: .secondary
        }
    }

    private func stat(_ symbol: String?, _ text: String, width: CGFloat, strong: Bool = false) -> some View {
        HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).monospacedDigit().fontWeight(strong ? .semibold : .regular)
        }
        .foregroundStyle(strong ? Color.primary : Color.secondary)
        .frame(minWidth: width, alignment: .trailing)
    }
}

/// The filter and sort of a release list: one menu for every Find Releases list on the iPhone. The
/// choices come from `CargoReleaseFilter` and `CargoReleaseSort`. The menu shows only the resolutions
/// that the results hold.
struct CargoReleaseListMenu: View {
    let available: [CargoReleaseFilter]
    @Binding var filter: CargoReleaseFilter
    @Binding var sort: CargoReleaseSort

    /// The filters of these results, and the filter in use. A filter that the results lack falls back to All.
    static func filters(for results: [CargoRemoteSearchResult]) -> [CargoReleaseFilter] {
        CargoReleaseFilter.available(in: results) { $0.releaseInfo?.resolution ?? "" }
    }

    /// Filter first, then sort. Best keeps the ranked order.
    static func shown(
        _ results: [CargoRemoteSearchResult], filter: CargoReleaseFilter, sort: CargoReleaseSort
    ) -> [CargoRemoteSearchResult] {
        let active = filters(for: results).contains(filter) ? filter : .all
        return sort.ordered(
            active.filtered(results) { $0.releaseInfo?.resolution ?? "" },
            seeders: { $0.seeders }, size: { $0.size }, uploadedAt: { $0.uploadedAt }
        )
    }

    var body: some View {
        Menu {
            if available.count > 1 {
                Picker("Resolution", selection: $filter) {
                    ForEach(available) { option in Text(option.title).tag(option) }
                }
                .pickerStyle(.inline)
            }
            Picker("Sort by", selection: $sort) {
                ForEach(CargoReleaseSort.allCases) { option in Text(option.title).tag(option) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Filter and sort")
        .accessibilityValue("\(filter.title), \(sort.title)")
    }
}

/// A failed Get shows as an error toast at the bottom of the release list, never an alert
/// (`CargoClientModel.releaseSendFailure`). A release list can sit in a sheet, over the root toast
/// host, so each list hosts it. Put it on the view that holds the scroll view, so the toast stays
/// on screen.
private struct CargoReleaseSendFailureHost: ViewModifier {
    @Environment(CargoClientModel.self) private var model

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                CargoToastStackView(toasts: [model.releaseSendFailure]) { _ in }
                    .padding()
            }
            .onDisappear { model.showReleaseSendFailure(nil) }
    }
}

extension View {
    func cargoReleaseSendFailureHost() -> some View {
        modifier(CargoReleaseSendFailureHost())
    }
}
