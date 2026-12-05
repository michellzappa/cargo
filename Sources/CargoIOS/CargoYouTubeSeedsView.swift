import CargoRemoteKit
import SwiftUI

/// Settings > YouTube Discover: the seeds that mz injects into the mix. Add, edit and remove.
/// The resident keeps the seeds. A removal goes through the undo queue, like every delete.
struct CargoYouTubeSeedsView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var list: CargoYouTubeSeedList?
    @State private var draft = ""
    @State private var boost = false
    @State private var error: String?
    @State private var adding = false
    @State private var editing: CargoYouTubeSeed?

    var body: some View {
        Form {
            Section {
                let seeds = (list?.seeds ?? []).filter { !model.undoQueue.hides(.discoverSeed($0.id)) }
                if seeds.isEmpty {
                    Text("No seeds yet").foregroundStyle(.secondary)
                }
                ForEach(seeds) { seed in
                    Button { editing = seed } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(seed.title).foregroundStyle(.primary)
                            Text(seed.summary).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            model.removeSeedWithUndo(seed) { list = $0 ?? list }
                        }
                    }
                }
            } footer: {
                if let list { Text(list.costLine) }
            }
            Section("Add a Seed") {
                TextField("A topic, a @channel or a playlist link", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await add() } }
                Toggle("Boost", isOn: $boost)
                Button(adding ? "Adding" : "Add") { Task { await add() } }
                    .disabled(adding || draft.trimmingCharacters(in: .whitespaces).isEmpty || !model.isConnected)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("YouTube Discover")
        .task { await load() }
        .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
        .sheet(item: $editing) { seed in
            CargoYouTubeSeedEditor(seed: seed) { list = $0 }
        }
    }

    private func load() async {
        do {
            list = try await model.youtubeSeeds(CargoYouTubeSeedRequest(action: .list))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func add() async {
        adding = true
        defer { adding = false }
        do {
            list = try await model.youtubeSeeds(CargoYouTubeSeedRequest(
                action: .add, text: draft, weight: boost ? .boost : .normal
            ))
            draft = ""
            boost = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct CargoYouTubeSeedEditor: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let seed: CargoYouTubeSeed
    let saved: (CargoYouTubeSeedList) -> Void
    @State private var weight: CargoYouTubeSeedWeight
    @State private var hasEnd: Bool
    @State private var end: Date
    @State private var error: String?

    init(seed: CargoYouTubeSeed, saved: @escaping (CargoYouTubeSeedList) -> Void) {
        self.seed = seed
        self.saved = saved
        _weight = State(initialValue: seed.weight)
        _hasEnd = State(initialValue: seed.until != nil)
        _end = State(initialValue: seed.until ?? Date().addingTimeInterval(7 * 86_400))
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Weight", selection: $weight) {
                    ForEach(CargoYouTubeSeedWeight.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Last day", isOn: $hasEnd)
                if hasEnd {
                    DatePicker("Ends", selection: $end, displayedComponents: .date)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                }
            }
            .navigationTitle(seed.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
        }
    }

    private func save() async {
        do {
            let day = hasEnd ? CargoYouTubeSeedText.isoDay(end) : nil
            saved(try await model.youtubeSeeds(CargoYouTubeSeedRequest(
                action: .edit, id: seed.id, weight: weight, until: day, clearUntil: !hasEnd
            )))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
