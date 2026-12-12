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
let dark = CommandLine.arguments.dropFirst(3).first == "dark"
let tileRect = CGRect(x: 104, y: 104, width: 816, height: 816)
let tile = CGPath(roundedRect: tileRect, cornerWidth: 186, cornerHeight: 186, transform: nil)
let outerEdge = CGPath(roundedRect: tileRect.insetBy(dx: 1, dy: 1),
                       cornerWidth: 189, cornerHeight: 189, transform: nil)
let insetEdge = CGPath(roundedRect: tileRect.insetBy(dx: 5.5, dy: 5.5),
                       cornerWidth: 183.5, cornerHeight: 183.5, transform: nil)
let background = dark
    ? CGColor(red: 16.0 / 255, green: 16.0 / 255, blue: 17.0 / 255, alpha: 1)
    : CGColor(red: 251.0 / 255, green: 251.0 / 255, blue: 252.0 / 255, alpha: 1)

func bitmap(_ pixels: Int) throws -> CGContext {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: pixels * 4, space: rgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return context
}

// MT-Aigis masks just the legacy tile. The character sits above its rim.
let master = try bitmap(1024)
master.saveGState()
master.setShadow(offset: CGSize(width: 0, height: -8), blur: 16,
                 color: CGColor(gray: 0, alpha: 0.16))
master.setFillColor(background)
master.addPath(tile)
master.fillPath()
master.restoreGState()
master.setLineWidth(2)
master.setStrokeColor(CGColor(gray: 1, alpha: (dark ? 34.0 : 56.0) / 255))
master.addPath(outerEdge)
master.strokePath()
master.setLineWidth(1)
master.setStrokeColor(CGColor(gray: 0, alpha: (dark ? 82.0 : 46.0) / 255))
master.addPath(insetEdge)
master.strokePath()
master.draw(character, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
guard let icon = master.makeImage() else { throw CocoaError(.fileWriteUnknown) }

for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = size * density
        let context = try bitmap(pixels)
        context.interpolationQuality = .high
        context.draw(icon, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let rendered = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let suffix = density == 1 ? "" : "@2x"
        try png.write(to: directory.appending(path: "icon_\(size)x\(size)\(suffix).png"))
    }
}
