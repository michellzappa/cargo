import CargoRemoteKit
import SwiftUI

// MARK: - Play control

/// The one Play control for a movie or an episode. With no screen it plays on
/// this device. With a screen it asks where. A saved position adds the choice
/// between Resume and Start from Beginning.
struct CargoPlayButton: View {
    enum Style { case card, row, menu }

    @Environment(CargoClientModel.self) private var model
    let itemID: String
    var season: Int? = nil
    var episode: Int? = nil
    var style: Style = .card
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        if model.isConnected {
            switch style {
            case .card:
                control
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .disabled(busy)
            case .row:
                control
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(busy)
            case .menu:
                control.disabled(busy)
            }
        }
    }

    @ViewBuilder
    private var control: some View {
        switch model.audienceChoice(itemID: itemID) {
        case .use(let audience):
            let position = model.playbackPosition(itemID: itemID, season: season, episode: episode, audience: audience)
            let targets = model.orderedPlayTargets
            if targets.count == 1, position == nil {
                Button { play(nil, on: .thisDevice, as: audience) } label: { label }
            } else {
                Menu { choices(audience: audience, position: position, targets: targets, remember: false) } label: { label }
            }
        case .ask:
            // A show with Together progress and no chosen audience asks here.
            // The choice becomes the default of the show.
            Menu {
                ForEach(CargoAudienceID.known, id: \.self) { audience in
                    Section(model.audienceNames.name(for: audience)) {
                        choices(
                            audience: audience,
                            position: model.playbackPosition(itemID: itemID, season: season, episode: episode, audience: audience),
                            targets: model.orderedPlayTargets, remember: true
                        )
                    }
                }
            } label: { label }
        }
    }

    @ViewBuilder
    private func choices(audience: CargoAudienceID, position: Double?, targets: [CargoPlayScreen], remember: Bool) -> some View {
        if targets.count == 1 {
            if position == nil {
                Button("Play", systemImage: "play.fill") { play(nil, on: .thisDevice, as: audience, remember: remember) }
            } else {
                resumeChoices(position, on: .thisDevice, as: audience, remember: remember)
            }
        } else {
            ForEach(targets) { screen in
                if position != nil {
                    Section(screen.name) { resumeChoices(position, on: screen.target, as: audience, remember: remember) }
                } else {
                    Button(screen.name, systemImage: screen.target == .thisDevice ? model.deviceSymbol : "tv") {
                        play(nil, on: screen.target, as: audience, remember: remember)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        let title = busy ? "Opening Player…" : "Play"
        if style == .card {
            Label(title, systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        } else {
            Label(title, systemImage: "play.fill")
        }
    }

    @ViewBuilder
    private func resumeChoices(_ position: Double?, on target: CargoPlayTarget, as audience: CargoAudienceID, remember: Bool = false) -> some View {
        if let position {
            Button(CargoPlaybackRequest.resumeTitle(position: position), systemImage: "play.fill") {
                play(position, on: target, as: audience, remember: remember)
            }
            Button("Start from Beginning", systemImage: "arrow.counterclockwise") {
                play(nil, on: target, as: audience, remember: remember)
            }
        }
    }

    private func play(_ position: Double?, on target: CargoPlayTarget, as audience: CargoAudienceID, remember: Bool = false) {
        if remember { model.setDefaultAudience(itemID: itemID, to: audience) }
        model.play(
            .init(itemID: itemID, season: season, episode: episode, startPosition: position, audience: audience),
            on: target, local: onLocal
        )
    }
}

/// Play in a long-press menu, for a title that is a movie in the Library.
/// A series plays from its episode rows.
struct CargoPlayMenuItem: View {
    let item: CargoRemoteLibraryItem?
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        if let item, item.kind == .movie {
            CargoPlayButton(itemID: item.id, style: .menu, busy: busy, onLocal: onLocal)
        }
    }
}

// MARK: - Mini player

struct CargoMiniPlayer: View {
    @Environment(CargoClientModel.self) private var model
    let player: CargoRemotePlayerState
    let onOpen: () -> Void
    @State private var haptic = 0

    private var subtitle: String {
        var parts: [String] = []
        if let season = player.season, let episode = player.episode {
            parts.append(CargoTitlePresentation.formatEpisodeCode(season: season, episode: episode))
        }
        parts.append(player.status == .loading ? "\(player.screenName), loading" : player.screenName)
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    CargoPosterImage(urlString: model.posterURL(for: player), cornerRadius: 6)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.title ?? "Now Playing")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now playing on \(player.screenName)")
            .accessibilityHint("Opens the remote")

            CargoAudienceChip(audience: player.audience ?? model.ownerAudience ?? .me, names: model.audienceNames, owner: model.ownerPerson, compact: true) { next in
                haptic += 1
                Task { await model.command(.setAudience(next), to: player) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            if player.status == .loading {
                ProgressView()
            } else {
                Button {
                    haptic += 1
                    Task { await model.command(player.status == .playing ? .pause : .resume, to: player) }
                } label: {
                    Image(systemName: player.status == .playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.status == .playing ? "Pause" : "Play")
            }
        }
        .padding(.horizontal, 12)
        .overlay(alignment: .bottom) { progressLine }
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
    }

    /// A thin line that shows how far the title has played.
    private var progressLine: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let duration = player.durationSeconds ?? 0
            let fraction = duration > 0 ? min(1, model.position(of: player, at: context.date) / duration) : 0
            GeometryReader { proxy in
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * fraction, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Remote sheet

struct CargoRemoteSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID
    @State private var dragPosition: Double?
    @State private var haptic = 0

    init(initialScreenID: UUID) {
        _selectedID = State(initialValue: initialScreenID)
    }

    private var player: CargoRemotePlayerState? {
        model.snapshot?.players.first { $0.screenID == selectedID }
    }

    var body: some View {
        VStack(spacing: 20) {
            let active = model.activePlayers
            if active.count > 1 {
                Picker("Screen", selection: $selectedID) {
                    ForEach(active) { Text($0.screenName).tag($0.screenID) }
                }
                .pickerStyle(.segmented)
            }
            if let player {
                content(player)
            } else {
                Text("Nothing is playing.")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            }
            if let error = model.playerError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
        .onAppear { model.remoteSheetOpen = true }
        .onDisappear { model.remoteSheetOpen = false }
        .onChange(of: model.activePlayers.isEmpty) { _, empty in
            if empty { dismiss() }
        }
        .onChange(of: model.activePlayers.map(\.screenID)) { _, ids in
            if !ids.contains(selectedID), let first = ids.first { selectedID = first }
        }
    }

    @ViewBuilder
    private func content(_ player: CargoRemotePlayerState) -> some View {
        VStack(spacing: 4) {
            CargoPosterImage(urlString: model.posterURL(for: player), cornerRadius: 12)
                .frame(maxHeight: 260)
            Text(player.title ?? "Now Playing")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            Text(subtitle(player))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        scrubber(player)
        HStack(spacing: 36) {
            transport("gobackward.10", "Back 10 seconds") { .skip(seconds: -10) }
            Button {
                haptic += 1
                Task { await model.command(player.status == .playing ? .pause : .resume, to: player) }
            } label: {
                if player.status == .loading {
                    ProgressView().frame(width: 64, height: 64)
                } else {
                    Image(systemName: player.status == .playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.status == .playing ? "Pause" : "Play")
            transport("goforward.30", "Forward 30 seconds") { .skip(seconds: 30) }
        }
        CargoAudienceChip(audience: player.audience ?? model.ownerAudience ?? .me, names: model.audienceNames, owner: model.ownerPerson) { next in
            haptic += 1
            Task { await model.command(.setAudience(next), to: player) }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        HStack(spacing: 12) {
            subtitleMenu(player)
            if !player.audioTracks.isEmpty { audioMenu(player) }
            if player.season != nil {
                Button("Next Episode", systemImage: "forward.end.fill") {
                    haptic += 1
                    Task { await model.command(.nextEpisode, to: player) }
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.regular)
        HStack(spacing: 12) {
            sleepMenu(player)
            moveMenu(player)
            Button("Continue Here", systemImage: "iphone") {
                haptic += 1
                dismiss()
                model.continueHere(player)
            }
            .buttonStyle(.bordered)
        }
        Spacer(minLength: 0)
        Button("Stop", systemImage: "stop.fill", role: .destructive) {
            haptic += 1
            Task { await model.command(.stop, to: player) }
        }
        .buttonStyle(.bordered)
    }

    private func subtitle(_ player: CargoRemotePlayerState) -> String {
        var parts: [String] = []
        if let season = player.season, let episode = player.episode {
            parts.append(CargoTitlePresentation.formatEpisodeCode(season: season, episode: episode))
        }
        parts.append(player.screenName)
        return parts.joined(separator: " · ")
    }

    private func transport(_ icon: String, _ label: String, _ action: () -> CargoRemotePlayerAction) -> some View {
        let built = action()
        return Button {
            haptic += 1
            if let player { Task { await model.command(built, to: player) } }
        } label: {
            Image(systemName: icon).font(.system(size: 30)).frame(width: 52, height: 52)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func scrubber(_ player: CargoRemotePlayerState) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(player.durationSeconds ?? 0, 0)
            let position = dragPosition ?? model.position(of: player, at: context.date)
            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { position }, set: { dragPosition = $0 }),
                    in: 0...max(duration, 1)
                ) { editing in
                    if !editing, let value = dragPosition {
                        haptic += 1
                        Task {
                            await model.command(.seek(seconds: value), to: player)
                            dragPosition = nil
                        }
                    }
                }
                .disabled(duration <= 0)
                HStack {
                    Text(Self.clock(position))
                    Spacer()
                    Text(duration > 0 ? "-" + Self.clock(max(0, duration - position)) : "")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func subtitleMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            Button {
                send(.setSubtitle(trackID: nil), player)
            } label: {
                Label("Off", systemImage: player.subtitleTrackID == nil ? "checkmark" : "")
            }
            ForEach(player.subtitleTracks) { track in
                Button {
                    send(.setSubtitle(trackID: track.id), player)
                } label: {
                    Label(track.label, systemImage: player.subtitleTrackID == track.id ? "checkmark" : "")
                }
            }
        } label: {
            Label("Subtitles", systemImage: "captions.bubble")
        }
        .buttonStyle(.bordered)
    }

    private func audioMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            ForEach(player.audioTracks) { track in
                Button {
                    send(.setAudio(trackID: track.id), player)
                } label: {
                    Label(track.label, systemImage: player.audioTrackID == track.id ? "checkmark" : "")
                }
            }
        } label: {
            Label("Audio", systemImage: "waveform")
        }
        .buttonStyle(.bordered)
    }

    private func sleepMenu(_ player: CargoRemotePlayerState) -> some View {
        Menu {
            ForEach(CargoSleepTimerSetting.menuChoices, id: \.self) { choice in
                Button(choice == .endOfItem ? (player.season == nil ? "End of this movie" : choice.title) : choice.title) {
                    send(.sleepTimer(choice), player)
                }
            }
            if player.sleepTimer != nil {
                Button("Turn Off", role: .destructive) { send(.sleepTimer(.off), player) }
            }
        } label: {
            TimelineView(.periodic(from: .now, by: 10)) { context in
                Label(player.sleepTimer?.label(at: context.date) ?? "Sleep Timer", systemImage: "moon.zzz")
            }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func moveMenu(_ player: CargoRemotePlayerState) -> some View {
        let targets = model.handoffTargets(from: player)
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { screen in
                    Button(screen.name, systemImage: "tv") {
                        haptic += 1
                        Task { await model.move(player, to: screen) }
                    }
                }
            } label: {
                Label("Send to", systemImage: "arrow.right.circle")
            }
            .buttonStyle(.bordered)
        }
    }

    private func send(_ action: CargoRemotePlayerAction, _ player: CargoRemotePlayerState) {
        haptic += 1
        Task { await model.command(action, to: player) }
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, total % 60)
            : String(format: "%d:%02d", minutes, total % 60)
    }
}
