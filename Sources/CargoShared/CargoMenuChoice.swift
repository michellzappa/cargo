import SwiftUI

/// One choice in a menu, with the system checkmark. Every choice keeps the same indent.
struct CargoMenuChoice: View {
    let title: String
    let isSelected: Bool
    let pick: () -> Void

    var body: some View {
        // A tap on the selected choice turns the toggle off. It picks the same value again.
        Toggle(title, isOn: Binding(get: { isSelected }, set: { _ in pick() }))
    }
}
