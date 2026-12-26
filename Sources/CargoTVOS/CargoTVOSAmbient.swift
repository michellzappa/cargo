import CargoRemoteKit
import CoreLocation
import Metal
import QuartzCore
import SwiftUI
import UIKit

// The moving background of Apple TV: a slow flow of light behind every screen. It follows the sun, the
// season and the weather (`CargoAmbientScenery`), and takes a little colour from the artwork in focus.
// No image and no video: a small fragment shader draws each frame.

/// The setting of the background, per Apple TV.
enum CargoTVOSAmbientSettings {
    static let movingKey = "ambientBackground"
}

/// What every background view shares, so a new page continues where the last one was.
@MainActor
final class CargoTVOSAmbient {
    static let shared = CargoTVOSAmbient()

    /// No frames while a video plays.
    var isPlaying = false

    private var tintTarget = SIMD3<Float>(0.45, 0.38, 0.34)
    private var tintNow = SIMD3<Float>(0.45, 0.38, 0.34)
    private var lastStep = CACurrentMediaTime()
    private var lastMove = CACurrentMediaTime()
    private let start = CACurrentMediaTime()
    private var tints: [URL: SIMD3<Float>] = [:]
    private var pendingTints: Set<URL> = []
    private var focusedURL: URL?
    private var phase = 40.0
    private var fetched: (weather: CargoAmbientWeather, date: Date)?
    private var nextFetch = Date.distantPast

    private static let weatherKey = "ambientWeatherReading"
    /// `-ambientWeather rain` and `-ambientDate 2026-07-15T21:00` show one scene at once.
    private let forcedWeather = UserDefaults.standard.string(forKey: "ambientWeather").flatMap(CargoAmbientWeather.named)
    private let dateShift: TimeInterval = {
        guard let text = UserDefaults.standard.string(forKey: "ambientDate") else { return 0 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.date(from: text)?.timeIntervalSinceNow ?? 0
    }()

    private let locator = CargoTVOSAmbientLocator()

    private struct Reading: Codable {
        var weather: CargoAmbientWeather
        var date: Date
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.weatherKey),
           let reading = try? JSONDecoder().decode(Reading.self, from: data) {
            fetched = (reading.weather, reading.date)
        }
    }

    /// Where this Apple TV is. The weather of another place is dropped.
    var place: CargoAmbientPlace {
        locator.start { [weak self] in
            self?.fetched = nil
            self?.nextFetch = .distantPast
        }
        return locator.place
    }

    /// The moment the background shows.
    var now: Date { Date().addingTimeInterval(dateShift) }

    /// The last reading, while it is under three hours old. Asks for a new one every half hour.
    func weather() -> CargoAmbientWeather {
        if let forcedWeather { return forcedWeather }
        if Date() >= nextFetch { fetchWeather() }
        guard let fetched, Date().timeIntervalSince(fetched.date) < 3 * 3600 else { return .calm }
        return fetched.weather
    }

    private func fetchWeather() {
        // A failed call tries again in five minutes.
        nextFetch = Date().addingTimeInterval(300)
        let place = place
        Task {
            let request = URLRequest(url: CargoAmbientScenery.weatherURL(place), timeoutInterval: 15)
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let weather = CargoAmbientWeather.parse(data), place == locator.place else { return }
            fetched = (weather, Date())
            nextFetch = Date().addingTimeInterval(1800)
            if let data = try? JSONEncoder().encode(Reading(weather: weather, date: Date())) {
                UserDefaults.standard.set(data, forKey: Self.weatherKey)
            }
        }
    }

    /// How far the flow has moved: very slowly, a little faster in wind, with no jump when the wind changes.
    func flow(wind: Float) -> Float {
        let now = CACurrentMediaTime()
        phase = (phase + min(1, now - lastMove) * 0.14 * Double(1 + 0.5 * wind)).truncatingRemainder(dividingBy: 20_000)
        lastMove = now
        return Float(phase)
    }

    /// The artwork in focus lends the flow its colour.
    func focus(_ url: URL?) {
        focusedURL = url
        guard let url else { return }
        if let tint = tints[url] {
            tintTarget = tint
        } else if !pendingTints.contains(url), let image = CargoArtworkStore.shared.cached(url)?.cgImage {
            pendingTints.insert(url)
            Task.detached(priority: .utility) {
                let tint = Self.colour(of: image)
                await MainActor.run {
                    let ambient = CargoTVOSAmbient.shared
                    ambient.pendingTints.remove(url)
                    guard let tint else { return }
                    ambient.tints[url] = tint
                    if ambient.focusedURL == url {
                        ambient.tintTarget = tint
                    }
                }
            }
        }
    }

    /// Seconds since launch, kept small so a `Float` stays exact.
    var time: Float { Float((CACurrentMediaTime() - start).truncatingRemainder(dividingBy: 20_000)) }

    /// The tint of this frame, eased towards the artwork in focus.
    func tint() -> SIMD3<Float> {
        let now = CACurrentMediaTime()
        let step = Float(min(1, (now - lastStep) * 0.4))
        lastStep = now
        tintNow += (tintTarget - tintNow) * step
        return tintNow
    }

    /// The average of a small copy of the image. Coloured pixels count more than grey ones.
    nonisolated private static func colour(of image: CGImage) -> SIMD3<Float>? {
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

/// The place of this Apple TV, asked once per launch and rounded before it is kept. Amsterdam stands in
/// until there is a location, and when the person says no.
@MainActor
private final class CargoTVOSAmbientLocator: NSObject, @preconcurrency CLLocationManagerDelegate {
    private static let key = "ambientPlace"

    private(set) var place: CargoAmbientPlace = .amsterdam
    private var manager: CLLocationManager?
    private var onMove: () -> Void = {}

    override init() {
        super.init()
        if let pair = UserDefaults.standard.array(forKey: Self.key) as? [Double], pair.count == 2 {
            place = CargoAmbientPlace(latitude: pair[0], longitude: pair[1])
        }
    }

    func start(onMove: @escaping () -> Void) {
        guard manager == nil else { return }
        self.onMove = onMove
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        self.manager = manager
        // The delegate hears of the current permission at once.
        manager.delegate = self
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        default: move(to: nil)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        move(to: CargoAmbientPlace(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        NSLog("Cargo ambient location failed: %@", String(describing: error))
    }

    private func move(to found: CargoAmbientPlace?) {
        if let found {
            UserDefaults.standard.set([found.latitude, found.longitude], forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
        let next = found ?? .amsterdam
        guard next != place else { return }
        place = next
        onMove()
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
    private var cachedScenery: (at: CFTimeInterval, place: CargoAmbientPlace, palette: [SIMD3<Float>], sun: CargoAmbientSun, spot: SIMD2<Float>)?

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

    func draw(into layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let ambient = CargoTVOSAmbient.shared
        let place = ambient.place
        let nowTick = CACurrentMediaTime()
        let scenery: (palette: [SIMD3<Float>], sun: CargoAmbientSun, spot: SIMD2<Float>)
        if let cached = cachedScenery, cached.place == place, nowTick - cached.at < 10 {
            scenery = (cached.palette, cached.sun, cached.spot)
        } else {
            let date = ambient.now
            let palette = CargoAmbientScenery.palette(date, at: place)
            let sun = CargoAmbientScenery.sun(date, at: place)
            let spot = sun.screenPosition(at: place)
            cachedScenery = (nowTick, place, palette, sun, spot)
            scenery = (palette, sun, spot)
        }
        let palette = scenery.palette
        let sun = scenery.sun
        let spot = scenery.spot
        let weather = ambient.weather()
        let tint = ambient.tint()
        var values: [SIMD4<Float>] = palette.map { SIMD4($0.x, $0.y, $0.z, 1) }
        values.append(SIMD4(tint.x, tint.y, tint.z, 1))
        values.append(SIMD4(ambient.flow(wind: weather.wind), ambient.time, 0, 0))
        values.append(SIMD4(weather.cloud, weather.rain, weather.snow, weather.fog))
        values.append(SIMD4(spot.x, spot.y, sun.visibility, max(0, min(1, sun.elevation / 30))))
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

    static float rain(float2 uv, float T, float scale, float speed) {
        float2 g = float2(uv.x * 1.7778 - uv.y * 0.14, uv.y) * float2(scale, scale * 0.09);
        float column = floor(g.x);
        float y = g.y + T * speed + hash(float2(column, 3.1)) * 7.0;
        float drop = step(0.7, hash(float2(column, floor(y))));
        float fy = fract(y);
        return drop * smoothstep(0.2, 0.0, abs(fract(g.x) - 0.5)) * smoothstep(0.0, 0.3, fy) * smoothstep(1.0, 0.4, fy);
    }

    static float snow(float2 uv, float T, float cells, float speed) {
        float2 p = float2(uv.x * 1.7778, uv.y) * cells;
        p.y += T * speed;
        p.x += sin(p.y * 0.7 + T * 0.1) * 0.35;
        float2 c = floor(p), f = fract(p) - 0.5;
        float2 off = float2(hash(c), hash(c + 7.3)) - 0.5;
        return step(0.55, hash(c + 3.7)) * smoothstep(0.13, 0.03, length(f - off * 0.6));
    }

    fragment float4 ambientFragment(Out in [[stage_in]], constant float4 *u [[buffer(0)]]) {
        float2 uv = in.uv;
        float2 p = uv * float2(1.7778, 1.0);
        float3 c0 = u[0].rgb, c1 = u[1].rgb, c2 = u[2].rgb, tint = u[3].rgb;
        float T = u[4].x, clock = u[4].y;
        float cloud = u[5].x, wet = u[5].y, white = u[5].z, fog = u[5].w;
        // The hour and the season lead. The artwork only leans the colour.
        float3 a = mix(c0, tint * 0.28, 0.35), b = mix(c1, tint * 0.75, 0.35), light = mix(c2, tint * 1.25, 0.25);
        float2 q = float2(fbm(p * 1.3 + T * 0.045), fbm(p * 1.3 + float2(5.2, 1.3) - T * 0.038));
        float r = fbm(p * 1.1 + 2.2 * q + T * 0.02);
        float3 col = mix(a, b, smoothstep(0.28, 0.78, r));
        float band = fbm(float2(p.x * 0.9, p.y * 2.6) + q * 2.2 + float2(T * 0.03, 0.0));
        col += light * pow(smoothstep(0.46, 0.84, band), 2.0) * 0.75 * (1.0 - 0.75 * cloud);
        // Cloud drains the colour and lays soft banks over the flow.
        float luma = dot(col, float3(0.299, 0.587, 0.114));
        col = mix(col, float3(luma) * float3(0.94, 0.99, 1.08), cloud * 0.55);
        float bank = smoothstep(0.42, 0.8, fbm(float2(p.x * 1.2 + T * 0.014, p.y * 2.4) + q));
        float3 pale = float3(dot(mix(b, light, 0.4), float3(0.333)));
        col = mix(col, pale, bank * cloud * 0.4);
        if (fog > 0.0) {
            float mist = 0.4 + 0.45 * fbm(p * 0.8 + float2(T * 0.02, 0.0));
            col = mix(col, pale * 0.9 + 0.05, fog * mist * (1.0 - 0.35 * uv.y));
        }
        // The sun: orange near the horizon, pale when high. Cloud and fog hide the disc and keep a faint glow.
        float4 sun = u[6];
        float away = length((uv - sun.xy) * float2(1.7778, 1.0));
        float3 warm = mix(float3(1.0, 0.58, 0.24), float3(1.0, 0.96, 0.86), sun.w);
        float open = (1.0 - 0.9 * cloud) * (1.0 - 0.8 * fog) * sun.z;
        col += warm * (exp(-away * away * 22.0) * 0.42 + exp(-away * 3.0) * 0.2) * max(open, 0.22 * sun.z);
        col = mix(col, mix(warm, float3(1.0, 0.97, 0.93), 0.55), smoothstep(0.074, 0.03, away) * open);
        if (wet > 0.0) {
            float drops = rain(uv, clock, 70.0, 1.4) + rain(uv + 0.37, clock, 110.0, 1.0) * 0.6;
            col += float3(0.55, 0.68, 0.85) * drops * wet * 0.4;
        }
        if (white > 0.0) {
            float flakes = snow(uv, clock, 11.0, 0.16) + snow(uv + 0.21, clock, 19.0, 0.22) * 0.55;
            col = mix(col, float3(0.92, 0.94, 1.0), saturate(flakes * white * 0.8));
        }
        // A scrim under the rows, strongest at the bottom, so titles stay readable.
        float under = uv.y < 0.38 ? mix(0.62, 0.16, uv.y / 0.38) : mix(0.16, 0.0, (uv.y - 0.38) / 0.62);
        col = mix(col, float3(0.031, 0.031, 0.043), under);
        col += (hash(in.position.xy) - 0.5) / 128.0;
        return float4(col, 1.0);
    }
    """
}

/// A layer that draws the scene while it is on screen. A page that leaves the window draws nothing.
/// Only the topmost visible layer draws, so stacked screens never run multiple Metal shaders at once.
private final class CargoTVOSAmbientLayerView: UIView {
    override static var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    private struct WeakLayer { weak var view: CargoTVOSAmbientLayerView? }
    private static var attached: [WeakLayer] = []

    private var link: CADisplayLink?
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
        Self.attached.removeAll { $0.view == nil || $0.view === self }
        guard window != nil else { return }
        Self.attached.append(WeakLayer(view: self))
        let link = CADisplayLink(target: self, selector: #selector(step))
        // The motion is slow. Reduce Motion keeps one still picture and follows the clock.
        // Default run loop mode lets scrolling and focus animations take priority over background frames.
        let rate: Float = animates ? 20 : 1
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .default)
        self.link = link
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The flow is soft, so a small picture scaled up costs little.
        metalLayer?.drawableSize = CGSize(width: 640, height: 360)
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

    private var isTopmostVisible: Bool {
        for entry in Self.attached.reversed() {
            guard let candidate = entry.view, !candidate.bounds.isEmpty, candidate.isOnScreen else { continue }
            return candidate === self
        }
        return false
    }

    @objc private func step() {
        guard !bounds.isEmpty, !CargoTVOSAmbient.shared.isPlaying, isTopmostVisible,
              let metalLayer, let renderer = CargoTVOSAmbientRenderer.shared else { return }
        renderer.draw(into: metalLayer)
    }
}

struct CargoTVOSAmbientView: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> UIView {
        let view = CargoTVOSAmbientLayerView(frame: .zero)
        view.backgroundColor = UIColor(CargoTVOSTheme.background)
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
            CargoTVOSAmbientView()
        } else {
            CargoTVOSTheme.background
        }
    }
}
