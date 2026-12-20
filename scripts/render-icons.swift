import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct RenderIcons {
    private static let circle = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private static let play = CGColor(srgbRed: 19 / 255, green: 19 / 255, blue: 24 / 255, alpha: 1)
    private static let rim = CGColor(srgbRed: 204 / 255, green: 149 / 255, blue: 42 / 255, alpha: 1)

    static func main() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let resources = root.appendingPathComponent("Resources")
        let ios = resources.appendingPathComponent("Assets.xcassets/AppIcon.appiconset")
        let manifest = try JSONDecoder().decode(AssetCatalog.self, from: Data(contentsOf: ios.appendingPathComponent("Contents.json")))
        for asset in Set(manifest.images) {
            guard let width = asset.size.split(separator: "x").first, let points = Double(width),
                  let scale = Double(asset.scale.dropLast()), points > 0, scale > 0 else {
                throw RenderError.cannotRender(asset.filename)
            }
            try render(pixels: Int(points * scale), style: .ios, to: ios.appendingPathComponent(asset.filename))
        }

        let preview = root.appendingPathComponent("build/icons", isDirectory: true)
        try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
        let iconset = preview.appendingPathComponent("Cargo.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                try render(pixels: points * scale, style: .mac, to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
            }
        }
        let iconutil = Process()
        iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
        try iconutil.run()
        iconutil.waitUntilExit()
        guard iconutil.terminationStatus == 0 else { throw RenderError.iconutilFailed }

        try renderTV(into: resources.appendingPathComponent("TVAssets.xcassets", isDirectory: true))
    }

    // MARK: tvOS brand assets

    // The tvOS icon uses the iOS colors: a gold plate, a white disc and the
    // dark play mark. The layers give tvOS its parallax depth.
    private static var info: [String: Any] { ["author": "xcode", "version": 1] }
    private static let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)

    private static func renderTV(into catalog: URL) throws {
        let fm = FileManager.default
        let brand = catalog.appendingPathComponent("App Icon & Top Shelf Image.brandassets", isDirectory: true)
        try? fm.removeItem(at: catalog)
        try fm.createDirectory(at: brand, withIntermediateDirectories: true)
        try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))

        var assets: [[String: Any]] = []
        let stacks: [(name: String, width: Int, height: Int, scales: [Int])] = [
            ("App Icon - App Store", 1280, 768, [1]),
            ("App Icon", 400, 240, [1, 2])
        ]
        for stack in stacks {
            let dir = brand.appendingPathComponent("\(stack.name).imagestack", isDirectory: true)
            var layers: [[String: Any]] = []
            for layer in [TVLayer.front, .middle, .back] {
                let layerDir = dir.appendingPathComponent("\(layer.name).imagestacklayer", isDirectory: true)
                let content = layerDir.appendingPathComponent("Content.imageset", isDirectory: true)
                try fm.createDirectory(at: content, withIntermediateDirectories: true)
                try writeJSON(["info": info], to: layerDir.appendingPathComponent("Contents.json"))
                var images: [[String: Any]] = []
                for scale in stack.scales {
                    let file = scale == 1 ? "\(layer.name).png" : "\(layer.name)@\(scale)x.png"
                    try renderTV(width: stack.width * scale, height: stack.height * scale, opaque: layer == .back,
                                 to: content.appendingPathComponent(file)) { context, w, h in
                        drawIconLayer(layer, in: context, width: w, height: h)
                    }
                    images.append(["filename": file, "idiom": "tv", "scale": "\(scale)x"])
                }
                try writeJSON(["images": images, "info": info], to: content.appendingPathComponent("Contents.json"))
                layers.append(["filename": "\(layer.name).imagestacklayer"])
            }
            try writeJSON(["layers": layers, "info": info], to: dir.appendingPathComponent("Contents.json"))
            assets.append(["filename": "\(stack.name).imagestack", "idiom": "tv", "role": "primary-app-icon",
                           "size": "\(stack.width)x\(stack.height)"])
        }

        let shelves: [(name: String, role: String, width: Int, height: Int)] = [
            ("Top Shelf Image Wide", "top-shelf-image-wide", 2320, 720),
            ("Top Shelf Image", "top-shelf-image", 1920, 720)
        ]
        for shelf in shelves {
            let dir = brand.appendingPathComponent("\(shelf.name).imageset", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var images: [[String: Any]] = []
            for scale in [1, 2] {
                let file = scale == 1 ? "\(shelf.name).png" : "\(shelf.name)@2x.png"
                try renderTV(width: shelf.width * scale, height: shelf.height * scale, opaque: true,
                             to: dir.appendingPathComponent(file)) { context, w, h in
                    drawTopShelf(in: context, width: w, height: h)
                }
                images.append(["filename": file, "idiom": "tv", "scale": "\(scale)x"])
            }
            try writeJSON(["images": images, "info": info], to: dir.appendingPathComponent("Contents.json"))
            assets.append(["filename": "\(shelf.name).imageset", "idiom": "tv", "role": shelf.role,
                           "size": "\(shelf.width)x\(shelf.height)"])
        }
        try writeJSON(["assets": assets, "info": info], to: brand.appendingPathComponent("Contents.json"))
    }

    private enum TVLayer {
        case front, middle, back
        var name: String {
            switch self {
            case .front: "Front"
            case .middle: "Middle"
            case .back: "Back"
            }
        }
    }

    private static func drawPlate(in context: CGContext, width: CGFloat, height: CGFloat) {
        context.setFillColor(CargoBrand.yellow)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func discRect(center: CGPoint, diameter: CGFloat) -> CGRect {
        CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
    }

    // The white disc alone. A white play mark on the white disc leaves only the disc.
    private static func drawDisc(in context: CGContext, center: CGPoint, diameter: CGFloat) {
        CargoBrand.drawPlayMark(in: context, rect: discRect(center: center, diameter: diameter),
                                color: circle, playColor: circle, playScale: 0.63 / 0.78)
    }

    // The play mark alone. A clear disc color leaves only the triangle.
    private static func drawPlay(in context: CGContext, center: CGPoint, diameter: CGFloat) {
        CargoBrand.drawPlayMark(in: context, rect: discRect(center: center, diameter: diameter),
                                color: clear, playColor: play, playScale: 0.63 / 0.78)
    }

    private static func drawIconLayer(_ layer: TVLayer, in context: CGContext, width: CGFloat, height: CGFloat) {
        let center = CGPoint(x: width / 2, y: height / 2)
        let diameter = height * 0.72
        switch layer {
        case .back: drawPlate(in: context, width: width, height: height)
        case .middle: drawDisc(in: context, center: center, diameter: diameter)
        case .front: drawPlay(in: context, center: center, diameter: diameter)
        }
    }

    // The Top Shelf image shows while the app has no titles to offer. It sits on the near-black
    // of every Apple TV screen, with a low gold horizon (the colours of the moving background at
    // dusk), a small gold play mark and the name in white.
    private static func drawTopShelf(in context: CGContext, width: CGFloat, height: CGFloat) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
            CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
        }
        let stops = [rgb(9, 9, 9), rgb(27, 20, 9), rgb(93, 63, 18), rgb(201, 141, 44)]
        if let gradient = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: [0, 0.55, 0.88, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        }

        let diameter = height * 0.2
        let center = CGPoint(x: width / 6 + height * 0.05, y: height * 0.5)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -height * 0.02), blur: height * 0.12,
                          color: CGColor(srgbRed: 245 / 255, green: 185 / 255, blue: 66 / 255, alpha: 0.5))
        CargoBrand.drawPlayMark(in: context, rect: discRect(center: center, diameter: diameter),
                                color: CargoBrand.yellow, playColor: play, playScale: 0.63 / 0.78)
        context.restoreGState()

        let size = height * 0.14
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: circle]
        guard let text = CFAttributedStringCreate(nil, "Cargo" as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(x: center.x + diameter * 0.5 + height * 0.06, y: center.y - bounds.midY)
        CTLineDraw(line, context)
    }

    private static func renderTV(width: Int, height: Int, opaque: Bool, to file: URL,
                                 draw: (CGContext, CGFloat, CGFloat) -> Void) throws {
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace, bitmapInfo: alpha.rawValue)
        else { throw RenderError.cannotRender(file.lastPathComponent) }
        draw(context, CGFloat(width), CGFloat(height))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw RenderError.cannotRender(file.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.cannotRender(file.lastPathComponent) }
    }

    private static func writeJSON(_ object: [String: Any], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: file)
    }

    private static func render(pixels: Int, style: Style, to file: URL) throws {
        let alpha: CGImageAlphaInfo = style == .ios ? .noneSkipLast : .premultipliedLast
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: pixels * 4, space: colorSpace, bitmapInfo: alpha.rawValue)
        else { throw RenderError.cannotRender(file.lastPathComponent) }
        let canvas = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        let size = CGFloat(pixels)

        switch style {
        case .mac:
            let tile = canvas.insetBy(dx: size * 0.09765625, dy: size * 0.09765625)
            let corner = size * 0.181
            context.setFillColor(CargoBrand.yellow)
            context.setStrokeColor(rim)
            context.setLineWidth(size * 0.004)
            context.addPath(CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.drawPath(using: .fillStroke)
            CargoBrand.drawPlayMark(
                in: context,
                rect: canvas.insetBy(dx: size * 0.172, dy: size * 0.172),
                color: circle,
                playColor: play,
                playScale: 0.53 / 0.656
            )
        case .ios:
            context.setFillColor(CargoBrand.yellow)
            context.fill(canvas)
            CargoBrand.drawPlayMark(
                in: context,
                rect: canvas.insetBy(dx: size * 0.11, dy: size * 0.11),
                color: circle,
                playColor: play,
                playScale: 0.63 / 0.78
            )
        }

        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw RenderError.cannotRender(file.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.cannotRender(file.lastPathComponent) }
    }

    private enum Style { case ios, mac }
    private enum RenderError: Error { case cannotRender(String), iconutilFailed }

    private struct AssetCatalog: Decodable {
        struct Image: Decodable, Hashable {
            let filename: String
            let size: String
            let scale: String
        }
        let images: [Image]
    }
}
