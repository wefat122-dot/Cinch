import AppKit

/// Draws a progress bar overlay on the app's Dock icon.
@MainActor
enum DockProgress {
    private static var baseImage: NSImage?

    static func set(_ fraction: Double?) {
        let dockTile = NSApp.dockTile
        guard let fraction else {
            dockTile.contentView = nil
            dockTile.display()
            return
        }

        let size = dockTile.size
        if baseImage == nil { baseImage = NSApp.applicationIconImage }

        let container = NSImageView(frame: NSRect(origin: .zero, size: size))
        container.image = baseImage

        let barHeight: CGFloat = 8
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: size.width, height: barHeight))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor

        let fill = NSView(frame: NSRect(
            x: 0, y: 0,
            width: size.width * CGFloat(min(1, max(0, fraction))),
            height: barHeight
        ))
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor.systemBlue.cgColor
        bar.addSubview(fill)

        container.addSubview(bar)
        dockTile.contentView = container
        dockTile.display()
    }
}
