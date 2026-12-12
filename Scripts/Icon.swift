import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = size * density
        let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                          bytesPerRow: pixels * 4, space: rgb,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(pixels) / 1024
        c.scaleBy(x: scale, y: scale)
        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 192, cornerHeight: 192, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 30 * scale,
                    color: CGColor(gray: 0, alpha: 0.3))
        c.addPath(tile)
        c.fillPath()
        c.restoreGState()
        c.addPath(tile)
        c.clip()
        let colors = [CGColor(red: 0.56, green: 0.67, blue: 1, alpha: 1),
                      CGColor(red: 0.31, green: 0.27, blue: 0.91, alpha: 1),
                      CGColor(red: 0.18, green: 0.09, blue: 0.54, alpha: 1)]
        let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: [0, 0.56, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 200, y: 940), end: CGPoint(x: 790, y: 90), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.addPath(tile)
        c.setLineWidth(10)
        c.setStrokeColor(CGColor(gray: 1, alpha: 0.26))
        c.strokePath()
        c.translateBy(x: 512, y: 512)
        for index in 0..<8 {
            c.setFillColor(CGColor(gray: 1, alpha: index.isMultiple(of: 2) ? 1 : 0.77))
            let radius: CGFloat = index.isMultiple(of: 2) ? 326 : 280
            c.move(to: CGPoint(x: -14, y: 60))
            c.addCurve(to: CGPoint(x: -33, y: radius - 20),
                       control1: CGPoint(x: -55, y: 105), control2: CGPoint(x: -116, y: radius - 97))
            c.addQuadCurve(to: CGPoint(x: 13, y: radius - 16), control: CGPoint(x: 4, y: radius + 12))
            c.addCurve(to: CGPoint(x: 11, y: 65),
                       control1: CGPoint(x: 111, y: radius - 89), control2: CGPoint(x: 42, y: 107))
            c.addQuadCurve(to: CGPoint(x: -14, y: 60), control: CGPoint(x: 0, y: 44))
            c.fillPath()
            c.rotate(by: .pi / 4)
        }
        let image = NSBitmapImageRep(cgImage: c.makeImage()!)
        let suffix = density == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(
            to: directory.appending(path: "icon_\(size)x\(size)\(suffix).png"))
    }
}
