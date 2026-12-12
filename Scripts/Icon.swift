import AppKit
import ImageIO

let artwork = URL(fileURLWithPath: CommandLine.arguments[1])
let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let source = CGImageSourceCreateWithURL(artwork as CFURL, nil),
      let character = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    throw CocoaError(.fileReadCorruptFile)
}
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                  cornerWidth: 185, cornerHeight: 185, transform: nil)
let colors = [CGColor(red: 0.94, green: 0.88, blue: 1, alpha: 1),
              CGColor(red: 0.77, green: 0.68, blue: 0.91, alpha: 1)]
let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: [0, 1])!

for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = size * density
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: pixels * 4, space: rgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let scale = CGFloat(pixels) / 1024
        context.scaleBy(x: scale, y: scale)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale,
                          color: CGColor(gray: 0, alpha: 0.25))
        context.setFillColor(colors[1])
        context.addPath(tile)
        context.fillPath()
        context.restoreGState()
        context.addPath(tile)
        context.clip()
        context.drawLinearGradient(gradient, start: CGPoint(x: 250, y: 920), end: CGPoint(x: 810, y: 100),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.interpolationQuality = .high
        context.draw(character, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        guard let rendered = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let suffix = density == 1 ? "" : "@2x"
        try png.write(to: directory.appending(path: "icon_\(size)x\(size)\(suffix).png"))
    }
}
