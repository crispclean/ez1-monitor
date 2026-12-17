import SwiftUI
import WattCore

/// Edits ~/.config/wattbar/config.json, the same list `wattbar devices` manages.
@MainActor @Observable
final class DeviceEditor {
    private(set) var config = Config.load()
    private(set) var found: [Found] = []
    private(set) var scanning = false
    private(set) var scanned = false
    private(set) var networkLabel: String?
    private(set) var busy = false
    private(set) var message: (text: String, isError: Bool)? { didSet { setup = [] } }   // `show` sets both
    /// With an error: how to switch on local access, per brand it may be.
    private(set) var setup: [Diagnosis.Setup] = []
    /// Set after adding failed the connection test, to offer "Add anyway".
    private(set) var unreachable: DeviceConfig?
    private(set) var loggerInstalled = LoggerService.isInstalled

    /// The type picker's first choice: find out what answers at the address.
    static let automatic = "automatic"
    var newKind = DeviceEditor.automatic
    var newHost = ""
    var newName = ""
    /// For a device that wants one (an Enphase gateway).
    var newToken = ""
    /// Set when a found device turned out to want a token, to show the field.
    private(set) var askToken = false

    var needsToken: Bool { askToken || Drivers.type(for: newKind)?.tokenHelp != nil }
    // Prices, as typed: "0,30" and "0.30" both work.
    var importRate = RateFields()
    var exportRate = RateFields()
    var capacityPrice = ""
    var billing = Billing.quarter
    private(set) var pricesMessage: (text: String, isError: Bool)?

    /// Called after every change, to refresh the menu bar.
    @ObservationIgnored var onChange: () async -> Void = {}

    func reload() {
        config = Config.load()
        loggerInstalled = LoggerService.isInstalled
        let p = config.prices
        importRate = RateFields(p?.importRate)
        exportRate = RateFields(p?.exportRate)
        capacityPrice = p?.capacityPrice.map(RateFields.text) ?? ""
        billing = p?.billing ?? .quarter
    }

    /// Saves the prices; all empty removes them (no euros shown).
    func savePrices() {
        var updated = config
        if importRate.isEmpty && exportRate.isEmpty && capacityPrice.trimmingCharacters(in: .whitespaces).isEmpty {
            updated.prices = nil
        } else {
            guard let imp = importRate.rate, let exp = exportRate.isEmpty ? .fixed(0) : exportRate.rate else {
                pricesMessage = ("Enter prices as numbers, e.g. 0.30.", true)
                return
            }
            let capacity = RateFields.number(capacityPrice)
            guard capacityPrice.trimmingCharacters(in: .whitespaces).isEmpty || capacity != nil else {
                pricesMessage = ("Enter the capacity tariff as a number, e.g. 53.", true)
                return
            }
            for rate in [imp, exp] {
                if case .fixed(let v) = rate, v >= 5 {
                    pricesMessage = ("Prices are per kWh, in euros: 0.30, not 30.", true)
                    return
                }
            }
            updated.prices = Prices(importRate: imp, exportRate: exp, capacityPrice: capacity,
                                    billing: billing, zone: config.prices?.zone ?? "BE")
        }
        do {
            try save(updated)
            pricesMessage = (updated.prices == nil ? "Prices removed." : "Saved. Euros show under the chart.", false)
        } catch {
            pricesMessage = (error.localizedDescription, true)
        }
    }

    func isAdded(_ f: Found) -> DeviceConfig? {
        config.devices.first { $0.kind == f.kind && $0.host == f.host }
    }

    func scan() async {
        scanning = true
        message = nil
        networkLabel = Discovery.localNetwork()?.label
        found = await Discovery.scan()
        scanning = false
        scanned = true
    }

    /// Test the connection first; if the device doesn't answer, say why and offer to
    /// add it anyway.
    func add(kind: String, host: String, name: String? = nil, force: Bool = false) async {
        if kind == Self.automatic { return await addDetected(host: host, name: name) }
        let name = (name?.isEmpty == false ? name! : config.suggestedName(for: kind))
        let token = Drivers.type(for: kind)?.tokenHelp == nil ? nil : newToken
        let entry = DeviceConfig(name: name, kind: kind, host: host.trimmingCharacters(in: .whitespaces), token: token)
        message = nil
        unreachable = nil
        do {
            var updated = config
            try updated.add(entry)          // validates name, host, kind
            if !force {
                busy = true
                let result = await (try Device(entry)).read()
                busy = false
                if case .failure = result {
                    busy = true
                    let why = await Discovery.diagnose(entry.host, kinds: Drivers.type(for: kind).map { [$0] })
                    busy = false
                    unreachable = entry
                    show(why)
                    return
                }
            }
            try save(updated)
            message = ("Added \(entry.name).", false)
            clearForm()
        } catch {
            busy = false
            message = (error.localizedDescription, true)
        }
    }

    /// Add every supported device that answers at an address: an inverter, or a
    /// Huawei inverter with its power meter and battery.
    func addDetected(host: String, name: String?) async {
        let host = host.trimmingCharacters(in: .whitespaces)
        message = nil
        unreachable = nil
        busy = true
        let found = await Discovery.identify(host)
        let why = found.isEmpty ? await Discovery.diagnose(host) : nil
        busy = false
        if let why { show(why); return }
        await addAll(found, name: found.count == 1 ? name : nil)
        if message?.isError == false { clearForm() }
    }

    private func clearForm() {
        newHost = ""
        newName = ""
        newToken = ""
        askToken = false
    }

    private func show(_ diagnosis: Diagnosis) {
        message = (diagnosis.summary, true)
        setup = diagnosis.setup
    }

    /// Add found devices that aren't added yet; they answered, so no connection test,
    /// except with a token (an Enphase gateway): without the right one, the form asks.
    func addAll(_ found: [Found], name: String? = nil) async {
        var updated = config
        var names: [String] = []
        var found = found.filter { isAdded($0) == nil }
        if found.contains(where: { Drivers.type(for: $0.kind)?.tokenHelp != nil }) {
            busy = true
            do {
                found = try await Discovery.confirmTokens(found, token: newToken).filter { isAdded($0) == nil }
                busy = false
            } catch {
                busy = false
                if let f = found.first(where: { Drivers.type(for: $0.kind)?.tokenHelp != nil }) {
                    newHost = f.host
                    newKind = Self.automatic
                }
                askToken = true
                message = (error.localizedDescription, true)
                return
            }
        }
        do {
            for f in found {
                let token = Drivers.type(for: f.kind)?.tokenHelp == nil ? nil : newToken
                let entry = DeviceConfig(name: name?.isEmpty == false ? name! : updated.suggestedName(for: f.kind),
                                         kind: f.kind, host: f.host, token: token)
                try updated.add(entry)
                names.append(entry.name)
            }
            guard !names.isEmpty else {
                message = ("Already added.", false)
                return
            }
            try save(updated)
            message = ("Added " + ListFormatter.localizedString(byJoining: names) + ".", false)
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    func remove(_ name: String) {
        var updated = config
        do {
            try updated.remove(name)
            try save(updated)
            message = ("Removed \(name). Its history is kept.", false)
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    func rename(_ old: String, to new: String) {
        var updated = config
        do {
            try updated.rename(old, to: new)
            try save(updated)
            message = nil
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    func startRecording() {
        guard let command = LoggerService.installedCommand else {
            message = ("Install the wattbar command first: brew install --cask crispclean/wattbar/wattbar, "
                       + "or ./install.sh in the project folder.", true)
            return
        }
        do {
            try LoggerService.install(program: command)
            loggerInstalled = true
            message = ("Recording every minute while you're logged in.", false)
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    private func save(_ updated: Config) throws {
        try updated.save()
        config = updated
        LoggerService.restartIfInstalled()   // so it records the new set of devices
        Task { await onChange() }
    }
}

/// The Devices window, opened from the menu bar panel.
struct DevicesWindow: View {
    let monitor: Monitor
    let close: () -> Void
    @State private var editor = DeviceEditor()

    var body: some View {
        ScrollView {
            DevicesView(monitor: monitor, editor: editor) { close() }
                .padding(20)
        }
        .frame(width: 400)
        .frame(minHeight: 360, idealHeight: 520)
        .onAppear {
            editor.onChange = { [monitor] in await monitor.refresh() }
            if monitor.scanWhenDevicesOpen {
                monitor.scanWhenDevicesOpen = false
                Task { await editor.scan() }
            }
        }
    }
}

struct DevicesView: View {
    let monitor: Monitor
    let editor: DeviceEditor
    let done: () -> Void

    @State private var renaming: String?
    @State private var renameText = ""
    @State private var confirmingRemove: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Devices").font(.headline)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.cancelAction)
            }

            if editor.config.devices.isEmpty {
                Text("No devices yet. Find them on your network, or add one by its IP address.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(editor.config.devices) { device in
                        row(device)
                        if device.id != editor.config.devices.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }

            discovery
            manualAdd

            if let message = editor.message {
                VStack(alignment: .leading, spacing: 6) {
                    Label(message.text, systemImage: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(message.isError ? .orange : .green)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)   // to copy into a message when asking for help
                    ForEach(editor.setup) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Switch it on: \(s.title)").font(.caption.weight(.semibold))
                            Text(s.steps.prefix(1).uppercased() + s.steps.dropFirst()).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    }
                    HStack {
                        if let entry = editor.unreachable {
                            Button("Add anyway") { Task { await editor.add(kind: entry.kind, host: entry.host, name: entry.name, force: true) } }
                                .controlSize(.small)
                        }
                        if message.isError { CopyDiagnosticsButton() }
                    }
                }
            }

            Divider()
            pricesSection
            Divider()
            recording
            HStack {
                Text("Something not right? Send the diagnostics to whoever helps you.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                CopyDiagnosticsButton(title: "Copy")
            }
        }
        .onAppear { editor.reload() }
    }

    // MARK: Configured devices

    private func row(_ device: DeviceConfig) -> some View {
        let entry = monitor.live?.entries.first { $0.device.name == device.name }
        let online = entry?.reading != nil
        let title = Drivers.type(for: device.kind)?.title ?? device.kind
        return HStack(spacing: 8) {
            Circle()
                .fill(entry == nil ? Color.secondary.opacity(0.4) : online ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
                .help(entry == nil ? "Checking…" : online ? "Answers" : "Doesn't answer")
            if renaming == device.name {
                TextField("Name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitRename(device.name) }
                Button("Save") { commitRename(device.name) }.controlSize(.small)
                Button("Cancel") { renaming = nil }.controlSize(.small)
            } else if confirmingRemove == device.name {
                Text("Remove \(device.name)?").font(.callout)
                Spacer()
                Button("Remove", role: .destructive) {
                    editor.remove(device.name)
                    confirmingRemove = nil
                }
                .controlSize(.small)
                Button("Cancel") { confirmingRemove = nil }.controlSize(.small)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.callout.weight(.medium))
                    Text("\(title) · \(device.host) · \((device.role ?? Drivers.type(for: device.kind)?.role)?.title ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Rename…") {
                        renameText = device.name
                        renaming = device.name
                    }
                    Button("Remove…", role: .destructive) { confirmingRemove = device.name }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.vertical, 7)
    }

    private func commitRename(_ old: String) {
        editor.rename(old, to: renameText)
        renaming = nil
    }

    // MARK: Finding devices

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Find on your network").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if editor.scanning {
                    ProgressView().controlSize(.small)
                    Text("Scanning \(editor.networkLabel ?? "")…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(editor.scanned ? "Scan again" : "Scan") { Task { await editor.scan() } }
                        .controlSize(.small)
                }
            }
            if editor.scanned && !editor.scanning {
                if editor.found.isEmpty {
                    Text("No supported devices answered. Is their local access switched on? "
                         + "If you know a device's IP address, add it below: WattBar then says why it doesn't answer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(editor.found) { f in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.title).font(.callout)
                            Text("\(f.host) · \(f.description)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let added = editor.isAdded(f) {
                            Text("Added as \(added.name)").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Add") { Task { await editor.addAll([f]) } }
                                .controlSize(.small)
                                .disabled(editor.busy)
                        }
                    }
                }
                if editor.found.filter({ editor.isAdded($0) == nil }).count > 1 {
                    HStack {
                        Spacer()
                        Button("Add all") { Task { await editor.addAll(editor.found) } }
                            .controlSize(.small)
                            .disabled(editor.busy)
                    }
                }
            }
        }
    }

    private var manualAdd: some View {
        @Bindable var editor = editor
        return VStack(alignment: .leading, spacing: 8) {
            Text("Add by IP address").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Picker("Type", selection: $editor.newKind) {
                Text("Detect automatically").tag(DeviceEditor.automatic)
                Divider()
                ForEach(Drivers.all.map { ($0.kind, $0.title) }, id: \.0) { kind, title in
                    Text(title).tag(kind)
                }
            }
            .labelsHidden()
            HStack {
                TextField("IP address, e.g. 192.168.1.20", text: $editor.newHost)
                    .textFieldStyle(.roundedBorder)
                TextField(editor.newKind == DeviceEditor.automatic ? "Name" : editor.config.suggestedName(for: editor.newKind),
                          text: $editor.newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .help("Name (optional)")
            }
            .onSubmit(addManually)
            if editor.needsToken {
                SecureField("Token (Enphase gateway, firmware 7 or later)", text: $editor.newToken)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addManually)
                Text("Sign in at entrez.enphaseenergy.com with your Enlighten account, choose your system and the gateway's serial number, and paste the token here. It's kept in WattBar's config file, readable only by you.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if editor.busy {
                    ProgressView().controlSize(.small)
                    Text(editor.newKind == DeviceEditor.automatic ? "Looking at \(editor.newHost)…" : "Checking the connection…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add", action: addManually)
                    .controlSize(.small)
                    .disabled(editor.newHost.trimmingCharacters(in: .whitespaces).isEmpty || editor.busy)
            }
        }
    }

    private func addManually() {
        Task { await editor.add(kind: editor.newKind, host: editor.newHost, name: editor.newName) }
    }

    // MARK: Prices

    private var pricesSection: some View {
        @Bindable var editor = editor
        let market = editor.config.prices?.marketName ?? "Belpex"
        return VStack(alignment: .leading, spacing: 10) {
            Text("Prices, for euros").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            rateEditor("Electricity from the grid", example: "0.30", market: market, $editor.importRate)
            rateEditor("Paid for export", example: "0.04", market: market, $editor.exportRate)
            if editor.importRate.market || editor.exportRate.market {
                HStack {
                    Text("Market price").font(.callout)
                    Spacer()
                    Picker("Market price", selection: $editor.billing) {
                        Text("Each quarter-hour").tag(Billing.quarter)
                        Text("Monthly average").tag(Billing.month)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Text(editor.billing == .quarter
                     ? "A dynamic contract: each quarter-hour at its own \(market) price, fetched from Energy-Charts."
                     : "A monthly indexed contract: the month's average \(market) price.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editor.config.devices.contains(where: { Drivers.type(for: $0.kind)?.role == .grid }) {
                HStack(spacing: 6) {
                    Text("Capacity tariff (optional)").font(.callout)
                    Spacer()
                    priceField("53", $editor.capacityPrice)
                    Text("€/kW a year").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("From your contract's price list, all in: energy, network costs and taxes. A formula follows the "
                 + "market price, e.g. \(market) × 0.94 − 11.33 €/MWh for export. Leave empty for kWh only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let m = editor.pricesMessage {
                    Text(m.text).font(.caption).foregroundStyle(m.isError ? .orange : .green)
                }
                Spacer()
                Button("Save Prices") { editor.savePrices() }.controlSize(.small)
            }
        }
    }

    /// A fixed price, or a formula on the market price.
    private func rateEditor(_ label: String, example: String, market: String, _ rate: Binding<RateFields>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.callout)
                Spacer()
                Picker(label, selection: rate.market) {
                    Text("Fixed").tag(false)
                    Text("Formula").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            HStack(spacing: 4) {
                if rate.wrappedValue.market {
                    Text("\(market) ×").font(.caption).foregroundStyle(.secondary)
                    priceField("1", rate.factor, width: 44)
                    Text("+").font(.caption).foregroundStyle(.secondary)
                    priceField("0", rate.add, width: 52)
                    Text("€/MWh +").font(.caption).foregroundStyle(.secondary)
                    priceField("0", rate.extra, width: 52)
                    Text("€/kWh").font(.caption).foregroundStyle(.secondary)
                } else {
                    Spacer()
                    priceField(example, rate.fixed)
                    Text("€/kWh").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func priceField(_ example: String, _ value: Binding<String>, width: CGFloat = 70) -> some View {
        TextField(example, text: value)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .multilineTextAlignment(.trailing)
            .onSubmit { editor.savePrices() }
    }

    // MARK: Logger

    private var recording: some View {
        HStack(spacing: 6) {
            Circle().fill(editor.loggerInstalled ? Color.green : Color.secondary).frame(width: 7, height: 7)
            Text(editor.loggerInstalled ? "Recording history every minute" : "Not recording history")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if !editor.loggerInstalled {
                Button("Start recording") { editor.startRecording() }
                    .controlSize(.small)
                    .disabled(editor.config.devices.isEmpty)
            }
        }
    }
}

/// One rate as typed in the Devices window.
struct RateFields: Equatable {
    var market = false
    var fixed = ""
    var factor = ""
    var add = ""
    var extra = ""

    init() {}

    init(_ rate: Rate?) {
        switch rate {
        case .fixed(let p): fixed = Self.text(p)
        case .market(let f, let a, let e):
            market = true
            factor = Self.text(f)
            add = a == 0 ? "" : Self.text(a)
            extra = e == 0 ? "" : Self.text(e)
        case nil: break
        }
    }

    var isEmpty: Bool { market ? false : fixed.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Nil when a field isn't a number.
    var rate: Rate? {
        if !market { return Self.number(fixed).map { .fixed($0) } }
        func value(_ s: String, _ empty: Double) -> Double? {
            s.trimmingCharacters(in: .whitespaces).isEmpty ? empty : Self.number(s)
        }
        guard let f = value(factor, 1), let a = value(add, 0), let e = value(extra, 0) else { return nil }
        return .market(factor: f, add: a, extra: e)
    }

    static func text(_ v: Double) -> String {
        let s = String(format: "%.4f", v)
        return s.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)   // "53", not "53."
    }

    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "€", with: "").replacingOccurrences(of: "−", with: "-")
        return t.isEmpty ? nil : Double(t)
    }
}
