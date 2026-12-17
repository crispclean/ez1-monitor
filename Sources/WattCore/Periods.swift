import Foundation

// Longer views of the history: the last 7 days, this month by day, this year by month,
// each with the same stretch a period earlier to compare with.

/// The period a report covers.
public enum Span: String, Sendable, CaseIterable {
    /// The last 7 days, today included.
    case week
    /// This calendar month, by day.
    case month
    /// This calendar year, by month.
    case year
}

/// Totals for one period up to now, with a bar per day (or month).
public struct Report: Sendable {
    public let span: Span
    /// The chart's range: [start, end); `end` lies in the future for a month or year.
    public let start: Date
    public let end: Date
    /// One per recorded day (week, month) or month (year), oldest first.
    public let bars: [Summary]
    /// Every recorded day in the period.
    public let days: [Summary]
    /// The period so far.
    public let total: Summary?
    public let money: Money?
    /// The same stretch one period earlier (the week before; last month to the same
    /// day; last year to the same date), when it was recorded from its first day.
    public let previous: Summary?
    public let previousStart: Date
    public let previousEnd: Date

    /// Change from `previous` as a fraction (+0.12 = 12 % more); nil without one, or
    /// when either is too small to compare.
    public func change(_ value: (Summary) -> Double?) -> Double? {
        guard let now = total.flatMap(value), let before = previous.flatMap(value), before >= 0.1 else { return nil }
        return now / before - 1
    }
}

extension Summary {
    /// Several periods' totals as one: energy added up, peaks the highest.
    public static func combined(_ parts: [Summary], start: Date) -> Summary? {
        guard !parts.isEmpty else { return nil }
        var total = Summary(start: start)
        for part in parts {
            for (role, flow) in part.flows { total.flows[role] = total.flows[role].map { $0 + flow } ?? flow }
            for (role, peak) in part.peak { total.peak[role] = max(total.peak[role] ?? 0, peak) }
        }
        let metered = parts.filter { $0.used != nil }
        if !metered.isEmpty {
            total.combinedUse = (metered.compactMap(\.used).reduce(0, +), metered.compactMap(\.fromOwn).reduce(0, +))
        }
        return total
    }
}

/// Day totals and euros, for long periods. A day that's over doesn't change, so it's
/// computed once; today is computed again each time.
public struct DayCache: Sendable {
    /// Start of day → totals; nil for a past day without readings.
    private var summaries: [Date: Summary?] = [:]
    private var money: [Date: Money] = [:]
    private var pricesUsed: Prices?

    public init() {}

    /// The day starting at `start` (a start of day).
    public mutating func summary(_ start: Date, history: History, now: Date = .now, calendar: Calendar = .current) -> Summary? {
        if let cached = summaries[start] { return cached }
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let summary = history.summary(from: start, to: end, wholeDay: true)
        if end <= calendar.startOfDay(for: now) { summaries[start] = .some(summary) }
        return summary
    }

    /// Euros for the day starting at `start`; kept once the day's prices are final.
    public mutating func money(_ start: Date, history: History, prices: Prices, market: SpotPrices?,
                               now: Date = .now, calendar: Calendar = .current) -> Money? {
        if pricesUsed != prices {
            money = [:]
            pricesUsed = prices
        }
        if let cached = money[start] { return cached }
        let value = history.money(on: start, prices: prices, market: market, now: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        var final = calendar.date(byAdding: .day, value: 1, to: start)! <= today
        if prices.usesMarket {
            switch prices.billing {
            case .quarter:
                final = final && market?.hasDay(start, calendar: calendar) == true
            case .month:   // the month's average is only known when it's over
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: start))!
                final = final && calendar.date(byAdding: .month, value: 1, to: monthStart)! <= today
            }
        }
        if final, let value { money[start] = value }
        return value
    }

    /// The days in [start, end), oldest first; days without readings are left out.
    public mutating func days(from start: Date, to end: Date, history: History,
                              now: Date = .now, calendar: Calendar = .current) -> [Summary] {
        var result: [Summary] = []
        var day = calendar.startOfDay(for: start)
        let last = min(end, now)
        while day < last {
            if let s = summary(day, history: history, now: now, calendar: calendar) { result.append(s) }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return result
    }

    public mutating func report(_ span: Span, history: History, prices: Prices?, market: SpotPrices?,
                                now: Date = .now, calendar: Calendar = .current) -> Report {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let start: Date, end: Date, previousStart: Date, previousEnd: Date
        switch span {
        case .week:
            start = calendar.date(byAdding: .day, value: -6, to: today)!
            end = tomorrow
            previousStart = calendar.date(byAdding: .day, value: -7, to: start)!
            previousEnd = start
        case .month:
            start = calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
            end = calendar.date(byAdding: .month, value: 1, to: start)!
            previousStart = calendar.date(byAdding: .month, value: -1, to: start)!
            // To the same day of the month (or the end of a shorter month), today included.
            previousEnd = min(start, calendar.date(byAdding: .month, value: -1, to: tomorrow)!)
        case .year:
            start = calendar.date(from: calendar.dateComponents([.year], from: now))!
            end = calendar.date(byAdding: .year, value: 1, to: start)!
            previousStart = calendar.date(byAdding: .year, value: -1, to: start)!
            previousEnd = calendar.date(byAdding: .year, value: -1, to: tomorrow)!
        }

        let days = self.days(from: start, to: end, history: history, now: now, calendar: calendar)
        var bars = days
        if span == .year {
            let byMonth = Dictionary(grouping: days) { calendar.date(from: calendar.dateComponents([.year, .month], from: $0.start))! }
            bars = byMonth.keys.sorted().compactMap { Summary.combined(byMonth[$0]!, start: $0) }
        }

        var money: Money?
        if let prices {
            let values = days.compactMap { self.money($0.start, history: history, prices: prices, market: market,
                                                      now: now, calendar: calendar) }
            money = values.isEmpty ? nil : values.reduce(.zero, +)
        }

        // Only a stretch recorded from its first day compares fairly: before that, the
        // counters' first change is missing.
        var previous: Summary?
        if let first = history.firstReading, first < calendar.date(byAdding: .day, value: 1, to: previousStart)! {
            let before = self.days(from: previousStart, to: previousEnd, history: history, now: now, calendar: calendar)
            if let combined = Summary.combined(before, start: previousStart), !combined.partial { previous = combined }
        }

        return Report(span: span, start: start, end: end, bars: bars, days: days,
                      total: Summary.combined(days, start: start), money: money, previous: previous,
                      previousStart: previousStart, previousEnd: previousEnd)
    }
}
