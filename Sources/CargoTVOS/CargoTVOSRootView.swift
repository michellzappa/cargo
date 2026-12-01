import SwiftUI

struct CargoTVOSRootView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        Group {
            if model.isConnected {
                CargoTVOSHomeView()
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
            CargoTVOSPlayerView(
                controller: controller,
                startPosition: model.playbackStartPosition,
                onCheckpoint: { position, completed in
                    await model.savePlaybackPosition(session, position: position, completed: completed)
                },
                onFinish: { await model.closePlayback(session) },
                onClose: { model.stopPlayback(sessionID: session.id) }
            )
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
    }
}

private struct CargoTVOSHomeView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            CargoTVOSLibraryView()
                .tabItem { Label("Library", systemImage: "rectangle.stack.fill") }
                .tag(0)

            CargoTVOSSettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(1)
        }
        .onChange(of: model.pendingTitleID) { _, id in
            if id != nil { tab = 0 }
        }
        .overlay(alignment: .topTrailing) {
            if let connectionError = model.connectionError {
                Label(connectionError, systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 16)
                    .padding(.trailing, 40)
            }
        }
        .task { await model.refresh() }
    }
}

private struct CargoTVOSSettingsView: View {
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
