import CargoRemoteKit
import SwiftUI

/// An empty list on iPhone, Apple TV and the Mac SwiftUI views. The text comes from the shared
/// catalog (`CargoEmptyState.make`). A view never writes its own empty text.
struct CargoEmptyStateView: View {
    let state: CargoEmptyState

    init(_ state: CargoEmptyState) {
        self.state = state
    }

    init(_ list: CargoEmptyList, _ context: CargoEmptyContext = CargoEmptyContext()) {
        self.state = CargoEmptyState.make(list, context)
    }

    var body: some View {
        ContentUnavailableView(state.title, systemImage: state.symbol, description: state.detail.map { Text($0) })
    }
}
