import Charts
import ServiceManagement
import SwiftUI
import WattCore

private let solarColor = Color.orange
private let houseColor = Color.blue
private let batteryColor = Color.green

// MARK: - Menu bar label

struct MenuLabel: View {
    let monitor: Monitor

    var body: some View {
        // A menu bar item flattens text with inline icons to plain text, dropping the
        // icons, so the whole label is drawn into one template image instead.
        Image(nsImage: Self.image(for: monitor))
            .accessibilityLabel(accessibilityText)
    }

    static func image(for monitor: Monitor) -> NSImage {
        let content = HStack(spacing: 3) {
            if monitor.has(.solar) {
                if let w = monitor.power(.solar) {
                    Image(systemName: w > 0 ? "sun.max.fill" : "sun.horizon.fill")
                    Text(Format.watts(w))
                } else {
                    Image(systemName: "moon.zzz.fill")
                }
            }
            if let w = monitor.power(.grid) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.leading, monitor.has(.solar) ? 6 : 0)
                Text("\(signed(w)) W")
            }
            if monitor.has(.battery), let soc = monitor.live?.stateOfCharge {
                Image(systemName: batteryIcon(soc)).padding(.leading, 6)
                Text("\(Int(soc)) %")
            }
            if monitor.devices.isEmpty {
                Image(systemName: "bolt.horizontal.circle")
            }
        }
        .font(.system(size: 13, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.black)
        .padding(.vertical, 1)

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true  // follows the menu bar's light/dark appearance
        return image
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if monitor.has(.solar) {
            parts.append(monitor.power(.solar).map { "Solar \(Int($0)) watts" } ?? "Solar offline")
        }
        if let g = monitor.power(.grid) {
            parts.append(g >= 0 ? "importing \(Int(g)) watts" : "exporting \(Int(-g)) watts")
        }
        if let soc = monitor.live?.stateOfCharge { parts.append("battery \(Int(soc)) percent") }
        return parts.isEmpty ? "WattBar" : parts.joined(separator: ", ")
    }
}

/// "166" when importing from the grid, "−40" when exporting to it.
func signed(_ w: Double) -> String {
    let v = Int(w.rounded())
    return v < 0 ? "−\(-v)" : "\(v)"
}

func batteryIcon(_ soc: Double) -> String {
    switch soc {
    case 88...: "battery.100percent"
    case 63..<88: "battery.75percent"
    case 38..<63: "battery.50percent"
    case 13..<38: "battery.25percent"
    default: "battery.0percent"
    }
}

// MARK: - Popover

struct PopoverView: View {
    let monitor: Monitor
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var showDevices = false
    @State private var editor = DeviceEditor()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showDevices {
                DevicesView(monitor: monitor, editor: editor) { showDevices = false }
            } else if monitor.devices.isEmpty {
                emptyState
            } else {
                nowTiles
                stats
                section(monitor.has(.grid) ? "Today · W" : "Today") { todayChart }
                section(monitor.days.contains { $0.used != nil } ? "Last 7 days · kWh used" : "Last 7 days · kWh") { weekChart }
                deviceDetails
                if let alarms = monitor.live?.alarms, !alarms.isEmpty { alarmList(alarms) }
            }
            if !showDevices {
                Divider()
                footer
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { editor.onChange = { [monitor] in await monitor.refresh() } }
    }

    // MARK: Now

    private var nowTiles: some View {
        let tiles = tileModels
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(tiles, id: \.title) { t in
                    tile(t.title, t.icon, t.color, t.value, t.unit, compact: tiles.count > 3)
                }
            }
            HStack {
                Text(monitor.summary ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                statusBadge
            }
        }
    }

    private struct TileModel {
        let title, icon: String
        let color: Color
        let value, unit: String
    }

    private var tileModels: [TileModel] {
        func w(_ v: Double?) -> String { v.map { "\(Int(abs($0).rounded()))" } ?? "—" }
        var tiles: [TileModel] = []
        if monitor.has(.solar) {
            tiles.append(.init(title: "Solar", icon: "sun.max.fill", color: solarColor, value: w(monitor.power(.solar)), unit: "W"))
        }
        if monitor.has(.grid) {
            tiles.append(.init(title: "House", icon: "house.fill", color: houseColor, value: w(monitor.house), unit: "W"))
            let grid = monitor.power(.grid)
            tiles.append(.init(title: (grid ?? 0) < 0 ? "To grid" : "From grid", icon: "bolt.fill", color: .secondary,
                               value: w(grid), unit: "W"))
        }
        if monitor.has(.battery) {
            let p = monitor.power(.battery)
            let title = p.map { $0 < 0 ? "Discharging" : "Charging" } ?? "Battery"
            tiles.append(.init(title: title, icon: batteryIcon(monitor.live?.stateOfCharge ?? 50), color: batteryColor,
                               value: w(p), unit: monitor.live?.stateOfCharge.map { "W · \(Int($0)) %" } ?? "W"))
        }
        return tiles
    }

    private func tile(_ title: String, _ icon: String, _ color: Color, _ value: String, _ unit: String,
                      compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(color == .secondary ? Color.secondary : color)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: compact ? 20 : 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(unit).font(compact ? .caption : .callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusBadge: some View {
        let live = monitor.lastUpdate != nil && monitor.live?.entries.contains { $0.reading != nil } == true
        return HStack(spacing: 5) {
            Circle().fill(live ? Color.green : Color.secondary).frame(width: 7, height: 7)
            if live, let t = monitor.lastUpdate {
                Text("Live · \(t.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("Offline")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    // MARK: Today

    @ViewBuilder
    private var stats: some View {
        if monitor.has(.grid) {
            let t = monitor.today
            let star = t?.flows[.grid]?.partial == true ? "*" : ""
            HStack(spacing: 0) {
                if monitor.has(.solar) { stat("Solar today", monitor.todaySolar.map { Format.kWh($0) }) }
                stat("Imported", t?.imported.map { Format.kWh($0) + star })
                stat("Exported", t?.exported.map { Format.kWh($0) + star })
                stat("Self-sufficient", t?.selfSufficiency.map { Format.percent($0) })
            }
        } else {
            HStack(spacing: 0) {
                stat("Today", monitor.todaySolar.map { Format.kWh($0) })
                stat("Peak today", monitor.peakSolarToday.map { Format.watts($0) })
                stat("Lifetime", monitor.lifetimeSolar.map { Format.kWh($0, digits: 1) })
            }
        }
    }

    @ViewBuilder
    private var todayChart: some View {
        if monitor.curve.count < 2 {
            placeholder
        } else {
            let series = Set(monitor.curve.map(\.series))
            Chart(monitor.curve) { p in
                if p.series == .solar {
                    AreaMark(x: .value("Time", p.time), y: .value("Power", p.watts), series: .value("Line", p.line))
                        .foregroundStyle(.linearGradient(colors: [solarColor.opacity(0.4), solarColor.opacity(0.05)],
                                                         startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                LineMark(x: .value("Time", p.time), y: .value("Power", p.watts), series: .value("Line", p.line))
                    .foregroundStyle(by: .value("Series", p.series.rawValue))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: p.series == .solar ? 2 : 1.5))
            }
            .chartForegroundStyleScale(domain: PowerPoint.Series.allCases.filter(series.contains).map(\.rawValue),
                                       range: PowerPoint.Series.allCases.filter(series.contains).map(color))
            .chartLegend(series.count > 1 ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .trailing, spacing: 4)
            .chartXScale(domain: todayDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let w = v.as(Int.self) { Text("\(w)") } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            } }
            .frame(height: 110)
        }
    }

    private func color(_ series: PowerPoint.Series) -> Color {
        switch series {
        case .solar: solarColor
        case .house: houseColor
        case .battery: batteryColor
        }
    }

    @ViewBuilder
    private var weekChart: some View {
        if monitor.days.isEmpty {
            placeholder
        } else {
            let usage = monitor.days.contains { $0.used != nil }
            // With a battery, "own" energy is solar or stored solar.
            let own = !usage ? "Solar" : monitor.has(.battery) ? "Own" : "From solar"
            Chart(monitor.days) { d in
                BarMark(x: .value("Day", d.start, unit: .day), y: .value("kWh", usage ? d.fromOwn ?? d.solar ?? 0 : d.solar ?? 0))
                    .foregroundStyle(by: .value("Source", own))
                if usage, let grid = d.imported {
                    BarMark(x: .value("Day", d.start, unit: .day), y: .value("kWh", grid))
                        .foregroundStyle(by: .value("Source", "From grid"))
                }
            }
            .chartForegroundStyleScale(domain: usage ? [own, "From grid"] : [own],
                                       range: usage ? [solarColor, houseColor.opacity(0.7)] : [solarColor])
            .chartLegend(usage ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .trailing, spacing: 4)
            .chartXScale(domain: weekDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let k = v.as(Double.self) { Text(String(format: "%g", k)) } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .day)) {
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            } }
            .frame(height: 80)
        }
    }

    // MARK: Devices

    private var deviceDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(monitor.live?.entries ?? []) { entry in
                section("\(entry.device.name) · \(entry.device.title)") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                        if let reading = entry.reading {
                            ForEach(reading.details, id: \.self) { d in
                                GridRow {
                                    Text(d.label).foregroundStyle(.secondary)
                                    HStack(spacing: 4) {
                                        Text(d.value)
                                        if d.warning {
                                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                                        }
                                    }
                                }
                            }
                        } else {
                            GridRow {
                                Text("Offline").foregroundStyle(.secondary)
                                Text(entry.device.host)
                            }
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()
                }
            }
        }
    }

    private func alarmList(_ alarms: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(alarms, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill") }
        }
        .font(.callout)
        .foregroundStyle(.red)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Welcome to WattBar").font(.headline)
            Text(monitor.configError
                 ?? "Add your solar inverter, grid meter or battery to see their power here. WattBar can find them on your network.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add devices…") {
                showDevices = true
                Task { await editor.scan() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if monitor.has(.grid), monitor.today?.flows[.grid]?.partial == true {
                Text("* Logging started during today, so today's grid totals are incomplete.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Toggle("Open at login", isOn: $openAtLogin)
                    .toggleStyle(.checkbox)
                    .onChange(of: openAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            NSLog("WattBar: login item: \(error)")
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Spacer()
                Button("Devices") { showDevices = true }
                Button("Refresh") { Task { await monitor.refresh() } }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .controlSize(.small)
        }
    }

    // MARK: Helpers

    /// 06:00–21:00, widened to whatever was logged (meters also log at night).
    private var todayDomain: ClosedRange<Date> {
        let start = Calendar.current.startOfDay(for: .now)
        let times = monitor.curve.map(\.time)
        let from = min(start.addingTimeInterval(6 * 3600), times.min() ?? .distantFuture)
        let to = max(start.addingTimeInterval(21 * 3600), times.max() ?? .distantPast)
        return from...to
    }

    private var weekDomain: ClosedRange<Date> {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return cal.date(byAdding: .day, value: -6, to: today)!...cal.date(byAdding: .day, value: 1, to: today)!
    }

    private var placeholder: some View {
        Text("No history yet. Run `wattbar service install` to start recording.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 50)
    }

    private func stat(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value ?? "—").font(.system(.callout, design: .rounded).weight(.medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}
