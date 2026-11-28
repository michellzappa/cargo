import CoreGraphics

enum CargoBrand {
    // The same gold used by the Theater player.
    static let yellow = CGColor(srgbRed: 245 / 255, green: 185 / 255, blue: 66 / 255, alpha: 1)
    static let yellowOnLight = CGColor(srgbRed: 139 / 255, green: 94 / 255, blue: 10 / 255, alpha: 1)

    static func drawPlayMark(in context: CGContext, rect: CGRect, color: CGColor) {
        let size = min(rect.width, rect.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: size, y: size)

        let ringRadius: CGFloat = 0.459
        context.setStrokeColor(color)
        context.setLineWidth(0.068)
        context.strokeEllipse(in: CGRect(x: -ringRadius, y: -ringRadius, width: 2 * ringRadius, height: 2 * ringRadius))

        // A right-pointing equilateral triangle with three equal corner radii.
        let radius: CGFloat = 0.348
        let height = radius * 3.squareRoot() / 2
        let vertices = [
            CGPoint(x: radius, y: 0),
            CGPoint(x: -radius / 2, y: height),
            CGPoint(x: -radius / 2, y: -height)
        ]
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: radius / 4, y: -height / 2))
        for (index, vertex) in vertices.enumerated() {
            triangle.addArc(tangent1End: vertex, tangent2End: vertices[(index + 1) % vertices.count], radius: 0.032)
        }
        triangle.closeSubpath()
        context.setFillColor(color)
        context.addPath(triangle)
        context.fillPath()
    }
}
