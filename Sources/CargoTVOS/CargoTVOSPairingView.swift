import CargoRemoteKit
import SwiftUI

/// The screen an unpaired Apple TV shows. A QR code and a 6-digit code pair
/// it through a paired iPhone or the Mac. The pairing link field stays as a
/// fallback.
struct CargoTVOSPairingView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var showManual = false
    @FocusState private var pairingFieldFocused: Bool

    private var pairing: CargoTVOSCodePairing { model.codePairing }

    var body: some View {
        VStack(spacing: 36) {
            HStack(spacing: 80) {
                codePanel
                VStack(alignment: .leading, spacing: 18) {
                    Label("Cargo", systemImage: "play.rectangle.on.rectangle.fill")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(Color.cargoTVOSAccent)
                    Text(instructions)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 640, alignment: .leading)
                    statusLine
                }
            }

            if pairing.noResidentFound || showManual {
                manualPairing
            } else {
                Button("Use a Pairing Link") { showManual = true }
                    .buttonStyle(.bordered)
            }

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
        .onAppear { pairing.start(screenName: model.screenName) }
        .onDisappear { pairing.stop() }
    }

    private var instructions: String {
        if let ticket = pairing.ticket {
            "Scan the code with Cargo on your iPhone, or enter \(ticket.code) in Cargo on your Mac under Settings, Remote Access."
        } else {
            "Pair this Apple TV with your Mac. Cargo looks for it on your network."
        }
    }

    @ViewBuilder private var codePanel: some View {
        if let ticket = pairing.ticket, let image = CargoTVOSQRCode.image(for: ticket.approveLink.urlString, side: 460) {
            VStack(spacing: 22) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 460, height: 460)
                    .padding(24)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                Text(spacedCode(ticket.code))
                    .font(.system(size: 64, weight: .bold, design: .monospaced))
                Text(ticket.residentName)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 22) {
                if pairing.phase == .searching { ProgressView() }
                Image(systemName: "qrcode")
                    .font(.system(size: 160, weight: .light))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 508, height: 508)
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch pairing.phase {
        case .searching:
            if pairing.noResidentFound {
                Text("Cargo cannot find your Mac. On the Mac, open Cargo Settings, then Remote Access, and set Network to Local network. Or use a pairing link.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 640, alignment: .leading)
            } else {
                Text("Looking for your Mac…").font(.callout).foregroundStyle(.secondary)
            }
        case .choosing:
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose a Mac").font(.headline)
                ForEach(pairing.residents) { resident in
                    Button(resident.name) { pairing.choose(resident) }
                }
            }
        case .waiting:
            Text("Waiting for approval…").font(.callout).foregroundStyle(.secondary)
        case .denied:
            VStack(alignment: .leading, spacing: 12) {
                Label("This request was denied.", systemImage: "xmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
                Button("Try Again") { pairing.retry() }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: 640, alignment: .leading)
                Button("Try Again") { pairing.retry() }
            }
        case .idle:
            EmptyView()
        }
    }

    private var manualPairing: some View {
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

            Text("Create a pairing link in Cargo on your Mac, then enter it here. Cargo keeps the resident token in Apple Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 850)
        }
    }

    private func spacedCode(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}
