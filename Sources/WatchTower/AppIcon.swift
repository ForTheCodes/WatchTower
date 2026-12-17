import AppKit

/// Draws the Dock icon at launch, so the project needs no image assets.
enum AppIcon {
    static func make() -> NSImage {
        NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            let tile = rect.insetBy(dx: 44, dy: 44)
            let path = NSBezierPath(roundedRect: tile, xRadius: 96, yRadius: 96)
            NSGradient(colors: [
                NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.20, alpha: 1),
                NSColor(calibratedRed: 0.22, green: 0.30, blue: 0.52, alpha: 1),
            ])?.draw(in: path, angle: 90)

            let config = NSImage.SymbolConfiguration(pointSize: 200, weight: .bold)
            if let symbol = NSImage(systemSymbolName: "binoculars.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let white = NSImage(size: symbol.size, flipped: false) { r in
                    symbol.draw(in: r)
                    NSColor.white.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let size = white.size
                let origin = NSPoint(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2)
                white.draw(in: NSRect(origin: origin, size: size))
            }
            return true
        }
    }
}
