import AppKit
import SwiftUI

/// `WattBarApp --snapshot out.png [--dark] [--devices | --welcome | --welcome-done]` renders
/// the popover, or the Devices or welcome screen after a scan, and the menu bar label (out-label.png) to images and
/// exits. Used for the README screenshot.
@MainActor func snapshot(to path: String, dark: Bool, devices: Bool) async {
    let monitor = Monitor()
    await monitor.refresh()
    let editor = DeviceEditor()
    let welcome = args.contains("--welcome") || args.contains("--welcome-done")
    if devices || welcome { await editor.scan() }
    let content: AnyView = welcome
        ? AnyView(WelcomeView(monitor: monitor, editor: editor, step: args.contains("--welcome-done") ? .finish : .find))
        : devices
        ? AnyView(DevicesView(monitor: monitor, editor: editor) {}.padding(16).frame(width: 340))
        : AnyView(PopoverView(monitor: monitor, curtailer: args.contains("--curtailed")
                ? Curtailer(preview: ["ez1": 250], original: ["ez1": 800], price: -0.012,
                            until: Calendar.current.startOfDay(for: .now).addingTimeInterval(16 * 3600))
                : nil,
              period: PopoverView.Period.allCases.first { args.contains("--\($0.rawValue)") } ?? .today))
    let view = content
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.isSnapshot, true)
        .clipShape(RoundedRectangle(cornerRadius: devices || welcome ? 0 : 16, style: .continuous))  // like the menu bar panel
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    renderer.isOpaque = false
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fputs("snapshot failed\n", stderr)
        exit(1)
    }
    try? png.write(to: URL(fileURLWithPath: path))

    let label = MenuLabel.image(for: monitor, layout: args.contains("--vertical") ? .vertical : .horizontal)
    if let tiff = label.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
       let labelPNG = rep.representation(using: .png, properties: [:]) {
        try? labelPNG.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-label.png")))
    }
    exit(0)
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let path = args[i + 1], dark = args.contains("--dark"), devices = args.contains("--devices")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)   // ImageRenderer needs a running app, but no Dock icon
    Task { @MainActor in await snapshot(to: path, dark: dark, devices: devices) }
    app.run()
} else {
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)   // menu bar only, also when run outside the bundle
    app.run()
}
