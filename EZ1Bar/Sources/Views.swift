import Charts
import ServiceManagement
import SwiftUI

private let solarColor = Color.orange
private let houseColor = Color.blue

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
            if monitor.online, let r = monitor.reading {
                Image(systemName: r.watts > 0 ? "sun.max.fill" : "sun.horizon.fill")
                Text("\(r.watts) W")
            } else {
                Image(systemName: "moon.zzz.fill")
            }
            if let g = monitor.grid {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.leading, 6)
                Text("\(signed(g.watts)) W")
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
        var parts = [monitor.online ? "Solar \(monitor.solarWatts) watts" : "Solar offline"]
        if let g = monitor.grid {
            parts.append(g.watts >= 0 ? "importing \(g.watts) watts" : "exporting \(-g.watts) watts")
        }
        return parts.joined(separator: ", ")
    }
}

/// "+166" when importing from the grid, "−40" when exporting to it.
func signed(_ w: Int) -> String { w > 0 ? "+\(w)" : w < 0 ? "−\(-w)" : "0" }

struct PopoverView: View {
    let monitor: Monitor
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if monitor.hasGrid { nowTiles } else { solarHeader }
            stats
            section(monitor.hasGrid ? "Today · W" : "Today") { todayChart }
            section(monitor.hasGrid ? "Last 7 days · kWh used" : "Last 7 days · kWh") { weekChart }
            if let g = monitor.grid { gridDetails(g) }
            if !monitor.alarms.isEmpty { alarmList }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: Now

    /// With a P1 Meter: where the power comes from and where it goes, right now.
    private var nowTiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                tile("Solar", "sun.max.fill", solarColor,
                     monitor.online ? "\(monitor.solarWatts)" : "—")
                tile("House", "house.fill", houseColor,
                     monitor.houseWatts.map { "\($0)" } ?? "—")
                tile(gridTitle, "bolt.fill", .secondary,
                     monitor.grid.map { "\(abs($0.watts))" } ?? "—")
            }
            HStack {
                Group {
                    if monitor.online, let r = monitor.reading {
                        Text("Panel 1  \(r.p1) W  ·  Panel 2  \(r.p2) W")
                    } else {
                        Text("Inverter asleep (no sun)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                statusBadge
            }
        }
    }

    private var gridTitle: String {
        guard let w = monitor.grid?.watts else { return "Grid" }
        return w < 0 ? "To grid" : "From grid"
    }

    private func tile(_ title: String, _ icon: String, _ color: Color, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(color == .secondary ? Color.secondary : color)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("W").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Without a P1 Meter: just the inverter, large.
    private var solarHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(monitor.online ? "\(monitor.solarWatts)" : "—")
                    .font(.system(size: 36, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("W").font(.title3).foregroundStyle(.secondary)
                Spacer()
                statusBadge
            }
            Group {
                if monitor.online, let r = monitor.reading {
                    Text("Panel 1  \(r.p1) W   ·   Panel 2  \(r.p2) W")
                } else {
                    Text("Inverter offline. It switches off when there's no sun.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(monitor.lastUpdate != nil && (monitor.online || monitor.grid != nil) ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
            if monitor.online || monitor.grid != nil, let t = monitor.lastUpdate {
                Text("Live · \(t.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("Offline")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Today

    @ViewBuilder
    private var stats: some View {
        if monitor.hasGrid {
            let g = monitor.todayGrid
            HStack(spacing: 0) {
                stat("Solar today", monitor.todaySolar.map { kWh($0) })
                stat("Imported", g.map { kWh($0.imported) + ($0.partial ? "*" : "") })
                stat("Exported", g.map { kWh($0.exported) + ($0.partial ? "*" : "") })
                stat("Self-sufficient", monitor.todaySelfSufficiency.map { "\(Int(($0 * 100).rounded())) %" })
            }
        } else {
            HStack(spacing: 0) {
                stat("Today", monitor.todaySolar.map { String(format: "%.2f kWh", $0) })
                stat("Peak today", monitor.peakToday.map { "\($0) W" })
                stat("Lifetime", monitor.lifetime.map { String(format: "%.1f kWh", $0) })
            }
        }
    }

    @ViewBuilder
    private var todayChart: some View {
        if monitor.history.today.count < 2 {
            placeholder
        } else {
            Chart(monitor.history.today) { p in
                if p.series == "Solar" {
                    AreaMark(x: .value("Time", p.time), y: .value("Power", p.watts), series: .value("Line", p.line))
                        .foregroundStyle(.linearGradient(colors: [solarColor.opacity(0.4), solarColor.opacity(0.05)],
                                                         startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                LineMark(x: .value("Time", p.time), y: .value("Power", p.watts), series: .value("Line", p.line))
                    .foregroundStyle(by: .value("Series", p.series == "Solar" ? "Solar" : "House use"))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: p.series == "Solar" ? 2 : 1.5))
            }
            .chartForegroundStyleScale(["Solar": solarColor, "House use": houseColor])
            .chartLegend(monitor.history.hasGrid ? .visible : .hidden)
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

    @ViewBuilder
    private var weekChart: some View {
        if monitor.history.isEmpty {
            placeholder
        } else {
            Chart(monitor.history.days) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("kWh", d.fromSolar))
                    .foregroundStyle(by: .value("Source", "From solar"))
                if let g = d.grid {
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("kWh", g.imported))
                        .foregroundStyle(by: .value("Source", "From grid"))
                }
            }
            .chartForegroundStyleScale(["From solar": solarColor, "From grid": houseColor.opacity(0.7)])
            .chartLegend(monitor.history.hasGrid ? .visible : .hidden)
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

    // MARK: Grid details

    private func gridDetails(_ g: GridReading) -> some View {
        section("Meter") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let avg = g.activePowerAverageW {
                    row("Quarter-hour", "\(Int(avg.rounded())) W average so far")
                }
                if let peak = g.montlyPowerPeakW {
                    row("Month peak", String(format: "%.2f kW", peak / 1000)
                        + (g.peakTime.map { "  ·  " + $0.formatted(.dateTime.day().month().hour().minute()) } ?? ""))
                }
                if !g.phases.isEmpty {
                    row("Phases", g.phases.enumerated().map { "L\($0.offset + 1) \($0.element) W" }.joined(separator: "  ·  "))
                }
                if let wifi = g.wifiStrength {
                    GridRow {
                        Text("Wi-Fi").foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text("\(wifi) %")
                            if wifi < 40 {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                                Text("weak signal").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value)
        }
    }

    private var alarmList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(monitor.alarms, id: \.self) { alarm in
                Label(alarm, systemImage: "exclamationmark.triangle.fill")
            }
        }
        .font(.callout)
        .foregroundStyle(.red)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if monitor.todayGrid?.partial == true {
                Text("* Meter logging started during today, so today's grid totals are incomplete.")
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
                            NSLog("EZ1Bar: login item: \(error)")
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Spacer()
                Button("Refresh") { Task { await monitor.refresh() } }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .controlSize(.small)
        }
    }

    // MARK: Helpers

    private func kWh(_ v: Double) -> String { String(format: "%.2f kWh", v) }

    /// 06:00–21:00, widened to whatever was logged (the meter also logs at night).
    private var todayDomain: ClosedRange<Date> {
        let start = Calendar.current.startOfDay(for: .now)
        let from = min(start.addingTimeInterval(6 * 3600), monitor.history.today.map(\.time).min() ?? .distantFuture)
        let to = max(start.addingTimeInterval(21 * 3600), monitor.history.today.map(\.time).max() ?? .distantPast)
        return from...to
    }

    private var weekDomain: ClosedRange<Date> {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return cal.date(byAdding: .day, value: -6, to: today)!...cal.date(byAdding: .day, value: 1, to: today)!
    }

    private var placeholder: some View {
        Text("No history yet. Run `ez1 service install` to start recording.")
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
