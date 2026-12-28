import AppKit
import SwiftUI

struct Thresholds: Equatable {
    let yellow: Int
    let red: Int

    init?(yellow: Int, red: Int) {
        guard (1...100).contains(yellow), (1...100).contains(red), yellow < red else { return nil }
        self.yellow = yellow
        self.red = red
    }

    static let initial = Thresholds(yellow: 75, red: 90)!

    func color(_ percent: Int?) -> Color {
        guard let percent else { return .primary }
        if percent >= red { return .red }
        if percent >= yellow { return .yellow }
        return .primary
    }
}

@MainActor
final class MeterModel: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var thresholds: Thresholds
    @Published var samples: [AccountSample] = []
    @Published var accountUnavailable = false
    @Published var accountBusy = false
    @Published var threadUnavailable = false
    @Published var historyNotice = "Importing local token records…"
    @Published var days: [TokenDay] = []
    @Published var notice: String?
    @Published var showSettings = false

    let demo: Bool
    private let offline: Bool
    private let defaults: UserDefaults
    private let threads = ThreadReader()
    private let history: HistoryStore
    private var readingThreads = false
    private var importing = false
    private var importTask: Task<Void, Never>?

    init(demo: Bool = false, offline: Bool = false, defaults: UserDefaults = .standard, historyURL: URL? = nil) {
        self.demo = demo
        self.offline = offline
        self.defaults = defaults
        // Keep the original preference key so saved thresholds carry over.
        thresholds = Thresholds(yellow: defaults.integer(forKey: "OrangeThreshold"),
                                red: defaults.integer(forKey: "RedThreshold")) ?? .initial
        let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Codex Meter/Usage.sqlite")
        history = HistoryStore(url: historyURL ?? path)
        if demo { populateDemo() }
    }

    var latest: AccountSample? { samples.last }
    func statusHelp(now: Date = .now) -> String {
        let context = conversations.first?.reading.map { "Context \($0.remaining)% left" } ?? "Context unavailable"
        let reset = latest?.metrics.windows.first(where: { $0.minutes == 300 })?.reset
        let countdown = reset.map { "5-hour limit: \(ResetCountdown(reset: $0, now: now).label())" }
        return ["Codex Context Meter", context, accountBadge, countdown].compactMap { $0 }.joined(separator: " · ")
    }

    var accountBadge: String? {
        if let shortWindow = latest?.metrics.windows.first(where: { $0.minutes == 300 }) {
            return "\(shortWindow.remaining)% 5h"
        }
        if let latest, let spend = latest.metrics.spend, spend.isCalendarMonthly(at: latest.date),
           let percent = spend.percent { return "\(max(0, 100 - percent))% mo" }
        guard let window = latest?.metrics.windows.first(where: \.isMonthly) ??
                latest?.metrics.windows.first(where: { $0.minutes == 10080 }) ??
                latest?.metrics.windows.first else { return nil }
        let unit: String
        switch window.minutes {
        case 10080: unit = "wk"
        case 300: unit = "5h"
        default:
            if window.isMonthly { unit = "mo" }
            else if let minutes = window.minutes { unit = "\(minutes)m" }
            else { return nil }
        }
        return "\(window.remaining)% \(unit)"
    }

    func save(_ value: Thresholds) {
        defaults.set(value.yellow, forKey: "OrangeThreshold")
        defaults.set(value.red, forKey: "RedThreshold")
        thresholds = value
        showSettings = false
    }

    func refreshThreads() {
        guard !demo, !readingThreads else { return }
        readingThreads = true
        Task {
            defer { readingThreads = false }
            do {
                conversations = try await threads.recent()
                threadUnavailable = false
            } catch {
                conversations = conversations.map { Conversation(id: $0.id, title: $0.title, reading: nil) }
                threadUnavailable = true
            }
        }
    }

    func refreshAccount() {
        guard !demo, !accountBusy else { return }
        accountBusy = true
        Task {
            defer { accountBusy = false }
            if let stored = try? await history.snapshots(), !stored.isEmpty { samples = stored }
            do {
                if offline { throw StorageError.unavailable }
                let metrics = try await Task.detached(priority: .utility) { try AccountClient.live() }.value
                let time = Date.now
                samples.append(AccountSample(date: time, metrics: metrics))
                samples.removeAll { $0.date < time.addingTimeInterval(-40 * 86400) }
                accountUnavailable = false
                do {
                    try await history.save(metrics, at: time)
                } catch {
                    notice = "Account usage updated. Local snapshot could not be saved."
                }
            } catch {
                accountUnavailable = true
            }
        }
    }

    func importHistory() {
        guard !demo, !importing else { return }
        importing = true
        importTask = Task(priority: .utility) {
            defer { importing = false }
            do {
                let complete = try await history.importSessions()
                days = try await history.days()
                historyNotice = complete ? "" : "Some local records could not be read. Import will retry."
            } catch {
                historyNotice = "Local history is temporarily unavailable."
            }
        }
    }

    func openToCompact(_ chat: Conversation, completion: @escaping () -> Void) {
        guard !demo else { return }
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(toOpen: chat.link) else {
            notice = "macOS could not find an app for the Codex link."
            return
        }
        workspace.open([chat.link], withApplicationAt: application, configuration: .init()) { _, error in
            Task { @MainActor in
                if error != nil {
                    self.notice = "macOS could not open this Codex conversation."
                    return
                }
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString("/compact", forType: .string) {
                    self.notice = "/compact copied. Paste it into Codex and send."
                    completion()
                } else {
                    self.notice = "Conversation opened. Type /compact in Codex."
                }
            }
        }
    }

    private func populateDemo() {
        thresholds = .initial
        let titles = ["Refine the trail map", "Build the recipe importer", "Review the release checklist"]
        conversations = zip(titles, [78, 94, 24]).map { title, pct in
            Conversation(id: UUID(), title: title, reading: ContextReading(used: Int64(pct * 4_750), limit: 475_000))
        }
        let calendar = Calendar.current
        let now = Date.now
        let reset = SpendCounter.utc.dateInterval(of: .month, for: now)!.end
        let monthStart = SpendCounter.utc.dateInterval(of: .month, for: now)!.start
        let used: [Decimal] = [19, 28, 35, 49, 52, 58, 64]
        samples = used.enumerated().map { index, amount in
            let date = monthStart.addingTimeInterval(now.timeIntervalSince(monthStart) * Double(index + 1) / 7)
            return AccountSample(date: date, metrics: AccountMetrics(windows: index == used.count - 1 ? [
                AllowanceWindow(id: "primary", used: 27, minutes: 300, reset: now.addingTimeInterval(5040)),
                AllowanceWindow(id: "secondary", used: 41, minutes: 10080, reset: now.addingTimeInterval(259200))
            ] : [], spend: SpendCounter(used: amount, limit: 100, reset: reset, unit: "usd")))
        }
        let startToday = calendar.startOfDay(for: now)
        let baseline = startToday.addingTimeInterval(-240)
        samples.removeAll { $0.date >= baseline && $0.date < now }
        if baseline >= monthStart {
            samples.insert(AccountSample(date: baseline, metrics: AccountMetrics(windows: [],
                spend: SpendCounter(used: Decimal(string: "59.75")!, limit: 100, reset: reset, unit: "usd"))),
                at: samples.count - 1)
        }
        let previousReset = now.addingTimeInterval(-3 * 3600)
        let nextReset = now.addingTimeInterval(5040)
        let demoQuota = [(-290, 19), (-275, 43), (-260, 73), (-245, 74),
                         (-230, 82), (-215, 84), (-200, 86), (-185, 87),
                         (-175, 2), (-160, 6), (-145, 9), (-130, 12),
                         (-115, 13), (-100, 14), (-85, 14), (-70, 18),
                         (-55, 20), (-40, 23), (-25, 24), (-10, 26)]
        for (minuteOffset, used) in demoQuota {
            let date = now.addingTimeInterval(Double(minuteOffset * 60))
            let reset = date < previousReset ? previousReset : nextReset
            let window = AllowanceWindow(id: "primary", used: used, minutes: 300, reset: reset)
            samples.append(AccountSample(date: date, metrics: AccountMetrics(windows: [window], spend: nil)))
        }
        samples.sort { $0.date < $1.date }
        days = (0..<90).reversed().compactMap { age in
            guard let date = calendar.date(byAdding: .day, value: -age, to: startToday) else { return nil }
            let trend = Int64((age * 677 + age * age * 113) % 750)
            return TokenDay(date: date, counts: [190_000 + trend * 1040, 80_000 + trend * 390,
                                                  35_000 + trend * 110, age.isMultiple(of: 4) ? 49_000 : 0])
        }
        historyNotice = ""
    }
}
