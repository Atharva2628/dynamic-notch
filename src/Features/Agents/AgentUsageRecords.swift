import Foundation

/// Codex's input includes cache hits. Output already includes reasoning tokens.
/// Standard API prices per million, including 30-minute writes.
/// https://developers.openai.com/api/docs/pricing
enum CodexPricing {
    static func cost(_ u: AgentsCostUsage) -> Double? {
        let rate: AgentsPricing.Rates
        switch u.model {
        case "gpt-6.3-astra", "gpt-6.2-astra": rate = .standard(8, 40, readFactor: 0.05)
        case "gpt-6.2-sol": rate = .standard(2, 10, readFactor: 0.05)
        case "gpt-6.1-terra": rate = .standard(1, 5, readFactor: 0.05)
        case "gpt-6-luna": rate = .standard(0.1, 0.5)
        case "gpt-6-astra": rate = .standard(10, 50)
        case "gpt-5.5": rate = .standard(5, 30)
        default: return nil
        }
        let long = u.input + u.read + u.write5m > 272_000
        let prompt = Double(u.input) * rate.input + Double(u.read) * rate.read + Double(u.write5m) * rate.write5m
        return (prompt * (long ? 2 : 1) + Double(u.output) * rate.output * (long ? 1.5 : 1)) / 1e6
    }
}

struct LocalUsageRecord {
    let key: String
    let session: String?
    let timestamp: String
    let usage: AgentsCostUsage
    let dollars: Double?
}

/// Saved alongside each file offset so a later scan can start mid-turn.
struct CodexUsageCursor: Codable {
    var id: String?
    var model: String?
    var total: Int?
    var turn: String?

    mutating func take(_ data: Data) -> LocalUsageRecord? {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let p = event["payload"] as? [String: Any] else { return nil }
        switch event["type"] as? String {
        case "session_meta":
            id = p["id"] as? String
            model = nil
            return nil
        case "turn_context":
            model = p["model"] as? String
            turn = p["turn_id"] as? String
            return nil
        case "event_msg": break
        default: return nil
        }
        guard p["type"] as? String == "token_count", let id, let model, model != "codex-auto-review",
              let stamp = event["timestamp"] as? String,
              let info = p["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any],
              let input = last["input_tokens"] as? Int, let output = last["output_tokens"] as? Int,
              (0...100_000_000).contains(input), (0...100_000_000).contains(output), input + output > 0 else { return nil }
        let cumulative = (info["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int
        if let cumulative, cumulative == total { return nil } // limit refresh with no new model call
        total = cumulative
        let hits = min(input, max(0, last["cached_input_tokens"] as? Int ?? 0))
        let writes = min(input - hits, max(0, last["cache_write_input_tokens"] as? Int ?? 0))
        let u = AgentsCostUsage(model: model, input: input - hits - writes, write5m: writes, read: hits, output: output)
        let key = "codex:\(turn ?? id):\(cumulative.map(String.init) ?? stamp)"
        return LocalUsageRecord(key: key, session: "codex:" + id, timestamp: stamp, usage: u, dollars: CodexPricing.cost(u))
    }
}

enum GrokCLIUsage {
    /// Grok's own per-turn ledger reports cost in 10^-10 USD ticks.
    /// A percentage of a shared subscription pool has no dollar conversion.
    static func records(_ data: Data) -> [LocalUsageRecord] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["sessionId"] as? String, let turns = json["turns"] as? [[String: Any]] else { return [] }
        var rows: [LocalUsageRecord] = []
        for turn in turns {
            guard let stamp = turn["endedAt"] as? String, let number = turn["turnNumber"] as? Int else { continue }
            var models = turn["modelUsage"] as? [String: [String: Any]] ?? [:]
            if models.isEmpty { models[turn["primaryModelId"] as? String ?? "unknown"] = turn }
            for (name, stats) in models {
                guard let input = stats["inputTokens"] as? Int, let output = stats["outputTokens"] as? Int,
                      (0...10_000_000_000).contains(input), (0...10_000_000_000).contains(output), input + output > 0 else { continue }
                let hits = min(input, max(0, stats["cachedReadTokens"] as? Int ?? 0))
                let writes = min(input - hits, max(0, stats["cacheCreationTokens"] as? Int ?? 0))
                let usage = AgentsCostUsage(model: "grok-cli:" + name, input: input - hits - writes,
                                            write5m: writes, read: hits, output: output)
                let ticks = stats["costUsdTicks"] as? Double
                let price = ticks.flatMap { $0.isFinite && $0 >= 0 ? $0 / 1e10 : nil }
                rows.append(.init(key: "grok:\(id):\(number):\(name)", session: nil, timestamp: stamp,
                                  usage: usage, dollars: price))
            }
        }
        return rows
    }
}
