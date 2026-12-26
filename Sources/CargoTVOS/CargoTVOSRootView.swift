import CargoRemoteKit
import SwiftUI

struct CargoTVOSRootView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        Group {
            // A paired TV with saved data opens Home at once, before the resident answers.
            if model.isConnected || (model.hasSavedResident && model.snapshot != nil) {
                CargoTVOSHomeView()
            } else if model.hasSavedResident {
                CargoTVOSReconnectView()
            } else {
                CargoTVOSPairingView()
            }
        }
        .task {
            // One loop for the whole launch: Home from saved data and the reconnect
            // screen both wait on it. It tries again every 15 seconds.
            await model.restoreConnection()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, model.hasSavedResident, !model.isConnected, !model.isConnecting else { continue }
                await model.restoreConnection()
            }
        }
        .onChange(of: model.playbackSession != nil, initial: true) { _, playing in
            CargoTVOSAmbient.shared.isPlaying = playing
        }
        // The cover keys on "a player is open", not on the session. A new
        // session (next episode, or a recovery after a resident restart)
        // swaps the player inside the cover and never closes it.
        .fullScreenCover(isPresented: Binding(
            get: { model.playbackSession != nil },
            set: { if !$0 { model.playbackSession = nil } }
        )) {
            CargoTVOSPlayerCover()
        }
        .alert("Can’t Play This Title", isPresented: Binding(
            get: { model.playbackError != nil },
            set: { if !$0 { model.playbackError = nil } }
        )) {
            Button("OK") { model.playbackError = nil }
        } message: {
            Text(model.playbackError ?? "")
        }
        .alert(
            model.pairingLinkConfirmation?.title ?? "Pair with this Mac?",
            isPresented: Binding(
                get: { model.pairingLinkConfirmation != nil },
                set: { if !$0 { model.pairingLinkConfirmation = nil } }
            ),
            presenting: model.pairingLinkConfirmation
        ) { confirmation in
            Button("Pair") { Task { await model.confirmPairingLink(confirmation) } }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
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

/// The player of the open session. `.id` gives each session a fresh view.
private struct CargoTVOSPlayerCover: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        if let session = model.playbackSession,
           let controller = model.playerController, controller.session.id == session.id {
            let item = controller.itemID.flatMap { model.libraryItem(id: $0) }
            CargoTVOSPlayerView(
                controller: controller,
                startPosition: model.playbackStartPosition,
                residentName: model.residentName,
                artworkURL: item?.posterImageURL,
                overview: item?.kind == .movie ? item?.metadata?.overview : nil,
                genres: item.flatMap { model.details(for: $0)?.genres } ?? [],
                contentRating: item.flatMap { model.details(for: $0)?.certification },
                nextEpisode: model.nextEpisode(after: controller),
                seasonEpisodes: item.map { item in
                    model.libraryEpisodes(of: item).filter { $0.season == controller.session.season }
                } ?? [],
                loadSeason: {
                    guard let tmdbID = item?.metadata?.tmdbID, tmdbID > 0,
                          let season = controller.session.season else { return nil }
                    return try? await model.imdbLiteSeason(tmdbID: tmdbID, season: season)
                },
                onPlayEpisode: { key in
                    guard let item else { return }
                    Task { await model.play(item, episode: key) }
                },
                onCheckpoint: { position, completed in
                    await model.savePlaybackPosition(session, position: position, completed: completed)
                },
                onPlayNext: { Task { await model.playNextEpisode() } },
                onRecover: { position in await model.recoverPlayback(from: controller, at: position) },
                subtitleSearch: controller.itemID.map { CargoSubtitleSearch.canSearch(libraryItemID: $0) } == true && !session.isLiveStream
                    ? model.subtitleSearchService(for: controller) : nil,
                onReload: { position, message in
                    await model.reloadPlayback(from: controller, at: position, message: message)
                },
                onFinish: { await model.closePlayback(session) },
                onClose: { model.stopPlayback(sessionID: session.id) }
            )
            .id(session.id)
        } else {
            Color.black.ignoresSafeArea()
        }
    }
}

struct CargoTVOSSettingsView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var confirmForget = false
    @State private var screenNameDraft = ""
    @AppStorage(CargoTVOSStartOn.storageKey) private var startOn = CargoTVOSStartOn.home
    @AppStorage(CargoHomeLayout.storageKey) private var homeLayoutRaw = ""
    @AppStorage(CargoTVOSFocusStyle.storageKey) private var focusStyle = CargoTVOSFocusStyle.both
    @AppStorage(CargoTVOSAmbientSettings.movingKey) private var movingBackground = true
    @AppStorage(CargoNeutralizer.defaultsKey) private var neutralizer = false
    @AppStorage(CargoSkipMode.introStorageKey) private var skipIntro = CargoSkipMode.button
    @AppStorage(CargoSkipMode.creditsStorageKey) private var skipCredits = CargoSkipMode.button
    @AppStorage(CargoPlaybackSubtitlePreference.storageKey) private var subtitlePreferenceValue = CargoPlaybackSubtitlePreference.system.storageValue

    /// Three groups (cargo#207). A control is here when it differs per device and a person sets it once.
    /// What acts on the screen sits next to its action. What the resident owns stays on the Mac.
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Screen Name", text: $screenNameDraft)
                        .onSubmit { Task { await model.setScreenName(screenNameDraft) } }
                    Picker("Start On", selection: $startOn) {
                        Text("Home").tag(CargoTVOSStartOn.home)
                        Text("Library").tag(CargoTVOSStartOn.library)
                    }
                    NavigationLink {
                        CargoTVOSHomeLayoutView()
                    } label: {
                        LabeledContent("Home Sections", value: CargoHomeLayout(storageValue: homeLayoutRaw).summaryText)
                    }
                    Picker("Focus Highlight", selection: $focusStyle) {
                        ForEach(CargoTVOSFocusStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Background", selection: $movingBackground) {
                        Text("Moving").tag(true)
                        Text("Plain").tag(false)
                    }
                    Picker("Titles and Posters", selection: $neutralizer) {
                        Text("Shown").tag(false)
                        Text("Hidden").tag(true)
                    }
                } header: {
                    Text("This Apple TV")
                } footer: {
                    Text("Controllers show the screen name. The moving background follows your local weather, from Open-Meteo.com.")
                }
                Section {
                    Picker("Skip Intro", selection: $skipIntro) {
                        ForEach(CargoSkipMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Skip Credits", selection: $skipCredits) {
                        ForEach(CargoSkipMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Subtitles", selection: $subtitlePreferenceValue) {
                        Text("System").tag(CargoPlaybackSubtitlePreference.system.storageValue)
                        Text("Off").tag(CargoPlaybackSubtitlePreference.off.storageValue)
                        if case .language(let code) = CargoPlaybackSubtitlePreference(storageValue: subtitlePreferenceValue) {
                            Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(subtitlePreferenceValue)
                        }
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Button shows a skip button. Auto skips and shows a short notice. Pick a subtitle language in the player.")
                }
                Section("Connection") {
                    LabeledContent(
                        "Resident",
                        value: "\(model.residentName ?? "Cargo") \u{00B7} \(model.isConnected ? CargoStatusLabel.connected.text : CargoStatusLabel.cantReach.text)"
                    )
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

/// Picks which sections appear on Apple TV Home and in what order (cargo#611).
private struct CargoTVOSHomeLayoutView: View {
    @AppStorage(CargoHomeLayout.storageKey) private var homeLayoutRaw = ""

    private var layout: CargoHomeLayout {
        CargoHomeLayout(storageValue: homeLayoutRaw)
    }

    private func update(_ mutate: (inout CargoHomeLayout) -> Void) {
        var next = layout
        mutate(&next)
        homeLayoutRaw = next.storageValue
    }

    var body: some View {
        let current = layout
        List {
            Section {
                ForEach(current.order) { section in
                    let visible = current.isVisible(section)
                    HStack(spacing: 16) {
                        Button {
                            update { $0.toggle(section) }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: visible ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(visible ? Color.accentColor : Color.secondary)
                                Text(section.title)
                                    .foregroundStyle(visible ? .primary : .secondary)
                                Spacer()
                            }
                        }
                        Button {
                            update { $0.moveUp(section) }
                        } label: {
                            Image(systemName: "arrow.up")
                        }
                        .disabled(!current.canMoveUp(section))
                        .accessibilityLabel("Move \(section.title) up")

                        Button {
                            update { $0.moveDown(section) }
                        } label: {
                            Image(systemName: "arrow.down")
                        }
                        .disabled(!current.canMoveDown(section))
                        .accessibilityLabel("Move \(section.title) down")
                    }
                }
            } header: {
                Text("Sections")
            } footer: {
                Text("Choose which shelves appear on Home and their order. Empty shelves stay hidden automatically.")
            }

            if current != .default {
                Section {
                    Button("Reset to Default") {
                        update { $0.reset() }
                    }
                }
            }
        }
        .navigationTitle("Home Sections")
    }
}
