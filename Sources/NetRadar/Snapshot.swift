import AppKit

// Fejlesztői segéd: az app saját ablakainak mentése képként (README-képekhez).
// Csak akkor látszik a menüben, ha: defaults write local.netradar.app devSnapshots -bool true

enum WindowSnapshot {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "devSnapshots") }

    static var folder: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRadar/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @MainActor
    static func saveAll() {
        let stamp = Int(Date().timeIntervalSince1970)
        for (i, w) in NSApp.windows.enumerated() where w.isVisible {
            guard let view = w.contentView, view.bounds.width > 50 else { continue }
            let scale = w.backingScaleFactor
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                             pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let name = (w.title.isEmpty ? "window\(i)" : w.title).replacingOccurrences(of: "/", with: "-")
            try? png.write(to: folder.appendingPathComponent("\(stamp)-\(name).png"))
        }
    }
}
