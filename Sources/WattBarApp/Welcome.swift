import AppKit
import ServiceManagement
import SwiftUI
import WattCore

/// Copies the diagnostics report, for a message to whoever helps you.
@MainActor @Observable
final class DiagnosticsCopier {
    static let shared = DiagnosticsCopier()

    private(set) var collecting = false
    /// When the last report was copied, to say so for a while.
    private(set) var copiedAt: Date?

    var justCopied: Bool { copiedAt.map { Date.now.timeIntervalSince($0) < 10 } ?? false }

    func copy() async {
        guard !collecting else { return }
        collecting = true
        let report = await Task.detached { await Diagnostics.report() }.value
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        collecting = false
        copiedAt = .now
        try? await Task.sleep(for: .seconds(10))
        if !justCopied { copiedAt = nil }   // hides the confirmation
    }
}

/// A button that copies the report, and then says so.
struct CopyDiagnosticsButton: View {
    var title = "Copy Diagnostics"
    private let copier = DiagnosticsCopier.shared

    var body: some View {
        HStack(spacing: 6) {
            Button(copier.collecting ? "Collecting…" : title) { Task { await copier.copy() } }
                .controlSize(.small)
                .disabled(copier.collecting)
                .help("Copies a report of WattBar's version, the recording and what each device answered, "
                      + "to paste into a message. No tokens or Wi-Fi names.")
            if copier.justCopied {
                Label("Copied. Paste it into a message.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
    }
}

/// The first start: find the devices, add them, start recording.
struct WelcomeView: View {
    let monitor: Monitor
    /// Opens the Devices window, for an address or the prices.
    let openDevices: () -> Void
    let done: () -> Void

    @State private var editor: DeviceEditor
    @State private var step: Step
    /// Found devices to add; all of them unless unticked.
    @State private var skipped: Set<String> = []
    @State private var record = true
    @State private var openAtLogin = true

    enum Step { case find, finish }

    /// A scanned editor and a step, for snapshots.
    init(monitor: Monitor, editor: DeviceEditor = DeviceEditor(), step: Step = .find,
         openDevices: @escaping () -> Void = {}, done: @escaping () -> Void = {}) {
        self.monitor = monitor
        self.openDevices = openDevices
        self.done = done
        _editor = State(initialValue: editor)
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: step == .find ? "bolt.horizontal.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(step == .find ? Color.orange : Color.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step == .find ? "Welcome to WattBar" : "Your devices are added").font(.title2.weight(.semibold))
                    if let subtitle = step == .find ? "Solar, grid and battery power, live in the menu bar." : editor.message?.text {
                        Text(subtitle).foregroundStyle(.secondary)
                    }
                }
            }
            switch step {
            case .find: find
            case .finish: finish
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear {
            editor.onChange = { [monitor] in await monitor.refresh() }
            if !editor.scanned { Task { await editor.scan() } }
        }
    }

    // MARK: Finding

    private var toAdd: [Found] {
        editor.found.filter { editor.isAdded($0) == nil && !skipped.contains($0.id) }
    }

    private var find: some View {
        @Bindable var editor = editor
        return VStack(alignment: .leading, spacing: 14) {
            Text("WattBar reads your devices over your own network, the way their apps do at home. Nothing goes through the cloud.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                if editor.scanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking on \(editor.networkLabel ?? "your network")… about five seconds.")
                            .foregroundStyle(.secondary)
                    }
                } else if editor.found.isEmpty {
                    notFound
                } else {
                    Text("Found on your network").font(.headline)
                    ForEach(editor.found) { f in foundRow(f) }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            if editor.askToken {
                SecureField("Token for the Enphase gateway", text: $editor.newToken)
                    .textFieldStyle(.roundedBorder)
                Text("Sign in at entrez.enphaseenergy.com with your Enlighten account, choose your system and the gateway's serial number, and paste the token here.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = editor.message, message.isError {
                Label(message.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Text("Works with APsystems EZ1, HomeWizard P1 Meter, Huawei SUN2000 with its meter and LUNA2000 battery, Fronius, SMA, Shelly EM and Enphase.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Add by IP Address…", action: openDevices)
                Spacer()
                if editor.busy { ProgressView().controlSize(.small) }
                Button("Not Now", action: done)
                Button(toAdd.count > 1 ? "Add \(toAdd.count) Devices" : "Add") {
                    Task { await add() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(toAdd.isEmpty || editor.busy || editor.scanning)
            }
        }
    }

    private func foundRow(_ f: Found) -> some View {
        let added = editor.isAdded(f)
        return Toggle(isOn: Binding(get: { added != nil || !skipped.contains(f.id) },
                                    set: { on in if on { skipped.remove(f.id) } else { skipped.insert(f.id) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(f.title)
                Text(added.map { "\(f.host) · added as \($0.name)" } ?? "\(f.host) · \(f.description)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(added != nil)
    }

    private var notFound: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No devices answered").font(.headline)
            Text("Most need their local access switched on first: Local Mode in the AP EasyPower app, the Local API in the HomeWizard Energy app, Modbus TCP for Huawei and SMA. The Mac needs to be on the same network as the devices.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("If you know a device's IP address, add it by address: WattBar then says why it doesn't answer.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Scan Again") { Task { await editor.scan() } }.controlSize(.small)
                CopyDiagnosticsButton()
            }
        }
        .font(.callout)
    }

    private func add() async {
        await editor.addAll(toAdd)
        if editor.message?.isError == false {
            record = LoggerService.installedCommand != nil && !editor.loggerInstalled
            step = .finish
        }
    }

    // MARK: Finishing

    private var finish: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                if editor.loggerInstalled {
                    Label("Recording history every minute", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else if LoggerService.installedCommand != nil {
                    Toggle(isOn: $record) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Record history")
                            Text("Every minute while you're logged in, also when WattBar is closed: for the charts, the totals per day, month and year, and the euros.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                Toggle(isOn: $openAtLogin) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Open WattBar at login")
                        Text("So it's in the menu bar after a restart.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            Text("To see what your energy costs and what solar saves, enter your prices in the Devices window, under the menu bar's Devices button.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let message = editor.message, message.isError {
                Label(message.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Enter Prices…", action: openDevices)
                Spacer()
                Button("Done") { finishSetup() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func finishSetup() {
        if record && !editor.loggerInstalled {
            editor.startRecording()
            if editor.message?.isError == true {   // shows why; Done again goes on without
                record = false
                return
            }
        }
        if openAtLogin && SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
        done()
    }
}
