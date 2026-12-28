import Foundation

struct AllowanceWindow: Codable, Identifiable {
    let id: String
    let used: Int
    let minutes: Int?
    let reset: Date?
    var title: String {
        switch minutes {
        case 300: return "5-hour limit"
        case 10080: return "Weekly limit"
        case let minutes? where (40320...44640).contains(minutes): return "Monthly limit"
        case let minutes?: return "\(minutes.formatted())-minute limit"
        case nil: return "Usage limit"
        }
    }
    var isMonthly: Bool { title == "Monthly limit" }
    var remaining: Int { max(0, 100 - used) }
}

struct ResetCountdown {
    let seconds: Int

    init(reset: Date, now: Date) {
        seconds = Int(max(0, reset.timeIntervalSince(now)).rounded(.up))
    }

    func label(precise: Bool = false) -> String {
        guard seconds > 0 else { return "Reset time reached" }
        let minutes = precise ? seconds / 60 : (seconds + 59) / 60
        let hours = minutes / 60
        let remainder = minutes % 60
        let duration = hours > 0 ? "\(hours)h \(remainder)m" : "\(minutes)m"
        if precise {
            return minutes == 0 ? "Resets in \(seconds)s" : "Resets in \(duration) \(seconds % 60)s"
        }
        return "Resets in \(duration)"
    }
}

struct SpendCounter: Codable {
    let used: Decimal
    let limit: Decimal?
    let reset: Date
    let unit: String

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func isCalendarMonthly(at date: Date) -> Bool {
        guard let end = Self.utc.dateInterval(of: .month, for: date)?.end else { return false }
        return abs(reset.timeIntervalSince(end)) < 60
    }

    var percent: Int? {
        guard let limit, limit > 0 else { return nil }
        return Int(min(999_999, NSDecimalNumber(decimal: used / limit * 100).doubleValue).rounded())
    }
}

struct AccountMetrics: Codable {
    let windows: [AllowanceWindow]
    let spend: SpendCounter?
}

struct AccountSample: Identifiable {
    var id: Date { date }
    let date: Date
    let metrics: AccountMetrics
}

struct FiveHourHistory {
    struct Point: Identifiable {
        var id: Date { date }
        let date: Date
        let percent: Int
        let reset: Date
        let cycle: Int
        let segment: Int
    }

    let points: [Point]
    var last: Point? { points.last }
    var previousReset: Date? {
        points.last { $0.cycle != last?.cycle }?.reset
    }

    init(_ samples: [AccountSample], now: Date = .now) {
        let earliest = now.addingTimeInterval(-12 * 60 * 60)
        var observed: [Point] = []
        var cycle = 0
        var segment = 0
        for sample in samples where sample.date >= earliest && sample.date <= now {
            guard let window = sample.metrics.windows.first(where: { $0.minutes == 300 }),
                  let reset = window.reset, reset >= sample.date else { continue }
            if let previous = observed.last {
                // The server can shift a future reset slightly as usage starts.
                let newCycle = sample.date >= previous.reset ||
                    abs(reset.timeIntervalSince(previous.reset)) >= 5 * 60
                if newCycle { cycle += 1 }
                if newCycle || sample.date.timeIntervalSince(previous.date) > 20 * 60 ||
                    window.used < previous.percent {
                    segment += 1
                }
            }
            observed.append(Point(date: sample.date, percent: window.used, reset: reset, cycle: cycle, segment: segment))
        }
        points = observed.filter { $0.cycle >= cycle - 1 }
    }
}

struct SpendHistory {
    let counter: SpendCounter
    let latest: AccountSample
    let period: [AccountSample]
    let todayBaseline: AccountSample?
    let todayChange: Decimal?
    let midnightBaseline: Bool
    let projected: Decimal?

    init?(_ samples: [AccountSample], calendar: Calendar = .current, now: Date = .now) {
        guard let latest = samples.last, let counter = latest.metrics.spend, counter.unit == "usd" else { return nil }
        self.counter = counter
        self.latest = latest
        period = samples.filter {
            $0.metrics.spend?.unit == "usd" && $0.metrics.spend?.reset == counter.reset
        }
        let midnight = calendar.startOfDay(for: now)
        let previous = period.last { $0.date < midnight && $0.date >= midnight.addingTimeInterval(-600) }
        let fallback = period.first { $0.date >= midnight }
        todayBaseline = previous ?? fallback
        midnightBaseline = previous != nil
        if latest.date >= midnight, let baseline = todayBaseline, baseline.date < latest.date,
           let value = baseline.metrics.spend?.used, counter.used >= value {
            todayChange = counter.used - value
        } else {
            todayChange = nil
        }
        let utc = SpendCounter.utc
        if counter.limit != nil, counter.isCalendarMonthly(at: now),
           let days = utc.range(of: .day, in: .month, for: now) {
            let amount = counter.used / Decimal(utc.component(.day, from: now)) * Decimal(days.count)
            projected = max(counter.used, amount)
        } else {
            projected = nil
        }
    }
}

enum AccountClient {
    static let installedExecutables = [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path
    ]

    static func live() throws -> AccountMetrics {
        guard let binary = installedExecutables.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw StorageError.unavailable
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server", "--listen", "stdio://"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        var pending = Data()
        func send(_ data: JSON) throws {
            var line = try JSONSerialization.data(withJSONObject: data)
            line.append(10)
            try input.fileHandleForWriting.write(contentsOf: line)
        }
        func receive(_ id: Int) throws -> JSON {
            while true {
                while let newline = pending.firstIndex(of: 10) {
                    let line = Data(pending.prefix(upTo: newline))
                    pending.removeSubrange(...newline)
                    guard let response = object(line), response["id"] as? Int == id else { continue }
                    guard let result = response["result"] as? JSON else { throw StorageError.unavailable }
                    return result
                }
                let bytes = output.fileHandleForReading.availableData
                guard !bytes.isEmpty, pending.count < 2_000_000 else { throw StorageError.unavailable }
                pending.append(bytes)
            }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "codex_meter", "title": "Codex Context Meter", "version": version]
        ]])
        _ = try receive(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/rateLimits/read"])
        let result = try receive(2)
        guard let rate = (result["rateLimitsByLimitId"] as? JSON)?["codex"] as? JSON
                ?? result["rateLimits"] as? JSON,
              let plan = rate["planType"] as? String,
              ["free", "go", "plus", "pro", "prolite", "pro_lite", "prolite_5x", "prolite_20x"].contains(plan.lowercased()) else {
            throw StorageError.unavailable
        }
        let windows = ["primary", "secondary"].compactMap { key -> AllowanceWindow? in
            guard let window = rate[key] as? JSON, let used = integer(window["usedPercent"]) else { return nil }
            return AllowanceWindow(id: key, used: Int(used), minutes: integer(window["windowDurationMins"]).map(Int.init),
                                   reset: integer(window["resetsAt"]).map { Date(timeIntervalSince1970: Double($0)) })
        }
        let limit = rate["individualLimit"] as? JSON
        let spend: SpendCounter?
        if let limit, let raw = limit["used"] as? String,
           let used = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), used >= 0,
           let reset = integer(limit["resetsAt"]) {
            let cap = (limit["limit"] as? String).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
            let unit = limit["unit"] as? String ?? "credit"
            spend = ["credit", "usd"].contains(unit) ? SpendCounter(used: used, limit: cap, reset: Date(timeIntervalSince1970: Double(reset)), unit: unit) : nil
        } else {
            spend = nil
        }
        guard !windows.isEmpty || spend != nil else { throw StorageError.unavailable }
        return AccountMetrics(windows: windows, spend: spend)
    }
}
