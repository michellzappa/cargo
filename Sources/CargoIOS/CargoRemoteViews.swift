import CargoRemoteKit
import SwiftUI

// MARK: - Play controls

/// One primary "Play on <screen>" button and a menu for the other screens.
/// Used on the title card, on episode rows and (as menu items) on long-press.
struct CargoPlayControls: View {
    enum Style { case card, row }

    @Environment(CargoClientModel.self) private var model
    let itemID: String
    var season: Int? = nil
    var episode: Int? = nil
    var style: Style = .card
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        if model.isConnected {
            let target = model.currentTarget
            let name = model.name(of: target)
            let position = model.playbackPosition(itemID: itemID, season: season, episode: episode)
            if let position {
                button(CargoPlaybackRequest.resumeTitle(position: position), icon: "play.fill") {
                    play(position, on: target)
                }
                button("Start from Beginning", icon: "arrow.counterclockwise") {
                    play(nil, on: target)
                }
            } else {
                button(busy ? "Opening Player…" : "Play on \(name)", icon: "play.fill") {
                    play(nil, on: target)
                }
            }
            let hasOthers = model.playTargets.contains { $0.target != target }
            if hasOthers || model.infuseAvailable(itemID: itemID) || model.hasNoScreens {
                Menu {
                    CargoPlayMenuItems(
                        itemID: itemID, season: season, episode: episode,
                        includeCurrent: false, onLocal: onLocal
                    )
                } label: {
                    menuLabel(position == nil ? nil : name)
                }
                .disabled(busy)
                .accessibilityLabel("Choose screen")
            }
        }
    }

    private func play(_ position: Double?, on target: CargoPlayTarget) {
        model.play(
            .init(itemID: itemID, season: season, episode: episode, startPosition: position),
            on: target, local: onLocal
        )
    }

    @ViewBuilder
    private func button(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        switch style {
        case .card:
            Button(action: action) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            }
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .modifier(CargoCardButtonStyle())
            .disabled(busy)
        case .row:
            Button(title, systemImage: icon, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busy)
        }
    }

    @ViewBuilder
    private func menuLabel(_ name: String?) -> some View {
        switch style {
        case .card:
            Label(name ?? "Screens", systemImage: "tv")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .modifier(CargoCardButtonStyle())
        case .row:
            Label(name ?? "Screens", systemImage: "tv")
                .font(.footnote.weight(.semibold))
        }
    }
}

private struct CargoCardButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// Menu entries for every screen. Long-press menus use all screens. The
/// controls menu leaves out the current screen, which has its own button.
struct CargoPlayMenuItems: View {
    @Environment(CargoClientModel.self) private var model
    let itemID: String
    var season: Int? = nil
    var episode: Int? = nil
    var includeCurrent = true
    let onLocal: (CargoPlaybackRequest) -> Void

    var body: some View {
        let current = model.currentTarget
        let position = model.playbackPosition(itemID: itemID, season: season, episode: episode)
        let targets = model.playTargets
            .filter { includeCurrent || $0.target != current }
            .sorted { ($0.target == current ? 0 : 1) < ($1.target == current ? 0 : 1) }
        ForEach(targets) { screen in
            if let position {
                Section(screen.name) {
                    Button(CargoPlaybackRequest.resumeTitle(position: position), systemImage: "play.fill") {
                        play(position, on: screen.target)
                    }
                    Button("Start from Beginning", systemImage: "arrow.counterclockwise") {
                        play(nil, on: screen.target)
                    }
                }
            } else {
                Button("Play on \(screen.name)", systemImage: screen.target == .thisDevice ? "iphone" : "tv") {
                    play(nil, on: screen.target)
                }
            }
        }
        if model.hasNoScreens {
            Button("Add a Screen", systemImage: "qrcode.viewfinder") {
                model.showScreenScanner = true
            }
        }
        if model.infuseAvailable(itemID: itemID) {
            Button("Infuse on Apple TV", systemImage: "appletv") {
                if let season, let episode {
                    Task { await model.execute(.playLibraryEpisode(id: itemID, season: season, episode: episode)) }
                } else {
                    Task { await model.execute(.playLibraryItem(id: itemID)) }
                }
            }
        }
    }

    private func play(_ position: Double?, on target: CargoPlayTarget) {
        model.play(
            .init(itemID: itemID, season: season, episode: episode, startPosition: position),
            on: target, local: onLocal
        )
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
        VStack(spacing: 4) {
            if let error = model.playerError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            HStack(spacing: 12) {
                Button(action: onOpen) {
                    HStack(spacing: 12) {
                        CargoPosterImage(urlString: model.posterURL(for: player), cornerRadius: 6)
                            .frame(width: 34)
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

                if player.status == .loading {
                    ProgressView()
                } else {
                    Button {
                        haptic += 1
                        Task { await model.command(player.status == .playing ? .pause : .resume, to: player) }
                    } label: {
                        Image(systemName: player.status == .playing ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.status == .playing ? "Pause" : "Play")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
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
