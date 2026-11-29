import CoreGraphics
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
