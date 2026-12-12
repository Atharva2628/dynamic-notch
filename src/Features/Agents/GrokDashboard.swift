import SwiftUI
import WebKit

/// Only accept an unambiguous percentage from the personal usage dashboard.
/// Do not infer a reset date from the day the user first connects.
enum GrokLimits {
    static func parse(_ text: String, now: Date) -> PlanReading? {
        let normalized = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard normalized.contains("weekly") || normalized.contains("this week") else { return nil }
        let matches = normalized.matches(of: #/(?:^|[^0-9.-])(\d{1,3}(?:\.\d+)?)%\s*(used|remaining|left)\b/#)
        let used: Double
        if matches.count == 1, let match = matches.first,
           let p = Double(match.1), (0...100).contains(p) {
            used = match.2 == "used" ? p : 100 - p
        } else if matches.isEmpty,
                  let match = normalized.firstMatch(of: #/weekly (usage|used|remaining)[: ]+(\d{1,3}(?:\.\d+)?)%/#),
                  let p = Double(match.2), (0...100).contains(p),
                  normalized.filter({ $0 == "%" }).count == 1 {
            used = match.1 == "remaining" ? 100 - p : p
        } else {
            return nil
        }
        var reset: Date?
        if let range = normalized.range(of: "reset"),
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let fragment = String(normalized[range.upperBound...].prefix(70))
            let date = detector.firstMatch(in: fragment, range: NSRange(fragment.startIndex..., in: fragment))?.date
            if let date, date > now, date.timeIntervalSince(now) <= 8 * 86400 { reset = date }
        }
        return reading(used, reset: reset, now: now, manual: false)
    }

    static func reading(_ used: Double, reset: Date?, now: Date, manual: Bool) -> PlanReading {
        PlanReading(windows: [.init(id: "grok.weekly", title: "Weekly", percent: used, resetsAt: reset)],
                    fetchedAt: now, manual: manual)
    }
}

/// The web view has its own sign-in. Only inspect visible dashboard labels,
/// never cookies, network requests, or the contents of the login form.
@MainActor
final class GrokDashboard: NSObject, NSWindowDelegate {
    static let url = URL(string: "https://grok.com/dashboard")!
    var onReading: (PlanReading) -> Void = { _ in }
    var onFailure: () -> Void = {}
    private var window: NSWindow?
    private var web: WKWebView?
    private var poll: Task<Void, Never>?

    func show() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        stop()
        let view = WKWebView()
        web = view
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window = panel
        panel.title = "Grok • Sign in and open Usage to sync your weekly limit"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: DashboardView(web: view) { [weak self] reading in
            self?.onReading(reading)
            self?.window?.close()
        })
        panel.setContentSize(NSSize(width: 900, height: 650))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        load(view, interactive: true)
    }

    func check() {
        guard web == nil else { return }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        web = view
        load(view, interactive: false)
    }

    private func load(_ view: WKWebView, interactive: Bool) {
        view.load(URLRequest(url: Self.url, cachePolicy: .reloadIgnoringLocalCacheData))
        poll = Task { [weak self, weak view] in
            for _ in 0..<(interactive ? 300 : 10) {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let view, !view.isLoading else {
                    if Task.isCancelled { return }
                    continue
                }
                let script = """
                location.origin === 'https://grok.com' && /^\\/dashboard(?:\\/|$)/.test(location.pathname)
                  ? (document.querySelector('main') || document.body).innerText.slice(0, 10000) : ''
                """
                guard let text = try? await view.evaluateJavaScript(script) as? String,
                      !Task.isCancelled, let reading = GrokLimits.parse(text, now: Date()) else { continue }
                self?.onReading(reading)
                self?.stop()
                return
            }
            if !interactive && !Task.isCancelled {
                self?.onFailure()
                self?.stop()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        stop()
    }

    func stop() {
        poll?.cancel()
        poll = nil
        web?.stopLoading()
        web = nil
        window?.close()
    }
}

private struct GrokPage: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct DashboardView: View {
    let web: WKWebView
    let save: (PlanReading) -> Void
    private let value = State(initialValue: "")
    private let addReset = State(initialValue: false)
    private let reset = State(initialValue: Date().addingTimeInterval(86400))

    var body: some View {
        VStack(spacing: 0) {
            GrokPage(web: web)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Load Usage") { web.load(URLRequest(url: GrokDashboard.url)) }
                    Text("Sync starts when weekly usage is recognized. Saving manually pauses automatic updates.")
                        .font(.callout)
                }
                HStack {
                    Link("Open in browser", destination: GrokDashboard.url)
                    Spacer()
                    TextField("0–100", text: value.projectedValue).frame(width: 60)
                    Text("% used")
                    Toggle("Resets", isOn: addReset.projectedValue)
                    if addReset.wrappedValue { DatePicker("", selection: reset.projectedValue, in: Date()...).labelsHidden() }
                    Button("Save manually") {
                        if let number = Double(value.wrappedValue), (0...100).contains(number) {
                            save(GrokLimits.reading(number, reset: addReset.wrappedValue ? reset.wrappedValue : nil, now: Date(), manual: true))
                        }
                    }
                    .disabled(!(0...100).contains(Double(value.wrappedValue) ?? -1))
                }
            }
            .padding(14)
        }
        .frame(minWidth: 760, minHeight: 460)
    }
}

/// The desktop app stores its last personal weekly meter under a base32-encoded
/// "weekly-usage.cache" suffix. Only read this small usage record.
enum GrokBotUsage {
    static func parse(_ data: Data, now: Date) -> PlanReading? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["value"] as? [String: Any],
              let record = value["reading"] as? [String: Any],
              let usage = record["usage"] as? [String: Any],
              usage["isTeamSeat"] as? Bool == false,
              usage["hasNonZeroIncludedLimit"] as? Bool == true,
              let used = usage["percentUsed"] as? Double, (0...100).contains(used),
              let date = AgentsUsageParser.date(record["readAtMs"]), date <= now,
              let expires = AgentsUsageParser.date(value["expiresAtMs"]), expires > now,
              let reset = AgentsUsageParser.date(usage["nextResetMs"]), reset > now else { return nil }
        var reading = GrokLimits.reading(used, reset: reset, now: date, manual: false)
        reading.fromBot = true
        return reading
    }

    static func latest(now: Date) -> PlanReading? {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let readings = files.compactMap { url -> PlanReading? in
            guard url.lastPathComponent.hasSuffix("o5swk23mpewxk43bm5ss4y3bmnugk.blob"),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) < 65536,
                  let data = try? Data(contentsOf: url) else { return nil }
            return parse(data, now: now)
        }
        return readings.count == 1 ? readings.first : nil
    }
}
