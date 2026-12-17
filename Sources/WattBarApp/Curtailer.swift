import Foundation
import Observation
import WattCore

/// Turns the inverters down to what the house uses while exporting costs money, and
/// back to the limit they had once it doesn't. The limit they had is kept in the
/// defaults, so it's put back also after WattBar quit or crashed in between.
@MainActor @Observable
final class Curtailer {
    static let enabledKey = "curtailNegative"
    static let originalKey = "curtailOriginal"

    var enabled: Bool {
        get { access(keyPath: \.enabled); return UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set { withMutation(keyPath: \.enabled) { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) } }
    }

    /// The limit each turned-down inverter had, by device name.
    private(set) var original: [String: Int] {
        didSet { UserDefaults.standard.set(original, forKey: Self.originalKey) }
    }
    /// The limits set now, by device name.
    private(set) var limits: [String: Int] = [:]
    /// Export price now, €/kWh, while turned down.
    private(set) var price: Double?
    /// Until when the export price stays below zero, by the known prices.
    private(set) var until: Date?
    /// The last thing that went wrong, for the panel.
    private(set) var problem: String?
    /// "Full power" in the panel: not turned down again before this.
    private(set) var pausedUntil: Date?

    var active: Bool { !original.isEmpty }

    @ObservationIgnored private var ranges: [String: ClosedRange<Int>] = [:]
    @ObservationIgnored private var lastChange: Date?
    @ObservationIgnored private var busy = false
    /// Set when WattBar quits: nothing is turned down any more.
    @ObservationIgnored private var stopping = false
    /// Since when the price isn't known while turned down; after a while, back to full.
    @ObservationIgnored private var unknownSince: Date?

    init() {
        original = UserDefaults.standard.dictionary(forKey: Self.originalKey) as? [String: Int] ?? [:]
    }

    /// A turned-down state for snapshots; stores nothing.
    init(preview limits: [String: Int], original: [String: Int], price: Double, until: Date) {
        self.original = original
        self.limits = limits
        self.price = price
        self.until = until
    }

    /// Inverters WattBar can limit, that answered.
    static func controllable(_ live: Live) -> [(entry: Live.Entry, control: any PowerControl, power: Double)] {
        live.entries(.solar).compactMap { entry in
            guard let control = entry.device.driver as? any PowerControl, let r = entry.reading else { return nil }
            return (entry, control, r.power)
        }
    }

    /// Whether the panel offers it: an inverter WattBar can limit, and a grid meter.
    static func possible(_ devices: [Device]) -> Bool {
        devices.contains { $0.role == .solar && $0.driver is any PowerControl } && devices.contains { $0.role == .grid }
    }

    /// Every live reading (10 s).
    func check(_ live: Live, prices: Prices?, market: SpotPrices?) {
        guard !busy, !stopping else { return }
        busy = true
        Task {
            await step(live, prices: prices, market: market)
            busy = false
        }
    }

    private func step(_ live: Live, prices: Prices?, market: SpotPrices?) async {
        let now = Date.now
        guard enabled, Curtail.applies(to: prices) else {
            if active { await restore(reason: enabled ? "Your export price no longer follows the market." : "Switched off in Settings.") }
            return
        }
        guard let exportPrice = Curtail.exportPrice(prices, market: market, at: now) else {
            // No price for now (yet): hold, but not for long.
            unknownSince = unknownSince ?? now
            if active, now.timeIntervalSince(unknownSince!) > 1800 { await restore(reason: "No market price for now.") }
            return
        }
        unknownSince = nil
        if let pausedUntil {
            if now < pausedUntil { return }
            self.pausedUntil = nil
        }
        guard exportPrice < 0 else {
            if active { await restore(reason: nil) }
            return
        }
        price = exportPrice
        until = prices.flatMap { market?.negative(from: now, rate: $0.exportRate)?.end }

        let inverters = Self.controllable(live)
        guard let grid = live.power(.grid), !inverters.isEmpty else { return }   // hold until they answer
        let wasActive = active
        var total = 0
        for inverter in inverters {
            let name = inverter.entry.device.name
            do {
                if original[name] == nil {
                    let limit = try await inverter.control.powerLimit()
                    ranges[name] = try await inverter.control.powerLimitRange()
                    limits[name] = limit
                    original[name] = limit
                } else if ranges[name] == nil {   // turned down before WattBar started again
                    ranges[name] = try await inverter.control.powerLimitRange()
                    limits[name] = try await inverter.control.powerLimit()
                }
                let target = Curtail.target(controlled: inverters.reduce(0) { $0 + $1.power }, grid: grid,
                                            count: inverters.count, range: ranges[name]!, ceiling: original[name]!)
                let current = limits[name] ?? original[name]!
                if Curtail.shouldChange(from: current, to: target, lastChange: lastChange, now: now) {
                    try await inverter.control.setPowerLimit(target)
                    limits[name] = target
                    lastChange = now
                }
                total += limits[name] ?? target
                problem = nil
            } catch {
                problem = "Couldn't set \(name)'s limit: \(error.localizedDescription)"
            }
        }
        if !wasActive && active {
            let cents = String(format: "%.1f", -exportPrice * 100)
            let till = until.map { " until about \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
            await Notifier.post(
                id: "curtail-\(now.timeIntervalSince1970)",
                title: "Solar turned down to \(total) W",
                body: "Exporting costs \(cents) c/kWh right now\(till), so the inverter only makes what the house uses. "
                    + "It goes back to full power when the price turns positive.")
        }
    }

    /// Full power for the rest of this negative stretch.
    func fullPower() async {
        pausedUntil = until ?? .now.addingTimeInterval(3600)
        await restore(reason: "As you asked; not turned down again until the price turns positive.")
    }

    /// Before WattBar quits: back to full power, and nothing more.
    func stop() async {
        stopping = true
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        await restore(reason: "WattBar quit.")
    }

    /// Back to the limits they had. Kept for a next try if an inverter doesn't answer.
    func restore(reason: String? = nil) async {
        guard active else { return }
        let devices = (try? Config.load().resolve()) ?? []
        var restored: [String] = []
        for (name, limit) in original {
            guard let control = devices.first(where: { $0.name == name })?.driver as? any PowerControl else {
                original[name] = nil   // removed from WattBar: nothing to restore
                continue
            }
            do {
                try await control.setPowerLimit(limit)
                original[name] = nil
                limits[name] = nil
                ranges[name] = nil
                restored.append("\(name) \(limit) W")
            } catch {
                problem = "Couldn't put \(name) back to \(limit) W yet: \(error.localizedDescription). WattBar tries again."
            }
        }
        if !active {
            price = nil
            until = nil
            lastChange = nil
            problem = nil
            if !restored.isEmpty {
                await Notifier.post(
                    id: "curtail-end-\(Date.now.timeIntervalSince1970)",
                    title: "Solar back to full power",
                    body: (reason ?? "Exporting pays again.") + " " + ListFormatter.localizedString(byJoining: restored) + ".")
            }
        }
    }
}
