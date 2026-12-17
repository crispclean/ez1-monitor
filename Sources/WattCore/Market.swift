import Foundation

// Prices: fixed, or a formula on the day-ahead market price (Belpex in Belgium) per
// quarter-hour, as in a dynamic or monthly indexed contract.

/// What a kWh costs or earns.
public enum Rate: Codable, Sendable, Equatable {
    /// €/kWh, all in.
    case fixed(Double)
    /// From your contract's price list: (market price × factor + add) in €/MWh, plus
    /// `extra` €/kWh for what doesn't follow the market (network costs, taxes).
    case market(factor: Double, add: Double, extra: Double)

    /// €/kWh at a market price in €/MWh; nil for a formula without a market price.
    public func price(spot: Double?) -> Double? {
        switch self {
        case .fixed(let p): return p
        case .market(let factor, let add, let extra): return spot.map { (factor * $0 + add) / 1000 + extra }
        }
    }

    public var usesMarket: Bool { if case .market = self { true } else { false } }

    /// "€0.30/kWh", or "Belpex × 0.94 − 11.33 €/MWh + €0.150/kWh".
    public func summary(market: String = "market") -> String {
        switch self {
        case .fixed(let p): return "\(Format.euros(p))/kWh"
        case .market(let factor, let add, let extra):
            var s = "\(market) × " + String(format: "%.3g", factor)
            if add != 0 { s += (add < 0 ? " − " : " + ") + String(format: "%.2f", abs(add)) + " €/MWh" }
            if extra != 0 { s += (extra < 0 ? " − " : " + ") + String(format: "€%.4g", abs(extra)) + "/kWh" }
            return s
        }
    }

    // config.json: a number (fixed) or { "factor", "add", "extra" } (formula).
    enum CodingKeys: String, CodingKey { case factor, add, extra }

    public init(from decoder: Decoder) throws {
        if let price = try? decoder.singleValueContainer().decode(Double.self) {
            self = .fixed(price)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = .market(factor: try c.decodeIfPresent(Double.self, forKey: .factor) ?? 1,
                       add: try c.decodeIfPresent(Double.self, forKey: .add) ?? 0,
                       extra: try c.decodeIfPresent(Double.self, forKey: .extra) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .fixed(let price):
            var c = encoder.singleValueContainer()
            try c.encode(price)
        case .market(let factor, let add, let extra):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(factor, forKey: .factor)
            try c.encode(add, forKey: .add)
            try c.encode(extra, forKey: .extra)
        }
    }
}

/// Which market price a formula uses.
public enum Billing: String, Codable, Sendable, CaseIterable {
    /// Each quarter-hour's own price: a dynamic contract.
    case quarter
    /// The month's average market price: a monthly indexed contract.
    case month
}

/// Your tariff, in config.json:
/// `"prices": { "import": 0.30 or { "factor", "add", "extra" }, "export": …, "capacity"?, "billing"?, "zone"? }`.
public struct Prices: Codable, Sendable, Equatable {
    public var importRate: Rate
    public var exportRate: Rate
    /// Capacity tariff, € per kW of month peak per year (Flanders), if you pay one.
    public var capacityPrice: Double?
    public var billing: Billing
    /// The market's bidding zone, as Energy-Charts names it: BE, NL, DE-LU, FR …
    public var zone: String

    enum CodingKeys: String, CodingKey {
        case importRate = "import", exportRate = "export", capacityPrice = "capacity", billing, zone
    }

    public init(importRate: Rate, exportRate: Rate, capacityPrice: Double? = nil,
                billing: Billing = .quarter, zone: String = "BE") {
        self.importRate = importRate
        self.exportRate = exportRate
        self.capacityPrice = capacityPrice
        self.billing = billing
        self.zone = zone
    }

    /// Fixed prices, €/kWh.
    public init(importPrice: Double, exportPrice: Double, capacityPrice: Double? = nil) {
        self.init(importRate: .fixed(importPrice), exportRate: .fixed(exportPrice), capacityPrice: capacityPrice)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        importRate = try c.decode(Rate.self, forKey: .importRate)
        exportRate = try c.decode(Rate.self, forKey: .exportRate)
        capacityPrice = try c.decodeIfPresent(Double.self, forKey: .capacityPrice)
        billing = try c.decodeIfPresent(Billing.self, forKey: .billing) ?? .quarter
        zone = try c.decodeIfPresent(String.self, forKey: .zone) ?? "BE"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(importRate, forKey: .importRate)
        try c.encode(exportRate, forKey: .exportRate)
        try c.encodeIfPresent(capacityPrice, forKey: .capacityPrice)
        if usesMarket { try c.encode(billing, forKey: .billing) }
        if zone != "BE" { try c.encode(zone, forKey: .zone) }
    }

    public var usesMarket: Bool { importRate.usesMarket || exportRate.usesMarket }

    /// What the market price is called in the zone: Belpex in Belgium.
    public var marketName: String { ["BE": "Belpex", "NL": "EPEX NL"][zone] ?? "market price" }

    /// Euros for a period's energy at one market price (that quarter-hour's, or the
    /// month's average). Nil without a grid meter, or a formula without a price.
    public func money(_ s: Summary, spot: Double? = nil) -> Money? {
        guard let imported = s.imported, let exported = s.exported,
              let importPrice = importRate.price(spot: spot), let exportPrice = exportRate.price(spot: spot) else { return nil }
        let earned = exported * exportPrice
        return Money(cost: imported * importPrice - earned, earned: earned, saved: (s.fromOwn ?? 0) * importPrice)
    }

    /// The capacity tariff for one month at this month peak (watts), at least 2.5 kW.
    public func capacityCost(monthPeak: Double?) -> Double? {
        capacityPrice.map { max(monthPeak ?? 0, Peak.minimum) / 1000 * $0 / 12 }
    }
}

public struct Money: Sendable, Equatable {
    /// What the energy from the grid cost, minus what the export earned.
    public var cost: Double
    /// What the export earned.
    public var earned: Double
    /// What own power (panels, battery) saved by not buying it.
    public var saved: Double

    /// What the panels were worth: energy not bought plus energy sold.
    public var solarValue: Double { saved + earned }

    public static let zero = Money(cost: 0, earned: 0, saved: 0)

    public static func + (a: Money, b: Money) -> Money {
        Money(cost: a.cost + b.cost, earned: a.earned + b.earned, saved: a.saved + b.saved)
    }
}

// MARK: - Market prices

/// Day-ahead market prices in €/MWh, per quarter-hour (or hour), from Energy-Charts
/// (Fraunhofer ISE): free, no account. Kept in ~/.local/share/wattbar/market-BE.json.
public struct SpotPrices: Sendable {
    public let zone: String
    /// Start of each quarter-hour (Unix seconds) → €/MWh.
    public private(set) var prices: [Int: Double]

    public init(zone: String, prices: [Int: Double] = [:]) {
        self.zone = zone
        self.prices = prices
    }

    static func file(zone: String) -> URL { Paths.dataDirectory.appendingPathComponent("market-\(zone).json") }

    public static func load(zone: String) -> SpotPrices {
        guard let data = try? Data(contentsOf: file(zone: zone)),
              let stored = try? JSONDecoder().decode([String: Double].self, from: data) else { return SpotPrices(zone: zone) }
        return SpotPrices(zone: zone, prices: Dictionary(uniqueKeysWithValues: stored.compactMap { k, v in Int(k).map { ($0, v) } }))
    }

    func save() {
        let stored = Dictionary(uniqueKeysWithValues: prices.map { (String($0.key), $0.value) })
        try? FileManager.default.createDirectory(at: Paths.dataDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(stored).write(to: Self.file(zone: zone), options: .atomic)
    }

    /// The price of the quarter-hour (or hour) `date` falls in.
    public func price(at date: Date) -> Double? {
        let t = Int(date.timeIntervalSince1970)
        return prices[t - t % 900] ?? prices[t - t % 3600]
    }

    /// The plain average over [start, end).
    public func average(from start: Date, to end: Date) -> Double? {
        let (a, b) = (Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970))
        let values = prices.filter { $0.key >= a && $0.key < b }.map(\.value)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Prices in [start, end), in order.
    public func points(from start: Date, to end: Date) -> [(time: Date, price: Double)] {
        let (a, b) = (Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970))
        return prices.filter { $0.key >= a && $0.key < b }.sorted { $0.key < $1.key }
            .map { (Date(timeIntervalSince1970: Double($0.key)), $0.value) }
    }

    func hasDay(_ day: Date, calendar: Calendar = .current) -> Bool {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return price(at: start) != nil && price(at: end.addingTimeInterval(-60)) != nil
    }

    /// Fetches what's missing: this month and the last week (for euros), back to
    /// `since` (this year's euros), today, and tomorrow once it's published (around
    /// 13:00). Returns whether anything changed.
    @discardableResult
    public mutating func update(since: Date? = nil, now: Date = .now, calendar: Calendar = .current) async -> Bool {
        let today = calendar.startOfDay(for: now)
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
        let yearAgo = calendar.date(byAdding: .day, value: -366, to: today)!
        let earliest = since.map { max(calendar.startOfDay(for: $0), yearAgo) } ?? today
        var day = min(monthStart, calendar.date(byAdding: .day, value: -7, to: today)!, earliest)
        while day <= today, hasDay(day, calendar: calendar) { day = calendar.date(byAdding: .day, value: 1, to: day)! }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let wantTomorrow = calendar.component(.hour, from: now) >= 13 && !hasDay(tomorrow, calendar: calendar)
        guard day <= today || wantTomorrow else { return false }
        let from = day <= today ? day : tomorrow
        guard let fetched = await Self.fetch(zone: zone, from: from, to: calendar.date(byAdding: .day, value: 2, to: today)!,
                                             calendar: calendar) else { return false }
        prices.merge(fetched) { $1 }
        let oldest = Int(min(calendar.date(byAdding: .day, value: -62, to: today)!, earliest).timeIntervalSince1970)
        prices = prices.filter { $0.key >= oldest }
        save()
        return !fetched.isEmpty
    }

    /// [from, to) by day; nil when Energy-Charts can't be reached or has nothing yet.
    static func fetch(zone: String, from: Date, to: Date, calendar: Calendar) async -> [Int: Double]? {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        var components = URLComponents(string: "https://api.energy-charts.info/price")!
        components.queryItems = [URLQueryItem(name: "bzn", value: zone), URLQueryItem(name: "start", value: f.string(from: from)),
                                 URLQueryItem(name: "end", value: f.string(from: to))]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("WattBar/\(wattBarVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }

    /// `{ "unix_seconds": [...], "price": [...], "unit": "EUR / MWh" }`
    static func parse(_ data: Data) -> [Int: Double]? {
        struct Payload: Decodable {
            let unix_seconds: [Int]
            let price: [Double?]
        }
        guard let p = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        var out: [Int: Double] = [:]
        for (t, price) in zip(p.unix_seconds, p.price) { if let price { out[t] = price } }
        return out
    }

    // MARK: When to use power

    public struct Window: Sendable, Equatable {
        public let start: Date
        public let end: Date
        /// Average €/kWh in the window, by the rate asked about.
        public let price: Double
    }

    /// The cheapest stretch of `hours`, starting from the current quarter-hour, among
    /// the known prices (today, and tomorrow from the afternoon on).
    public func cheapest(hours: Double = 2, from now: Date = .now, rate: Rate) -> Window? {
        let quarters = Int(hours * 4)
        let first = Peak.start(of: now)
        let times = (0..<(48 * 4)).map { first.addingTimeInterval(Double($0) * 900) }
        let costs = times.map { t in price(at: t).flatMap { rate.price(spot: $0) } }
        let known = costs.firstIndex { $0 == nil } ?? costs.count   // prices run out here
        guard quarters > 0, known >= quarters else { return nil }
        var best: (index: Int, total: Double)?
        for i in 0...(known - quarters) {
            let total = costs[i..<(i + quarters)].reduce(0) { $0 + $1! }
            if best == nil || total < best!.total - 1e-9 { best = (i, total) }
        }
        return best.map { Window(start: times[$0.index], end: times[$0.index + quarters], price: $0.total / Double(quarters)) }
    }

    /// The next stretch where the rate is below zero: for export, sending power then costs money.
    public func negative(from now: Date = .now, rate: Rate) -> Window? {
        let first = Peak.start(of: now)
        var start: Date?, values: [Double] = []
        for i in 0..<(48 * 4) {
            let t = first.addingTimeInterval(Double(i) * 900)
            guard let p = price(at: t).flatMap({ rate.price(spot: $0) }) else { break }
            if p < 0 {
                start = start ?? t
                values.append(p)
            } else if let s = start {
                return Window(start: s, end: t, price: values.reduce(0, +) / Double(values.count))
            }
        }
        return start.map { Window(start: $0, end: first.addingTimeInterval(Double(48 * 4) * 900), price: values.reduce(0, +) / Double(values.count)) }
    }
}

// MARK: - Euros from history

extension History {
    /// Totals per quarter-hour of a day (until now), from the counters' changes.
    public func quarters(of day: Date, now: Date = .now, calendar: Calendar = .current) -> [Summary] {
        let start = calendar.startOfDay(for: day)
        let end = min(calendar.date(byAdding: .day, value: 1, to: start)!, Peak.start(of: now).addingTimeInterval(900))
        let count = max(0, Int(end.timeIntervalSince(start) / 900))
        var quarters = (0..<count).map { Summary(start: start.addingTimeInterval(Double($0) * 900)) }
        for (device, role) in db.devices() {
            let rows = db.rows(device: device, from: start, to: end)
            var before = db.last(device: device, before: start)
            var i = 0
            for q in 0..<count {
                let qEnd = quarters[q].start.addingTimeInterval(900)
                let first = i
                while i < rows.count, rows[i].time < qEnd { i += 1 }
                let slice = Array(rows[first..<i])
                if let flow = Energy.flow(slice, before: before, start: quarters[q].start) {
                    quarters[q].flows[role] = quarters[q].flows[role].map { $0 + flow } ?? flow
                }
                if let last = slice.last { before = last }
            }
        }
        return quarters.filter { !$0.flows.isEmpty }
    }

    /// Euros for one day: per quarter-hour at its market price (dynamic), at the
    /// month's average market price (monthly), or at fixed prices.
    public func money(on day: Date, prices: Prices, market: SpotPrices?, now: Date = .now,
                      calendar: Calendar = .current) -> Money? {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        guard prices.usesMarket else {
            return summary(from: start, to: end, wholeDay: true).flatMap { prices.money($0) }
        }
        guard let market else { return nil }
        switch prices.billing {
        case .month:
            // The whole month's average; this month's so far.
            let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: day))!
            let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart)!
            let average = market.average(from: monthStart, to: min(monthEnd, now.addingTimeInterval(900)))
            return summary(from: start, to: end, wholeDay: true).flatMap { prices.money($0, spot: average) }
        case .quarter:
            let fallback = market.average(from: start, to: end)
            let money = quarters(of: day, now: now, calendar: calendar).compactMap { q in
                prices.money(q, spot: market.price(at: q.start) ?? fallback)
            }
            return money.isEmpty ? nil : money.reduce(.zero, +)
        }
    }
}
