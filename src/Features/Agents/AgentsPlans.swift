import AppKit

/// Additional subscriptions have independent clocks. An expired Claude login must
/// never pause the other providers or mark their data stale.
struct PlanReading: Codable, Equatable {
    var windows: [AgentsUsageWindow]
    var fetchedAt: Date
    var manual = false
    var fromBot: Bool?
}

struct PlanState: Equatable {
    var reading: PlanReading?
    var problem: String?

    func stale(_ now: Date) -> Bool {
        guard let reading else { return false }
        return reading.manual || problem != nil || now.timeIntervalSince(reading.fetchedAt) > 900
    }

    func status(_ now: Date) -> String {
        guard let reading else { return problem ?? "Checking…" }
        let age = now.timeIntervalSince(reading.fetchedAt)
        let time = age < 60 ? "just now" : AgentsFormat.duration(age) + " ago"
        if reading.manual { return "Saved " + time }
        if reading.fromBot == true { return "Grok Bot · " + time }
        return problem ?? "Updated " + time
    }
}

enum CodexLimits {
    /// account/rateLimits/read can put a weekly window in either slot.
    static func parse(_ result: [String: Any], now: Date) -> PlanReading? {
        var limits = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        if let base = result["rateLimits"] as? [String: Any] {
            let id = base["limitId"] as? String ?? "codex"
            if limits[id] == nil { limits[id] = base }
        }
        var windows: [AgentsUsageWindow] = []
        for key in limits.keys.sorted(by: { ($0 != "codex" ? 1 : 0, $0) < ($1 != "codex" ? 1 : 0, $1) }) {
            guard let limit = limits[key] else { continue }
            for slot in ["primary", "secondary"] {
                guard let item = limit[slot] as? [String: Any],
                      let used = AgentsUsageParser.number(item["usedPercent"]), (0...100).contains(used) else { continue }
                let mins = item["windowDurationMins"] as? Int ?? 0
                let duration: String
                switch mins {
                case 10080: duration = "Weekly"
                case 1440: duration = "Daily"
                case 1...: duration = mins % 60 == 0 ? "\(mins / 60)h" : "\(mins)m"
                default: duration = slot.capitalized
                }
                let name = key == "codex" ? "" : ((limit["limitName"] as? String) ?? key) + " "
                let id = "codex.\(key)." + (mins > 0 ? String(mins) : slot)
                guard !windows.contains(where: { $0.id == id }) else { continue }
                windows.append(.init(id: id, title: name + duration, percent: used,
                                     resetsAt: AgentsUsageParser.date(item["resetsAt"])))
            }
        }
        return windows.isEmpty ? nil : PlanReading(windows: windows, fetchedAt: now)
    }

    /// A short-lived stdio client. Codex owns authentication. No model turn,
    /// transcript scan, account identifiers or credit balances are needed.
    static func fetch() async -> PlanState {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                     "/Applications/Codex.app/Contents/Resources/codex", "\(home)/.local/bin/codex",
                     "\(home)/homebrew/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return PlanState(problem: "Install Codex to see limits")
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let failure = PlanState(problem: "Check Codex sign-in or connection")
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
            defer {
                timeout.cancel()
                try? input.fileHandleForWriting.close()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { process.terminate() }
                }
            }
            func send(_ line: String) throws {
                try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
            }
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"dynamic_notch","version":"1.0"}}}"#)
            for try await line in output.fileHandleForReading.bytes.lines {
                guard let reply = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = reply["id"] as? Int else { continue }
                guard let result = reply["result"] as? [String: Any] else { return failure }
                if id == 1 {
                    try send(#"{"method":"initialized"}"#)
                    try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
                } else if id == 2 {
                    guard let reading = parse(result, now: Date()) else { return PlanState(problem: "No windows reported") }
                    return PlanState(reading: reading)
                }
            }
        } catch { return failure }
        return failure
    }
}

@MainActor
final class AgentsPlanMonitor {
    struct Cache: Codable {
        var codex: PlanReading?
        var grok: PlanReading?
        var alerts = AgentsUsageAlerts()
    }

    private let store: AgentsStore
    private let file: JSONFile<Cache>
    private var cache = Cache()
    private var timer: Timer?
    private var request: Task<Void, Never>?
    private var lastCheck = Date.distantPast
    private let dashboard = GrokDashboard()
    var thresholds: () -> [Int] = { [] }
    var onAlerts: ([(window: AgentsUsageWindow, threshold: Int)]) -> Void = { _ in }

    init(store: AgentsStore, url: URL) {
        self.store = store
        file = JSONFile(url: url)
        dashboard.onReading = { [weak self] reading in self?.update(PlanState(reading: reading), grok: true) }
        dashboard.onFailure = { [weak self] in self?.store.grok.problem = "Check Grok dashboard" }
    }

    func start() {
        guard timer == nil else { return }
        cache = file.load() ?? Cache()
        store.codex = PlanState(reading: cache.codex)
        store.grok = PlanState(reading: cache.grok, problem: cache.grok == nil ? "Connect Grok" : nil)
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        lastCheck = .distantPast
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        request?.cancel()
        request = nil
        dashboard.stop()
    }

    func connectGrok() { dashboard.show() }

    func refresh() {
        guard timer != nil, Date().timeIntervalSince(lastCheck) >= 30 else { return }
        lastCheck = Date()
        if let bot = GrokBotUsage.latest(now: lastCheck),
           bot.fetchedAt > (cache.grok?.fetchedAt ?? .distantPast) || (cache.grok?.manual == true && cache.grok?.windows.first?.resetsAt == nil) {
            update(PlanState(reading: bot), grok: true)
        } else if cache.grok?.manual == false && cache.grok?.fromBot != true {
            dashboard.check()
        }
        guard request == nil else { return }
        request = Task { [weak self] in
            let result = await CodexLimits.fetch()
            guard !Task.isCancelled else { return }
            self?.request = nil
            self?.update(result, grok: false)
        }
    }

    private func update(_ state: PlanState, grok: Bool) {
        guard timer != nil else { return }
        guard let reading = state.reading else { store.codex.problem = state.problem; return }
        if grok {
            cache.grok = reading
            store.grok = state
        } else {
            cache.codex = reading
            store.codex = state
        }
        let active = reading.windows.filter { $0.percent(at: Date()) != nil }
        let fired = cache.alerts.check(.init(scoped: active, fetchedAt: reading.fetchedAt), thresholds: thresholds())
        if !fired.isEmpty { onAlerts(fired) }
        file.save(cache)
    }
}
