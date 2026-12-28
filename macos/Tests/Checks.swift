import Foundation
import SwiftUI

@main
struct Checks {
    @MainActor
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-meter-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sessions = dir.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appending(path: "rollout-00000000-0000-4000-8000-000000000001.jsonl")
        let db = dir.appending(path: "Usage.sqlite")
        let before = ContextReading(used: 44_000, limit: 475_000)
        let after = ContextReading(used: 20_000, limit: 475_000)
        precondition(before.percent == 9 && before.remaining == 91 && before.remainingCells == 9)
        precondition(after.percent == 4 && after.remaining == 96 && after.remainingCells == 10)
        let now = Date.now
        let countdown = ResetCountdown(reset: now.addingTimeInterval(5_001), now: now)
        precondition(countdown.label() == "Resets in 1h 24m")
        precondition(countdown.label(precise: true) == "Resets in 1h 23m 21s")
        precondition(ResetCountdown(reset: now, now: now).label() == "Reset time reached")
        let iso = ISO8601DateFormatter()
        iso.formatOptions.insert(.withFractionalSeconds)
        func line(total: Int, input: Int?, cached: Int?, output: Int?, context: Int, date: Date = .now) throws -> Data {
            var counters = ["total_tokens": total]
            counters["input_tokens"] = input
            counters["cached_input_tokens"] = cached
            counters["output_tokens"] = output
            return try JSONSerialization.data(withJSONObject: [
                "type": "event_msg", "timestamp": iso.string(from: date),
                "payload": ["type": "token_count", "info": [
                    "total_token_usage": counters, "last_token_usage": ["total_tokens": context],
                    "model_context_window": 475_000
                ]]
            ])
        }
        let first = try line(total: 100, input: 80, cached: 55, output: 20, context: 44_000)
        let duplicate = try line(total: 100, input: 80, cached: 55, output: 20, context: 44_000)
        let third = try line(total: 130, input: nil, cached: nil, output: nil, context: 20_000)
        let newline = Data([10])
        let compact = Data("{\"type\":\"compacted\",\"payload\":{}}\n".utf8)
        let firstPass = first + newline + duplicate + newline
        try firstPass.write(to: file)
        let observedBefore = try LocalCodex.latestContext(file, length: UInt64(firstPass.count))
        precondition(observedBefore == before)
        let unfinished = firstPass + compact + third
        try unfinished.write(to: file)
        let duringCompact = try LocalCodex.latestContext(file, length: UInt64(unfinished.count))
        precondition(duringCompact == nil)
        let store = HistoryStore(url: db, root: dir)
        let imported = try await store.importSessions()
        let daysBefore = try await store.days(now: now).last!.counts
        precondition(imported && daysBefore == [55, 25, 20, 0])
        let complete = unfinished + newline
        try complete.write(to: file)
        let observedAfter = try LocalCodex.latestContext(file, length: UInt64(complete.count))
        precondition(observedAfter == after)
        let restarted = HistoryStore(url: db, root: dir)
        _ = try await restarted.importSessions()
        _ = try await restarted.importSessions()
        let daysAfter = try await restarted.days(now: now).last!.counts
        precondition(daysAfter == [55, 25, 20, 30])

        let suite = "local.codexmeter.checks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(Thresholds(yellow: 0, red: 60) == nil)
        precondition(Thresholds(yellow: 60, red: 60) == nil)
        precondition(Thresholds(yellow: 60, red: 101) == nil)
        let model = MeterModel(defaults: defaults)
        precondition(model.thresholds.yellow == 75 && model.thresholds.red == 90)
        precondition(model.thresholds.color(74) == .primary)
        precondition(model.thresholds.color(75) == .yellow)
        precondition(model.thresholds.color(89) == .yellow)
        precondition(model.thresholds.color(90) == .red)
        let demo = MeterModel(demo: true)
        precondition(demo.accountBadge == "73% 5h")
        precondition(demo.statusHelp(now: demo.latest!.date).contains("5-hour limit: Resets in 1h 24m"))
        precondition(!model.statusHelp().contains("Resets in"))
        let selected = Thresholds(yellow: 7, red: 9)!
        model.showSettings = true
        model.save(selected)
        precondition(!model.showSettings && model.thresholds == selected)
        precondition(model.thresholds.color(before.percent) == .red)
        let reloaded = MeterModel(defaults: UserDefaults(suiteName: suite)!)
        precondition(reloaded.thresholds == selected)
        precondition(reloaded.thresholds.color(after.percent) == .primary)

        let previousReset = now.addingTimeInterval(-60 * 60)
        let upcomingReset = now.addingTimeInterval(4 * 60 * 60)
        func quota(_ minutesAgo: Int, _ used: Int, reset: Date, window: Int = 300) -> AccountSample {
            AccountSample(date: now.addingTimeInterval(-Double(minutesAgo * 60)),
                          metrics: AccountMetrics(windows: [
                            AllowanceWindow(id: "quota", used: used, minutes: window, reset: reset)
                          ], spend: nil))
        }
        let quotaHistory = FiveHourHistory([
            quota(75, 80, reset: previousReset),
            quota(65, 87, reset: previousReset),
            quota(55, 2, reset: upcomingReset.addingTimeInterval(-89)),
            quota(50, 9, reset: upcomingReset),
            quota(45, 10, reset: upcomingReset, window: 10080),
            quota(10, 30, reset: upcomingReset)
        ], now: now)
        precondition(quotaHistory.points.map(\.percent) == [80, 87, 2, 9, 30])
        precondition(quotaHistory.points.map(\.segment) == [0, 0, 1, 1, 2])
        precondition(quotaHistory.previousReset == previousReset)

        let local = SpendCounter.utc
        let date = iso.date(from: "2026-12-10T14:00:00.000Z")!
        let midnight = local.startOfDay(for: date)
        let reset = local.dateInterval(of: .month, for: date)!.end
        func sample(_ sampleDate: Date, _ amount: Decimal) -> AccountSample {
            AccountSample(date: sampleDate, metrics: AccountMetrics(windows: [], spend:
                SpendCounter(used: amount, limit: 100, reset: reset, unit: "usd")))
        }
        let recent = sample(midnight.addingTimeInterval(-240), 12)
        let morning = sample(midnight.addingTimeInterval(200), 13)
        let latest = sample(date, 15)
        let spend = SpendHistory([recent, morning, latest], calendar: local, now: date)
        precondition(spend?.todayChange == 3 && spend?.projected == Decimal(string: "46.5"))
        precondition(SpendHistory([morning, latest], calendar: local, now: date)?.todayChange == 2)
        precondition(SpendHistory([latest], calendar: local, now: date)?.todayChange == nil)
        try await restarted.save(latest.metrics, at: date)
        let snapshot = try await HistoryStore(url: db, root: dir).snapshots(now: date).last
        precondition(snapshot?.metrics.spend?.used == 15)
        print("Passed: context, rounding, compaction, partial import, deduplication, threshold validation and reload, snapshots and spend calculations.")
    }
}
