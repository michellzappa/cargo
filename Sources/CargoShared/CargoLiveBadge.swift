import CargoRemoteKit
import SwiftUI

/// The LIVE badge of a YouTube live stream, on every SwiftUI screen. The text lives in
/// `CargoYouTubeResultRow.liveBadgeText`.
struct CargoLiveBadge: View {
    var body: some View {
        Text(CargoYouTubeResultRow.liveBadgeText)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel("Live")
    }
}
