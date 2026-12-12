import SwiftUI

/// What the views can ask for. The feature supplies these; snapshots use the no-ops.
struct AgentsActions {
    var open: @MainActor (String) -> Void = { _ in }                   // bring a session's window forward
    var answer: @MainActor (Int, AgentsAnswer) -> Void = { _, _ in }   // a permission request's buttons
    var refreshUsage: @MainActor () -> Void = {}
    var connectGrok: @MainActor () -> Void = {}
    var signIn: @MainActor () -> Void = {}                             // signs the claude command in, in a terminal tab
    var setKeepAwake: @MainActor (Bool) -> Void = { _ in }
    var showTab: @MainActor () -> Void = {}                            // the Home card opens the Agents tab
}

/// The Agents tab: permission requests and sessions on the left with the API-price table
/// under them, usage limits and Agent Away on the right.
struct AgentsTabView: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions
    var scrolls = true          // false in snapshots: ImageRenderer can't draw a scroll view

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                AgentsSessionsColumn(store: store, actions: actions, scrolls: scrolls)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if let cost = store.cost, store.queue.items.isEmpty {
                    AgentsCostLine(report: cost)
                }
            }
            AgentsSideColumn(store: store, actions: actions)
                .frame(width: 330)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(.white)
    }
}

private struct AgentsSessionsColumn: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions
    let scrolls: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if store.queue.items.isEmpty && store.sessions.isEmpty {
                empty
            } else if scrolls {
                ScrollView(.vertical, showsIndicators: false) { list }
            } else {
                // Match the live scroll viewport without growing the whole HStack.
                GeometryReader { box in
                    list.frame(width: box.size.width, height: box.size.height, alignment: .topLeading)
                        .clipped()
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Sessions").font(NotchStyle.titleFont)
            Text(counts).font(NotchStyle.smallFont).foregroundStyle(NotchStyle.secondary)
            Spacer(minLength: 0)
            if !store.approvals {
                Text("Approvals off").font(NotchStyle.smallFont).foregroundStyle(NotchStyle.tertiary)
            }
        }
        .frame(height: 16)
    }

    private var counts: String {
        let b = store
        var parts: [String] = []
        if b.count(.working) > 0 { parts.append("\(b.count(.working)) working") }
        if b.count(.waiting) > 0 { parts.append("\(b.count(.waiting)) waiting") }
        if b.count(.idle) > 0 { parts.append("\(b.count(.idle)) idle") }
        return parts.joined(separator: " · ")
    }

    private var list: some View {
        VStack(spacing: 6) {
            ForEach(store.queue.items) { request in
                AgentsRequestCard(request: request, actions: actions, fullText: scrolls)
            }
            ForEach(store.sessions.prefix(scrolls ? Int.max : store.queue.items.isEmpty ? 2 : 1)) { session in
                AgentsSessionRow(session: session, cost: store.cost?.sessions[session.id]) { actions.open(session.id) }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(NotchStyle.secondary)
            Text("No active sessions").font(NotchStyle.bodyFont)
            Text("Start a Claude Code or Codex turn to see it here.")
                .font(NotchStyle.smallFont)
                .foregroundStyle(NotchStyle.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One session: state, project, current tool and age. Clicking brings its window forward.
private struct AgentsSessionRow: View {
    let session: AgentsSession
    var cost: Double? = nil         // the session's tokens at API prices
    let open: () -> Void
    private let hovering = State(initialValue: false)   // @State is a macro, unavailable without Xcode

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                AgentsStateChip(state: session.state)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.project)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(session.isCodex ? "Codex" : "Claude")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(session.isCodex ? Color.mint : Color.orange)
                            .fixedSize()
                        Text(session.tool ?? placeholder)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(session.tool == nil ? NotchStyle.tertiary : NotchStyle.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 6)
                if let cost, cost >= 0.01 {
                    Text(AgentsCostFormat.dollars(cost))
                        .font(NotchStyle.monoFont)
                        .foregroundStyle(NotchStyle.tertiary)
                        .fixedSize()
                        .help("This session's tokens at API prices")
                }
                AgentsClockText(since: session.started, step: 10).fixedSize()
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering.wrappedValue ? Color.white : NotchStyle.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(hovering.wrappedValue ? NotchStyle.cardHover : NotchStyle.card,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering.wrappedValue = $0 }
        .help("\(session.state.title) in \(session.cwd). Click to bring its window to the front.")
    }

    private var placeholder: String {
        switch session.state {
        case .working: "Thinking…"
        case .waiting: "Needs you"
        case .idle: "Ready"
        }
    }
}

private struct AgentsStateChip: View {
    let state: AgentsSessionState

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(color.opacity(0.16), in: Capsule())
        .frame(width: 70, alignment: .leading)
    }

    private var title: String {
        switch state {
        case .working: "Working"
        case .waiting: "Waiting"
        case .idle: "Idle"
        }
    }

    private var color: Color {
        switch state {
        case .working: Color(red: 0.45, green: 0.75, blue: 1)
        case .waiting: .orange
        case .idle: Color.white.opacity(0.55)
        }
    }
}

/// A permission request with the whole command and the same buttons as the notch's peek.
private struct AgentsRequestCard: View {
    let request: AgentsPermissionRequest
    let actions: AgentsActions
    let fullText: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(AgentsToolText.verb(tool: request.tool)).font(NotchStyle.titleFont)
                Text(request.project)
                    .font(NotchStyle.smallFont)
                    .foregroundStyle(NotchStyle.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                AgentsClockText(since: request.received, step: 1)
            }
            Text(request.detail)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(fullText ? nil : 3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let note = request.note {
                Text(note)
                    .font(NotchStyle.smallFont)
                    .foregroundStyle(NotchStyle.tertiary)
                    .lineLimit(1)
            }
            // What the second button allows, before you click it.
            if let scope = request.alwaysScope {
                Text(scope.text)
                    .font(NotchStyle.smallFont)
                    .foregroundStyle(NotchStyle.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(scope.text)
            }
            HStack(spacing: 6) {
                AgentsPillButton(title: "Allow", style: .primary) { actions.answer(request.id, .allow) }
                if let scope = request.alwaysScope {
                    AgentsPillButton(title: scope.button) { actions.answer(request.id, .always) }
                }
                AgentsPillButton(title: "Deny", style: .destructive) { actions.answer(request.id, .deny) }
                AgentsPillButton(title: "Open") { actions.answer(request.id, .open) }
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
    }
}

/// A capsule button like the ones in the notch's peek.
private struct AgentsPillButton: View {
    enum Style { case normal, primary, destructive }
    let title: String
    var style: Style = .normal
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 24)
                .foregroundStyle(style == .primary ? Color.black : Color.white)
                .background(background, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var background: Color {
        switch style {
        case .primary: .white
        case .destructive: .red.opacity(0.8)
        case .normal: .white.opacity(0.16)
        }
    }
}

/// Time since `since`, redrawn every `step` seconds while it is on screen.
private struct AgentsClockText: View {
    let since: Date
    let step: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: .now, by: step)) { context in
            Text(AgentsFormat.duration(context.date.timeIntervalSince(since)))
                .font(NotchStyle.smallFont)
                .monospacedDigit()
                .foregroundStyle(NotchStyle.tertiary)
        }
    }
}

private struct AgentsSideColumn: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.usage.enabled {
                AgentsUsageSummary(store: store, actions: actions)
            } else {
                Text("Usage limits are off")
                    .font(NotchStyle.smallFont)
                    .foregroundStyle(NotchStyle.tertiary)
            }
            Spacer(minLength: 0)
            if let away = store.away {
                AgentsAwayRow(status: away, setKeepAwake: actions.setKeepAwake)
            }
        }
    }
}

/// Opens a terminal tab that signs the `claude` command in, which is where the limits come from.
struct AgentsSignInButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Sign in", systemImage: "person.crop.circle.badge.checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Runs claude auth login in a terminal tab; it opens your browser to sign in")
    }
}

/// Agent Away's state, with its keep-awake switch when its app is running.
private struct AgentsAwayRow: View {
    let status: AgentsAwayStatus
    let setKeepAwake: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: status.keepAwake ? "sun.max.fill" : "moon.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(status.keepAwake ? Color.yellow : NotchStyle.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Agent Away · Claude + Codex").font(.system(size: 11, weight: .semibold))
                Text(status.line)
                    .font(.system(size: 10))
                    .foregroundStyle(status.heat == nil ? NotchStyle.secondary : Color.orange)
                    .lineLimit(1)
                    .help(status.line)
            }
            Spacer(minLength: 4)
            if status.running {
                Button { setKeepAwake(!status.keepAwake) } label: {
                    ZStack(alignment: status.keepAwake ? .trailing : .leading) {
                        Capsule().fill(status.keepAwake ? Color.green.opacity(0.85) : Color.white.opacity(0.2))
                        Circle().fill(.white).padding(2)
                    }
                    .frame(width: 30, height: 18)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(status.keepAwake ? "Turn keep awake off (also turns off ask first)"
                                       : "Keep the Mac awake for Claude and Codex, even with the lid closed")
            }
        }
        .padding(8)
        .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The Home card: how many sessions work or wait, and weekly, session and Fable usage.
struct AgentsHomeCard: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions

    var body: some View {
        let working = store.count(.working)
        let waiting = store.count(.waiting)
        let requests = store.queue.items.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.8, green: 0.6, blue: 1))
                Text("Agents").font(NotchStyle.titleFont)
                Spacer(minLength: 0)
                if requests > 0 {
                    Label("\(requests)", systemImage: "hand.raised.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 6)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(working)").font(.system(size: 24, weight: .semibold)).monospacedDigit()
                Text("working").font(NotchStyle.smallFont).foregroundStyle(NotchStyle.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(waiting)")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(waiting > 0 ? Color.orange : Color.white)
                Text("waiting for you").font(NotchStyle.smallFont).foregroundStyle(NotchStyle.secondary)
            }
            if let cost = store.cost, !cost.scanning {
                Text("≈\(AgentsCostFormat.dollars(cost.today)) · \(AgentsCostFormat.tokens(cost.day.tokens)) tok today")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(NotchStyle.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 3)
            }
            Spacer(minLength: 6)
            if store.usage.enabled {
                HomeLimits(store: store)
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { actions.showTab() }
    }

}

/// The spans the cost views show, shortest first.
enum AgentsCostSpans {
    static func list(_ r: AgentsCostReport) -> [(short: String, long: String, totals: AgentsCostTotals)] {
        [("5h", "Last 5 hours", r.fiveHour), ("today", "Today", r.day), ("7d", "Last 7 days", r.last7),
         ("30d", "Last 30 days", r.last30), ("all", "All time", r.all)]
    }

    /// "since Oct 11" for the all-time figure.
    static func since(_ r: AgentsCostReport) -> String {
        guard let first = r.firstDay else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: first) else { return "since \(first)" }
        return "since " + d.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// The Agents tab's cost block: dollars at API prices and tokens for 5 hours, today, 7 and
/// 30 days, and all time.
private struct AgentsCostLine: View {
    let report: AgentsCostReport

    var body: some View {
        if report.scanning {
            HStack(spacing: 6) {
                Text("API ≈").font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchStyle.tertiary)
                Text("adding up your transcripts…").foregroundStyle(NotchStyle.secondary)
            }
            .font(.system(size: 14))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            let spans = AgentsCostSpans.list(report)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 2) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(spans, id: \.short) { s in
                        Text(s.short).foregroundStyle(NotchStyle.tertiary)
                    }
                }
                .font(.system(size: 12))
                GridRow {
                    Text("API ≈").font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchStyle.tertiary)
                        .gridColumnAlignment(.leading)
                    ForEach(spans, id: \.short) { s in
                        Text(AgentsCostFormat.dollars(s.totals.cost, compact: true)).fontWeight(.semibold)
                    }
                }
                GridRow {
                    Text("tokens").font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchStyle.tertiary)
                    ForEach(spans, id: \.short) { s in
                        Text(AgentsCostFormat.tokens(s.totals.tokens)).font(.system(size: 14)).foregroundStyle(NotchStyle.secondary)
                            .help(s.long + ": " + AgentsCostFormat.breakdown(s.totals))
                    }
                }
            }
            .font(.system(size: 16))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .help("Estimated API cost of Claude Code, Codex and Grok CLI usage, "
                  + "read from this Mac's transcripts. All time is \(AgentsCostSpans.since(report)).")
        }
    }
}

/// The Usage dropdown's cost section: totals, the last 14 days, and the models behind them.
struct AgentsCostPanel: View {
    let report: AgentsCostReport

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("API equivalent").font(NotchStyle.titleFont)
                Text("Claude Code + Codex + Grok CLI · Grok Bot has no token breakdown")
                    .font(NotchStyle.smallFont)
                    .foregroundStyle(NotchStyle.tertiary)
                    .lineLimit(1)
            }
            if report.scanning {
                Text("Adding up local usage… The first pass reads them all once.")
                    .font(NotchStyle.bodyFont)
                    .foregroundStyle(NotchStyle.secondary)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        ForEach(AgentsCostSpans.list(report), id: \.short) { s in
                            GridRow {
                                Text(AgentsCostFormat.dollars(s.totals.cost))
                                    .font(.system(size: 14, weight: .semibold))
                                    .monospacedDigit()
                                    .gridColumnAlignment(.trailing)
                                Text("\(AgentsCostFormat.tokens(s.totals.tokens)) tok")
                                    .font(NotchStyle.smallFont)
                                    .monospacedDigit()
                                    .foregroundStyle(NotchStyle.secondary)
                                    .gridColumnAlignment(.trailing)
                                    .help(AgentsCostFormat.breakdown(s.totals))
                                Text(s.short == "all" ? "All time, \(AgentsCostSpans.since(report))" : s.long)
                                    .font(NotchStyle.smallFont)
                                    .foregroundStyle(NotchStyle.tertiary)
                            }
                        }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    chart
                    models
                }
                if report.unpriced > 0 {
                    Text("\(report.unpriced) responses from models without a known price aren't counted.")
                        .font(NotchStyle.smallFont)
                        .foregroundStyle(NotchStyle.tertiary)
                }
            }
        }
    }

    /// The last 14 days as bars, today on the right.
    private var chart: some View {
        let peak = max(report.days.map(\.cost).max() ?? 0, 0.01)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(report.days.enumerated()), id: \.element.id) { i, day in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(i == report.days.count - 1 ? Color.white : Color.white.opacity(0.35))
                        .frame(width: 9, height: max(2, 64 * day.cost / peak))
                        .help("\(day.id): \(AgentsCostFormat.dollars(day.cost))")
                }
            }
            .frame(height: 64, alignment: .bottom)
            Text("Last 14 days").font(.system(size: 9)).foregroundStyle(NotchStyle.tertiary)
        }
    }

    /// The models behind the last 30 days, most expensive first.
    private var models: some View {
        Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 4) {
            ForEach(report.models) { m in
                GridRow {
                    Text(AgentsCostFormat.modelName(m.id))
                        .font(NotchStyle.bodyFont)
                        .minimumScaleFactor(0.82)
                        .help(m.id)
                    Text(AgentsCostFormat.dollars(m.cost))
                        .font(NotchStyle.bodyFont).monospacedDigit()
                        .gridColumnAlignment(.trailing)
                        .fixedSize()
                    Text("\(AgentsCostFormat.tokens(m.tokens)) tok")
                        .font(NotchStyle.smallFont).foregroundStyle(NotchStyle.tertiary)
                        .gridColumnAlignment(.trailing)
                        .fixedSize()
                }
            }
        }
        .lineLimit(1)
    }
}
