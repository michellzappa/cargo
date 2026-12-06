import AppKit
import CargoRemoteKit

/// Text helpers for Now Playing on the Mac.
enum CargoNowPlayingFormat {
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, total % 60)
            : String(format: "%d:%02d", minutes, total % 60)
    }

    /// "12:30 / 45:00", or just the position when the length is unknown.
    static func progress(of screen: CargoRemotePlayerState, at date: Date = Date()) -> String {
        let position = CargoHandoff.estimatedPosition(of: screen, at: date)
        guard let duration = screen.durationSeconds, duration > 0 else { return clock(position) }
        return "\(clock(position)) / \(clock(duration))"
    }

    static func title(of screen: CargoRemotePlayerState) -> String {
        var title = screen.title ?? "Now Playing"
        if let season = screen.season, let episode = screen.episode {
            title += " · " + CargoTitlePresentation.formatEpisodeCode(season: season, episode: episode)
        }
        return title
    }
}

/// The Now Playing controls at the bottom of the main window's sidebar. It
/// reads the state once a second and reports the playing title, or nil when
/// no screen plays, so its fold section can show or hide.
@MainActor
final class CargoNowPlayingView: NSStackView {
    private let coordinator: CargoCoordinator
    private let titleLabel = Theme.label(style: .rowTitle)
    private let detailLabel = Theme.label(style: .detail)
    private let progressBar = CargoProgressBar()
    private let backButton = NSButton()
    private let toggleButton = NSButton()
    private let forwardButton = NSButton()
    private let moreButton = NSButton()
    private var screen: CargoRemotePlayerState?
    private var timer: Timer?
    /// The title that plays, or nil when no screen plays. Called on change only.
    var onTitleChange: ((String?) -> Void)?
    private var reportedTitle: String??

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        translatesAutoresizingMaskIntoConstraints = false

        configure(backButton, symbol: "gobackward.10", label: "Back 10 seconds", action: #selector(back))
        configure(toggleButton, symbol: "pause.fill", label: "Pause", action: #selector(toggle))
        configure(forwardButton, symbol: "goforward.30", label: "Forward 30 seconds", action: #selector(forward))
        configure(moreButton, symbol: "ellipsis.circle", label: "More Now Playing actions", action: #selector(showMore))
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [backButton, toggleButton, forwardButton, spacer, moreButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        for view in [titleLabel, detailLabel, progressBar, buttons] { addArrangedSubview(view) }
        for view in [titleLabel, detailLabel, progressBar, buttons] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        refresh()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = Theme.symbol(symbol, pointSize: 13)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func refresh() {
        guard window?.isVisible ?? false else { return }
        guard let current = coordinator.nowPlayingScreen else {
            screen = nil
            report(nil)
            return
        }
        screen = current
        let title = CargoNowPlayingFormat.title(of: current)
        report(title)
        titleLabel.stringValue = title
        detailLabel.stringValue = "\(current.screenName) · \(CargoNowPlayingFormat.progress(of: current))"
        let duration = current.durationSeconds ?? 0
        progressBar.fraction = duration > 0 ? CargoHandoff.estimatedPosition(of: current, at: Date()) / duration : 0
        let playing = current.status == .playing
        toggleButton.image = Theme.symbol(playing ? "pause.fill" : "play.fill", pointSize: 13)
        toggleButton.setAccessibilityLabel(playing ? "Pause" : "Play")
        toggleButton.isEnabled = current.status != .loading
    }

    private func report(_ title: String?) {
        guard reportedTitle != .some(title) else { return }
        reportedTitle = .some(title)
        onTitleChange?(title)
    }

    @objc private func back() { send(.skip(seconds: -10)) }
    @objc private func forward() { send(.skip(seconds: 30)) }
    @objc private func toggle() {
        guard let screen else { return }
        send(screen.status == .playing ? .pause : .resume)
    }

    @objc private func showMore() {
        guard let screen else { return }
        let menu = NSMenu()
        coordinator.nowPlayingMenuItems(for: screen).forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height + 2), in: moreButton)
    }

    private func send(_ action: CargoRemotePlayerAction) {
        guard let screen else { return }
        coordinator.runPlayerAction(action, on: screen)
    }
}
