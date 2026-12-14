import AppKit

@MainActor
enum MenuBarMark {
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let result = NSImage(size: size)
        for scale in [1, 2] {
            let pixels = 18 * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            let cg = context.cgContext
            cg.translateBy(x: 0, y: CGFloat(pixels))
            cg.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
            draw(in: cg)
            rep.size = size
            result.addRepresentation(rep)
        }
        result.isTemplate = true
        return result
    }()

    // A single silhouette and open lenses stay legible at menu-bar size.
    private static func draw(in cg: CGContext) {
        cg.setFillColor(gray: 0, alpha: 1)
        cg.move(to: CGPoint(x: 6.5, y: 3.5))
        cg.addQuadCurve(to: CGPoint(x: 11.5, y: 3.5), control: CGPoint(x: 9, y: 2.5))
        cg.addCurve(to: CGPoint(x: 16, y: 1.5), control1: CGPoint(x: 14, y: 0.5), control2: CGPoint(x: 15.7, y: 0))
        cg.addQuadCurve(to: CGPoint(x: 16, y: 7), control: CGPoint(x: 16.7, y: 4))
        cg.addCurve(to: CGPoint(x: 9, y: 17), control1: CGPoint(x: 19, y: 13), control2: CGPoint(x: 15.5, y: 17))
        cg.addCurve(to: CGPoint(x: 2, y: 7), control1: CGPoint(x: 2.5, y: 17), control2: CGPoint(x: -1, y: 13))
        cg.addQuadCurve(to: CGPoint(x: 2, y: 1.5), control: CGPoint(x: 1.3, y: 4))
        cg.addCurve(to: CGPoint(x: 6.5, y: 3.5), control1: CGPoint(x: 2.3, y: 0), control2: CGPoint(x: 4, y: 0.5))
        cg.fillPath()

        cg.setBlendMode(.clear)
        for x in [3.0, 10.0] {
            cg.fillEllipse(in: CGRect(x: x, y: 8.5, width: 5, height: 5))
        }
        cg.fill(CGRect(x: 7, y: 10, width: 4, height: 1))
        cg.setLineCap(.round)
        cg.setLineWidth(1.5)
        cg.move(to: CGPoint(x: 4, y: 6.5))
        cg.addLine(to: CGPoint(x: 6.5, y: 5))
        cg.strokePath()
    }
}
