@preconcurrency import AVFoundation
import CargoRemoteKit
import SwiftUI

/// The sheet behind "Scan Screen Code" and "Add a Screen". It reads the QR
/// code on an Apple TV and hands the approval to the model.
struct CargoScreenScannerSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var message = "Point the camera at the QR code on your Apple TV."
    @State private var denied = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if denied {
                    ContentUnavailableView(
                        "Camera Is Off",
                        systemImage: "camera.fill",
                        description: Text("Allow camera access for Cargo in Settings, or scan the code with the Camera app.")
                    )
                } else {
                    CargoQRScannerView { text in
                        guard let link = CargoApproveScreenLink(parsing: text) else {
                            message = "This is not a Cargo screen code."
                            return false
                        }
                        dismiss()
                        Task { await model.prepareApproval(link) }
                        return true
                    } onDenied: {
                        denied = true
                    }
                    .ignoresSafeArea()
                    Text(message)
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding()
                }
            }
            .navigationTitle("Add a Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct CargoQRScannerView: UIViewControllerRepresentable {
    /// Returns true when the code was accepted and scanning should stop.
    let onCode: (String) -> Bool
    let onDenied: () -> Void

    func makeUIViewController(context: Context) -> CargoQRScannerController {
        let controller = CargoQRScannerController()
        controller.onCode = onCode
        controller.onDenied = onDenied
        return controller
    }

    func updateUIViewController(_ controller: CargoQRScannerController, context: Context) {}
}

private final class SessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.cargo.qr-scanner")

    func start() { queue.async { [session] in if !session.isRunning { session.startRunning() } } }
    func stop() { queue.async { [session] in if session.isRunning { session.stopRunning() } } }
}

private final class CargoQRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Bool)?
    var onDenied: (() -> Void)?
    private let box = SessionBox()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var finished = false
    private var lastRejected = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        Task { @MainActor [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self else { return }
            if allowed { self.configure() } else { self.onDenied?() }
        }
    }

    private func configure() {
        let session = box.session
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            onDenied?()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
        box.start()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        box.stop()
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let text = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        Task { @MainActor [weak self] in self?.accept(text) }
    }

    private func accept(_ text: String) {
        guard !finished, text != lastRejected else { return }
        if onCode?(text) == true {
            finished = true
            box.stop()
        } else {
            lastRejected = text
        }
    }
}
