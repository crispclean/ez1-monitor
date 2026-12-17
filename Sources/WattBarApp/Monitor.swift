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
        struct Snapshot: Sendable {
            var days: [Summary] = []
            var curve: [PowerPoint] = []
        }
        let snapshot = await Task.detached { () -> Snapshot in
            guard let db = try? Database(readOnly: true) else { return Snapshot() }
            let history = History(db)
            return Snapshot(days: history.days(7), curve: history.curve(of: .now))
        }.value
        days = snapshot.days
        curve = snapshot.curve
        today = days.last.flatMap { Calendar.current.isDateInToday($0.start) ? $0 : nil }
    }
}
