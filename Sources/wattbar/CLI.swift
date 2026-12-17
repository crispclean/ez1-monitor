import Foundation
import WattCore

let usage = """
    wattbar: solar, grid and battery power from devices on your network

    Live
      wattbar                            power now per role, house use, today's totals
      wattbar watch [-i SECONDS]         a line every few seconds (Ctrl-C to stop)
      wattbar info [DEVICE]              firmware, Wi-Fi and other device facts
      wattbar json                       all devices' readings as JSON

    History (recorded by the background logger)
      wattbar history [-d DAYS]          per day: solar, import, export, use
      wattbar history month | year       this month by day, this year by month, vs. before
      wattbar day [YYYY-MM-DD]           hour by hour (default today)
      wattbar export                     every reading as CSV

    Prices (for euros next to kWh)
      wattbar prices                     show your tariff
      wattbar prices IMPORT EXPORT [CAPACITY]   €/kWh from and to the grid, € per kW a year
      wattbar prices off                 back to kWh only

    Devices (~/.config/wattbar/config.json)
      wattbar devices                    list configured devices and whether they answer
      wattbar devices scan               find supported devices on your network
      wattbar devices add HOST           add what answers there (type detected)
      wattbar devices check HOST         what's at an address, or why nothing answers
      wattbar devices kinds              supported device kinds
      wattbar devices add KIND HOST [--name NAME] [--role solar|grid|battery] [--token TOKEN]
      wattbar devices remove NAME
      wattbar devices rename NAME NEW-NAME
      wattbar control DEVICE on|off      switch an inverter's output
      wattbar control DEVICE limit [W]   show or set its output limit

    Logger
      wattbar service install            record every minute in the background (launchd)
      wattbar service uninstall | status
      wattbar log [-i SECONDS]           what the service runs, in the foreground

    Help
      wattbar diagnostics                a report to send to whoever helps you: versions,
                                         recording, and what each device answered (no tokens)

      wattbar version                    the installed version
    """

@main
struct CLI {
    static func main() async {
        signal(SIGPIPE, SIG_DFL)            // quiet exit when piped to `head`
        setvbuf(stdout, nil, _IOLBF, 0)     // line by line, also into the logger's file
        var args = Array(CommandLine.arguments.dropFirst())
        let command = args.isEmpty ? "status" : args.removeFirst()
        do {
            switch command {
            case "status": try await status()
            case "watch": try await watch(interval: try option("-i", &args) ?? 5)
            case "info": try await info(args.first)
            case "json": try await json()
            case "history":
                if let span = args.first.flatMap(Span.init(rawValue:)) {
                    try await history(span)
                } else {
                    try await history(days: Int(try option("-d", &args) ?? 14))
                }
            case "day": try day(args.first)
            case "export": try export()
            case "prices": try await prices(args)
            case "devices": try await devicesCommand(&args)
            case "control": try await control(args)
            case "log": try await log(interval: try option("-i", &args) ?? 60)
            case "service": try service(args.first ?? "status", interval: try option("-i", &args) ?? 60)
            case "diagnostics": print(await Diagnostics.report(), terminator: "")
            case "help", "-h", "--help": print(usage)
            case "version", "--version": print("wattbar \(wattBarVersion)")
            default: throw DeviceError("unknown command '\(command)'. Run `wattbar help`.")
            }
        } catch {
            fputs("wattbar: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

// MARK: - Helpers

func option(_ flag: String, _ args: inout [String]) throws -> Double? {
    guard let i = args.firstIndex(of: flag) else { return nil }
    guard i + 1 < args.count, let value = Double(args[i + 1]) else { throw DeviceError("\(flag) needs a number") }
    args.removeSubrange(i...(i + 1))
    return value
}

func stringOption(_ flag: String, _ args: inout [String]) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}

func configuredDevices() throws -> [Device] {
    let devices = try Config.load().resolve()
    if devices.isEmpty {
        throw DeviceError("no devices configured yet. Add one, e.g.\n"
                          + "  wattbar devices add \(APsystemsEZ1.kind) 192.168.1.x\n"
                          + "  wattbar devices add \(HomeWizardP1.kind) 192.168.1.y\n"
                          + "Supported kinds: `wattbar devices kinds`.")
    }
    return devices
}

func device(named name: String) throws -> Device {
    let devices = try configuredDevices()
    guard let device = devices.first(where: { $0.name == name }) else {
        throw DeviceError("no device named '\(name)'. Configured: \(devices.map(\.name).joined(separator: ", "))")
    }
    return device
}

func pad(_ s: String, _ width: Int, left: Bool = false) -> String {
    let n = max(0, width - s.count)
    return left ? String(repeating: " ", count: n) + s : s + String(repeating: " ", count: n)
}

func num(_ v: Double?, _ width: Int = 7, digits: Int = 2) -> String {
    pad(v.map { String(format: "%.\(digits)f", $0) } ?? "—", width, left: true)
}

func bar(_ value: Double, _ maximum: Double, width: Double = 24) -> String {
    guard maximum > 0 else { return "" }
    let n = value / maximum * width
    return String(repeating: "█", count: Int(n)) + (n - n.rounded(.down) >= 0.5 ? "▌" : "")
}

func today() -> Summary? {
    guard let db = try? Database(readOnly: true),
          let day = History(db).days(1).last,
          Calendar.current.isDateInToday(day.start) else { return nil }
    return day
}

// MARK: - Live

func status() async throws {
    let live = await Live.read(try configuredDevices())

    func line(_ label: String, _ watts: Double?, _ note: String) {
        print(pad(label, 9) + pad(watts.map { Format.watts($0) } ?? "—", 8, left: true) + "   " + note)
    }
    for role in Role.allCases where live.has(role) {
        let power = live.power(role)
        let summaries = live.entries(role).compactMap(\.reading?.summary).joined(separator: "  |  ")
        switch role {
        case .solar:
            line("Solar", power, power == nil ? "offline (an inverter switches off without sun)" : summaries)
        case .grid:
            let flow = power.map { $0 < 0 ? "to grid" : "from grid" } ?? "offline"
            line("Grid", power.map(abs), [flow, summaries].filter { !$0.isEmpty }.joined(separator: " · "))
        case .battery:
            let flow = power.map { $0 < 0 ? "discharging" : "charging" } ?? "offline"
            let soc = live.stateOfCharge.map { "\(Int($0)) %" }
            line("Battery", power.map(abs), [flow, soc, summaries].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · "))
        }
    }
    if let house = live.house { line("House", house, "in use (solar + grid − battery)") }

    if let day = today() {
        var parts: [String] = []
        if let s = day.solar { parts.append("\(Format.kWh(s)) solar") }
        if let i = day.imported { parts.append("\(Format.kWh(i)) imported") }
        if let e = day.exported { parts.append("\(Format.kWh(e)) exported") }
        if let s = day.selfSufficiency { parts.append("\(Format.percent(s)) self-sufficient") }
        print(pad("Today", 9) + "  " + parts.joined(separator: " · ")
              + (day.partial ? "  (incomplete: logging started today)" : ""))
        if let prices = Config.load().prices, let db = try? Database(readOnly: true),
           let m = History(db).money(on: .now, prices: prices, market: await marketPrices(prices)) {
            print(pad("", 9) + "  \(Format.euros(m.cost)) energy cost · solar saved \(Format.euros(m.solarValue))")
        }
    }

    for entry in live.entries {
        print("\n\(entry.device.name) · \(entry.device.title) · \(entry.device.host)")
        if let error = entry.error {
            print("  offline: \(error.message)")
        }
        for detail in entry.reading?.details ?? [] {
            print("  " + pad(detail.label, 13) + detail.value)
        }
    }
    let alarms = live.alarms
    if !alarms.isEmpty { print("\nAlarms\n  " + alarms.joined(separator: "\n  ")) }
}

func watch(interval: Double) async throws {
    let devices = try configuredDevices()
    let roles = Role.allCases.filter { role in devices.contains { $0.role == role } }
    let showHouse = roles.contains(.grid)
    print("time      " + roles.map { pad($0.title.lowercased(), 9, left: true) }.joined()
          + (showHouse ? pad("house", 9, left: true) : ""))
    while true {
        let live = await Live.read(devices)
        let cells = roles.map { pad(live.power($0).map { Format.watts($0) } ?? "—", 9, left: true) }
        let house = showHouse ? pad(live.house.map { Format.watts($0) } ?? "—", 9, left: true) : ""
        print(live.time.formatted(date: .omitted, time: .standard).padding(toLength: 10, withPad: " ", startingAt: 0)
              + cells.joined() + house)
        try await Task.sleep(for: .seconds(interval))
    }
}

func info(_ name: String?) async throws {
    let devices = try name.map { [try device(named: $0)] } ?? configuredDevices()
    for (i, device) in devices.enumerated() {
        if i > 0 { print() }
        print("\(device.name) · \(device.title) · \(device.host) · \(device.role.rawValue)")
        do {
            for d in try await device.driver.info() { print("  " + pad(d.label, 13) + d.value) }
        } catch {
            print("  offline: \(error.localizedDescription)")
        }
    }
}

func json() async throws {
    let live = await Live.read(try configuredDevices())
    let items: [[String: Any]] = live.entries.map { entry in
        var item: [String: Any] = ["device": entry.device.name, "kind": entry.device.config.kind,
                                   "role": entry.device.role.rawValue, "host": entry.device.host,
                                   "online": entry.reading != nil]
        if let r = entry.reading {
            item["power_w"] = r.power
            item["energy_in_kwh"] = r.energyIn
            item["energy_out_kwh"] = r.energyOut
            item["state_of_charge"] = r.stateOfCharge
            item["details"] = Dictionary(r.details.map { ($0.label, $0.value) }, uniquingKeysWith: { a, _ in a })
            item["alarms"] = r.alarms
        }
        if let e = entry.error { item["error"] = e.message }
        return item
    }
    var output: [String: Any] = ["time": ISO8601DateFormatter().string(from: live.time), "devices": items]
    if let house = live.house { output["house_w"] = house }
    let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

// MARK: - History

func history(days count: Int) async throws {
    let history = History(try Database(readOnly: true))
    let prices = Config.load().prices
    let market = await marketPrices(prices)
    var cache = DayCache()
    let today = Calendar.current.startOfDay(for: .now)
    let days = cache.days(from: Calendar.current.date(byAdding: .day, value: 1 - max(1, count), to: today)!,
                          to: .now, history: history)
    guard !days.isEmpty else { throw DeviceError("no readings in the last \(count) days.") }
    let money = prices.map { p in days.map { cache.money($0.start, history: history, prices: p, market: market) } }
    table(days, money: money, label: { $0.formatted(.dateTime.weekday(.abbreviated).day(.twoDigits).month(.abbreviated)) },
          history: history, prices: prices)
}

/// This month by day or this year by month, with the same stretch a period earlier.
func history(_ span: Span) async throws {
    let history = History(try Database(readOnly: true))
    let prices = Config.load().prices
    let year = Calendar.current.date(from: Calendar.current.dateComponents([.year], from: .now))!
    let market = await marketPrices(prices, since: span == .year ? max(year, history.firstReading ?? .now) : nil)
    var cache = DayCache()
    let report = cache.report(span, history: history, prices: prices, market: market)
    guard !report.bars.isEmpty else { throw DeviceError("nothing recorded this \(span.rawValue).") }
    let cal = Calendar.current
    let money = prices.map { p in
        report.bars.map { bar -> Money? in
            let end = span == .year ? cal.date(byAdding: .month, value: 1, to: bar.start)! : cal.date(byAdding: .day, value: 1, to: bar.start)!
            let values = report.days.filter { $0.start >= bar.start && $0.start < end }
                .compactMap { cache.money($0.start, history: history, prices: p, market: market) }
            return values.isEmpty ? nil : values.reduce(.zero, +)
        }
    }
    let label: (Date) -> String = span == .year
        ? { $0.formatted(.dateTime.month(.wide)) }
        : { $0.formatted(.dateTime.weekday(.abbreviated).day(.twoDigits).month(.abbreviated)) }
    switch span {
    case .week: print("Last 7 days")
    case .month: print(report.start.formatted(.dateTime.month(.wide).year()))
    case .year: print(report.start.formatted(.dateTime.year()))
    }
    print()
    table(report.bars, money: money, label: label, history: history, prices: prices, footer: comparison(report))
}

/// "Compared with 1–17 Nov: used −8 %, solar +20 %."
func comparison(_ r: Report) -> String? {
    func percent(_ c: Double) -> String {
        let p = Int((c * 100).rounded())
        return p == 0 ? "±0 %" : p > 0 ? "+\(p) %" : "−\(-p) %"
    }
    let parts = [r.change(\.used).map { "used \(percent($0))" }, r.change(\.solar).map { "solar \(percent($0))" },
                 r.change(\.imported).map { "import \(percent($0))" }].compactMap { $0 }
    let range = r.span == .week ? "the week before"
        : (r.previousStart..<r.previousEnd.addingTimeInterval(-1)).formatted(.interval.day().month(.abbreviated).year())
    guard !parts.isEmpty else {
        return "Nothing to compare with yet: \(range) wasn't recorded from its start."
    }
    return "Compared with \(range): " + parts.joined(separator: ", ") + "."
}

/// One line per day (or month), with totals.
func table(_ rows: [Summary], money: [Money?]?, label: (Date) -> String, history: History,
           prices: Prices?, footer: String? = nil) {
    let hasGrid = rows.contains { $0.flows[.grid] != nil }
    let hasBattery = rows.contains { $0.flows[.battery] != nil }
    let width = max(12, (rows.map { label($0.start).count }.max() ?? 0) + 2)

    if !hasGrid {
        let top = rows.compactMap(\.solar).max() ?? 0
        print(pad("date", width) + "   solar     peak")
        for d in rows {
            let peak = d.peak[.solar].map { Format.watts($0) } ?? "—"
            print(pad(label(d.start), width) + num(d.solar, 8) + " kWh" + pad(peak, 8, left: true) + "  " + bar(d.solar ?? 0, top))
        }
        print(pad("total", width) + num(rows.compactMap(\.solar).reduce(0, +), 8) + " kWh")
    } else {
        func euros(_ m: Money?) -> String {
            prices == nil ? "" : pad(m.map { Format.euros($0.cost) } ?? "—", 9, left: true)
                + pad(m.map { Format.euros($0.solarValue) } ?? "—", 9, left: true)
        }
        print(pad("date", width) + ["solar", "import", "export"].map { pad($0, 8, left: true) }.joined()
              + (hasBattery ? ["charge", "dischg"].map { pad($0, 8, left: true) }.joined() : "")
              + pad("used", 8, left: true) + pad("own", 7, left: true)
              + (prices == nil ? "" : pad("cost", 9, left: true) + pad("saved", 9, left: true)))
        for (i, d) in rows.enumerated() {
            let own = d.selfSufficiency.map { pad(Format.percent($0), 7, left: true) } ?? pad("—", 7, left: true)
            print(pad(label(d.start), width) + num(d.solar, 8) + num(d.imported, 8) + num(d.exported, 8)
                  + (hasBattery ? num(d.flows[.battery]?.input, 8) + num(d.flows[.battery]?.output, 8) : "")
                  + num(d.used, 8) + own + euros(money?[i]) + (d.partial ? "  *" : ""))
        }
        func total(_ f: (Summary) -> Double?) -> String { num(rows.compactMap(f).reduce(0, +), 8) }
        let known = money?.compactMap { $0 } ?? []
        print(pad("total", width) + total(\.solar) + total(\.imported) + total(\.exported)
              + (hasBattery ? total { $0.flows[.battery]?.input } + total { $0.flows[.battery]?.output } : "")
              + total(\.used) + (prices == nil ? "" : pad("", 7) + euros(known.isEmpty ? nil : known.reduce(.zero, +))))
        if let footer { print("\n" + footer) }
        print("\nkWh. used = solar + import − export (± battery); own = share of use not from the grid.")
        if let prices {
            print("cost = import × price − export × price; saved = own power not bought, plus the export."
                  + (prices.usesMarket ? (prices.billing == .quarter ? " Per quarter-hour at its market price." : " At the month's average market price.") : ""))
        }
        if rows.contains(where: \.partial) {
            print("* logging started during this period, so its grid totals are incomplete.")
        }
    }
    if !hasGrid, let footer { print("\n" + footer) }
    if let first = history.firstReading {
        print("Recording since \(first.formatted(date: .abbreviated, time: .shortened)). "
              + "Gaps mean the Mac was asleep or off the network.")
    }
}

/// "08:00"; the date-time style drops the minutes' leading zero ("08:0").
let hourFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

func day(_ argument: String?) throws {
    var date = Date.now
    if let argument {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: argument) else { throw DeviceError("dates look like 2026-12-15") }
        date = d
    }
    let history = History(try Database(readOnly: true))
    let hours = history.hours(of: date).filter { h in h.flows.values.contains { $0.input > 0 || $0.output > 0 } }
    guard !hours.isEmpty else { throw DeviceError("nothing recorded on \(date.formatted(date: .long, time: .omitted)).") }
    let hasGrid = hours.contains { $0.flows[.grid] != nil }
    func wh(_ v: Double?) -> String { pad(v.map { String(format: "%.0f", $0 * 1000) } ?? "—", 8, left: true) }

    print(date.formatted(date: .complete, time: .omitted) + "\n")
    if hasGrid {
        let top = hours.compactMap(\.used).max() ?? 0
        print("hour " + ["solar", "import", "export", "used"].map { pad($0, 8, left: true) }.joined() + "   (Wh)")
        for h in hours {
            print(hourFormat.string(from: h.start) + wh(h.solar) + wh(h.imported)
                  + wh(h.exported) + wh(h.used) + "  " + bar(h.used ?? 0, top, width: 20))
        }
    } else {
        let top = hours.compactMap(\.solar).max() ?? 0
        print("hour    solar     peak")
        for h in hours {
            print(hourFormat.string(from: h.start) + wh(h.solar) + " Wh"
                  + pad(h.peak[.solar].map { Format.watts($0) } ?? "—", 8, left: true) + "  " + bar(h.solar ?? 0, top))
        }
    }
    let start = Calendar.current.startOfDay(for: date)
    if let total = history.summary(from: start, to: start.addingTimeInterval(86_400), wholeDay: true) {
        var parts = [total.solar.map { "\(Format.kWh($0)) solar" }, total.used.map { "\(Format.kWh($0)) used" },
                     total.selfSufficiency.map { "\(Format.percent($0)) own" }].compactMap { $0 }
        if parts.isEmpty { parts = ["—"] }
        print("\ntotal  " + parts.joined(separator: " · "))
    }
}

/// Market prices for the configured zone, brought up to date.
func marketPrices(_ prices: Prices?, since: Date? = nil) async -> SpotPrices? {
    guard let prices, prices.usesMarket else { return nil }
    var market = SpotPrices.load(zone: prices.zone)
    await market.update(since: since)
    return market
}

/// `wattbar prices …`: show or set the tariff.
func prices(_ args: [String]) async throws {
    var config = Config.load()
    func number(_ s: String) throws -> Double {
        guard let v = Double(s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")) else {
            throw DeviceError("'\(s)' is not a number")
        }
        return v
    }
    /// "0.30" or "market FACTOR [ADD €/MWh] [EXTRA €/kWh]"
    func rate(_ args: ArraySlice<String>) throws -> Rate {
        guard let first = args.first else { throw DeviceError("give a price, or: market FACTOR ADD EXTRA") }
        if first == "market" {
            let n = try args.dropFirst().map(number)
            guard !n.isEmpty, n.count <= 3 else { throw DeviceError("usage: market FACTOR [ADD €/MWh] [EXTRA €/kWh]") }
            return .market(factor: n[0], add: n.count > 1 ? n[1] : 0, extra: n.count > 2 ? n[2] : 0)
        }
        let p = try number(first)
        guard p >= 0, p < 5 else { throw DeviceError("prices are in euros per kWh: 0.30, not 30") }
        return .fixed(p)
    }
    var prices = config.prices ?? Prices(importPrice: 0, exportPrice: 0)

    switch args.first {
    case nil:
        guard let p = config.prices else {
            print("""
                No prices set: WattBar shows kWh only. For example:
                  wattbar prices 0.30 0.04                       fixed €/kWh from and to the grid
                  wattbar prices import market 1 12 0.15         Belpex × 1 + 12 €/MWh + €0.15/kWh
                  wattbar prices export market 0.94 -11.33       Belpex × 0.94 − 11.33 €/MWh
                  wattbar prices billing quarter|month           dynamic contract, or monthly average
                  wattbar prices capacity 53                     capacity tariff, € per kW a year
                """)
            return
        }
        print(pad("From the grid", 16) + p.importRate.summary(market: p.marketName))
        print(pad("Export", 16) + p.exportRate.summary(market: p.marketName))
        if let c = p.capacityPrice { print(pad("Capacity", 16) + "\(Format.euros(c)) per kW a year") }
        guard p.usesMarket else { return }
        print(pad("Billing", 16) + (p.billing == .quarter ? "each quarter-hour's market price (dynamic)" : "the month's average market price"))
        guard let market = await marketPrices(p), let spot = market.price(at: .now) else {
            print("\nNo market prices: Energy-Charts can't be reached.")
            return
        }
        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: .now))!
        func c(_ eur: Double?) -> String { eur.map { String(format: "%.1f c/kWh", $0 * 100) } ?? "—" }
        print("\n\(p.marketName) now     " + String(format: "%.2f €/MWh", spot)
              + " · from the grid \(c(p.importRate.price(spot: spot))) · export \(c(p.exportRate.price(spot: spot)))")
        if let avg = market.average(from: monthStart, to: .now.addingTimeInterval(900)) {
            print("Month average   " + String(format: "%.2f €/MWh", avg)
                  + " · from the grid \(c(p.importRate.price(spot: avg))) · export \(c(p.exportRate.price(spot: avg)))")
        }
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        if p.billing == .quarter, let w = market.cheapest(rate: p.importRate) {
            let day = cal.isDateInToday(w.start) ? "" : " tomorrow"
            print("Cheapest 2 h    \(time(w.start))–\(time(w.end))\(day), \(c(w.price)) on average")
        }
        if p.billing == .quarter, let n = market.negative(rate: p.exportRate) {
            print("Export costs money \(time(n.start))–\(time(n.end)) (\(c(n.price)))")
        }
        return
    case "off":
        config.prices = nil
        try config.save()
        print("Prices removed: kWh only.")
        return
    case "import": prices.importRate = try rate(args.dropFirst())
    case "export": prices.exportRate = try rate(args.dropFirst())
    case "capacity":
        prices.capacityPrice = args.count > 1 && args[1] != "off" ? try number(args[1]) : nil
    case "billing":
        guard args.count > 1, let b = Billing(rawValue: args[1]) else { throw DeviceError("usage: wattbar prices billing quarter|month") }
        prices.billing = b
    case "zone":
        guard args.count > 1 else { throw DeviceError("usage: wattbar prices zone BE|NL|DE-LU|FR …") }
        prices.zone = args[1]
    default:
        guard args.count == 2 || args.count == 3 else {
            throw DeviceError("usage: wattbar prices IMPORT EXPORT [CAPACITY], wattbar prices import|export …, or wattbar prices off")
        }
        prices.importRate = try rate(args[0...0])
        prices.exportRate = try rate(args[1...1])
        prices.capacityPrice = args.count == 3 ? try number(args[2]) : nil
    }
    config.prices = prices
    try config.save()
    print("Saved: from the grid \(prices.importRate.summary(market: prices.marketName)), "
          + "export \(prices.exportRate.summary(market: prices.marketName)).")
    if prices.usesMarket, await marketPrices(prices)?.price(at: .now) == nil {
        print("Market prices can't be fetched right now (Energy-Charts); euros show once they are.")
    }
}

func export() throws {
    let db = try Database(readOnly: true)
    let iso = ISO8601DateFormatter()
    iso.timeZone = .current
    func v(_ x: Double?) -> String { x.map { String($0) } ?? "" }
    print("time,device,role,power_w,energy_in_kwh,energy_out_kwh,energy_in_at_day_start_kwh,state_of_charge")
    db.forEach { device, role, r in
        print([iso.string(from: r.time), device, role.rawValue, v(r.power), v(r.energyIn), v(r.energyOut),
               v(r.energyInAtDayStart), v(r.stateOfCharge)].joined(separator: ","))
    }
}

// MARK: - Devices

func devicesCommand(_ args: inout [String]) async throws {
    let sub = args.isEmpty ? "list" : args.removeFirst()
    var config = Config.load()
    switch sub {
    case "list":
        guard !config.devices.isEmpty else { _ = try configuredDevices(); return }
        let live = await Live.read(try config.resolve())
        for entry in live.entries {
            let d = entry.device
            print(pad(d.name, 10) + pad(d.config.kind, 16) + pad(d.role.rawValue, 9) + pad(d.host, 17)
                  + (entry.reading != nil ? "online" : "offline"))
        }
        print("\n\(Paths.config.path)")
    case "kinds":
        for type in Drivers.all {
            print(pad(type.kind, 16) + pad(type.role.rawValue, 9) + type.title)
        }
    case "scan":
        guard let network = Discovery.localNetwork() else { throw DeviceError("no network connection found") }
        print("Scanning \(network.label) …")
        let found = await Discovery.scan()
        if found.isEmpty {
            print("No supported devices answered. Is their local access switched on?")
            print("For a device you know the address of: wattbar devices check IP-ADDRESS")
        }
        for f in found {
            let added = config.devices.first { $0.kind == f.kind && $0.host == f.host }
            print(pad(f.host, 17) + pad(f.kind, 16) + f.description
                  + (added.map { "   (added as \($0.name))" } ?? "   wattbar devices add \(f.kind) \(f.host)"))
        }
    case "check":
        guard let host = args.first else { throw DeviceError("usage: wattbar devices check HOST") }
        print("Looking at \(host) …")
        let found = await Discovery.identify(host)
        if found.isEmpty { print("\n" + (await Discovery.diagnose(host)).text); exit(1) }
        for f in found {
            let added = config.devices.first { $0.kind == f.kind && $0.host == f.host }
            print(pad(f.title, 20) + f.description + (added.map { "   (added as \($0.name))" } ?? ""))
        }
        if found.contains(where: { f in !config.devices.contains { $0.kind == f.kind && $0.host == f.host } }) {
            print("\nAdd: wattbar devices add \(host)")
        }
    case "add":
        let name = stringOption("--name", &args)
        let roleName = stringOption("--role", &args)
        let token = stringOption("--token", &args)
        if args.count == 1, roleName == nil {
            return try await addDetected(host: args[0], name: name, token: token, config: &config)
        }
        guard args.count >= 2 else { throw DeviceError("usage: wattbar devices add HOST [--token T], or wattbar devices add KIND HOST [--name NAME] [--role ROLE] [--token T]") }
        let (kind, host) = (args[0], args[1])
        guard let type = Drivers.type(for: kind) else {
            throw DeviceError("unknown kind '\(kind)'. Supported: \(Drivers.all.map { $0.kind }.joined(separator: ", "))")
        }
        var role: Role?
        if let roleName {
            guard let r = Role(rawValue: roleName) else { throw DeviceError("role must be solar, grid or battery") }
            role = r == type.role ? nil : r
        }
        if token != nil, type.tokenHelp == nil { throw DeviceError("\(type.title) doesn't take a token") }
        let entry = DeviceConfig(name: name ?? config.suggestedName(for: kind), kind: kind, host: host, role: role, token: token)
        try config.add(entry)
        try config.save()
        print("Added \(entry.name): \(type.title) at \(host)")
        switch await (try Device(entry)).read() {
        case .success(let r): print("  It answers: \(Format.watts(r.power)) now.")
        case .failure:
            print("  It doesn't answer right now. " + (await Discovery.diagnose(host, kinds: [type])).text)
        }
        restartLogger()
    case "remove":
        guard let name = args.first else { throw DeviceError("usage: wattbar devices remove NAME") }
        try config.remove(name)
        try config.save()
        print("Removed \(name). Its history stays in the database.")
        restartLogger()
    case "rename":
        guard args.count >= 2 else { throw DeviceError("usage: wattbar devices rename NAME NEW-NAME") }
        try config.rename(args[0], to: args[1])
        try config.save()
        print("Renamed \(args[0]) to \(args[1]), with its history.")
        restartLogger()
    default:
        throw DeviceError("unknown `devices` command '\(sub)'. Use list, scan, check, kinds, add, remove or rename.")
    }
}

/// `wattbar devices add HOST [--name NAME]`: adds every supported device that answers
/// there, such as a Huawei inverter with its power meter and battery.
func addDetected(host: String, name: String?, token: String?, config: inout Config) async throws {
    print("Looking at \(host) …")
    var found = await Discovery.identify(host)
    guard !found.isEmpty else { throw DeviceError((await Discovery.diagnose(host)).text) }
    found = try await Discovery.confirmTokens(found, token: token)
    var added = 0
    for f in found {
        if let existing = config.devices.first(where: { $0.kind == f.kind && $0.host == f.host }) {
            print("\(f.title) at \(f.host) is already added, as \(existing.name).")
            continue
        }
        let entry = DeviceConfig(name: (found.count == 1 ? name : nil) ?? config.suggestedName(for: f.kind),
                                 kind: f.kind, host: f.host,
                                 token: Drivers.type(for: f.kind)?.tokenHelp == nil ? nil : token)
        try config.add(entry)
        print("Added \(entry.name): \(f.title) at \(f.host) (\(f.description))")
        added += 1
    }
    guard added > 0 else { return }
    try config.save()
    restartLogger()
}

func control(_ args: [String]) async throws {
    guard args.count >= 2 else { throw DeviceError("usage: wattbar control DEVICE on|off|limit [W]") }
    let device = try device(named: args[0])
    guard let control = device.driver as? any PowerControl else {
        throw DeviceError("\(device.title) can't be controlled")
    }
    switch args[1] {
    case "on", "off":
        try await control.setOn(args[1] == "on")
        print("\(device.name) output \(try await control.isOn() ? "on" : "off")")
    case "limit":
        if args.count > 2 {
            guard let watts = Int(args[2]) else { throw DeviceError("limit needs a number of watts") }
            let range = try await control.powerLimitRange()
            guard range.contains(watts) else { throw DeviceError("limit must be \(range.lowerBound)–\(range.upperBound) W") }
            try await control.setPowerLimit(watts)
        }
        print("\(device.name) output limit \(try await control.powerLimit()) W")
    default:
        throw DeviceError("use on, off or limit")
    }
}

// MARK: - Logger

func log(interval: Double) async throws {
    let devices = try configuredDevices()
    let db = try Database(readOnly: false)
    print("wattbar: logging \(devices.map { "\($0.name) (\($0.host))" }.joined(separator: ", ")) "
          + "to \(Paths.database.path) every \(Int(interval))s")
    var wasUp: [String: Bool] = [:]
    let stampFormat = DateFormatter()
    stampFormat.dateFormat = "yyyy-MM-dd HH:mm:ss"
    while true {
        let live = await Live.read(devices)
        for entry in live.entries {
            if let reading = entry.reading { db.insert(reading, device: entry.device.name, role: entry.device.role) }
            let up = entry.reading != nil
            if wasUp[entry.device.name] != up {   // only transitions, so the log stays small
                let stamp = stampFormat.string(from: live.time)
                print("\(stamp) \(entry.device.name) " + (up ? "online" : "offline: \(entry.error?.message ?? "")"))
                wasUp[entry.device.name] = up
            }
        }
        try await Task.sleep(for: .seconds(interval))
    }
}

func restartLogger() {
    if LoggerService.restartIfInstalled() { print("Background logger restarted.") }
}

func service(_ action: String, interval: Double) throws {
    switch action {
    case "install":
        _ = try configuredDevices()
        _ = try Database(readOnly: false)    // creates it, converting ez1-monitor's history once
        let program = LoggerService.stablePath(of: Bundle.main.executablePath ?? CommandLine.arguments[0])
        if try LoggerService.install(program: program, interval: Int(interval)) {
            print("Replaced the old ez1 logger.")
        }
        print("Logger installed: records every \(Int(interval))s while you're logged in.")
        print("  database  \(Paths.database.path)\n  log       \(LoggerService.logFile.path)")
    case "uninstall":
        LoggerService.uninstall()
        print("Logger removed. History kept in \(Paths.database.path)")
    case "status":
        print(pad("Logger", 10) + (LoggerService.isRunning ? "running" : "not installed"))
        if let db = try? Database(readOnly: true) {
            for s in db.stats() {
                print(pad(s.device, 10) + "\(s.count) readings, last \(s.last.formatted(date: .abbreviated, time: .standard))")
            }
        }
        if let text = try? String(contentsOf: LoggerService.logFile, encoding: .utf8) {
            let tail = text.split(separator: "\n").suffix(3)
            print(pad("Log", 10) + tail.joined(separator: "\n" + pad("", 10)))
        }
    default:
        throw DeviceError("use `wattbar service install`, `uninstall` or `status`")
    }
}
