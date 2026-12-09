import SQLite3
import XCTest
@testable import AgentDeckBridge

final class AntigravityThreadsTests: XCTestCase {
    private let conversation = "0a1b2c3d-1111-4222-8333-444455556666"
    private let installation = "9f8e7d6c-aaaa-4bbb-8ccc-ddddeeeeffff"
    private let project = "1234abcd-5555-4666-8777-88889999aaaa"

    private func thread(_ id: String? = nil, project: String? = nil, working: Bool = false) -> AgyThread {
        AgyThread(conversationId: id ?? conversation, title: "Review the parser", cwd: "/Users/someone/repo",
                  projectId: project ?? self.project, working: working)
    }

    func testWebAddressMatchesTheShapeOfARealLink() {
        XCTAssertEqual(
            thread().webURL(installation: installation, account: "someone@example.com"),
            "https://antigravity.google.com/r/\(installation)-v2?authuser=someone@example.com"
                + "&p=c%2F\(conversation)%3Fproject%3D\(project)")
        XCTAssertEqual(thread().paneId, "rc:agy:\(conversation)")
    }

    func testWebAddressIsRefusedWhenAPartIsNotTheExpectedShape() {
        XCTAssertNil(thread("not-a-uuid'; rm -rf ~").webURL(installation: installation, account: "someone@example.com"))
        XCTAssertNil(thread(project: "x' && open evil").webURL(installation: installation, account: "someone@example.com"))
        XCTAssertNil(thread().webURL(installation: "$(whoami)", account: "someone@example.com"))
        XCTAssertNil(thread().webURL(installation: installation, account: "x@y.com' ; open z"))
        XCTAssertNil(thread().webURL(installation: installation, account: "2"))
        XCTAssertNil(thread().webURL(installation: installation, account: ""))
        XCTAssertNotNil(thread(project: "default-cli-project").webURL(installation: installation, account: "someone@example.com"))
    }

    func testInstallationIsReadFromTheStateFile() {
        let state = """
            agent_onboarding_completed:  AGENT_ONBOARDING_STATE_COMPLETED
            installation_uuid:  "\(installation)"
            migrations:  {
            }
            """
        XCTAssertEqual(AgyThread.installation(stateFile: state), installation)
        XCTAssertNil(AgyThread.installation(stateFile: "installation_uuid:  \"nope\""))
    }

    func testFolderComesFromTheFirstWorkspaceURI() {
        XCTAssertEqual(AgyThread.cwd(workspaceURIs: #"["file:///Users/someone/My%20Notes","file:///tmp"]"#),
                       "/Users/someone/My Notes")
        XCTAssertNil(AgyThread.cwd(workspaceURIs: "[]"))
        XCTAssertNil(AgyThread.cwd(workspaceURIs: #"["https://example.com/x"]"#))
    }

    private func makeDatabase(_ rows: [String], wal: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-\(UUID().uuidString).db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = (wal ? "PRAGMA journal_mode=WAL;" : "") + """
            CREATE TABLE conversation_summaries (conversation_id text, title text, workspace_uris text,
              project_id text, status text, last_modified_time datetime, app_data_dir text,
              killed integer, nesting_depth integer, parent_conversation_id text);
            """ + rows.map { "INSERT INTO conversation_summaries VALUES (\($0));" }.joined()
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return url
    }

    func testReadsRunningAndRecentTopLevelConversationsOnly() throws {
        let uris = #"'["file:///Users/someone/repo"]'"#
        func row(_ id: String, status: String = "CASCADE_RUN_STATUS_IDLE", age: String = "-1 hours",
                 app: String = "antigravity-cli", killed: Int = 0, depth: Int = 0,
                 parent: String = "") -> String {
            "'\(id)','Title \(id.prefix(2))',\(uris),'default-cli-project','\(status)',"
                + "strftime('%Y-%m-%d %H:%M:%f+00:00','now','\(age)'),'\(app)',\(killed),\(depth),'\(parent)'"
        }
        func id(_ n: Int) -> String { "aaaaaaaa-0000-4000-8000-00000000000\(n)" }
        let url = try makeDatabase([
            row(id(1)),                                              // recent
            row(id(2), status: "CASCADE_RUN_STATUS_RUNNING", age: "-30 hours"),  // old but running
            row(id(3), age: "-30 hours"),                            // old and idle
            row(id(4), app: "antigravity"),                          // the desktop app's
            row(id(5), killed: 1),
            row(id(6), depth: 1, parent: id(1)),                     // a subagent
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let found = AgyThread.read(database: url.path, recentHours: 6)
        XCTAssertEqual(found?.map(\.conversationId), [id(1), id(2)])
        XCTAssertEqual(found?.map(\.working), [false, true])
        XCTAssertEqual(found?.first?.cwd, "/Users/someone/repo")
        XCTAssertEqual(found?.first?.title, "Title aa")
        // With no cut-off the old idle one stays too: only archiving removes a card.
        XCTAssertEqual(Set(AgyThread.read(database: url.path, recentHours: 0)?.map(\.conversationId) ?? []),
                       [id(1), id(2), id(3)])
        // Unreadable is not the same as empty: the caller keeps what it had.
        XCTAssertNil(AgyThread.read(database: "/nonexistent/x.db", recentHours: 6))
    }

    /// The server writes the table in WAL mode and removes the log when it closes it. A
    /// plain read-only open of what is left fails, which once emptied the deck of every
    /// Antigravity card after a bridge restart.
    func testReadsATableWhoseLogTheServerHasClosed() throws {
        let id = "aaaaaaaa-0000-4000-8000-000000000001"
        let url = try makeDatabase([
            "'\(id)','Title','[\"file:///Users/someone/repo\"]','p','CASCADE_RUN_STATUS_IDLE',"
                + "strftime('%Y-%m-%d %H:%M:%f+00:00','now'),'antigravity-cli',0,0,''"
        ], wal: true)
        defer { try? FileManager.default.removeItem(at: url) }
        // The system SQLite leaves the log behind on close where the server's does not.
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        var plain: OpaquePointer?
        sqlite3_open_v2(url.path, &plain, SQLITE_OPEN_READONLY, nil)
        XCTAssertNotEqual(sqlite3_exec(plain, "SELECT count(*) FROM conversation_summaries", nil, nil, nil),
                          SQLITE_OK, "a plain read-only open is expected to fail here")
        sqlite3_close(plain)
        XCTAssertEqual(AgyThread.read(database: url.path, recentHours: 0)?.map(\.conversationId), [id])
    }

    func testThreadsBecomeAgentsUnlessAPaneAlreadyRunsThem() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        func id(_ n: Int) -> String { "bbbbbbbb-0000-4000-8000-00000000000\(n)" }
        func transcript(_ id: String, _ text: String) throws {
            let logs = home.appendingPathComponent(".gemini/antigravity-cli/brain/\(id)/.system_generated/logs")
            try fm.createDirectory(at: logs, withIntermediateDirectories: true)
            try text.write(to: logs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        }
        try transcript(id(1), "{}\n")
        try transcript(id(2), "{}\n")
        try transcript(id(3), "")          // nothing said yet

        let pane = HerdrAgent(agent: "agy", agentSession: HerdrAgentSession(kind: "id", value: id(2)),
                              agentStatus: "idle", cwd: "/Users/someone/repo", focused: false,
                              paneId: "w9:p1", tabId: "w9:t1", workspaceId: "w9",
                              terminalTitleStripped: nil, stateChangeSeq: nil, revision: nil)
        let rc = HerdrWorkspace(workspaceId: "w2", label: "rc", number: 2, agentStatus: nil,
                                focused: nil, paneCount: nil, tabCount: nil, worktree: nil)
        let snap = HerdrSnapshot(version: "t", agents: [pane], workspaces: [rc], tabs: [],
                                 focusedPaneId: nil, focusedWorkspaceId: nil)
        let threads = [1, 2, 3, 4].map { thread(id($0), working: $0 == 1) }

        let out = snap.addingAgyThreads(workspaceLabel: "rc", threads: threads,
                                        opened: { $0.hasSuffix(id(1)) }, home: home.path)
        XCTAssertEqual(out.agents.map(\.paneId), ["w9:p1", "rc:agy:\(id(1))"])
        let card = try XCTUnwrap(out.agents.last)
        XCTAssertEqual(card.agent, "agy")
        XCTAssertEqual(card.agentStatus, "working")
        XCTAssertEqual(card.workspaceId, "w2")
        XCTAssertEqual(card.terminalTitleStripped, "Review the parser")
        XCTAssertTrue(card.focused)

        // Without the workspace there is nowhere to file them.
        XCTAssertEqual(snap.addingAgyThreads(workspaceLabel: "elsewhere", threads: threads,
                                             opened: { _ in false }, home: home.path).agents.count, 1)
    }

    func testTabReuseScriptSwitchesInPlaceAndIsRefusedWhenAPartCouldEscapeItsQuotes() throws {
        let url = try XCTUnwrap(thread().webURL(installation: installation, account: "someone@example.com"))
        let script = try XCTUnwrap(thread().reuseTabScript(browser: "Google Chrome", url: url))
        XCTAssertTrue(script.contains("tell application \"Google Chrome\""))
        XCTAssertTrue(script.contains("u.searchParams.set(`p`,`c/\(conversation)?project=\(project)`)"))
        XCTAssertTrue(script.contains("set URL of t to \"\(url)\""))
        XCTAssertTrue(script.contains("open location \"\(url)\""))
        // It travels inside single quotes, and its JavaScript inside double quotes.
        XCTAssertFalse(script.contains("'"))
        let js = try XCTUnwrap(script.components(separatedBy: "execute t javascript \"").last?
            .components(separatedBy: "\"\n").first)
        XCTAssertFalse(js.contains("\""))
        XCTAssertFalse(js.contains("\\"))

        XCTAssertNil(thread().reuseTabScript(browser: "Chrome\" & do shell script \"x", url: url))
        XCTAssertNil(thread().reuseTabScript(browser: "Chrome", url: url + "'; rm -rf ~; '"))
        XCTAssertNil(thread().reuseTabScript(browser: "Chrome", url: url + "\""))
        XCTAssertNil(thread("x").reuseTabScript(browser: "Chrome", url: url))
        XCTAssertNil(thread(project: "p`+alert(1)+`").reuseTabScript(browser: "Chrome", url: url))
    }

    func testArchivedConversationsAreRecognisedFromTheirAnnotation() {
        XCTAssertTrue(AgyThread.isArchived(annotation:
            #"title:"General Greeting"  archived:true  archival_status_timestamp:{seconds:1795609260}"#))
        XCTAssertFalse(AgyThread.isArchived(annotation:
            #"title:"Chapter 7"  last_user_view_time:{seconds:1795610614  nanos:186000000}"#))
        XCTAssertFalse(AgyThread.isArchived(annotation: #"title:"unarchived:true is a title""#))
        XCTAssertFalse(AgyThread.isArchived(annotation: "archived:false"))
    }
}
