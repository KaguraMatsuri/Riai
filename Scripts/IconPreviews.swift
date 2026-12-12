import AppKit

// Run inside a temporary app containing the layered catalog. Icon Services
// supplies the same rounded mask, lighting and shadow it uses for the Dock.
guard #available(macOS 26, *) else { fatalError("Generating glass previews requires macOS 26 or later") }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.appearance = NSAppearance(named: .aqua)
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func render(_ pixels: Int) throws -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
    let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
              from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func hasArtwork(_ image: NSBitmapImageRep, size: Int) -> Bool {
    // A single pixel can be translucent even after the icon is rendered. Look
    // for opaque portions of the portrait on several points inside the tile.
    let step = size / 8
    for y in stride(from: step * 2, through: step * 6, by: step) {
        for x in stride(from: step * 2, through: step * 6, by: step) {
            if let color = image.colorAt(x: x, y: y), color.alphaComponent >= 0.98 {
                return true
            }
        }
    }
    return false
}

for size in [32, 64, 128, 256, 512, 1024] {
    // A cold icon cache can supply just the shadow on the first draw.
    let deadline = Date().addingTimeInterval(5)
    var image = try render(size)
    while !hasArtwork(image, size: size) {
        guard Date() < deadline else { fatalError("Missing icon artwork at \(size)px") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        image = try render(size)
    }
    guard image.colorAt(x: 0, y: 0)?.alphaComponent == 0,
          let png = image.representation(using: .png, properties: [:]) else {
        fatalError("Invalid icon mask at \(size)px")
    }
    try png.write(to: output.appending(path: "\(size).png"))
}
