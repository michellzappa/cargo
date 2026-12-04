import CoreGraphics
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

enum CargoBrand {
    // The same gold used by the Theater player.
    static let yellow = CGColor(srgbRed: 245 / 255, green: 185 / 255, blue: 66 / 255, alpha: 1)
    static let yellowOnLight = CGColor(srgbRed: 139 / 255, green: 94 / 255, blue: 10 / 255, alpha: 1)

    static func drawPlayMark(
        in context: CGContext,
        rect: CGRect,
        color: CGColor,
        playColor: CGColor? = nil,
        playScale: CGFloat = 1
    ) {
        let size = min(rect.width, rect.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: size, y: size)

        // A right-pointing equilateral triangle with three equal corner radii.
        let radius: CGFloat = 0.39 * playScale
        let height = radius * 3.squareRoot() / 2
        let vertices = [
            CGPoint(x: radius, y: 0),
            CGPoint(x: -radius / 2, y: height),
            CGPoint(x: -radius / 2, y: -height)
        ]
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: radius / 4, y: -height / 2))
        for (index, vertex) in vertices.enumerated() {
            triangle.addArc(tangent1End: vertex, tangent2End: vertices[(index + 1) % vertices.count], radius: 0.032 * playScale)
        }
        triangle.closeSubpath()

        let discRadius: CGFloat = 0.493
        let discRect = CGRect(x: -discRadius, y: -discRadius, width: 2 * discRadius, height: 2 * discRadius)
        if let playColor {
            context.setFillColor(color)
            context.fillEllipse(in: discRect)
            context.setFillColor(playColor)
            context.addPath(triangle)
            context.fillPath()
        } else {
            context.setFillColor(color)
            context.addEllipse(in: discRect)
            context.addPath(triangle)
            context.drawPath(using: .eoFill)
        }
    }
}

#if canImport(UIKit)
/// The Cargo play mark from `CargoBrand`: a gold disc with a dark triangle.
struct CargoBrandMark: View {
    var side: CGFloat = 120

    var body: some View {
        Image(uiImage: Self.image(side: side))
            .resizable()
            .frame(width: side, height: side)
            .accessibilityLabel("Cargo")
    }

    private static func image(side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { context in
            CargoBrand.drawPlayMark(
                in: context.cgContext,
                rect: CGRect(origin: .zero, size: size),
                color: CargoBrand.yellow,
                playColor: CGColor(srgbRed: 19 / 255, green: 19 / 255, blue: 24 / 255, alpha: 1)
            )
        }
    }
}
#endif
