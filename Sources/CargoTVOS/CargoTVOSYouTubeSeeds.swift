import CargoRemoteKit
import SwiftUI

/// Settings > YouTube Discover Seeds: the seeds that mz injects into the mix. Add, edit and remove,
/// like the iPhone. The resident keeps the seeds. A removal goes through the undo queue, like every delete.
struct CargoTVOSYouTubeSeedsView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var list: CargoYouTubeSeedList?
    @State private var draft = ""
    @State private var boost = false
    @State private var error: String?
    @State private var adding = false

    var body: some View {
        List {
            Section {
                let seeds = (list?.seeds ?? []).filter { !model.undoQueue.hides(.discoverSeed($0.id)) }
                if seeds.isEmpty {
                    Text("No seeds yet").foregroundStyle(.secondary)
                }
                ForEach(seeds) { seed in
                    NavigationLink {
                        CargoTVOSYouTubeSeedEditor(seed: seed, saved: { list = $0 }, remove: { remove(seed) })
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(seed.title)
                            Text(seed.summary).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(seed) }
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
        .navigationTitle("YouTube Discover Seeds")
        .task { await load() }
        .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
    }

    private func remove(_ seed: CargoYouTubeSeed) {
        model.removeSeedWithUndo(seed) { list = $0 ?? list }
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

/// The last day of a seed. tvOS has no date picker, so the editor offers fixed spans from today.
private enum CargoTVOSSeedEnd: Hashable {
    case none, current, days(Int)

    static let spans: [(String, Int)] = [("1 Week", 7), ("2 Weeks", 14), ("1 Month", 30), ("3 Months", 90)]
}

private struct CargoTVOSYouTubeSeedEditor: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let seed: CargoYouTubeSeed
    let saved: (CargoYouTubeSeedList) -> Void
    let remove: () -> Void
    @State private var weight: CargoYouTubeSeedWeight
    @State private var end: CargoTVOSSeedEnd
    @State private var saving = false
    @State private var error: String?

    init(seed: CargoYouTubeSeed, saved: @escaping (CargoYouTubeSeedList) -> Void, remove: @escaping () -> Void) {
        self.seed = seed
        self.saved = saved
        self.remove = remove
        _weight = State(initialValue: seed.weight)
        _end = State(initialValue: seed.until == nil ? .none : .current)
    }

    var body: some View {
        List {
            Section {
                Picker("Weight", selection: $weight) {
                    ForEach(CargoYouTubeSeedWeight.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Ends", selection: $end) {
                    Text("No End").tag(CargoTVOSSeedEnd.none)
                    if let until = seed.until {
                        Text(Self.dayText(until)).tag(CargoTVOSSeedEnd.current)
                    }
                    ForEach(CargoTVOSSeedEnd.spans, id: \.1) { span in
                        Text("In \(span.0)").tag(CargoTVOSSeedEnd.days(span.1))
                    }
                }
            } footer: {
                Text(seed.summary)
            }
            Section {
                Button(saving ? "Saving" : "Save") { Task { await save() } }
                    .disabled(saving || !model.isConnected)
                Button("Remove", systemImage: "trash", role: .destructive) {
                    remove()
                    dismiss()
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(seed.title)
    }

    private static func dayText(_ date: Date) -> String {
        CargoYouTubeText.date(CargoDiscoverCandidate.isoText(date)) ?? CargoYouTubeSeedText.isoDay(date)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let day: String?
        switch end {
        case .none: day = nil
        case .current: day = seed.until.map(CargoYouTubeSeedText.isoDay)
        case .days(let count): day = CargoYouTubeSeedText.isoDay(Date().addingTimeInterval(Double(count) * 86_400))
        }
        do {
            saved(try await model.youtubeSeeds(CargoYouTubeSeedRequest(
                action: .edit, id: seed.id, weight: weight, until: day, clearUntil: day == nil
            )))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
