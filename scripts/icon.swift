import AppKit
guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: icon.swift <iconset-directory> <white-logo.svg>")
}
let directory = CommandLine.arguments[1]
let logoURL = URL(fileURLWithPath: CommandLine.arguments[2])
guard let logo = NSImage(contentsOf: logoURL), logo.size.width > 0, logo.size.height > 0 else {
    fatalError("Unable to load ASCEND logo: \(logoURL.path)")
}
try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let w = CGFloat(pixels)
        // macOS icon grid: 824pt body inside a 1024pt canvas, so the Dock tile matches other apps.
        let margin = w * 100 / 1024
        let side = w * 824 / 1024
        let bounds = NSRect(x: margin, y: margin, width: side, height: side)
        let radius = side * 185 / 824
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        (logoURL.lastPathComponent.contains("black") ? NSColor.white : NSColor.black).setFill()
        shape.fill()

        // Render the source SVG directly, preserving its aspect ratio.
        let markWidth = side * 0.64
        let markHeight = markWidth * logo.size.height / logo.size.width
        let markBounds = NSRect(
            x: (w - markWidth) / 2, y: (w - markHeight) / 2,
            width: markWidth, height: markHeight)
        logo.draw(in: markBounds, from: .zero, operation: .sourceOver, fraction: 1)

        NSGraphicsContext.restoreGraphicsState()
        let png = bitmap.representation(using: .png, properties: [:])!
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: URL(fileURLWithPath: "\(directory)/icon_\(size)x\(size)\(suffix).png"))
    }
}
