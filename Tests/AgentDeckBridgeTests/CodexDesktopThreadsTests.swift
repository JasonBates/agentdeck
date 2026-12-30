import SQLite3
import XCTest
@testable import AgentDeckBridge

final class CodexDesktopThreadsTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("desktop \(UUID())")
    private var root: URL { home.appendingPathComponent(".codex") }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let fm = FileManager.default
    private var db: OpaquePointer?

    override func setUpWithError() throws {
        try fm.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        sql("""
            PRAGMA journal_mode=WAL;
            ATTACH DATABASE '\(root.path)/thread_history_1.sqlite' AS history;
            PRAGMA history.journal_mode=WAL;
            CREATE TABLE threads (id TEXT PRIMARY KEY, source TEXT DEFAULT 'vscode',
              originator TEXT DEFAULT 'Codex Desktop', thread_source TEXT DEFAULT 'user',
              attached_thread_parent_id TEXT, archived INTEGER DEFAULT 0,
              updated_at INTEGER, name TEXT, cwd TEXT, rollout_path TEXT);
            CREATE TABLE history.thread_turns (thread_id TEXT, rollout_ordinal INTEGER,
              status TEXT, completed_at INTEGER, PRIMARY KEY (thread_id, rollout_ordinal));
            """)
    }

    override func tearDownWithError() throws {
        sqlite3_close(db)
        try fm.removeItem(at: home)
    }

    private func sql(_ query: String) {
        XCTAssertEqual(sqlite3_exec(db, query, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private func rollout(_ id: String) -> String { "\(root.path)/sessions/rollout-example-\(id).jsonl" }

    @discardableResult
    private func add(id: String = UUID().uuidString.lowercased(), age: Int = 0, ended: Int? = nil) throws -> String {
        let path = rollout(id)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: path))
        let timestamp = Int(now.timeIntervalSince1970)
        let status = ended == nil ? "inProgress" : "completed"
        let end = ended.map { String(timestamp - $0) } ?? "NULL"
        sql("""
            INSERT INTO threads (id, updated_at, name, cwd, rollout_path)
            VALUES ('\(id)', \(timestamp - age), '  Fix imports ', '/example', '\(path)');
            INSERT INTO history.thread_turns VALUES ('\(id)', 1, '\(status)', \(end));
            """)
        return id
    }

    func testActiveAndRecentUseLatestTurnAndDoNotRevealOldHistory() throws {
        let active = try add(age: 7200)
        let recent = try add(ended: 300)
        sql("UPDATE threads SET name = NULL WHERE id = '\(recent)'")
        try add(age: 86401)
        try add(ended: 1801)
        let old = try add()
        sql("INSERT INTO history.thread_turns VALUES ('\(old)', 2, 'completed', \(Int(now.timeIntervalSince1970)-4000))")
        let source = CodexDesktopThreads(home: home.path)
        let found = source.read(now: now)
        XCTAssertEqual(found, [
            CodexDesktopThread(id: active, title: "Fix imports", cwd: "/example",
                               working: true, rolloutPath: rollout(active)),
            CodexDesktopThread(id: recent, title: "Codex Desktop", cwd: "/example",
                               working: false, rolloutPath: rollout(recent))
        ])
        XCTAssertEqual(found.first?.paneId, "rc:codex:\(active)")
        XCTAssertEqual(source.read(now: now.addingTimeInterval(1800)).map(\.id), [active])
    }

    func testOnlyUnarchivedDesktopUserThreads() throws {
        for mutation in ["archived=1", "source='cli'", "originator='Other'",
                         "thread_source='automation'", "attached_thread_parent_id='parent'"] {
            let id = try add()
            sql("UPDATE threads SET \(mutation) WHERE id = '\(id)'")
        }
        try add(id: "invalid-id")
        let valid = try add()
        XCTAssertEqual(CodexDesktopThreads(home: home.path).read(now: now).map(\.id), [valid])
    }

    func testRequiresMatchingNonemptyRolloutBeneathSessions() throws {
        let missing = try add()
        try fm.removeItem(atPath: rollout(missing))
        let empty = try add()
        try Data().write(to: URL(fileURLWithPath: rollout(empty)))
        let outside = try add()
        let otherPath = "\(root.path)/rollout-example-\(outside).jsonl"
        try fm.moveItem(atPath: rollout(outside), toPath: otherPath)
        sql("UPDATE threads SET rollout_path = '\(otherPath)' WHERE id = '\(outside)'")
        let traversal = try add()
        sql("UPDATE threads SET rollout_path = '\(root.path)/sessions/../sessions/rollout-example-\(traversal).jsonl' WHERE id = '\(traversal)'")
        let symlink = try add()
        try fm.removeItem(atPath: rollout(symlink))
        try fm.createSymbolicLink(atPath: rollout(symlink), withDestinationPath: otherPath)
        let wrong = try add()
        sql("UPDATE threads SET rollout_path = '\(rollout(traversal))' WHERE id = '\(wrong)'")
        XCTAssertTrue(CodexDesktopThreads(home: home.path).read(now: now).isEmpty)
    }

    func testBoundsTheNumberOfCardsAndPrefersActive() throws {
        for age in 0..<15 { try add(age: age, ended: age) }
        let active = try add(age: 100)
        let found = CodexDesktopThreads(home: home.path).read(now: now)
        XCTAssertEqual(found.count, 12)
        XCTAssertEqual(found.first?.id, active)
    }

    func testMissingHistoryFailsClosedAndDoesNotCreateAFile() throws {
        try add()
        sql("DETACH DATABASE history")
        let path = root.appendingPathComponent("thread_history_1.sqlite")
        try fm.removeItem(at: path)
        XCTAssertTrue(CodexDesktopThreads(home: home.path).read(now: now).isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: path.path))
    }
}

extension CodexDesktopThreadsTests {
    func testDesktopCardReadsLocalTranscriptAndOpensOnlyKnownThreads() throws {
        let id = try add()
        sql("UPDATE threads SET updated_at = \(Int(Date().timeIntervalSince1970))")
        let prompt = """
        <send_user_message_question_reply>
        [{"questionItemId":"private","question":"Which environment?","answer":"Please use the test environment"}]
        </send_user_message_question_reply>
        """
        let reply = "Checked the build. " + String(repeating: "Detail. ", count: 300) + "Deploy to staging?"
        let turns = [("user", prompt), ("assistant", reply), ("developer", "Internal instruction")]
        let records = try turns.map { role, text in
            let record: [String: Any] = ["type": "response_item",
                "payload": ["type": "message", "role": role, "content": [["text": text]]] as [String: Any]]
            return String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        }
        let path = rollout(id)
        try (records.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        let reader = CodexDesktopThreads(home: home.path)
        let t = try XCTUnwrap(reader.current().first)
        XCTAssertFalse(reader.open(pane: t.paneId + "x") { _ in XCTFail("Unknown thread"); return true })
        XCTAssertFalse(reader.open(pane: t.paneId) { _ in false })
        XCTAssertFalse(reader.isOpen(pane: t.paneId))
        XCTAssertTrue(reader.open(pane: t.paneId) { $0 == "codex://threads/\(id)" })
        let ws = HerdrWorkspace(workspaceId: "w2", label: "rc", number: 2, agentStatus: nil,
                                focused: nil, paneCount: nil, tabCount: nil, worktree: nil)
        let empty = HerdrSnapshot(version: "t", agents: [], workspaces: [ws], tabs: [],
                                  focusedPaneId: nil, focusedWorkspaceId: nil)
        XCTAssertTrue(empty.addingCodexDesktopThreads(workspaceLabel: nil, threads: [t],
                                                       opened: reader.isOpen).agents.isEmpty)
        let snap = empty.addingCodexDesktopThreads(workspaceLabel: "rc", threads: [t, t], opened: reader.isOpen)
        let payload = Deck.payload(from: snap, herdrDetail: nil, source: nil, summariser: nil,
                                   desktopRollouts: [t.paneId: path])
        XCTAssertEqual(payload.agents.count, 1)
        let card = try XCTUnwrap(payload.agents.first)
        XCTAssertEqual(card.kind, "codex")
        XCTAssertEqual(card.status, "working")
        XCTAssertTrue(card.focused)
        XCTAssertFalse(card.starting)
        let digest = try XCTUnwrap(Transcript.digest(agent: "codex", path: path))
        XCTAssertEqual(digest.lastPrompt, "Please use the test environment")
        XCTAssertEqual(digest.lastReply.count, 1400)
        XCTAssertTrue(digest.lastReply.hasPrefix("Checked the build."))
        XCTAssertTrue(digest.lastReply.hasSuffix("Deploy to staging?"))

        let pane = HerdrAgent(agent: "codex", agentSession: HerdrAgentSession(kind: "id", value: id.uppercased()),
                              agentStatus: "working", cwd: "/example", focused: false, paneId: "p1", tabId: "t1",
                              workspaceId: "w1", terminalTitleStripped: nil, stateChangeSeq: nil, revision: nil)
        let terminal = HerdrSnapshot(version: "t", agents: [pane], workspaces: [ws], tabs: [],
                                     focusedPaneId: nil, focusedWorkspaceId: nil)
        XCTAssertEqual(terminal.addingCodexDesktopThreads(workspaceLabel: "rc", threads: [t],
                                                           opened: reader.isOpen).agents.map(\.paneId), ["p1"])
    }
}
