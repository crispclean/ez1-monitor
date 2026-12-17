import Foundation
import Observation
import WattCore

/// Watches the live readings for what's worth a notification: a quarter-hour heading
/// for a new month peak, and solar power going to the grid.
@MainActor @Observable
final class Alerts {
    static let peakKey = "peakAlert"
    static let surplusKey = "surplusAlert"
    /// Choices for the surplus notification, in watts; 0 is off.
    static let surplusChoices = [0, 200, 500, 1000, 2000]

    @ObservationIgnored private var surplus = SurplusWatch(threshold: 0)
    /// The quarter-hour already warned about, by its end.
    @ObservationIgnored private var warnedQuarter: Date?
    /// Readings in a row that saw a peak coming: one is a kettle, two (20 s) a trend.
    @ObservationIgnored private var peakReadings = 0

    var peakWarning: Bool {
        get { access(keyPath: \.peakWarning); return UserDefaults.standard.object(forKey: Self.peakKey) as? Bool ?? true }
        set { withMutation(keyPath: \.peakWarning) { UserDefaults.standard.set(newValue, forKey: Self.peakKey) } }
    }

    /// Watts of export that count as surplus; 0 is off.
    var surplusThreshold: Int {
        get { access(keyPath: \.surplusThreshold); return UserDefaults.standard.object(forKey: Self.surplusKey) as? Int ?? 500 }
        set { withMutation(keyPath: \.surplusThreshold) { UserDefaults.standard.set(newValue, forKey: Self.surplusKey) } }
    }

    func check(_ live: Live) {
        guard let grid = live.power(.grid) else { return }

        let forecast = live.demand.flatMap { Peak.forecast(average: $0.average, importing: grid, monthPeak: $0.monthPeak) }
        peakReadings = forecast?.avoidable == true ? peakReadings + 1 : 0
        if peakWarning, let f = forecast, peakReadings >= 2, warnedQuarter != f.end {
            warnedQuarter = f.end
            let until = f.end.formatted(date: .omitted, time: .shortened)
            Task {
                await Notifier.post(
                    id: "peak-\(f.end.timeIntervalSince1970)",
                    title: "Heading for a new quarter-hour peak",
                    body: "At this rate this quarter-hour averages \(kW(f.projected)), above this month's \(kW(f.limit)). "
                        + "Keep below \(kW(max(0, f.allowed))) until \(until) to stay under.")
            }
        }

        surplus.threshold = Double(surplusThreshold)
        if let average = surplus.update(grid: grid) {
            let watts = Format.watts((average / 50).rounded() * 50)
            Task {
                await Notifier.post(
                    id: "surplus-\(Date.now.timeIntervalSince1970)",
                    title: "\(watts) of solar power to spare",
                    body: "You've been sending about \(watts) to the grid for 10 minutes. "
                        + "A good moment for the dishwasher, the washing machine or the water heater.")
            }
        }
    }

    private func kW(_ w: Double) -> String { String(format: "%.1f kW", w / 1000) }
}
