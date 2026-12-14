import Charts
import ServiceManagement
import SwiftUI

struct MenuLabel: View {
    let monitor: Monitor

    var body: some View {
        if monitor.online, let r = monitor.reading {
            Image(systemName: r.watts > 0 ? "sun.max.fill" : "sun.horizon")
            Text("\(r.watts) W")
        } else {
            Image(systemName: "moon.zzz")
        }
    }
}

struct PopoverView: View {
    let monitor: Monitor
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            stats
            section("Today") { todayChart }
            section("Last 7 days · kWh") { weekChart }
            if !monitor.alarms.isEmpty { alarmList }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(monitor.online ? "\(monitor.reading?.watts ?? 0)" : "—")
                    .font(.system(size: 36, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("W").font(.title3).foregroundStyle(.secondary)
                Spacer()
                statusBadge
            }
            Group {
                if monitor.online, let r = monitor.reading {
                    Text("Panel 1  \(r.p1) W   ·   Panel 2  \(r.p2) W")
                } else {
                    Text("Inverter offline. It switches off when there's no sun.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(monitor.online ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
            if monitor.online, let t = monitor.lastUpdate {
                Text("Live · \(t.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("Offline")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var stats: some View {
        HStack(spacing: 0) {
            stat("Today", monitor.todayKWh.map { String(format: "%.2f kWh", $0) })
            stat("Peak today", monitor.peakToday.map { "\($0) W" })
            stat("Lifetime", monitor.lifetime.map { String(format: "%.1f kWh", $0) })
        }
    }

    @ViewBuilder
    private var todayChart: some View {
        if monitor.history.today.count < 2 {
            placeholder
        } else {
            Chart(monitor.history.today) { s in
                AreaMark(x: .value("Time", s.time), y: .value("Power", s.watts))
                    .foregroundStyle(.linearGradient(colors: [.orange.opacity(0.45), .orange.opacity(0.05)],
                                                     startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", s.time), y: .value("Power", s.watts))
                    .foregroundStyle(.orange)
                    .interpolationMethod(.monotone)
            }
            .chartXScale(domain: todayDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let w = v.as(Int.self) { Text("\(w) W") } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            } }
            .frame(height: 100)
        }
    }

    @ViewBuilder
    private var weekChart: some View {
        if monitor.history.isEmpty {
            placeholder
        } else {
            Chart(monitor.history.days) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Energy", d.kWh))
                    .foregroundStyle(Calendar.current.isDateInToday(d.day) ? .orange : .orange.opacity(0.55))
                    .cornerRadius(3)
            }
            .chartXScale(domain: weekDomain)
            .chartYAxis { AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let k = v.as(Double.self) { Text(String(format: "%g", k)) } }
            } }
            .chartXAxis { AxisMarks(values: .stride(by: .day)) {
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            } }
            .frame(height: 70)
        }
    }

    private var alarmList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(monitor.alarms, id: \.self) { alarm in
                Label(alarm, systemImage: "exclamationmark.triangle.fill")
            }
        }
        .font(.callout)
        .foregroundStyle(.red)
    }

    private var footer: some View {
        HStack {
            Toggle("Open at login", isOn: $openAtLogin)
                .toggleStyle(.checkbox)
                .onChange(of: openAtLogin) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        NSLog("EZ1Bar: login item: \(error)")
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Spacer()
            Button("Refresh") { Task { await monitor.refresh() } }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .controlSize(.small)
    }

    // MARK: Helpers

    /// 06:00–21:00, widened if production falls outside it.
    private var todayDomain: ClosedRange<Date> {
        let start = Calendar.current.startOfDay(for: .now)
        let from = min(start.addingTimeInterval(6 * 3600), monitor.history.today.first?.time ?? .distantFuture)
        let to = max(start.addingTimeInterval(21 * 3600), monitor.history.today.last?.time ?? .distantPast)
        return from...to
    }

    private var weekDomain: ClosedRange<Date> {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return cal.date(byAdding: .day, value: -6, to: today)!...cal.date(byAdding: .day, value: 1, to: today)!
    }

    private var placeholder: some View {
        Text("No history yet. Run `ez1 service install` to start recording.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 50)
    }

    private func stat(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.system(.callout, design: .rounded).weight(.medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}
