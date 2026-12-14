import Foundation
import Observation

@MainActor @Observable
final class Monitor {
    private(set) var reading: Reading?
    private(set) var online = false
    private(set) var lastUpdate: Date?
    private(set) var alarms: [String] = []
    private(set) var history = HistorySnapshot()

    /// Change with: defaults write local.ez1.bar host 192.168.1.x
    let host = UserDefaults.standard.string(forKey: "host") ?? "192.168.1.194"

    @ObservationIgnored private var task: Task<Void, Never>?

    var todayKWh: Double? {
        if online, let reading { return reading.today }
        return history.days.last.flatMap { Calendar.current.isDateInToday($0.day) ? $0.kWh : nil }
    }

    var peakToday: Int? {
        let values = history.today.map(\.watts) + (online ? [reading?.watts ?? 0] : [])
        return values.max()
    }

    var lifetime: Double? { online ? reading?.lifetime : history.lifetime }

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
        if let r = await Inverter.output(host: host) {
            reading = r
            online = true
            lastUpdate = .now
        } else {
            online = false
        }
    }

    private func refreshSlow() async {
        history = await History.load()
        if online, let a = await Inverter.alarms(host: host) { alarms = a }
    }
}
