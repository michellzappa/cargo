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
                            .foregroundStyle(chip.kind == .plain ? Color.secondary : Color.black)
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
                Button(action: onSend) {
                    if let symbol = state.symbolName {
                        Label(state.title, systemImage: symbol)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(state.title)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!state.canSend)
                .accessibilityValue(state.accessibilityValue)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func background(_ kind: CargoReleaseDisplay.ChipKind) -> Color {
        switch kind {
        case .resolution: .yellow
        case .highlight: .orange
        case .plain: Color.secondary.opacity(0.15)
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
