import SwiftUI

struct LimitGroup: Identifiable {
    let name: String
    let windows: [AgentsUsageWindow]
    let status: String
    let stale: Bool
    var id: String { name }

    func homeWindow(_ column: String) -> AgentsUsageWindow? {
        windows.first { $0.shortTitle == column }
    }

    var accent: Color {
        switch name {
        case "Claude": Color(red: 1, green: 0.66, blue: 0.48)
        case "Codex": Color(red: 0.45, green: 0.87, blue: 0.76)
        default: Color(red: 0.60, green: 0.76, blue: 1)
        }
    }

    func color(_ p: Double) -> Color { p >= 95 ? .red : p >= 80 ? .orange : accent }

    var tooltip: String {
        ([name + " · " + status] + windows.map { window in
            let reset = window.resetsAt.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            return window.title + "  " + window.label(at: Date()) + reset
        }).joined(separator: "\n")
    }
}

extension AgentsStore {
    func limits(_ now: Date) -> [LimitGroup] {
        var claude = usage.snapshot?.displayWindows ?? []
        // A cache from a plan without a session limit can outlive the plan.
        // Keep the slot visible until Claude reports it. Never persist or alert on it.
        if usage.snapshot != nil && usage.snapshot?.fiveHour == nil {
            claude.insert(.init(id: "missing.five_hour", title: "5-hour", percent: .nan, resetsAt: nil), at: 0)
        }
        return [.init(name: "Claude", windows: claude,
               status: usage.status(now: now), stale: usage.isStale(now: now)),
         .init(name: "Codex", windows: codex.reading?.windows ?? [],
               status: codex.status(now), stale: codex.stale(now)),
         .init(name: "Grok", windows: grok.reading?.windows ?? [],
               status: grok.status(now), stale: grok.stale(now))]
    }
}

extension AgentsUsageWindow {
    var shortTitle: String {
        switch title {
        case "5-hour": "5h"
        case "Weekly": "Week"
        case "Daily": "Day"
        default: title.replacingOccurrences(of: " weekly", with: "")
        }
    }

    func label(at now: Date) -> String {
        percent(at: now).map { "\(Int($0.rounded()))%" } ?? "–"
    }
}

private struct LimitMeter: View {
    let group: LimitGroup
    let window: AgentsUsageWindow
    let now: Date

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                if let p = window.percent(at: now), p > 0 {
                    Capsule().fill(group.color(p)).frame(width: box.size.width * min(1, p / 100))
                }
            }
        }
        .frame(height: 4)
    }
}

private struct LimitHeader: View {
    let actions: AgentsActions
    let usage: AgentsUsageState
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Text("Plan usage").font(NotchStyle.titleFont)
            Spacer(minLength: 0)
            if usage.needsSignIn {
                AgentsSignInButton(action: actions.signIn)
            } else if let problem = usage.problem {
                Text(problem == .rateLimited ? "Claude refresh delayed" : problem.message).font(NotchStyle.smallFont).foregroundStyle(.orange)
                    .lineLimit(1).help(usage.status(now: now))
            }
            Button(action: actions.refreshUsage) {
                Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Refresh usage")
        }
    }
}

/// Bounded to three rows, even if an account reports more model-specific windows.
struct AgentsUsageSummary: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(spacing: 4) {
                LimitHeader(actions: actions, usage: store.usage, now: now)
                ForEach(store.limits(now)) { group in
                    HStack(spacing: 8) {
                        Text(group.name).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(group.accent).frame(width: 42, alignment: .leading)
                        if group.windows.isEmpty {
                            Text(group.status).foregroundStyle(NotchStyle.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        } else {
                            ForEach(group.windows.prefix(3)) { window in
                                VStack(spacing: 4) {
                                    HStack(spacing: 2) {
                                        Text(window.shortTitle).foregroundStyle(NotchStyle.secondary)
                                        Spacer(minLength: 0)
                                        Text(window.label(at: now)).monospacedDigit().fontWeight(.semibold).fixedSize()
                                    }
                                    LimitMeter(group: group, window: window, now: now)
                                }
                                .frame(maxWidth: .infinity)
                                .opacity(group.stale ? 0.65 : 1)
                            }
                        }
                        if group.windows.count > 3 { Text("+\(group.windows.count - 3)") }
                        if group.name == "Grok" {
                            Button(store.grok.reading?.manual == false ? "Dashboard" : "Sync", action: actions.connectGrok)
                                .buttonStyle(.plain).foregroundStyle(group.accent)
                        }
                        if group.stale { Image(systemName: "clock").foregroundStyle(.orange) }
                    }
                    .font(.system(size: 11)).lineLimit(1)
                    .padding(.horizontal, 8).frame(height: 31)
                    .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 8))
                    .help(group.tooltip)
                }
            }
        }
    }
}

struct HomeLimits: View {
    @ObservedObject var store: AgentsStore

    private let columns = ["Week", "5h", "Fable"]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let groups = store.limits(context.date)
            Grid(alignment: .trailing, horizontalSpacing: 3, verticalSpacing: 3) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(columns, id: \.self) { title in
                        Text(title).foregroundStyle(title == "Week" ? Color.white : NotchStyle.secondary)
                    }
                }
                ForEach(groups) { group in
                    GridRow {
                        Text(group.name).foregroundStyle(group.accent).gridColumnAlignment(.leading)
                        ForEach(columns, id: \.self) { column in
                            let window = group.homeWindow(column)
                            let used = window?.percent(at: context.date)
                            Text(window?.label(at: context.date) ?? (column == "Week" ? "–" : ""))
                                .monospacedDigit()
                                .fontWeight(column == "Week" ? .bold : .regular)
                                .foregroundStyle((used ?? 0) >= 80 ? group.color(used ?? 0) : column == "Week" ? .white : NotchStyle.secondary)
                                .opacity(group.stale ? 0.6 : 1)
                        }
                    }
                    .help(group.tooltip)
                }
            }
            .font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AgentsUsagePanel: View {
    @ObservedObject var store: AgentsStore
    let actions: AgentsActions
    var scrolls = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if scrolls {
                ScrollView([.vertical, .horizontal]) {
                    contents(context.date).frame(minWidth: 680, alignment: .topLeading)
                }
            } else {
                contents(context.date)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private func contents(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.usage.enabled {
                LimitHeader(actions: actions, usage: store.usage, now: now)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(store.limits(now)) { group in
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text(group.name).foregroundStyle(group.accent).font(NotchStyle.titleFont)
                                Spacer(minLength: 0)
                                if group.name == "Grok" {
                                    Button("Sync Grok", action: actions.connectGrok)
                                        .font(NotchStyle.smallFont).buttonStyle(.plain)
                                }
                            }
                            ForEach(group.windows) { window in
                                VStack(spacing: 4) {
                                    HStack(spacing: 4) {
                                        Text(window.shortTitle).fontWeight(.medium)
                                        Text(window.resetsAt == nil ? "" : AgentsFormat.reset(window.resetsAt, now: now)
                                            .replacingOccurrences(of: "resets in ", with: "↻ "))
                                            .foregroundStyle(NotchStyle.secondary)
                                        Spacer(minLength: 0)
                                        Text(window.label(at: now)).monospacedDigit().fontWeight(.semibold).fixedSize()
                                    }
                                    LimitMeter(group: group, window: window, now: now)
                                }
                                .opacity(group.stale ? 0.65 : 1)
                            }
                            Spacer(minLength: 0)
                            Text(group.status).foregroundStyle(group.stale ? Color.orange : NotchStyle.secondary)
                        }
                        .font(.system(size: 11)).lineLimit(1)
                        .frame(width: 194, alignment: .leading)
                        .frame(minHeight: 130, alignment: .topLeading)
                        .padding(12)
                        .background(NotchStyle.card, in: RoundedRectangle(cornerRadius: 12))
                        .help(group.tooltip)
                    }
                }
            } else {
                Text("Turn on AI usage limits in Settings to show your plans.")
            }
            if let cost = store.cost { AgentsCostPanel(report: cost) }
        }
        .frame(width: 674, alignment: .leading)
        .padding(16)
    }
}
