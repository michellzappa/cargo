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

private struct CargoTVOSPairingView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @FocusState private var pairingFieldFocused: Bool

    var body: some View {
        VStack(spacing: 30) {
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.system(size: 76, weight: .light))
                .foregroundStyle(Color.cargoTVOSAccent)

            VStack(spacing: 12) {
                Text("Cargo")
                    .font(.largeTitle.weight(.bold))
                Text("Browse and play your resident Mac’s Library.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 18) {
                TextField("Cargo pairing link or resident address", text: Binding(
                    get: { model.pairingInput },
                    set: { model.pairingInput = $0 }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($pairingFieldFocused)
                .submitLabel(.go)
                .onSubmit { Task { await model.connectFromPairingInput() } }
                .frame(maxWidth: 760)

                Button {
                    Task { await model.connectFromPairingInput() }
                } label: {
                    if model.isConnecting {
                        ProgressView("Connecting…")
                    } else {
                        Label("Connect to Cargo", systemImage: "link")
                    }
                }
                .disabled(model.isConnecting || model.pairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.borderedProminent)
            }

            Text("Create a pairing link in Cargo on your Mac, then enter it here. Cargo keeps the resident token in Apple Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 850)

            if let error = model.connectionError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 850)
            }
        }
        .padding(70)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.10, blue: 0.12), .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }
}

private struct CargoTVOSHomeView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        TabView {
            CargoTVOSLibraryView()
                .tabItem { Label("Library", systemImage: "rectangle.stack.fill") }

            CargoTVOSSettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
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
                Section("This Screen") {
                    TextField("Screen Name", text: $screenNameDraft)
                        .onSubmit { Task { await model.setScreenName(screenNameDraft) } }
                    Text("Controllers show this name.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Resident") {
                    LabeledContent("Connected", value: model.residentName ?? "Cargo")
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
            }
            .navigationTitle("Settings")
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
