import CargoRemoteKit
import Metal
import QuartzCore
import SwiftUI
import UIKit

// The moving background of Apple TV: a slow flow of light while a person uses the TV, and a sky with a clock
// when nobody has touched the remote for a while. Both take their colour from the time of day. The flow also
// takes a little of the artwork in focus. No image and no video: a small fragment shader draws each frame.

/// The settings of the background, per Apple TV.
enum CargoTVOSAmbientSettings {
    static let movingKey = "ambientBackground"
    static let clockKey = "ambientClock"
    /// Seconds without input before the clock shows. A launch argument can shorten it for a check.
    static let idleSecondsKey = "ambientIdleSeconds"
    static let defaultIdleSeconds: Double = 180
    /// From midnight to this hour Cargo lets tvOS show its screen saver and sleep.
    static let nightEndsAtHour = 7
}

enum CargoTVOSAmbientScene: Float {
    case flow, sky
}

/// What every background view shares, so a new page continues where the last one was.
@MainActor
final class CargoTVOSAmbient {
    static let shared = CargoTVOSAmbient()

    /// No frames while a video plays.
    var isPlaying = false
    /// The idle clock covers the pages, so their flow draws nothing.
    var isCovered = false

    private var tintTarget = SIMD3<Float>(0.45, 0.38, 0.34)
    private var tintNow = SIMD3<Float>(0.45, 0.38, 0.34)
    private var lastStep = CACurrentMediaTime()
    private let start = CACurrentMediaTime()
    private var tints: [URL: SIMD3<Float>] = [:]

    /// The artwork in focus lends the flow its colour.
    func focus(_ url: URL?) {
        guard let url else { return }
        if let tint = tints[url] {
            tintTarget = tint
        } else if let image = CargoArtworkStore.shared.cached(url)?.cgImage, let tint = Self.colour(of: image) {
            tints[url] = tint
            tintTarget = tint
        }
    }

    /// Seconds since launch, kept small so a `Float` stays exact.
    var time: Float { Float((CACurrentMediaTime() - start).truncatingRemainder(dividingBy: 20_000)) }

    /// The tint of this frame, eased towards the artwork in focus.
    func tint() -> SIMD3<Float> {
        let now = CACurrentMediaTime()
        let step = Float(min(1, (now - lastStep) * 1.6))
        lastStep = now
        tintNow += (tintTarget - tintNow) * step
        return tintNow
    }

    /// The hour of the day with a fraction, such as 17.5.
    static func hour(_ date: Date = Date(), calendar: Calendar = .current) -> Float {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Float(parts.hour ?? 12) + Float(parts.minute ?? 0) / 60 + Float(parts.second ?? 0) / 3600
    }

    private static let keys: [(hour: Float, colours: [UInt32])] = [
        (0, [0x05060f, 0x10142b, 0x3a4a8c]),
        (5, [0x0b1026, 0x2c2346, 0x8a5a8c]),
        (7, [0x2b3f6e, 0xc4685a, 0xffc27a]),
        (10, [0x24558f, 0x5f97bd, 0xffe2a8]),
        (13, [0x1b5a9c, 0x4fa0c4, 0xeaf6ff]),
        (17, [0x2a4a80, 0xb0785a, 0xffc066]),
        (19.5, [0x2a1d4a, 0xb8435a, 0xff8a4a]),
        (21.5, [0x0d1130, 0x3a2458, 0x9a5a9a]),
        (24, [0x05060f, 0x10142b, 0x3a4a8c])
    ]

    /// The base, middle and light colour of an hour.
    static func palette(hour: Float) -> [SIMD3<Float>] {
        let next = keys.firstIndex { $0.hour > hour } ?? keys.count - 1
        let low = keys[max(0, next - 1)], high = keys[max(1, next)]
        let share = max(0, min(1, (hour - low.hour) / (high.hour - low.hour)))
        return zip(low.colours, high.colours).map { a, b in rgb(a) + (rgb(b) - rgb(a)) * share }
    }

    private static func rgb(_ value: UInt32) -> SIMD3<Float> {
        SIMD3(Float(value >> 16 & 0xff), Float(value >> 8 & 0xff), Float(value & 0xff)) / 255
    }

    /// The average of a small copy of the image. Coloured pixels count more than grey ones.
    private static func colour(of image: CGImage) -> SIMD3<Float>? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var sum = SIMD3<Float>(repeating: 0)
        var total: Float = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let colour = SIMD3(Float(pixels[index]), Float(pixels[index + 1]), Float(pixels[index + 2])) / 255
            let weight = colour.max() - colour.min() + 0.05
            sum += colour * weight
            total += weight
        }
        return total > 0 ? sum / total : nil
    }
}

/// The Metal objects, made once. The shader compiles on the Apple TV at the first use, so the build needs
/// no Metal toolchain. With no Metal device or a failed compile, the plain background stays.
@MainActor
private final class CargoTVOSAmbientRenderer {
    static let shared = CargoTVOSAmbientRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "ambientVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "ambientFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Cargo ambient shader failed: %@", String(describing: error))
            return nil
        }
        self.device = device
        self.queue = queue
    }

    func draw(into layer: CAMetalLayer, scene: CargoTVOSAmbientScene, shade: Float) {
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let ambient = CargoTVOSAmbient.shared
        let hour = CargoTVOSAmbient.hour()
        let palette = CargoTVOSAmbient.palette(hour: hour)
        let tint = ambient.tint()
        var values: [SIMD4<Float>] = palette.map { SIMD4($0.x, $0.y, $0.z, 1) }
        values.append(SIMD4(tint.x, tint.y, tint.z, 1))
        values.append(SIMD4(ambient.time + 40, hour, scene.rawValue, shade))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&values, length: MemoryLayout<SIMD4<Float>>.stride * values.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Out { float4 position [[position]]; float2 uv; };

    vertex Out ambientVertex(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        Out out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = p;
        return out;
    }

    static float hash(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
    }

    static float fbm(float2 p) {
        float value = 0.0, amplitude = 0.5;
        for (int i = 0; i < 5; i++) {
            value += amplitude * noise(p);
            p = p * 2.03 + float2(1.7, 9.2);
            amplitude *= 0.5;
        }
        return value;
    }

    fragment float4 ambientFragment(Out in [[stage_in]], constant float4 *u [[buffer(0)]]) {
        float2 uv = in.uv;
        float2 p = uv * float2(1.7778, 1.0);
        float3 c0 = u[0].rgb, c1 = u[1].rgb, c2 = u[2].rgb, tint = u[3].rgb;
        float T = u[4].x, H = u[4].y, scene = u[4].z, shade = u[4].w;
        float3 col;
        if (scene < 0.5) {
            float3 a = mix(c0, tint * 0.28, 0.6), b = mix(c1, tint * 0.75, 0.6), light = mix(c2, tint * 1.25, 0.45);
            float2 q = float2(fbm(p * 1.3 + T * 0.045), fbm(p * 1.3 + float2(5.2, 1.3) - T * 0.038));
            float r = fbm(p * 1.1 + 2.2 * q + T * 0.02);
            col = mix(a, b, smoothstep(0.28, 0.78, r));
            float band = fbm(float2(p.x * 0.9, p.y * 2.6) + q * 2.2 + float2(T * 0.03, 0.0));
            col += light * pow(smoothstep(0.46, 0.84, band), 2.0) * 0.75;
        } else {
            col = mix(c1, c0, smoothstep(0.12, 0.95, uv.y));
            bool day = H >= 6.0 && H < 20.0;
            float along = day ? (H - 6.0) / 14.0 : fmod(H + 4.0, 24.0) / 10.0;
            float2 body = float2(mix(0.08, 0.92, along) * 1.7778, 0.30 + 0.55 * sin(3.14159 * along));
            float d = distance(p, body);
            float night = 1.0 - smoothstep(5.0, 7.5, H) * (1.0 - smoothstep(18.5, 21.0, H));
            float2 cell = floor(p * 150.0);
            float star = step(0.9965, hash(cell)) * (0.6 + 0.4 * sin(T * 0.9 + hash(cell + 3.0) * 40.0));
            col += float3(star) * night * smoothstep(0.25, 0.7, uv.y);
            if (day) {
                col += c2 * exp(-d * 5.5) * 0.55;
                col = mix(col, mix(c2, float3(1.0), 0.5), 1.0 - smoothstep(0.050, 0.055, d));
            } else {
                col += float3(0.55, 0.62, 0.85) * exp(-d * 9.0) * 0.35;
                float moon = (1.0 - smoothstep(0.036, 0.040, d)) * smoothstep(0.030, 0.040, distance(p, body + float2(0.020, 0.012)));
                col = mix(col, float3(0.93, 0.94, 1.0), moon);
            }
            float cloud = smoothstep(0.50, 0.86, fbm(float2(p.x * 1.6 - T * 0.025, p.y * 4.2)));
            col = mix(col, mix(c1, c2, 0.55) * (1.0 - night * 0.55), cloud * 0.55 * smoothstep(0.22, 0.5, uv.y));
            for (int i = 0; i < 3; i++) {
                float k = float(i);
                float ridge = 0.30 - 0.085 * k + 0.11 * (fbm(float2(p.x * (1.4 + k * 0.7) + k * 7.3 + T * 0.002 * (k + 1.0), k)) - 0.5);
                col = mix(col, mix(c1, c0, 0.4 + 0.3 * k) * (0.60 - 0.17 * k), 1.0 - smoothstep(ridge, ridge + 0.003, uv.y));
            }
        }
        // A scrim under the rows, strongest at the bottom, so titles stay readable.
        float under = uv.y < 0.38 ? mix(0.62, 0.16, uv.y / 0.38) : mix(0.16, 0.0, (uv.y - 0.38) / 0.62);
        col = mix(col, float3(0.031, 0.031, 0.043), under * shade);
        col += (hash(in.position.xy) - 0.5) / 128.0;
        return float4(col, 1.0);
    }
    """
}

/// A layer that draws the scene while it is on screen. A page that leaves the window draws nothing.
private final class CargoTVOSAmbientLayerView: UIView {
    override static var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    private var link: CADisplayLink?
    var scene = CargoTVOSAmbientScene.flow
    var shade: Float = 1
    var animates = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        guard let renderer = CargoTVOSAmbientRenderer.shared, let metalLayer else { return }
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        // The motion is slow. Reduce Motion keeps one still picture and follows the clock.
        let rate: Float = animates ? 20 : 1
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The flow is soft, so a small picture scaled up costs little. The sky has thin edges and stars.
        metalLayer?.drawableSize = scene == .flow ? CGSize(width: 640, height: 360) : CGSize(width: 1280, height: 720)
        step()
    }

    /// False for a page that the window holds but does not show.
    private var isOnScreen: Bool {
        guard let window else { return false }
        var view: UIView? = self
        while let current = view {
            if current.isHidden || current.alpha < 0.01 { return false }
            view = current.superview
        }
        return window.bounds.intersects(convert(bounds, to: window))
    }

    @objc private func step() {
        let ambient = CargoTVOSAmbient.shared
        guard !bounds.isEmpty, !ambient.isPlaying, !(ambient.isCovered && scene == .flow), isOnScreen,
              let metalLayer, let renderer = CargoTVOSAmbientRenderer.shared else { return }
        renderer.draw(into: metalLayer, scene: scene, shade: shade)
    }
}

struct CargoTVOSAmbientView: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scene: CargoTVOSAmbientScene
    var shade: Float = 1

    func makeUIView(context: Context) -> UIView {
        let view = CargoTVOSAmbientLayerView(frame: .zero)
        view.backgroundColor = UIColor(CargoTVOSTheme.background)
        view.scene = scene
        view.shade = shade
        view.animates = !reduceMotion
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// The background of a whole screen: the flow, or the plain color when the person picks Plain.
struct CargoTVOSBackground: View {
    @AppStorage(CargoTVOSAmbientSettings.movingKey) private var isMoving = true

    var body: some View {
        if isMoving {
            CargoTVOSAmbientView(scene: .flow)
        } else {
            CargoTVOSTheme.background
        }
    }
}

// MARK: The idle clock

/// Shows the sky and the time after a while with no input. Any button or swipe closes it, and the press does
/// nothing else. While it may show, Cargo holds off the tvOS screen saver, except at night.
struct CargoTVOSIdleClock: ViewModifier {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(CargoTVOSAmbientSettings.clockKey) private var isOn = true
    @State private var lastInput = Date()
    @State private var isShown = false

    private var isPlaying: Bool { model.playbackSession != nil }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isShown) {
                CargoTVOSClockScreen { close() }
            }
            .background(CargoTVOSInputWatcher { lastInput = Date() })
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
                lastInput = Date()
            }
            .onChange(of: isPlaying, initial: true) { _, playing in
                CargoTVOSAmbient.shared.isPlaying = playing
                lastInput = Date()
                if playing { isShown = false }
            }
            .onChange(of: isShown) { _, shown in CargoTVOSAmbient.shared.isCovered = shown }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { lastInput = Date() } else { isShown = false }
            }
            .task(id: "\(isOn) \(isPlaying) \(scenePhase == .active)") { await watch() }
    }

    private func close() {
        lastInput = Date()
        isShown = false
    }

    private func watch() async {
        let stored = UserDefaults.standard.double(forKey: CargoTVOSAmbientSettings.idleSecondsKey)
        let limit = stored > 0 ? stored : CargoTVOSAmbientSettings.defaultIdleSeconds
        while !Task.isCancelled {
            let isDay = Calendar.current.component(.hour, from: Date()) >= CargoTVOSAmbientSettings.nightEndsAtHour
            let mayShow = isOn && isDay && !isPlaying && scenePhase == .active
            // The video player manages the idle timer itself.
            if !isPlaying { UIApplication.shared.isIdleTimerDisabled = mayShow }
            if !mayShow {
                isShown = false
            } else if !isShown, Date().timeIntervalSince(lastInput) >= limit {
                isShown = true
            }
            try? await Task.sleep(for: .seconds(min(5, limit)))
        }
    }
}

private struct CargoTVOSClockScreen: View {
    let close: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CargoTVOSAmbientView(scene: .sky, shade: 0.15)
                .ignoresSafeArea()
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 0) {
                    Text(context.date, format: Date.VerbatimFormatStyle(
                        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                        locale: Locale(identifier: "en_GB"), timeZone: .current, calendar: .current
                    ))
                    .font(.system(size: 170, weight: .thin))
                    .monospacedDigit()
                    Text(context.date, format: .iso8601.year().month().day().dateSeparator(.dash))
                        .font(.title3)
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 14, y: 2)
                // The clock moves a little over minutes, so no pixel holds it all day.
                .offset(
                    x: 30 * sin(context.date.timeIntervalSinceReferenceDate / 240),
                    y: 20 * cos(context.date.timeIntervalSinceReferenceDate / 310)
                )
            }
            .padding(40)
        }
        .focusable()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onTapGesture(perform: close)
        .onMoveCommand { _ in close() }
        .onExitCommand(perform: close)
        .onPlayPauseCommand(perform: close)
    }
}

/// Reports every remote press and touch in the window without taking it, so a person who reads or
/// scrolls slowly counts as active.
private struct CargoTVOSInputWatcher: UIViewRepresentable {
    let onInput: () -> Void

    final class Recognizer: UIGestureRecognizer {
        var onInput: (() -> Void)?

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            onInput?()
            state = .failed
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            onInput?()
            state = .failed
        }
    }

    final class Host: UIView {
        let recognizer = Recognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.recognizer.cancelsTouchesInView = false
        host.recognizer.delaysTouchesEnded = false
        host.recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        host.recognizer.onInput = onInput
        return host
    }

    func updateUIView(_ uiView: Host, context: Context) {
        uiView.recognizer.onInput = onInput
    }
}
