import Foundation
import Observation

@MainActor @Observable
final class Monitor {
    private(set) var reading: Reading?
    private(set) var online = false
    private(set) var grid: GridReading?
    private(set) var lastUpdate: Date?
    private(set) var alarms: [String] = []
    private(set) var history = HistorySnapshot()

    let host = Config.host
    let p1Host = Config.p1Host

    @ObservationIgnored private var task: Task<Void, Never>?

    var hasGrid: Bool { p1Host != nil }
    var solarWatts: Int { online ? reading?.watts ?? 0 : 0 }
    var houseWatts: Int? { grid.map { max(0, $0.watts + solarWatts) } }

    var todaySolar: Double? {
        if online, let reading { return reading.today }
        return todayHistory?.solar
    }

    /// Today's grid totals: live meter counters minus the counters at the start of today.
    var todayGrid: GridTotal? {
        if let grid, let base = history.gridBaseline {
            return GridTotal(imported: max(0, grid.totalPowerImportKwh - base.imported),
                             exported: max(0, grid.totalPowerExportKwh - base.exported),
                             partial: todayHistory?.grid?.partial ?? false)
        }
        return todayHistory?.grid
    }

    /// Share of today's consumption covered by your own panels.
    var todaySelfSufficiency: Double? {
        guard let g = todayGrid, !g.partial, let solar = todaySolar else { return nil }
        let used = solar + g.imported - g.exported
        return used > 0 ? max(0, solar - g.exported) / used : nil
    }

    var peakToday: Int? {
        let values = history.today.filter { $0.series == "Solar" }.map(\.watts) + (online ? [solarWatts] : [])
        return values.max()
    }

    var lifetime: Double? { online ? reading?.lifetime : history.lifetime }

    private var todayHistory: DayTotal? {
        history.days.last.flatMap { Calendar.current.isDateInToday($0.day) ? $0 : nil }
    }

    /// Live power every 10 s; history and alarms every minute.
    func start() {
        guard task == nil else { return }
        task = Task {
            var tick = 0
            while !Task.isCancelled {
                await refreshLive()
                if tick % 6 == 0 { await refreshSlow() }
                tick += 1
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refresh() async {
        await refreshLive()
        await refreshSlow()
    }

    private func refreshLive() async {
        async let solar = Inverter.output(host: host)
        async let meter: GridReading? = p1Host == nil ? nil : HomeWizard.data(host: p1Host!)
        let (r, g) = await (solar, meter)
        if let r { reading = r }
        online = r != nil
        grid = g
        if r != nil || g != nil { lastUpdate = .now }
    }

    private func refreshSlow() async {
        history = await History.load()
        if online, let a = await Inverter.alarms(host: host) { alarms = a }
    }
}
