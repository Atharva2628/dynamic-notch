import AppKit
import SQLite3

/// Only the latest turn's state, workspace and model. No prompt or response text.
enum CodexSessions {
    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
                     now: Date = Date()) -> [AgentsSession]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(home.appendingPathComponent("thread_history_1.sqlite").path, &db, flags, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 100)
        let state = home.appendingPathComponent("state_5.sqlite").absoluteString.replacingOccurrences(of: "'", with: "''")
        guard sqlite3_exec(db, "ATTACH DATABASE '\(state)?mode=ro' AS app", nil, nil, nil) == SQLITE_OK else { return nil }
        let sql = """
            SELECT t.id, t.cwd, t.model, t.updated_at, a.status, a.started_at, a.completed_at
            FROM app.threads t JOIN thread_turns a ON a.thread_id = t.id
             AND a.rollout_ordinal = (SELECT max(rollout_ordinal) FROM thread_turns WHERE thread_id = t.id)
            WHERE t.archived = 0 AND t.source IN ('cli','vscode','appServer','exec')
              AND t.updated_at >= ?1 AND (a.status = 'inProgress' OR a.completed_at >= ?2)
            ORDER BY t.updated_at DESC
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt, 1, Int64(now.timeIntervalSince1970) - 7200)
        sqlite3_bind_int64(stmt, 2, Int64(now.timeIntervalSince1970) - 300)
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        var result: [AgentsSession] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let id = text(0), cwd = text(1), model = text(2)
                guard UUID(uuidString: id) != nil else { continue }
                let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                let started = sqlite3_column_double(stmt, 5)
                let busy = text(4) == "inProgress" && sqlite3_column_type(stmt, 6) == SQLITE_NULL
                result.append(AgentsSession(id: "codex:" + id, project: cwd.isEmpty ? "Codex" : AgentsSession.project(for: cwd),
                                            cwd: cwd, state: busy ? .working : .idle,
                                            tool: model.isEmpty ? nil : AgentsCostFormat.modelName(model),
                                            started: started > 0 ? Date(timeIntervalSince1970: started) : updated,
                                            lastEvent: updated))
            case SQLITE_DONE: return result
            default: return nil
            }
        }
    }
}

extension AgentsSession {
    var isCodex: Bool { id.hasPrefix("codex:") }
}

extension AgentsStore {
    var sessions: [AgentsSession] {
        (book.ordered + codexSessions).sorted {
            if $0.state.rank != $1.state.rank { return $0.state.rank < $1.state.rank }
            return $0.lastEvent != $1.lastEvent ? $0.lastEvent > $1.lastEvent : $0.id < $1.id
        }
    }
    func count(_ state: AgentsSessionState) -> Int {
        book.count(state) + codexSessions.filter { $0.state == state }.count
    }
}

/// Poll outside the UI thread. Keep the last result through short database locks.
@MainActor
final class CodexSessionMonitor {
    private var task: Task<Void, Never>?
    func start(store: AgentsStore, onFinish: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task { [weak store] in
            var failures = 0
            while !Task.isCancelled {
                let rows = await Task.detached(priority: .utility) { CodexSessions.read() }.value
                guard let store, !Task.isCancelled else { return }
                failures = rows == nil ? failures + 1 : 0
                if let next = rows ?? (failures >= 3 ? [] : nil), next != store.codexSessions {
                    let active = Set(next.filter { $0.state == .working }.map(\.id))
                    if store.codexSessions.contains(where: { $0.state == .working && !active.contains($0.id) }) { onFinish() }
                    store.codexSessions = next
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    func stop() { task?.cancel(); task = nil }
}
