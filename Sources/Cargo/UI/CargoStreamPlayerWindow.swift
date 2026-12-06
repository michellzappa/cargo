import AppKit
import AVKit

/// The Mac window that plays one resident HLS session (YouTube Play now on This Mac). A stream has no
/// file, so the Mac cannot hand it to another app as it does a library file. AVPlayerView takes the
/// session URL. A live stream has no length, so AVPlayerView shows no seek bar for it.
@MainActor
final class CargoStreamPlayerWindowController: NSObject, NSWindowDelegate {
    private static var open: [ObjectIdentifier: CargoStreamPlayerWindowController] = [:]

    private let window: NSWindow
    private let player: AVPlayer
    private var revoke: (@MainActor () -> Void)?

    /// Opens a window and starts the stream. `revoke` runs once when the window closes, so the
    /// resident ends the session.
    static func show(title: String, url: URL, revoke: @escaping @MainActor () -> Void) {
        let controller = CargoStreamPlayerWindowController(title: title, url: url, revoke: revoke)
        open[ObjectIdentifier(controller)] = controller
        controller.window.center()
        controller.window.makeKeyAndOrderFront(nil)
        controller.player.play()
    }

    private init(title: String, url: URL, revoke: @escaping @MainActor () -> Void) {
        self.revoke = revoke
        player = AVPlayer(url: url)
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
        view.player = player
        view.controlsStyle = .floating
        window = NSWindow(
            contentRect: view.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentView = view
        window.contentMinSize = NSSize(width: 320, height: 180)
        window.isReleasedWhenClosed = false
        super.init()
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        player.replaceCurrentItem(with: nil)
        let end = revoke
        revoke = nil
        end?()
        Self.open[ObjectIdentifier(self)] = nil
    }
}
