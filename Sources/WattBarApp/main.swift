import AppKit
import SwiftUI

struct WattBarApp: App {
    @State private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(monitor: monitor)
        } label: {
            MenuLabel(monitor: monitor)
                .task { monitor.start() }
        }
        .menuBarExtraStyle(.window)
    }
}

/// `WattBarApp --snapshot out.png [--dark]` renders the popover (and the menu bar
/// label, as out-label.png) to images and exits. Used for the README screenshot.
@MainActor func snapshot(to path: String, dark: Bool) async {
    let monitor = Monitor()
    await monitor.refresh()
    let view = PopoverView(monitor: monitor)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fputs("snapshot failed\n", stderr)
        exit(1)
    }
    try? png.write(to: URL(fileURLWithPath: path))

    let label = MenuLabel.image(for: monitor)
    if let tiff = label.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
       let labelPNG = rep.representation(using: .png, properties: [:]) {
        try? labelPNG.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-label.png")))
    }
    exit(0)
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let path = args[i + 1], dark = args.contains("--dark")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)   // ImageRenderer needs a running app, but no Dock icon
    Task { @MainActor in await snapshot(to: path, dark: dark) }
    app.run()
} else {
    WattBarApp.main()
}
