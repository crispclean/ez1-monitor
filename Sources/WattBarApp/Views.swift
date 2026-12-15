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
    @State private var showWeek = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if monitor.devices.isEmpty {
                emptyState
            } else {
                header
                chips.padding(.bottom, 4)
                metricGrid
                if let alarms = monitor.live?.alarms, !alarms.isEmpty { alarmCard(alarms) }
                historyCard
                deviceTable
            }
            footer
        }
        .padding(14)
        .frame(width: 372)
        .background(alignment: .top) {
            LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 320)
        }
    }

    /// Warm while the panels produce, cool otherwise.
    private var tint: Color { (monitor.power(.solar) ?? 0) > 0 ? solarColor : houseColor }

    /// Devices get their own window: resizing the menu bar panel for them would
    /// detach it from the menu bar.
    private func openDevices(scan: Bool = false) {
        monitor.scanWhenDevicesOpen = scan
        openWindow(id: DevicesWindow.id)
        NSApp.activate()
    }

    // MARK: Header

    private var header: some View {
        let h = headerModel
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: h.icon)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(h.color)
                .frame(width: 34)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(h.value)
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(h.label)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var headerModel: (icon: String, color: Color, value: String, label: String) {
        let icon: String
        if !monitor.has(.solar) {
            icon = "bolt.fill"
        } else if let w = monitor.power(.solar) {
            icon = w > 0 ? "sun.max.fill" : "sun.horizon.fill"
        } else {
            icon = "moon.zzz.fill"
        }
        let color = icon == "moon.zzz.fill" ? Color.indigo : icon == "bolt.fill" ? houseColor : solarColor
        if let share = monitor.today?.selfSufficiency {
            return (icon, color, "\(Int((share * 100).rounded())) %", rating(share))
        }
        if monitor.has(.solar) {
            return (icon, color, monitor.todaySolar.map { String(format: "%.2f", $0) } ?? "—", "kWh today")
        }
        return (icon, color, monitor.house.map { "\(Int($0.rounded()))" } ?? "—", "W in use")
    }

    private func rating(_ share: Double) -> String {
        switch share {
        case 0.8...: "self-sufficient · excellent"
        case 0.5..<0.8: "self-sufficient · good"
        case 0.2..<0.5: "self-sufficient"
        default: "self-sufficient · low"
        }
    }

    private var chips: some View {
        let live = monitor.lastUpdate != nil && monitor.live?.entries.contains { $0.reading != nil } == true
        return HStack(spacing: 6) {
            ForEach(monitor.live?.entries ?? []) { entry in
                chip(entry.device.name, dot: entry.reading != nil ? .green : .red)
            }
            if live, let t = monitor.lastUpdate {
                chip("Live \(t.formatted(date: .omitted, time: .shortened))", highlight: true)
            } else {
                chip("Offline")
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ text: String, dot: Color? = nil, highlight: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(highlight ? Color.green : Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(highlight ? Color.green.opacity(0.15) : Color.primary.opacity(0.07)))
    }

    // MARK: Metric cards

    private enum Visual {
        case spark(PowerPoint.Series, Color)
        case bar(Double, Color)
    }

    private struct Metric {
        let title, icon: String
        let color: Color
        var badge: String?
        let value, unit: String
        let visual: Visual
        let footer: String
    }

    private var metrics: [Metric] {
        func w(_ v: Double?) -> String { v.map { "\(Int(abs($0).rounded()))" } ?? "—" }
        var cards: [Metric] = []
        let today = monitor.today
        let star = today?.flows[.grid]?.partial == true ? "*" : ""

        if monitor.has(.solar) {
            let solarLine = monitor.live?.entries(.solar).compactMap(\.reading?.summary).joined(separator: " · ")
            cards.append(Metric(title: "Solar", icon: "sun.max", color: solarColor,
                                badge: monitor.peakSolarToday.map { "Peak \(Format.watts($0))" },
                                value: w(monitor.power(.solar) ?? 0), unit: "W",
                                visual: .spark(.solar, solarColor),
                                footer: monitor.solarOnline ? (solarLine ?? "") : "Asleep without sun"))
        }
        if monitor.has(.grid) {
            var share: String?
            if let s = monitor.power(.solar), let h = monitor.house, h > 0, s > 0 {
                share = "\(Int(min(100, s / h * 100).rounded())) % solar"
            }
            cards.append(Metric(title: "House", icon: "house", color: houseColor, badge: share,
                                value: w(monitor.house), unit: "W", visual: .spark(.house, houseColor),
                                footer: today?.used.map { "\(Format.kWh($0))\(star) used today" } ?? "In use now"))
            let grid = monitor.power(.grid)
            let phases = monitor.live?.entries(.grid).compactMap(\.reading?.summary).first
            cards.append(Metric(title: "Grid", icon: "bolt", color: .secondary,
                                badge: grid.map { $0 < 0 ? "Exporting" : "Importing" },
                                value: w(grid), unit: "W", visual: .spark(.grid, .secondary),
                                footer: phases ?? "From and to the grid"))
        }
        if monitor.has(.solar) {
            let best = max(monitor.days.compactMap(\.solar).max() ?? 0, monitor.todaySolar ?? 0)
            let fraction = best > 0 ? (monitor.todaySolar ?? 0) / best : 0
            cards.append(Metric(title: "Solar today", icon: "calendar", color: solarColor,
                                badge: monitor.lifetimeSolar.map { "\(Format.kWh($0, digits: 1)) total" },
                                value: monitor.todaySolar.map { String(format: "%.2f", $0) } ?? "—", unit: "kWh",
                                visual: .bar(fraction, solarColor),
                                footer: best > 0 ? "Best this week \(Format.kWh(best))" : "No history yet"))
        }
        if monitor.has(.battery) {
            let p = monitor.power(.battery)
            let soc = monitor.live?.stateOfCharge
            cards.append(Metric(title: "Battery", icon: batteryIcon(soc ?? 50), color: batteryColor,
                                badge: p.map { $0 < -5 ? "Discharging" : $0 > 5 ? "Charging" : "Idle" },
                                value: soc.map { "\(Int($0))" } ?? "—", unit: "%",
                                visual: .bar((soc ?? 0) / 100, batteryColor),
                                footer: p.map { "\(Format.watts(abs($0))) \($0 < 0 ? "to the house" : "stored")" } ?? "Offline"))
        }
        return cards
    }

    private var metricGrid: some View {
        let cards = metrics
        return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: cards.count, by: 2)), id: \.self) { i in
                GridRow {
                    metricCard(cards[i])
                    if i + 1 < cards.count {
                        metricCard(cards[i + 1])
                    }
                }
                .gridCellColumns(i + 1 < cards.count ? 1 : 2)
            }
        }
    }

    private func metricCard(_ m: Metric) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: m.icon).foregroundStyle(m.color == .secondary ? Color.secondary : m.color)
                    Text(m.title).lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge = m.badge { Badge(text: badge).fixedSize() }
                }
                .font(.system(size: 13, weight: .medium))
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(m.value)
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(m.unit).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Group {
                    switch m.visual {
                    case .spark(let series, let color): sparkline(series, color)
                    case .bar(let fraction, let color): ProgressBar(fraction: fraction, color: color)
                    }
                }
                .frame(height: 24)
                Text(m.footer)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    @ViewBuilder
    private func sparkline(_ series: PowerPoint.Series, _ color: Color) -> some View {
        let points = monitor.curve.filter { $0.series == series }
        if points.count < 2 {
            VStack { Spacer(); Rectangle().fill(color.opacity(0.4)).frame(height: 1) }
        } else {
            Chart(points) { p in
                AreaMark(x: .value("Time", p.time), y: .value("W", p.watts), series: .value("Line", p.line))
                    .foregroundStyle(.linearGradient(colors: [color.opacity(0.35), color.opacity(0.02)],
                                                     startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", p.time), y: .value("W", p.watts), series: .value("Line", p.line))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
            }
            .chartXScale(domain: todayDomain)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
        }
    }

    // MARK: Charts

    private var historyCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Picker("Period", selection: $showWeek) {
                        Text("Today").tag(false)
                        Text("Last 7 days").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Badge(text: showWeek ? (monitor.days.contains { $0.used != nil } ? "kWh used" : "kWh") : "W")
                }
                if showWeek { weekChart } else { todayChart }
            }
        }
    }

    @ViewBuilder
    private var todayChart: some View {
        let curve = monitor.curve.filter { $0.series != .grid }
        if curve.count < 2 {
            placeholder
        } else {
            let series = Set(curve.map(\.series))
            let shown = PowerPoint.Series.allCases.filter(series.contains)
            Chart(curve) { p in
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
            .chartForegroundStyleScale(domain: shown.map(\.rawValue), range: shown.map(color))
            .chartLegend(series.count > 1 ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
            .chartXScale(domain: todayDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let w = v.as(Int.self) { Text("\(w)") } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            } }
            .frame(height: 120)
        }
    }

    private func color(_ series: PowerPoint.Series) -> Color {
        switch series {
        case .solar: solarColor
        case .house: houseColor
        case .battery: batteryColor
        case .grid: .secondary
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
                    .cornerRadius(2)
                if usage, let grid = d.imported {
                    BarMark(x: .value("Day", d.start, unit: .day), y: .value("kWh", grid))
                        .foregroundStyle(by: .value("Source", "From grid"))
                        .cornerRadius(2)
                }
            }
            .chartForegroundStyleScale(domain: usage ? [own, "From grid"] : [own],
                                       range: usage ? [solarColor, houseColor.opacity(0.7)] : [solarColor])
            .chartLegend(usage ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
            .chartXScale(domain: weekDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let k = v.as(Double.self) { Text(String(format: "%g", k)) } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .day)) {
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            } }
            .frame(height: 90)
        }
    }

    // MARK: Devices

    private var deviceTable: some View {
        Card {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Devices")
                    Spacer()
                    Text("Power").frame(width: 70, alignment: .trailing)
                    Color.clear.frame(width: 22, height: 1)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

                ForEach(monitor.live?.entries ?? []) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(entry.device.name).font(.system(size: 14, weight: .semibold))
                        Text(entry.device.title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        if entry.reading?.details.contains(where: \.warning) == true {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.yellow)
                                .help(entry.reading?.details.filter(\.warning).map { "\($0.label): \($0.value)" }
                                    .joined(separator: "\n") ?? "")
                        }
                        Spacer()
                        Text(entry.reading.map { Format.watts($0.power) } ?? "Offline")
                            .font(.system(size: 13))
                            .foregroundStyle(entry.reading == nil ? .secondary : .primary)
                            .monospacedDigit()
                            .frame(width: 70, alignment: .trailing)
                        deviceMenu(entry)
                    }
                }
            }
        }
    }

    /// The device's details, like a process's in a system monitor.
    private func deviceMenu(_ entry: Live.Entry) -> some View {
        Menu {
            if let reading = entry.reading {
                ForEach(reading.details, id: \.self) { d in
                    Text("\(d.label): \(d.value)\(d.warning ? " ⚠️" : "")")
                }
            } else {
                Text("Not answering at \(entry.device.host)")
            }
            Divider()
            Button("Copy IP Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.device.host, forType: .string)
            }
            Button("Manage Devices…") { openDevices() }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 22)
        .foregroundStyle(.secondary)
    }

    private func alarmCard(_ alarms: [String]) -> some View {
        Card(tint: .red) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(alarms, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill") }
            }
            .font(.callout)
            .foregroundStyle(.red)
        }
    }

    private var emptyState: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Welcome to WattBar", systemImage: "bolt.horizontal.circle")
                    .font(.headline)
                Text(monitor.configError
                     ?? "Add your solar inverter, grid meter or battery to see their power here. WattBar can find them on your network.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Add devices…") { openDevices(scan: true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    footerButton(openAtLogin ? "checkmark.circle.fill" : "circle", "Open at login") {
                        openAtLogin.toggle()
                        do {
                            if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            NSLog("WattBar: login item: \(error)")
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                    Spacer(minLength: 0)
                    footerButton("slider.horizontal.3", "Devices") { openDevices() }
                    Spacer(minLength: 0)
                    footerButton("arrow.clockwise", "Refresh") { Task { await monitor.refresh() } }
                    Spacer(minLength: 0)
                    footerButton("power", "Quit") { NSApplication.shared.terminate(nil) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                if !monitor.devices.isEmpty {
                    Divider().padding(.horizontal, 14)
                    HStack(spacing: 0) { ForEach(footerStats, id: \.label) { stat($0.value, $0.label) } }
                        .padding(.vertical, 12)
                    if monitor.has(.grid), monitor.today?.flows[.grid]?.partial == true {
                        Text("* Logging started during today, so today's grid totals are incomplete.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding([.horizontal, .bottom], 12)
                    }
                }
            }
        }
    }

    private var footerStats: [(value: String, label: String)] {
        let t = monitor.today
        let star = t?.flows[.grid]?.partial == true ? "*" : ""
        func kWh(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) + star } ?? "—" }
        if monitor.has(.grid) {
            return [(kWh(t?.imported), "kWh imported"), (kWh(t?.exported), "kWh exported"), (kWh(t?.used), "kWh used")]
        }
        return [(monitor.todaySolar.map { String(format: "%.2f", $0) } ?? "—", "kWh today"),
                (monitor.peakSolarToday.map { "\(Int($0))" } ?? "—", "W peak"),
                (monitor.lifetimeSolar.map { String(format: "%.1f", $0) } ?? "—", "kWh lifetime")]
    }

    private func footerButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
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
        Text("No history yet. Click Start recording in the Devices window.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 50)
    }
}

// MARK: - Building blocks

/// A rounded panel, as in the macOS system monitors.
private struct Card<Content: View>: View {
    var padding: CGFloat = 12
    var tint: Color = .primary
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.08)))
    }
}

private struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

private struct ProgressBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(color.gradient)
                        .frame(width: max(8, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 8)
            Spacer(minLength: 0)
        }
    }
}
