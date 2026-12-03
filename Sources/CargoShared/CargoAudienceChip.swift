import CargoRemoteKit
import SwiftUI

/// Shows who watches: "Me", "Anna" or "Me & Anna". One tap or click moves to
/// the next audience. A shared screen cycles me, partner, both. A device with
/// an owner cycles the owner and both.
struct CargoAudienceChip: View {
    let audience: CargoAudienceID
    let names: CargoAudienceNames
    var owner: CargoPersonID?
    var compact = false
    let onSwitch: (CargoAudienceID) -> Void

    private var next: CargoAudienceID { audience.next(owner: owner) }

    var body: some View {
        Button { onSwitch(next) } label: {
            Label(
                compact ? names.initials(for: audience) : names.name(for: audience),
                systemImage: audience.isShared ? "person.2.fill" : "person.fill"
            )
            .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
            .lineLimit(1)
        }
        .accessibilityLabel("Watching: \(names.name(for: audience))")
        .accessibilityHint("Switches to \(names.name(for: next))")
    }
}
