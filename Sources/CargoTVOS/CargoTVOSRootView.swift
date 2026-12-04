import CargoRemoteKit
import SwiftUI

struct CargoTVOSRootView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        Group {
            if model.isConnected {
                CargoTVOSHomeView()
            } else if model.hasSavedResident {
                CargoTVOSReconnectView()
            } else {
                CargoTVOSPairingView()
            }
        }
        .task { await model.restoreConnection() }
        .fullScreenCover(item: Binding(
            get: { model.playbackSession },
            set: { model.playbackSession = $0 }
        )) { session in
            if let controller = model.playerController, controller.session.id == session.id {
                let item = model.libraryItem(id: controller.itemID)
                CargoTVOSPlayerView(
                    controller: controller,
                    startPosition: model.playbackStartPosition,
                    artworkURL: item?.posterImageURL,
                    overview: item?.kind == .movie ? item?.metadata?.overview : nil,
                    genres: item.flatMap { model.details(for: $0)?.genres } ?? [],
                    contentRating: item.flatMap { model.details(for: $0)?.certification },
                    nextEpisode: model.nextEpisode(after: controller),
                    seasonEpisodes: item.map { item in
                        model.libraryEpisodes(of: item).filter { $0.season == controller.session.season }
                    } ?? [],
                    onPlayEpisode: { key in
                        guard let item else { return }
                        Task { await model.play(item, episode: key) }
                    },
                    onCheckpoint: { position, completed in
                        await model.savePlaybackPosition(session, position: position, completed: completed)
                    },
                    onPlayNext: { Task { await model.playNextEpisode() } },
                    onFinish: { await model.closePlayback(session) },
                    onClose: { model.stopPlayback(sessionID: session.id) }
                )
                .id(session.id)
            }
        }
        .alert("Can’t Play This Title", isPresented: Binding(
            get: { model.playbackError != nil },
            set: { if !$0 { model.playbackError = nil } }
        )) {
            Button("OK") { model.playbackError = nil }
        } message: {
            Text(model.playbackError ?? "")
        }
        .alert("Can’t Save the Change", isPresented: Binding(
            get: { model.actionError != nil },
            set: { if !$0 { model.actionError = nil } }
        )) {
            Button("OK") { model.actionError = nil }
        } message: {
            Text(model.actionError ?? "")
        }
    }
}

struct CargoTVOSSettingsView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var confirmForget = false
    @State private var screenNameDraft = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Resident") {
                    LabeledContent("Name", value: model.residentName ?? "Cargo")
                    LabeledContent("Address", value: model.residentAddress)
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("Refresh Library", systemImage: "arrow.clockwise")
                    }
                    Button(role: .destructive) {
                        confirmForget = true
                    } label: {
                        Label("Forget Resident", systemImage: "trash")
                    }
                }
                Section("Devices") {
                    let items = model.deviceList
                    if items.isEmpty {
                        Text("No devices yet.").foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        CargoDeviceRow(item: item, iconSize: 64)
                            .focusable()
                    }
                }
                Section("Not Interested") {
                    let entries = model.snapshot?.personalCatalog.notInterestedTitles ?? []
                    if entries.isEmpty {
                        Text("Titles you mark Not Interested stay out of Discover. Undo one here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries, id: \.title.listKey) { entry in
                        Button {
                            Task { await model.setNotInterested(entry.title, false) }
                        } label: {
                            LabeledContent(entry.title.displayTitle, value: "Undo")
                        }
                    }
                }
                Section("Screen") {
                    TextField("Screen Name", text: $screenNameDraft)
                        .onSubmit { Task { await model.setScreenName(screenNameDraft) } }
                    Text("Controllers show this name.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .task {
                while !Task.isCancelled {
                    await model.refreshPresence()
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            .onAppear { screenNameDraft = model.screenName }
            .onDisappear { Task { await model.setScreenName(screenNameDraft) } }
            .confirmationDialog("Forget this Cargo resident?", isPresented: $confirmForget) {
                Button("Forget Resident", role: .destructive) {
                    Task { await model.forgetResident() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Cargo will remove the saved token from this Apple TV.")
            }
        }
    }
}
