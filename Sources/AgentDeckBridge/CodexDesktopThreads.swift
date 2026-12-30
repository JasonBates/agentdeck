import Foundation
import SQLite3

/// Only top-level desktop conversations. A CLI session can have a rollout in the
/// very same directory, so a recent file alone is not a reason to show a card.
struct CodexDesktopThread: Equatable {
    let id: String
    let title: String
    let cwd: String
    let working: Bool
    let rolloutPath: String

    static let panePrefix = RemoteThread.panePrefix + "codex:"
    var paneId: String { Self.panePrefix + id }
}

final class CodexDesktopThreads {
    private let home: String
    private let lock = NSLock()
    private var scannedAt = Date.distantPast
    private var threads: [CodexDesktopThread] = []

    private var lastOpened: String?

    func open(pane: String, using launch: (String) -> Bool) -> Bool {
        guard let thread = current().first(where: { $0.paneId == pane }),
              let id = UUID(uuidString: thread.id),
              launch("codex://threads/\(id.uuidString.lowercased())") else { return false }
        lock.lock(); lastOpened = pane; lock.unlock()
        return true
    }

    func isOpen(pane: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lastOpened == pane
    }

    init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    func current() -> [CodexDesktopThread] {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(scannedAt) >= 5 {
            scannedAt = now
            threads = read(now: now)
            if !threads.contains(where: { $0.paneId == lastOpened }) { lastOpened = nil }
        }
        return threads
    }

    /// Both databases are live WAL databases. Keep reads short and read-only.
    /// A missing table or an unknown schema must never broaden the selection.
    func read(now: Date) -> [CodexDesktopThread] {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".codex")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path, &db, flags, nil) == SQLITE_OK
        else { return [] }
        sqlite3_busy_timeout(db, 100)
        let history = root.appendingPathComponent("thread_history_1.sqlite").absoluteString + "?mode=ro"
        var attach: OpaquePointer?
        guard sqlite3_prepare_v2(db, "ATTACH DATABASE ? AS history", -1, &attach, nil) == SQLITE_OK
        else { return [] }
        let attached = history.withCString { name in
            defer { sqlite3_finalize(attach) }
            guard sqlite3_bind_text(attach, 1, name, -1, nil) == SQLITE_OK else { return SQLITE_ERROR }
            return sqlite3_step(attach)
        }
        guard attached == SQLITE_DONE, sqlite3_db_readonly(db, "history") == 1 else { return [] }

        // A metadata edit must not resurrect an old conversation. Use the end of
        // the latest turn for the half-hour grace period, and expire abandoned
        // in-progress turns after a day without updates.
        let sql = """
            SELECT t.id, t.name, t.cwd, t.rollout_path, u.status
            FROM main.threads t JOIN history.thread_turns u
              ON u.thread_id = t.id AND u.rollout_ordinal = (
                SELECT MAX(v.rollout_ordinal) FROM history.thread_turns v WHERE v.thread_id = t.id
              )
            WHERE t.archived = 0 AND t.source = 'vscode' AND t.originator = 'Codex Desktop'
              AND t.thread_source = 'user' AND t.attached_thread_parent_id IS NULL
              AND ((u.status = 'inProgress' AND u.completed_at IS NULL AND t.updated_at >= ?1 - 86400)
                OR (u.status <> 'inProgress' AND u.completed_at BETWEEN ?1 - 1800 AND ?1))
            ORDER BY (u.status = 'inProgress') DESC, t.updated_at DESC, t.id
            LIMIT 12
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(now.timeIntervalSince1970))
        func text(_ column: Int32) -> String {
            sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
        }
        var result: [CodexDesktopThread] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(stmt) }
            let id = text(0)
            let cwd = text(2)
            guard UUID(uuidString: id)?.uuidString.lowercased() == id,
                  !cwd.isEmpty, validRollout(text(3), id: id) else { continue }
            let name = text(1).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(CodexDesktopThread(id: id, title: name.isEmpty ? "Codex Desktop" : name,
                                             cwd: cwd, working: text(4) == "inProgress",
                                             rolloutPath: text(3)))
        }
        return step == SQLITE_DONE ? result : []
    }

    /// Never follow an arbitrary file reference from the database. Permit an
    /// alias for the home directory itself, but no symlinks beneath it.
    private func validRollout(_ path: String, id: String) -> Bool {
        let root = "\(home)/.codex/sessions/"
        guard path.hasPrefix(root), path.hasSuffix("-\(id).jsonl") else { return false }
        let relative = String(path.dropFirst(root.count))
        let file = URL(fileURLWithPath: path)
        let base = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        guard file.lastPathComponent.hasPrefix("rollout-"),
              !relative.split(separator: "/").contains(".."),
              file.resolvingSymlinksInPath().path == "\(base)/.codex/sessions/\(relative)",
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.intValue > 0 else { return false }
        return true
    }
}

extension HerdrSnapshot {
    func addingCodexDesktopThreads(workspaceLabel label: String?, threads: [CodexDesktopThread],
                                   opened: (String) -> Bool) -> HerdrSnapshot {
        guard !threads.isEmpty, let label, let ws = workspaces.first(where: { $0.label == label })
        else { return self }
        var seen = Set(agents.filter { $0.agent == "codex" }
            .compactMap { $0.agentSession?.value?.lowercased() })
        let cards: [HerdrAgent] = threads.compactMap { t in
            guard seen.insert(t.id.lowercased()).inserted else { return nil }
            return HerdrAgent(agent: "codex", agentSession: HerdrAgentSession(kind: "id", value: t.id),
                              agentStatus: t.working ? "working" : "idle", cwd: t.cwd,
                              focused: opened(t.paneId), paneId: t.paneId, tabId: t.paneId,
                              workspaceId: ws.workspaceId, terminalTitleStripped: t.title,
                              stateChangeSeq: nil, revision: nil)
        }
        return HerdrSnapshot(version: version, agents: cards + agents, workspaces: workspaces,
                             tabs: tabs, focusedPaneId: focusedPaneId,
                             focusedWorkspaceId: focusedWorkspaceId)
    }
}
