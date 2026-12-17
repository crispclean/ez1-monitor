import Foundation
import Observation
import WattCore

/// Everything the menu bar shows, refreshed in the background.
@MainActor @Observable
final class Monitor {
    private(set) var devices: [Device] = []
    private(set) var configError: String?
    /// Your tariff, for euros; nil until entered.
    private(set) var prices: Prices?
    /// Market prices, when the tariff follows them.
    private(set) var market: SpotPrices?
    private(set) var todayMoney: Money?
    private(set) var weekMoney: Money?
    @ObservationIgnored private var marketChecked = Date.distantPast
    /// Each new set of live readings, for the notifications.
    @ObservationIgnored var onLive: (Live) -> Void = { _ in }
    private(set) var live: Live?
    private(set) var lastUpdate: Date?
    private(set) var today: Summary?
    private(set) var days: [Summary] = []
    private(set) var curve: [PowerPoint] = []
    /// Set when "Add devices…" opens the Devices window, so it starts scanning.
    var scanWhenDevicesOpen = false

    @ObservationIgnored private var task: Task<Void, Never>?

    init() { reloadConfig() }

    func has(_ role: Role) -> Bool { devices.contains { $0.role == role } }

    // MARK: Now

    func power(_ role: Role) -> Double? { live?.power(role) }
    var house: Double? { live?.house }
    var solarOnline: Bool { power(.solar) != nil }

    /// One line under the live numbers: inverter panels, or meter phases.
    var summary: String? {
        guard let live else { return nil }
        if has(.solar) {
            let lines = live.entries(.solar).compactMap(\.reading?.summary)
            return lines.isEmpty ? "Solar offline (an inverter switches off without sun)" : lines.joined(separator: "  |  ")
        }
        return live.entries.compactMap(\.reading?.summary).first
    }

    // MARK: Today

    /// From history; without it (no logger yet), from inverters that count since start-up.
    var todaySolar: Double? {
        if let solar = today?.solar { return solar }
        let readings = live?.entries(.solar).compactMap(\.reading) ?? []
        let values = readings.compactMap { r in r.energyIn.flatMap { e in r.energyInAtDayStart.map { e - $0 } } }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    var peakSolarToday: Double? {
        let values = curve.filter { $0.series == .solar }.map(\.watts) + [power(.solar)].compactMap { $0 }
        return values.max()
    }

    var lifetimeSolar: Double? {
        let values = live?.entries(.solar).compactMap(\.reading?.energyIn) ?? []
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    // MARK: Refreshing

    /// Live readings every 10 s; history (and config changes) every minute.
    func start() {
        guard task == nil else { return }
        task = Task {
            var tick = 0
            while !Task.isCancelled {
                if tick % 6 == 0 { reloadConfig() }
                await refreshLive()
                if tick % 6 == 0 { await refreshHistory() }
                tick += 1
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refresh() async {
        reloadConfig()
        await refreshLive()
        await refreshHistory()
    }

    private func reloadConfig() {
        do {
            let config = Config.load()
            devices = try config.resolve()
            prices = config.prices
            configError = nil
        } catch {
            devices = []
            configError = error.localizedDescription
        }
    }

    private func refreshLive() async {
        let live = await Live.read(devices)
        self.live = live
        onLive(live)
        if live.entries.contains(where: { $0.reading != nil }) { lastUpdate = live.time }
    }

    private func refreshHistory() async {
        await refreshMarket()
        struct Snapshot: Sendable {
            var days: [Summary] = []
            var curve: [PowerPoint] = []
            var todayMoney: Money?
            var weekMoney: Money?
        }
        let (prices, market) = (self.prices, self.market)
        let snapshot = await Task.detached { () -> Snapshot in
            guard let db = try? Database(readOnly: true) else { return Snapshot() }
            let history = History(db)
            let days = history.days(7)
            var snapshot = Snapshot(days: days, curve: history.curve(of: .now))
            if let prices {
                // Per quarter-hour with a dynamic tariff: the expensive part, done here.
                let money = days.compactMap { history.money(on: $0.start, prices: prices, market: market) }
                snapshot.weekMoney = money.isEmpty ? nil : money.reduce(.zero, +)
                if let last = days.last, Calendar.current.isDateInToday(last.start) {
                    snapshot.todayMoney = history.money(on: last.start, prices: prices, market: market)
                }
            }
            return snapshot
        }.value
        days = snapshot.days
        curve = snapshot.curve
        today = days.last.flatMap { Calendar.current.isDateInToday($0.start) ? $0 : nil }
        todayMoney = snapshot.todayMoney
        weekMoney = snapshot.weekMoney
    }

    /// Market prices from the cache, fetched again at most every 15 minutes when
    /// something is missing (tomorrow's come around 13:00).
    private func refreshMarket() async {
        guard let prices, prices.usesMarket else {
            market = nil
            return
        }
        if market?.zone != prices.zone {
            market = SpotPrices.load(zone: prices.zone)
            marketChecked = .distantPast
        }
        guard var updated = market, Date.now.timeIntervalSince(marketChecked) > 900 else { return }
        marketChecked = .now
        if await updated.update() { market = updated }
    }
}
