import Foundation

// Turning the inverter down while exporting costs money: with a dynamic contract the
// export price follows the market each quarter-hour, and goes below zero on sunny,
// windy afternoons. Then the inverter only makes what the house uses.

public enum Curtail {
    /// Watts above what the house uses: importing costs the full price (network
    /// costs and taxes), exporting a little at a negative price costs far less.
    public static let headroom = 50.0
    /// Smaller changes aren't sent, nor changes within a minute of the last: the
    /// inverter needn't follow every kettle.
    public static let step = 50
    public static let interval: TimeInterval = 60

    /// Whether the export price can go below zero: a market formula, billed per
    /// quarter-hour. With the month's average, one quarter-hour's price doesn't matter.
    public static func applies(to prices: Prices?) -> Bool {
        guard let prices else { return false }
        return prices.exportRate.usesMarket && prices.billing == .quarter
    }

    /// The export price now, €/kWh; nil when it doesn't apply or isn't known.
    public static func exportPrice(_ prices: Prices?, market: SpotPrices?, at now: Date = .now) -> Double? {
        guard applies(to: prices), let prices, let spot = market?.price(at: now) else { return nil }
        return prices.exportRate.price(spot: spot)
    }

    /// The limit for each controlled inverter: what they make now plus the grid power
    /// (importing positive) is what the house and battery take; split between them.
    /// Never above `ceiling`, the limit they had before.
    public static func target(controlled: Double, grid: Double, count: Int, range: ClosedRange<Int>, ceiling: Int) -> Int {
        guard count > 0 else { return range.upperBound }
        let each = (controlled + grid + headroom) / Double(count)
        let rounded = Int((each / 10).rounded(.up)) * 10
        return min(max(rounded, range.lowerBound), min(range.upperBound, max(ceiling, range.lowerBound)))
    }

    /// Whether to send a new limit: a real change, and not too soon after the last one.
    /// Raising waits less: until then the house imports at the full price.
    public static func shouldChange(from current: Int, to target: Int, lastChange: Date?, now: Date = .now) -> Bool {
        guard abs(target - current) >= step else { return false }
        guard let lastChange else { return true }
        let wait = target > current ? interval / 3 : interval
        return now.timeIntervalSince(lastChange) >= wait
    }
}
