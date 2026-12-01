import SwiftUI

/// One device row for the iPhone and Apple TV Devices lists. The Mac draws the
/// same item in AppKit (`CargoDeviceRowView`).
struct CargoDeviceRow: View {
    let item: CargoDeviceListItem
    var iconSize: CGFloat = 38

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: item.symbolName)
                .font(.system(size: iconSize * 0.45, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: iconSize, height: iconSize)
                .background(.tint.opacity(0.16), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                    ForEach(item.tags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(item.detailText())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let text = item.nowPlayingText {
                    Text(text)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    if let progress = item.progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .tint(.accentColor)
                    }
                }
            }
            Spacer(minLength: 8)
            Circle()
                .fill(item.isOnline ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.name, item.detailText(), item.nowPlayingText].compactMap { $0 }.joined(separator: ", "))
    }
}
