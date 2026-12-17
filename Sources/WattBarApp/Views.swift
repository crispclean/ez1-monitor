import Charts
import ServiceManagement
import SwiftUI
import WattCore

private let solarColor = Color.orange
private let houseColor = Color.blue
private let batteryColor = Color.green
private let gridColor = Color.gray
private let priceColor = Color.purple
private let panelBackground = Color(red: 0.10, green: 0.10, blue: 0.11)

// MARK: - Menu bar label

/// How the menu bar item arranges its values.
enum MenuBarLayout: String, CaseIterable {
    case horizontal, vertical

    static let key = "menuBarLayout"
    var title: String { rawValue.capitalized }
}

struct MenuLabel: View {
    let monitor: Monitor
    @AppStorage(MenuBarLayout.key) private var layout = MenuBarLayout.horizontal

    var body: some View {
        // A menu bar item flattens text with inline icons to plain text, dropping the
        // icons, so the whole label is drawn into one template image instead.
        Image(nsImage: Self.image(for: monitor, layout: layout))
            .accessibilityLabel(Self.accessibilityText(for: monitor))
    }

    /// One value in the menu bar: an icon and its text, or an icon alone.
    private struct Item: Identifiable {
        let icon: String
        let text: String?
        var iconSize: CGFloat?
        var id: String { icon }
    }

    private static func items(for monitor: Monitor) -> [Item] {
        var items: [Item] = []
        if monitor.has(.solar) {
            if let w = monitor.power(.solar) {
                items.append(Item(icon: w > 0 ? "sun.max.fill" : "sun.horizon.fill", text: Format.watts(w)))
            } else {
                items.append(Item(icon: "moon.zzz.fill", text: nil))
            }
        }
        if let w = monitor.power(.grid) {
            items.append(Item(icon: "bolt.fill", text: "\(signed(w)) W", iconSize: 10))
        }
        if monitor.has(.battery), let soc = monitor.live?.stateOfCharge {
            items.append(Item(icon: batteryIcon(soc), text: "\(Int(soc)) %"))
        }
        if monitor.devices.isEmpty {
            items.append(Item(icon: "bolt.horizontal.circle", text: nil))
        }
        return items
    }

    static func image(for monitor: Monitor, layout: MenuBarLayout = .horizontal) -> NSImage {
        let items = items(for: monitor)
        let content = Group {
            if layout == .vertical, items.count > 1 {
                stacked(items)
            } else {
                HStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        Image(systemName: item.icon)
                            .font(item.iconSize.map { .system(size: $0, weight: .medium) })
                            .padding(.leading, i > 0 ? 6 : 0)
                        if let text = item.text { Text(text) }
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.vertical, 1)
            }
        }
        .monospacedDigit()
        .foregroundStyle(.black)

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true  // follows the menu bar's light/dark appearance
        return image
    }

    /// Two values above each other, right-aligned, like a network speed meter; a
    /// third (the battery) goes beside them.
    private static func stacked(_ items: [Item]) -> some View {
        let column = Array(items.prefix(2)), rest = Array(items.dropFirst(2))
        return HStack(spacing: 6) {
            Grid(alignment: .trailing, horizontalSpacing: 3, verticalSpacing: -1) {
                ForEach(column) { item in
                    GridRow {
                        Image(systemName: item.icon)
                            .font(.system(size: 8, weight: .semibold))
                            .frame(width: 10)   // icons differ in width; centre them in one column
                        Text(item.text ?? "—")
                    }
                }
            }
            .font(.system(size: 10, weight: .semibold))
            ForEach(rest) { item in
                HStack(spacing: 3) {
                    Image(systemName: item.icon)
                    if let text = item.text { Text(text) }
                }
                .font(.system(size: 13, weight: .medium))
            }
        }
        .frame(height: 22)
    }

    static func accessibilityText(for monitor: Monitor) -> String {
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

extension EnvironmentValues {
    /// Set when rendering images (`--snapshot`): ImageRenderer can't draw AppKit-backed
    /// controls such as menus and segmented pickers, so they're drawn as lookalikes.
    @Entry var isSnapshot = false
}

struct PopoverView: View {
    let monitor: Monitor
    /// Nil in snapshots.
    let updater: Updater?
    let alerts: Alerts?
    let curtailer: Curtailer?
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var period: Period

    init(monitor: Monitor, updater: Updater? = nil, alerts: Alerts? = nil, curtailer: Curtailer? = nil, period: Period = .today) {
        self.curtailer = curtailer
        self.monitor = monitor
        self.updater = updater
        self.alerts = alerts
        _period = State(initialValue: period)
    }

    /// What the history card shows.
    enum Period: String, CaseIterable, Identifiable {
        case today, week, month, year

        var id: Self { self }
        var title: String { ["today": "Today", "week": "7 Days", "month": "Month", "year": "Year"][rawValue]! }
        var span: Span? { Span(rawValue: rawValue) }
    }
    @AppStorage(MenuBarLayout.key) private var menuBarLayout = MenuBarLayout.horizontal
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(\.openDevices) private var openDevicesWindow
    @Environment(\.openWelcome) private var openWelcome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if monitor.devices.isEmpty {
                emptyState
            } else {
                header
                chips.padding(.bottom, 4)
                metricGrid
                if let alarms = monitor.live?.alarms, !alarms.isEmpty { alarmCard(alarms) }
                if let curtailer, curtailer.active { curtailCard(curtailer) }
                historyCard
                deviceTable
            }
            updateCard
            diagnosticsCard
            footer
        }
        .padding(14)
        .frame(width: 372)
        // Always dark, like a system monitor: near-black, warmed at the top while the
        // panels produce and cooled at night.
        .background {
            ZStack(alignment: .top) {
                panelBackground
                LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 380)
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }

    /// Warm while the panels produce, cool otherwise.
    private var tint: Color { (monitor.power(.solar) ?? 0) > 0 ? solarColor : houseColor }

    /// Devices get their own window: resizing the menu bar panel for them would
    /// detach it from the menu bar.
    private func openDevices(scan: Bool = false) {
        openDevicesWindow(scan)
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
            return (icon, color, "\(Int((share * 100).rounded())) %", "self-sufficient today")
        }
        if monitor.has(.solar) {
            return (icon, color, monitor.todaySolar.map { String(format: "%.2f", $0) } ?? "—", "kWh today")
        }
        return (icon, color, monitor.house.map { "\(Int($0.rounded()))" } ?? "—", "W in use")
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
        /// Parts of a whole, side by side: what supplies the house.
        case split([(Double, Color)])
        /// Price per quarter-hour (€/kWh) through today and tomorrow, now marked.
        case prices([(time: Date, price: Double)])
    }

    private struct Metric {
        let title, icon: String
        let color: Color
        var badge: String?
        let value, unit: String
        let visual: Visual
        let footer: Text
    }

    private var metrics: [Metric] {
        func w(_ v: Double?) -> String { v.map { "\(Int(abs($0).rounded()))" } ?? "—" }
        var cards: [Metric] = []

        if monitor.has(.solar) {
            cards.append(Metric(title: "Solar", icon: "sun.max", color: solarColor,
                                badge: monitor.peakSolarToday.map { "Peak \(Format.watts($0))" },
                                value: w(monitor.power(.solar) ?? 0), unit: "W",
                                visual: .spark(.solar, solarColor),
                                footer: Text(monitor.todaySolar.map { String(format: "%.2f kWh today", $0) }
                                             ?? (monitor.solarOnline ? "" : "Asleep without sun"))))
        }
        if monitor.has(.grid) {
            var share: String?
            if let s = monitor.power(.solar), let h = monitor.house, h > 0, s > 0, s < h {  // all solar: the footer says so
                share = "\(Int(min(100, s / h * 100).rounded()))% solar"
            }
            cards.append(Metric(title: "House", icon: "house", color: houseColor, badge: share,
                                value: w(monitor.house), unit: "W", visual: .split(houseSources),
                                footer: houseFooter))
            let grid = monitor.power(.grid)
            let phases = monitor.live?.entries(.grid).compactMap(\.reading?.summary).first
            cards.append(Metric(title: "Grid", icon: "bolt", color: .secondary,
                                badge: grid.map { $0 < 0 ? "Exporting" : "Importing" },
                                value: grid.map(signed) ?? "—", unit: "W", visual: .spark(.grid, .secondary),
                                footer: Text(phases ?? "From and to the grid")))
        }
        if let demand = monitor.live?.demand {
            cards.append(demandCard(demand))
        }
        if let price = priceCard { cards.append(price) }
        if monitor.has(.battery) {
            let p = monitor.power(.battery)
            let soc = monitor.live?.stateOfCharge
            cards.append(Metric(title: "Battery", icon: batteryIcon(soc ?? 50), color: batteryColor,
                                badge: p.map { $0 < -5 ? "Discharging" : $0 > 5 ? "Charging" : "Idle" },
                                value: soc.map { "\(Int($0))" } ?? "—", unit: "%",
                                visual: .bar((soc ?? 0) / 100, batteryColor),
                                footer: Text(p.map { "\(Format.watts(abs($0))) \($0 < 0 ? "to the house" : "stored")" } ?? "Offline")))
        }
        return cards
    }

    /// The capacity tariff bills the month's highest quarter-hour average, at least 2.5 kW
    /// (Flanders). The bar shows how close this quarter-hour comes to that.
    private func demandCard(_ d: Demand) -> Metric {
        let limit = max(d.monthPeak ?? 0, Peak.minimum)
        let fraction = d.average / limit
        let forecast = monitor.power(.grid).flatMap { Peak.forecast(average: d.average, importing: $0, monthPeak: d.monthPeak) }
        let heading = forecast?.exceeds == true
        let color: Color = d.average > limit || heading ? .red : fraction > 0.8 ? solarColor : houseColor
        var footer = d.monthPeak.map { String(format: "Month peak %.2f kW", $0 / 1000) } ?? "No peak yet this month"
        if let f = forecast, f.avoidable {
            footer = String(format: "Heading for %.1f kW: keep below %.1f kW", f.projected / 1000, f.allowed / 1000)
        } else if d.average > limit || heading {
            footer = "New month peak"
        } else if fraction > 0.8 {
            footer = "Close to the month peak"
        } else if let cost = monitor.prices?.capacityCost(monthPeak: d.monthPeak) {
            footer = String(format: "%.2f kW peak", limit / 1000) + " · \(Format.euros(cost))/mo"
        } else if let t = d.monthPeakTime {
            footer += " · " + t.formatted(.dateTime.day().month(.abbreviated))
        }
        return Metric(title: "Quarter-hour", icon: "gauge.with.needle", color: color,
                      value: "\(Int(d.average.rounded()))", unit: "W avg",
                      visual: .bar(fraction, color),
                      footer: fraction > 0.8 || heading ? Text(footer).foregroundStyle(color) : Text(footer))
    }

    /// The market price now, by the tariff's formula, with the cheapest time to use power.
    private var priceCard: Metric? {
        guard let prices = monitor.prices, prices.usesMarket, let market = monitor.market,
              let spot = market.price(at: .now) else { return nil }
        // The rate that follows the market: usually import; export-only formulas too.
        let importing = prices.importRate.usesMarket
        let rate = importing ? prices.importRate : prices.exportRate
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let points = market.points(from: today, to: today.addingTimeInterval(2 * 86_400))
            .compactMap { p in rate.price(spot: p.price).map { (time: p.time, price: $0) } }
        func cents(_ eur: Double) -> String { String(format: "%.1f", eur * 100) }
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }

        var footer = Text("")
        var badge: String?
        var value = rate.price(spot: spot) ?? 0
        if prices.billing == .month {
            let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: .now))!
            if let avg = market.average(from: monthStart, to: .now.addingTimeInterval(900)).flatMap({ rate.price(spot: $0) }) {
                value = avg
                badge = "Month avg"
                footer = Text("Now \(cents(rate.price(spot: spot) ?? 0)) c · billed at the month's average")
            }
        } else if let n = market.negative(rate: prices.exportRate) {
            footer = Text("Export costs money \(time(n.start))–\(time(n.end))").foregroundStyle(.red)
        } else if importing, let w = market.cheapest(rate: rate) {
            let day = cal.isDateInToday(w.start) ? "" : " tomorrow"
            footer = Text("Cheapest \(time(w.start))–\(time(w.end))\(day) · \(cents(w.price)) c")
        }
        if badge == nil, points.contains(where: { !cal.isDateInToday($0.time) }) { badge = "+ tomorrow" }
        return Metric(title: importing ? "Price" : "Export price", icon: "eurosign.circle", color: priceColor,
                      badge: badge, value: cents(value), unit: "c/kWh", visual: .prices(points), footer: footer)
    }

    @ViewBuilder
    private func priceChart(_ points: [(time: Date, price: Double)]) -> some View {
        if points.count < 2 {
            VStack { Spacer(); Rectangle().fill(priceColor.opacity(0.4)).frame(height: 1) }
        } else {
            let now = Peak.start(of: .now)
            let prices = points.map(\.price)
            let (lo, hi) = (min(prices.min()!, 0 < prices.min()! ? prices.min()! : 0), prices.max()!)
            let floor = lo - max(hi - lo, 0.01) * 0.25   // low prices still show as a sliver
            Chart(points, id: \.time) { p in
                RectangleMark(xStart: .value("From", p.time), xEnd: .value("To", p.time.addingTimeInterval(840)),
                              yStart: .value("Base", floor), yEnd: .value("Price", p.price))
                    .foregroundStyle(p.price < 0 ? Color.red
                                     : p.time == now ? priceColor : priceColor.opacity(p.time < now ? 0.3 : 0.6))
            }
            .chartXScale(domain: (points.first!.time)...(points.last!.time.addingTimeInterval(900)))
            .chartYScale(domain: floor...hi)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
        }
    }

    /// Where the house's power comes from right now: own solar, the grid, the battery.
    private var houseParts: (solar: Double, grid: Double, battery: Double) {
        let house = monitor.house ?? 0
        let solar = min(max(0, monitor.power(.solar) ?? 0), house)
        let grid = max(0, monitor.power(.grid) ?? 0)
        let battery = max(0, -(monitor.power(.battery) ?? 0))
        return (solar, grid, battery)
    }

    private var houseSources: [(Double, Color)] {
        let p = houseParts
        return [(p.solar, solarColor), (p.grid, gridColor), (p.battery, batteryColor)].filter { $0.0 > 0 }
    }

    /// "91 W solar + 176 W grid", coloured like the bar above it.
    private var houseFooter: Text {
        let p = houseParts
        if let grid = monitor.power(.grid), grid < 0, p.battery == 0 {
            return Text("All from solar, \(Int(-grid.rounded())) W to the grid").foregroundStyle(solarColor)
        }
        var parts: [Text] = []
        if monitor.has(.solar) { parts.append(Text("\(Int(p.solar.rounded())) W solar").foregroundStyle(solarColor)) }
        parts.append(Text("\(Int(p.grid.rounded())) W grid").foregroundStyle(.secondary))
        if p.battery > 0 { parts.append(Text("\(Int(p.battery.rounded())) W battery").foregroundStyle(batteryColor)) }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(" + ").foregroundStyle(.secondary) + $1 }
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
                    Text(m.title).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    if let badge = m.badge { Badge(text: badge) }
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
                    case .split(let parts): SplitBar(parts: parts)
                    case .prices(let points): priceChart(points)
                    }
                }
                .frame(height: 24)
                m.footer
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
                    if isSnapshot {
                        SegmentedLookalike(titles: Period.allCases.map(\.title),
                                           selected: Period.allCases.firstIndex(of: period)!)
                    } else {
                        Picker("Period", selection: $period) {
                            ForEach(Period.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Spacer()
                    Badge(text: badge)
                }
                if period == .today { todayChart } else if let report { barChart(report) } else { placeholder }
                Divider()
                HStack(spacing: 0) { ForEach(periodStats, id: \.label) { stat($0.value, $0.label) } }
                if let report, let line = comparison(report) { line }
                if let money = periodMoney { moneyLine(money) }
                if monitor.has(.grid), (period == .today ? monitor.today : report?.total)?.flows[.grid]?.partial == true {
                    Text("* Logging started during \(period == .today ? "today" : "this period"), so its grid totals are incomplete.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The chosen period's totals; nil for today, which is drawn from the live curve.
    private var report: Report? { period.span.flatMap { monitor.reports[$0] } }

    private var badge: String {
        let usage = report?.days.contains { $0.used != nil } ?? false
        switch period {
        case .today: return "W"
        case .week: return usage ? "kWh used" : "kWh"
        case .month: return Date.now.formatted(.dateTime.month(.abbreviated)) + " · kWh"
        case .year: return Date.now.formatted(.dateTime.year()) + " · kWh"
        }
    }

    /// Euros for what the chart shows, once prices are entered.
    private var periodMoney: Money? { period == .today ? monitor.todayMoney : report?.money }

    private func moneyLine(_ m: Money) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "eurosign.circle")
            Text(m.cost >= 0 ? "\(Format.euros(m.cost)) energy cost" : "\(Format.euros(-m.cost)) earned on balance")
            Text("·")
            Text("solar saved \(Format.euros(m.solarValue))").foregroundStyle(solarColor)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .help("Energy cost: grid import minus what the export earned. Solar saved: own power you didn't buy, "
              + "plus the export. Prices are set in the Devices window.")
    }

    /// "Used −8 % · solar +20 % vs. 1–17 Nov", once that stretch was recorded.
    private func comparison(_ r: Report) -> Text? {
        func percent(_ change: Double) -> String {
            let p = Int((change * 100).rounded())
            return p == 0 ? "±0 %" : p > 0 ? "+\(p) %" : "−\(-p) %"
        }
        var parts: [Text] = []
        if let c = r.change(\.used) {
            parts.append(Text("Used \(percent(c))").foregroundStyle(c <= 0 ? Color.green : .secondary))
        }
        if monitor.has(.solar), let c = r.change(\.solar) {
            parts.append(Text("\(parts.isEmpty ? "Solar" : "solar") \(percent(c))").foregroundStyle(c >= 0 ? solarColor : .secondary))
        }
        guard let first = parts.first else { return nil }
        let last = r.previousEnd.addingTimeInterval(-1)
        let range: String
        switch r.span {
        case .week: range = "the week before"
        case .month: range = (r.previousStart..<last).formatted(.interval.day().month(.abbreviated))
        case .year: range = (r.previousStart..<last).formatted(.interval.day().month(.abbreviated).year())
        }
        let line = parts.dropFirst().reduce(first) { $0 + Text(" · ").foregroundStyle(.secondary) + $1 }
        return line + Text(" vs. \(range)").foregroundStyle(.secondary)
    }

    /// Totals for what the chart shows: today since midnight, or the period so far.
    private var periodStats: [(value: String, label: String)] {
        func kWh(_ v: Double?, _ mark: String = "") -> String {
            v.map { String(format: $0 >= 100 ? "%.0f" : $0 >= 10 ? "%.1f" : "%.2f", $0) + mark } ?? "—"
        }
        let star = { (s: Summary?) in s?.flows[.grid]?.partial == true ? "*" : "" }
        if period != .today {
            let t = report?.total
            if monitor.has(.grid) {
                return [(kWh(t?.imported, star(t)), "kWh imported"), (kWh(t?.exported, star(t)), "kWh exported"),
                        (kWh(t?.used, star(t)), "kWh used")]
            }
            let solar = report?.days.compactMap(\.solar) ?? []
            return [(kWh(t?.solar), "kWh solar"), (kWh(solar.max()), "kWh best day"),
                    (kWh(solar.isEmpty ? nil : solar.reduce(0, +) / Double(solar.count)), "kWh a day")]
        }
        if monitor.has(.grid) {
            let t = monitor.today
            return [(kWh(t?.imported, star(t)), "kWh imported"), (kWh(t?.exported, star(t)), "kWh exported"),
                    (kWh(t?.used, star(t)), "kWh used")]
        }
        return [(kWh(monitor.todaySolar), "kWh solar"),
                (monitor.peakSolarToday.map { "\(Int($0))" } ?? "—", "W peak"),
                (monitor.lifetimeSolar.map { String(format: "%.1f", $0) } ?? "—", "kWh lifetime")]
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

    /// A bar per day (7 days, month) or per month (year): own energy and the grid's.
    @ViewBuilder
    private func barChart(_ report: Report) -> some View {
        if report.bars.isEmpty {
            placeholder
        } else {
            let usage = report.days.contains { $0.used != nil }
            // With a battery, "own" energy is solar or stored solar.
            let own = !usage ? "Solar" : monitor.has(.battery) ? "Own" : "From solar"
            let unit: Calendar.Component = report.span == .year ? .month : .day
            let labelled = report.span != .month   // the month's 31 bars are too narrow for totals
            Chart(report.bars) { d in
                BarMark(x: .value("Date", d.start, unit: unit), y: .value("kWh", usage ? d.fromOwn ?? d.solar ?? 0 : d.solar ?? 0))
                    .foregroundStyle(by: .value("Source", own))
                    .cornerRadius(2)
                if usage, let grid = d.imported {
                    BarMark(x: .value("Date", d.start, unit: unit), y: .value("kWh", grid))
                        .foregroundStyle(by: .value("Source", "From grid"))
                        .cornerRadius(2)
                }
                // The total above its bar.
                let total = barTotal(d, usage: usage)
                if labelled, total > 0 {
                    PointMark(x: .value("Date", d.start, unit: unit), y: .value("kWh", total))
                        .opacity(0)
                        .annotation(position: .top, spacing: 2) {
                            Text(String(format: total < 10 ? "%.1f" : "%.0f", total))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                }
            }
            .chartYScale(domain: 0...(max(report.bars.map { barTotal($0, usage: usage) }.max() ?? 0, 0.1) * (labelled ? 1.25 : 1.05)))
            .chartForegroundStyleScale(domain: usage ? [own, "From grid"] : [own],
                                       range: usage ? [solarColor, gridColor] : [solarColor])
            .chartLegend(usage ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
            .chartXScale(domain: report.start...report.end)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let k = v.as(Double.self) { Text(String(format: "%g", k)) } }
            } }
            .chartXAxis { xAxis(report) }
            .frame(height: 110)
        }
    }

    private func barTotal(_ d: Summary, usage: Bool) -> Double {
        usage ? (d.fromOwn ?? d.solar ?? 0) + (d.imported ?? 0) : d.solar ?? 0
    }

    private func xAxis(_ report: Report) -> some AxisContent {
        let cal = Calendar.current
        switch report.span {
        case .week:
            return AnyAxisContent(AxisMarks(values: .stride(by: .day)) {
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            })
        case .month:
            // The 1st, 8th, 15th …, under the middle of their bar.
            let days = stride(from: 0, to: cal.range(of: .day, in: .month, for: report.start)?.count ?? 30, by: 7).map {
                cal.date(byAdding: .day, value: $0, to: report.start)!.addingTimeInterval(12 * 3600)
            }
            return AnyAxisContent(AxisMarks(values: days) {
                AxisValueLabel(format: .dateTime.day(), anchor: .top)
            })
        case .year:
            return AnyAxisContent(AxisMarks(values: .stride(by: .month)) {
                AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
            })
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
    @ViewBuilder
    private func deviceMenu(_ entry: Live.Entry) -> some View {
        if isSnapshot {
            Image(systemName: "ellipsis").frame(width: 22).foregroundStyle(.secondary)
        } else {
            deviceMenuControl(entry)
        }
    }

    private func deviceMenuControl(_ entry: Live.Entry) -> some View {
        Menu {
            if let reading = entry.reading {
                if let summary = reading.summary { Text(summary) }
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

    /// While an inverter is turned down because exporting costs money.
    private func curtailCard(_ c: Curtailer) -> some View {
        let watts = c.limits.values.reduce(0, +)
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        var detail = c.price.map { "Exporting costs \(String(format: "%.1f", -$0 * 100)) c/kWh" } ?? "Exporting costs money"
        if let until = c.until { detail += " until \(time(until))" }
        detail += ". Back to \(c.original.values.reduce(0, +)) W after."
        return Card(tint: solarColor) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max.trianglebadge.exclamationmark")
                        .font(.system(size: 20))
                        .foregroundStyle(solarColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(watts > 0 ? "Solar turned down to \(watts) W" : "Solar turned down")
                            .font(.callout.weight(.medium))
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("Full Power") { Task { await c.fullPower() } }
                        .controlSize(.small)
                        .help("Back to full power until the export price turns positive")
                }
                if let problem = c.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A newer version, or the answer to "Check for Updates…".
    @ViewBuilder
    private var updateCard: some View {
        if let updater, let release = updater.available {
            Card(tint: .blue) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("WattBar \(release.version) is available").font(.callout.weight(.medium))
                        Link("What's new", destination: release.page).font(.caption)
                    }
                    Spacer()
                    Button("Update") { updater.update() }
                        .controlSize(.small)
                        .help(Updates.homebrew == nil ? "Opens the download page" : "Runs brew upgrade in Terminal, then opens WattBar again")
                }
            }
        } else if let updater, updater.upToDate {
            Card {
                Label("WattBar \(wattBarVersion) is the latest version.", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// While the diagnostics report is collected, and once it's copied.
    @ViewBuilder
    private var diagnosticsCard: some View {
        let copier = DiagnosticsCopier.shared
        if copier.collecting || copier.justCopied {
            Card {
                HStack(spacing: 8) {
                    if copier.collecting {
                        ProgressView().controlSize(.small)
                        Text("Asking each device for the diagnostics…")
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Diagnostics copied. Paste them into a message to whoever helps you.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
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
                Button("Add devices…") { openWelcome(true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    settingsMenu
                    Spacer(minLength: 0)
                    footerButton("slider.horizontal.3", "Devices") { openDevices() }
                    Spacer(minLength: 0)
                    footerButton("arrow.clockwise", "Refresh") { Task { await monitor.refresh() } }
                    Spacer(minLength: 0)
                    footerButton("power", "Quit") { NSApplication.shared.terminate(nil) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

            }
        }
    }

    @ViewBuilder
    private var settingsMenu: some View {
        if isSnapshot {
            settingsLabel.foregroundStyle(.secondary)
        } else {
            settingsMenuControl
        }
    }

    private var settingsLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "gearshape")
            Text("Settings")
        }
        .font(.system(size: 13, weight: .medium))
    }

    private var settingsMenuControl: some View {
        Menu {
            Toggle("Open at Login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
            Picker("Menu Bar Values", selection: $menuBarLayout) {
                ForEach(MenuBarLayout.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            if let alerts {
                Divider()
                Section("Notifications") {
                    if monitor.live?.demand != nil {
                        Toggle("Before a New Quarter-Hour Peak", isOn: Binding(get: { alerts.peakWarning },
                                                                             set: { alerts.peakWarning = $0 }))
                    }
                    if monitor.has(.grid) && monitor.has(.solar) {
                        Picker("Solar Surplus", selection: Binding(get: { alerts.surplusThreshold },
                                                                   set: { alerts.surplusThreshold = $0 })) {
                            ForEach(Alerts.surplusChoices, id: \.self) { w in
                                Text(w == 0 ? "Off" : "Above \(w) W for 10 Minutes").tag(w)
                            }
                        }
                    }
                }
            }
            if let curtailer, Curtailer.possible(monitor.devices) {
                Divider()
                Section("Negative Prices") {
                    Toggle("Turn Solar Down When Export Costs Money",
                           isOn: Binding(get: { curtailer.enabled }, set: { curtailer.enabled = $0 }))
                        .disabled(!Curtail.applies(to: monitor.prices))
                    Text(Curtail.applies(to: monitor.prices)
                         ? "Only what the house uses, back to full at a positive price"
                         : "Needs an export price that follows the market per quarter-hour")
                }
            }
            Divider()
            if let updater {
                Button(updater.checking ? "Checking for Updates…" : "Check for Updates…") {
                    Task { await updater.check(manual: true) }
                }
                .disabled(updater.checking)
                Toggle("Check for Updates Automatically", isOn: Binding(get: { updater.automatic }, set: { updater.automatic = $0 }))
                Divider()
            }
            Button("Copy Diagnostics") { Task { await DiagnosticsCopier.shared.copy() } }
                .disabled(DiagnosticsCopier.shared.collecting)
            Divider()
            Text("WattBar \(wattBarVersion)")
        } label: {
            settingsLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("WattBar: login item: \(error)")
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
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
                .font(.system(size: 20, weight: .semibold, design: .rounded))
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
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

private struct SplitBar: View {
    let parts: [(Double, Color)]

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            GeometryReader { geo in
                let total = parts.map(\.0).reduce(0, +)
                HStack(spacing: 2) {
                    if total <= 0 {
                        Capsule().fill(Color.primary.opacity(0.1))
                    } else {
                        ForEach(parts.indices, id: \.self) { i in
                            Capsule().fill(parts[i].1.gradient)
                                .frame(width: max(6, (geo.size.width - CGFloat(parts.count - 1) * 2) * parts[i].0 / total))
                        }
                    }
                }
            }
            .frame(height: 8)
            Spacer(minLength: 0)
        }
    }
}

/// A segmented control drawn in SwiftUI, for snapshots only.
private struct SegmentedLookalike: View {
    let titles: [String]
    let selected: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles.indices, id: \.self) { i in
                Text(titles[i])
                    .font(.system(size: 12, weight: i == selected ? .semibold : .regular))
                    .fixedSize()
                    .foregroundStyle(i == selected ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(i == selected ? Color.primary.opacity(0.2) : .clear))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.08)))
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
