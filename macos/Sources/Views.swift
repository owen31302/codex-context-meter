import Charts
import SwiftUI

struct Segments: View {
    let reading: ContextReading?
    let thresholds: Thresholds
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 1.5 : 3) {
            ForEach(0..<10) { index in
                let filled = index < (reading?.filled ?? 0)
                let shape = RoundedRectangle(cornerRadius: compact ? 1 : 1.5)
                shape.fill(filled ? thresholds.color(reading?.percent) : Color.primary.opacity(0.10))
                    .overlay {
                        if !filled { shape.strokeBorder(Color.primary.opacity(0.56), lineWidth: 0.7) }
                    }
                    .frame(width: compact ? 3 : 8, height: compact ? 8 : 9)
            }
        }
        .accessibilityHidden(true)
    }
}

struct StatusContent: View {
    @ObservedObject var model: MeterModel
    var body: some View {
        let reading = model.conversations.first?.reading
        HStack(spacing: 5) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(.system(size: 12, weight: .semibold))
            Segments(reading: reading, thresholds: model.thresholds, compact: true)
            Text(reading.map { "\($0.percent)%" } ?? "—")
            if let account = model.accountBadge {
                Text("·")
                Text(account).fontWeight(.semibold)
            }
        }
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .padding(.horizontal, 6)
        .frame(height: 24)
        .fixedSize()
    }
}

struct MenuContent: View {
    @ObservedObject var model: MeterModel
    var onHistory: () -> Void
    var onCompact: (Conversation) -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "gauge.with.dots.needle.50percent").foregroundStyle(Color.primary.opacity(0.82))
                Text("Codex Context Meter").font(.headline)
                Spacer()
                Button {
                    model.showSettings.toggle()
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 15))
                        .frame(width: 24, height: 23)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .help("Settings")
            }
            .padding(.bottom, 12)
            Divider()
            if model.showSettings {
                ThresholdEditor(model: model)
            } else {
                recent
                Divider()
                account
                Divider()
                footer
            }
        }
        .padding(16)
        .frame(width: 420)
        .background(.background)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Recent conversations").font(.subheadline.weight(.semibold))
            if model.threadUnavailable {
                Text("Local conversations are temporarily unavailable.").foregroundStyle(Color.primary.opacity(0.82))
            } else if model.conversations.isEmpty {
                Text("No local desktop conversations found.").foregroundStyle(Color.primary.opacity(0.82))
            }
            ForEach(model.conversations) { chat in
                VStack(alignment: .leading, spacing: 6) {
                    Text(chat.title)
                        .font(.system(size: 13, weight: .medium)).lineLimit(1).help(chat.title)
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Segments(reading: chat.reading, thresholds: model.thresholds)
                            Text(chat.reading.map { "\($0.percent)% used" } ?? "No data")
                                .monospacedDigit().fixedSize()
                        }
                        .help(chat.reading?.help ?? "Context usage is unavailable")
                        .accessibilityLabel(chat.reading?.help ?? "Context usage is unavailable")
                        Spacer()
                        Button("Open to Compact") { onCompact(chat) }
                            .controlSize(.small)
                            .help("Open this conversation and copy /compact so you can paste and send it.")
                    }
                }
                .padding(.vertical, 7).padding(.horizontal, 10)
                .background(.quaternary.opacity(0.37), in: RoundedRectangle(cornerRadius: 8))
            }
            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(Color.primary.opacity(0.82))
            }
        }
        .font(.callout)
        .padding(.vertical, 12)
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Account usage").font(.subheadline.weight(.semibold))
            if let latest = model.latest {
                if let spend = latest.metrics.spend {
                    let format = spend.unit == "usd" ? spend.used.formatted(.currency(code: "USD")) : "\(spend.used.formatted()) credits"
                    Text("\(spend.isCalendarMonthly(at: latest.date) ? "Monthly" : "Spending limit") · \(format) used")
                        .font(.callout.weight(.medium))
                    if let limit = spend.limit {
                        let remaining = max(0, limit - spend.used)
                        let label = spend.unit == "usd" ?
                            "\(remaining.formatted(.currency(code: "USD"))) left / \(limit.formatted(.currency(code: "USD"))) cap" :
                            "\(remaining.formatted()) credits left / \(limit.formatted()) credits cap"
                        Text(label).foregroundStyle(Color.primary.opacity(0.82))
                    }
                    Text("Resets \(spend.reset.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(Color.primary.opacity(0.82))
                }
                ForEach(latest.metrics.windows) { window in
                    HStack {
                        Text(window.title).fontWeight(.medium)
                        Spacer()
                        Text(window.minutes == 300 ? "\(window.remaining)% left" : "\(window.used)% used · \(window.remaining)% left").monospacedDigit()
                    }
                    if let reset = window.reset {
                        if window.minutes == 300 {
                            ResetCountdownLabel(reset: reset)
                        } else {
                            Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                        }
                    }
                }
                Text("Last updated \(latest.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                if model.accountUnavailable {
                    Text("Refresh failed. Showing last successful read.").font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                }
            } else {
                Text(model.accountUnavailable ? "Account usage unavailable" : "Checking account usage…")
                    .foregroundStyle(Color.primary.opacity(0.82))
            }
        }
        .font(.callout)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Usage History", action: onHistory)
            Button(model.accountBusy ? "Refreshing…" : "Refresh") {
                model.refreshThreads()
                model.refreshAccount()
                model.importHistory()
            }
            .disabled(model.accountBusy)
            Spacer()
            Button("Quit", action: onQuit)
        }
        .controlSize(.small)
        .padding(.top, 12)
    }
}

private struct ResetCountdownLabel: View {
    let reset: Date
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            Text(ResetCountdown(reset: reset, now: timeline.date).label(precise: hovering))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.82))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .help("Scheduled reset: \(reset.formatted(.dateTime.month(.abbreviated).day().hour().minute().second().timeZone()))")
    }
}

struct ThresholdEditor: View {
    @ObservedObject var model: MeterModel
    @State private var yellow = ""
    @State private var red = ""

    private var value: Thresholds? {
        func parse(_ text: String) -> Int? { Int(text.trimmingCharacters(in: .whitespaces)) }
        guard let first = parse(yellow), let second = parse(red) else { return nil }
        return Thresholds(yellow: first, red: second)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Color thresholds").font(.subheadline.weight(.semibold))
            HStack(spacing: 12) {
                TextField("Yellow (%)", text: $yellow)
                TextField("Red (%)", text: $red)
            }
            Text("Enter whole percentages from 1 to 100. Yellow must be lower than red.")
                .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
            HStack {
                Spacer()
                Button("Cancel") { model.showSettings = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { if let value { model.save(value) } }
                    .keyboardShortcut(.defaultAction).disabled(value == nil)
            }
        }
        .padding(.top, 12)
        .onAppear {
            yellow = String(model.thresholds.yellow)
            red = String(model.thresholds.red)
        }
    }
}

struct HistoryContent: View {
    @ObservedObject var model: MeterModel
    @State private var range = 30
    static let categories = ["Cached input", "Uncached input", "Output", "Unclassified"]
    private static let chartBlue = Color(red: 0.26, green: 0.54, blue: 0.87)
    static let palette: [Color] = [
        chartBlue.opacity(0.46),
        Color(red: 0.36, green: 0.70, blue: 0.72),
        Color(red: 0.53, green: 0.41, blue: 0.78),
        Color(red: 0.59, green: 0.62, blue: 0.68)
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            fiveHourChart(FiveHourHistory(model.samples))
            if let history = SpendHistory(model.samples) { spendOverview(history) }
            tokenChart
            if let history = SpendHistory(model.samples), history.counter.isCalendarMonthly(at: history.latest.date) {
                spendChart(history)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Usage History").font(.system(size: 24, weight: .semibold))
                Text("Codex Context Meter").font(.callout).foregroundStyle(Color.primary.opacity(0.82))
            }
            Spacer()
            Button("Refresh", systemImage: "arrow.clockwise") {
                model.refreshAccount()
                model.importHistory()
            }
            .disabled(model.accountBusy)
        }
    }

    private func fiveHourChart(_ history: FiveHourHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("5-hour quota usage").font(.headline)
                Spacer()
                if let last = history.last {
                    Text("\(last.percent)% used").font(.callout.weight(.semibold)).monospacedDigit()
                }
            }
            if let first = history.points.first, let last = history.last {
                let padding = max(60, last.date.timeIntervalSince(first.date) * 0.04)
                let sampleRange = first.date.addingTimeInterval(-padding)...last.date.addingTimeInterval(padding)
                Chart {
                    if let reset = history.previousReset, sampleRange.contains(reset) {
                        RuleMark(x: .value("Quota reset", reset))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top) {
                                Text("Reset").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                    ForEach(history.points) { point in
                        LineMark(x: .value("Sample time", point.date), y: .value("Used", point.percent),
                                 series: .value("Segment", point.segment))
                            .foregroundStyle(Self.chartBlue)
                        PointMark(x: .value("Sample time", point.date), y: .value("Used", point.percent))
                            .foregroundStyle(Self.chartBlue)
                            .symbolSize(11)
                    }
                }
                .chartXScale(domain: sampleRange)
                .chartYScale(domain: 0...100)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) {
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { mark in
                        AxisGridLine()
                        AxisValueLabel {
                            if let value = mark.as(Int.self) { Text("\(value)%") }
                        }
                    }
                }
                .accessibilityLabel("Five-hour account quota used over time")
                .frame(height: 155)
                if history.points.count == 1 {
                    Text("The trend appears after another sample in this quota window.")
                        .font(.caption)
                        .foregroundStyle(Color.primary.opacity(0.82))
                }
                Text("Last sampled \(last.date.formatted(date: .omitted, time: .shortened)) · Scheduled reset \(last.reset.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.82))
            } else {
                Text("No recent five-hour quota snapshots. Refresh to start tracking.")
                    .font(.callout)
                    .foregroundStyle(Color.primary.opacity(0.82))
            }
        }
        .historyCard()
    }

    private var tokenChart: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Daily Codex tokens").font(.headline)
                Spacer()
                HStack(spacing: 3) {
                    ForEach([7, 30, 90], id: \.self) { days in
                        Button {
                            range = days
                        } label: {
                            Text("\(days) days")
                                .font(.caption.weight(range == days ? .semibold : .regular))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(range == days ? Color(nsColor: .windowBackgroundColor) : .clear,
                                            in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(range == days ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Date range")
            }
            if !model.historyNotice.isEmpty {
                Text(model.historyNotice).font(.callout).foregroundStyle(Color.primary.opacity(0.82))
            }
            let visible = Array(model.days.suffix(range))
            if visible.contains(where: { $0.counts.contains(where: { $0 > 0 }) }) {
                Chart {
                    ForEach(visible) { day in
                        ForEach(Self.categories.indices, id: \.self) { category in
                            BarMark(x: .value("Date", day.date, unit: .day),
                                    y: .value("Tokens", day.counts[category]))
                                .foregroundStyle(by: .value("Category", Self.categories[category]))
                        }
                    }
                }
                .chartForegroundStyleScale(domain: Self.categories, range: Self.palette)
                .chartXScale(domain: domain(visible))
                .chartXAxis { AxisMarks(values: tickDates(visible.map(\.date))) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day(), anchor: .top)
                } }
                .chartYAxis {
                    AxisMarks(position: .leading) { mark in
                        AxisGridLine()
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(value.formatted(.number.notation(.compactName)))
                            }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading, spacing: 12)
                .frame(height: 245)
                .accessibilityLabel("Daily local Codex tokens, \(range) days")
            } else {
                ContentUnavailableView("No token records in this range", systemImage: "chart.bar")
                    .frame(height: 190)
            }
        }
        .historyCard()
    }

    private func tickDates(_ dates: [Date]) -> [Date] {
        guard dates.count > 2 else { return dates }
        let strideSize = max(1, (dates.count - 2) / 4)
        return stride(from: strideSize, to: dates.count - 1, by: strideSize).map { dates[$0] }
    }

    private func domain(_ days: [TokenDay]) -> ClosedRange<Date> {
        let first = days.first?.date ?? .now
        let last = days.last?.date ?? first
        return first...(Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last.addingTimeInterval(86400))
    }

    private func spendOverview(_ history: SpendHistory) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Today’s spend").font(.headline)
                if let value = history.todayChange, let baseline = history.todayBaseline {
                    Text(value.formatted(.currency(code: "USD"))).font(.title2.weight(.semibold)).monospacedDigit()
                    Text(history.midnightBaseline ? "Local midnight estimate" :
                         "Sampled since \(baseline.date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                } else {
                    Text("Waiting for a comparable sample today").font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                    if let first = history.todayBaseline {
                        Text("First sample at \(first.date.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .historyCard()
            if let projection = history.projected, let cap = history.counter.limit, cap > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Projected EOM").font(.headline)
                    Text(projection.formatted(.currency(code: "USD"))).font(.title2.weight(.semibold)).monospacedDigit()
                    Text("\((projection / cap).formatted(.percent.precision(.fractionLength(0)))) of monthly cap")
                        .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .historyCard()
            }
        }
    }

    private func spendChart(_ history: SpendHistory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Month-to-date spend").font(.headline)
                Spacer()
                Text(history.counter.used.formatted(.currency(code: "USD"))).font(.headline.monospacedDigit())
            }
            if let first = history.period.first {
                Text("Sampled \(first.date.formatted(date: .abbreviated, time: .shortened)) – \(history.latest.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(Color.primary.opacity(0.82))
            }
            if history.period.count > 1 {
                Chart(history.period) { sample in
                    if let spend = sample.metrics.spend {
                        LineMark(x: .value("Sample time", sample.date),
                                 y: .value("USD", NSDecimalNumber(decimal: spend.used).doubleValue))
                            .foregroundStyle(Self.chartBlue)
                        PointMark(x: .value("Sample time", sample.date),
                                  y: .value("USD", NSDecimalNumber(decimal: spend.used).doubleValue))
                            .foregroundStyle(Self.chartBlue)
                            .symbolSize(12)
                    }
                }
                .chartXScale(domain: history.period.first!.date...history.latest.date)
                .chartXAxis { AxisMarks(values: tickDates(history.period.map(\.date))) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day(), anchor: .top)
                } }
                .chartYAxis {
                    AxisMarks(position: .leading) { mark in
                        AxisGridLine()
                        AxisValueLabel {
                            if let value = mark.as(Double.self) { Text(value.formatted(.currency(code: "USD").precision(.fractionLength(0)))) }
                        }
                    }
                }
                .frame(height: 134)
            }
        }
        .historyCard()
    }
}

private extension View {
    func historyCard() -> some View {
        padding(15)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.quaternary) }
    }
}
