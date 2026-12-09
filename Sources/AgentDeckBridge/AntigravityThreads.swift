import Foundation
import SQLite3

// MARK: - Conversations behind Antigravity's remote-control server
//
// `agy remote-control start` installs a background server (a launchd job running
// `agy remote-control serve`) that the Antigravity web view at antigravity.google.com
// drives. It has no terminal, so Herdr never sees it, and one process holds every
// conversation, so there is no child process per thread to find either, which is how the
// Claude threads are found (RemoteThreads.swift).
//
// What it does keep is a summary table, `conversation_summaries.db`, with a row per
// conversation: its id, Antigravity's own title for it, the folder it works in, whether a
// turn is running, and when it last changed. With AGENTDECK_AGY_THREADS set, each
// conversation that has not been archived becomes a thread card on the deck (All and the agy pill), read from that table and from the same
// transcript an `agy` pane's card reads. Tapping one opens the conversation in the web
// view, since there is no pane to focus.
//
// The web address was read off two real links (November 2026) and is not documented:
//
//   https://antigravity.google.com/r/<installation>-v2?authuser=<email>&p=c/<conversation>?project=<project>
//
// with the `p` value percent-encoded. <installation> is `installation_uuid` in
// `antigravity_state.pbtxt`. The real links carry `/u/<n>/` instead, the account's slot
// in that browser; the slot differs from one browser to the next, so the account is
// named by email with `authuser`, which the site accepts (checked by hand). The email is
// a setting, and with none set a card cannot be opened: the web view must only ever be
// opened under the account the server is signed in with. A conversation whose parts do
// not fit the expected shapes likewise gets no link rather than a guessed one.

struct AgyThread: Equatable {
    let conversationId: String
    let title: String
    let cwd: String
    let projectId: String
    let working: Bool

    static let panePrefix = RemoteThread.panePrefix + "agy:"
    var paneId: String { Self.panePrefix + conversationId }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: "^\(pattern)$", options: .regularExpression) != nil
    }
    static let uuidPattern = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

    /// The conversation's address in the web view. Every part is held to a strict
    /// pattern: the laptop deck's tap hands this to a shell on the laptop.
    func webURL(installation: String, account: String) -> String? {
        guard Self.matches(conversationId, Self.uuidPattern),
              Self.matches(installation, Self.uuidPattern),
              Self.matches(projectId, "[A-Za-z0-9-]{1,64}"),
              Self.matches(account, "[A-Za-z0-9._+-]{1,64}@[A-Za-z0-9-]{1,63}(\\.[A-Za-z0-9-]{1,63}){1,4}")
        else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let target = "c/\(conversationId)?project=\(projectId)"
        guard let p = target.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "https://antigravity.google.com/r/\(installation)-v2?authuser=\(account)&p=\(p)"
    }

    /// AppleScript that shows this conversation in `browser` without opening a tab each
    /// time. `open` makes a new tab on every tap, and the web view is slow to start, so a
    /// few taps left a row of half-loaded copies. In order:
    ///
    ///   1. a tab already on this conversation is brought forward untouched;
    ///   2. otherwise an Antigravity tab (the window's active one for preference) is
    ///      switched to it in place: the address is changed with `pushState` and a
    ///      `popstate` event tells the page's router, as the Back button would. Nothing
    ///      reloads, so the page keeps its connection to the server. Pointing the tab at
    ///      the address instead reloads it and it spends seconds "connecting to instance";
    ///   3. if the browser refuses scripts in tabs ("Allow JavaScript from Apple Events"
    ///      is off), the tab is pointed at the address after all;
    ///   4. with no Antigravity tab open, a new one is made.
    ///
    /// The conversation's own interface sits in a frame from another origin, which no
    /// script can reach, so the router is the only way in. Chromium browsers share the
    /// tab vocabulary used here.
    ///
    /// The script crosses a shell on its way to the laptop, wrapped in single quotes, and
    /// the JavaScript sits inside an AppleScript string, so neither kind of quote nor a
    /// backslash may appear anywhere: the JavaScript uses backticks for its strings, and
    /// the script is refused unless every part fits a strict pattern.
    func reuseTabScript(browser: String, url: String) -> String? {
        guard Self.matches(browser, "[A-Za-z0-9 ._-]{1,40}"),
              Self.matches(conversationId, Self.uuidPattern),
              Self.matches(projectId, "[A-Za-z0-9-]{1,64}"),
              !url.contains("'"), !url.contains("\""), !url.contains("\\"), !url.contains("`")
        else { return nil }
        let js = "(function(){var u=new URL(location.href);"
            + "u.searchParams.set(`p`,`c/\(conversationId)?project=\(projectId)`);"
            + "history.pushState(history.state,``,u.pathname+u.search);"
            + "window.dispatchEvent(new PopStateEvent(`popstate`,{state:history.state}));return 1})()"
        return """
            tell application "\(browser)"
              set target to missing value
              set spare to missing value
              repeat with w in windows
                set i to 0
                set front_i to active tab index of w
                repeat with t in tabs of w
                  set i to i + 1
                  set u to URL of t
                  if u starts with "https://antigravity.google.com/" then
                    if u contains "\(conversationId)" then
                      set target to {w, i}
                      exit repeat
                    else if spare is missing value or i is front_i then
                      set spare to {w, i}
                    end if
                  end if
                end repeat
                if target is not missing value then exit repeat
              end repeat
              if target is missing value and spare is not missing value then
                set target to spare
                set t to tab (item 2 of target) of (item 1 of target)
                try
                  execute t javascript "\(js)"
                on error
                  set URL of t to "\(url)"
                end try
              end if
              if target is missing value then
                open location "\(url)"
              else
                set active tab index of (item 1 of target) to (item 2 of target)
                set index of (item 1 of target) to 1
              end if
              activate
            end tell
            """
    }

    /// `installation_uuid:  "…"` in Antigravity's state file.
    static func installation(stateFile text: String) -> String? {
        guard let r = text.range(of: "installation_uuid:\\s*\"\(uuidPattern)\"",
                                 options: .regularExpression),
              let id = text[r].range(of: uuidPattern, options: .regularExpression)
        else { return nil }
        return String(text[r][id])
    }

    /// Whether a conversation's annotation file marks it archived. Archiving in the web
    /// view is not recorded in the summary table at all; it lands in
    /// `annotations/<conversation>.pbtxt` as `archived:true`, beside the title and the
    /// last time it was viewed. Without this an archived chat kept its card for hours.
    static func isArchived(annotation text: String) -> Bool {
        text.range(of: "(^|\\s)archived:\\s*true(\\s|$)", options: .regularExpression) != nil
    }

    /// The first folder in the row's `workspace_uris`, a JSON array of file URLs.
    static func cwd(workspaceURIs json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String],
              let first = uris.first, let url = URL(string: first), url.isFileURL
        else { return nil }
        return url.path
    }

    /// Top-level conversations of the CLI, newest first. Subagent conversations and
    /// killed ones are left out. A conversation stays until it is archived (see
    /// `isArchived`): one left running overnight must still be there in the morning, and
    /// the deck already fades a card that finished hours ago and has been looked at.
    /// `recentHours`, when above zero, restores a cut-off for idle conversations.
    ///
    /// The table is in WAL mode and the server is writing to it, so it is opened
    /// read-only, queried and closed each time; an immutable open would read a stale
    /// main file and miss whatever is still in the log.
    ///
    /// nil means the table could not be read this time (the server holds it briefly
    /// while it writes), which is not the same as there being no conversations: the
    /// caller keeps what it had, or every card would blink out and a tap in that moment
    /// would land on a card the bridge no longer knew.
    ///
    /// When the server has closed the table cleanly it takes the log and its index away
    /// with it, and a read-only connection can neither find the index nor create one, so
    /// the query fails although the file is whole. With no log on disk there is nothing
    /// an immutable open could miss, so that is the one case it is used for. Without it
    /// a bridge started while the server sat idle showed no conversations at all.
    static func read(database path: String, recentHours: Double) -> [AgyThread]? {
        if let found = query(path, flags: SQLITE_OPEN_READONLY, recentHours: recentHours) {
            return found
        }
        guard FileManager.default.fileExists(atPath: path),
              !FileManager.default.fileExists(atPath: path + "-wal"),
              let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return query("file:\(escaped)?immutable=1", flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
                     recentHours: recentHours)
    }

    private static func query(_ name: String, flags: Int32, recentHours: Double) -> [AgyThread]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(name, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        let sql = """
            SELECT conversation_id, title, workspace_uris, project_id, status
            FROM conversation_summaries
            WHERE app_data_dir = 'antigravity-cli'
              AND killed = 0 AND nesting_depth = 0 AND parent_conversation_id = ''
              AND (?1 <= 0 OR status = 'CASCADE_RUN_STATUS_RUNNING'
                   OR julianday('now') - julianday(last_modified_time) < ?1 / 24.0)
            ORDER BY last_modified_time DESC
            LIMIT 24
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, recentHours)
        func text(_ column: Int32) -> String {
            sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
        }
        var found: [AgyThread] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(stmt) }
            let id = text(0).lowercased()
            guard matches(id, uuidPattern), let cwd = cwd(workspaceURIs: text(2)) else { continue }
            found.append(AgyThread(conversationId: id, title: text(1), cwd: cwd,
                                   projectId: text(3),
                                   working: text(4) == "CASCADE_RUN_STATUS_RUNNING"))
        }
        return step == SQLITE_DONE ? found : nil
    }
}

final class AgyThreads {
    private let lock = NSLock()
    private var threads: [AgyThread] = []
    private var scannedAt = Date.distantPast
    private var installation: String?
    private var open: String?
    private let interval: TimeInterval = 5
    private let root: String
    private let recentHours: Double
    private let account: String

    init(home: String = NSHomeDirectory(), recentHours: Double, account: String) {
        root = "\(home)/.gemini/antigravity-cli"
        self.recentHours = recentHours
        self.account = account
    }

    /// Recent conversations, re-read at most every few seconds.
    func current() -> [AgyThread] {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(scannedAt) >= interval else { return threads }
        scannedAt = Date()
        if let read = AgyThread.read(database: "\(root)/conversation_summaries.db",
                                     recentHours: recentHours) {
            threads = read.filter { t in
                guard let note = try? String(
                    contentsOfFile: "\(root)/annotations/\(t.conversationId).pbtxt",
                    encoding: .utf8) else { return true }
                return !AgyThread.isArchived(annotation: note)
            }
        }
        if installation == nil,
           let text = try? String(contentsOfFile: "\(root)/antigravity_state.pbtxt", encoding: .utf8) {
            installation = AgyThread.installation(stateFile: text)
        }
        if let open, !threads.contains(where: { $0.paneId == open }) { self.open = nil }
        return threads
    }

    /// The web address for a card, looked up from what was read off disk. The pane id a
    /// tap posts is only ever used to find the thread, never to build the address.
    func webURL(pane: String) -> (url: String, thread: AgyThread)? {
        lock.lock(); defer { lock.unlock() }
        guard let installation, let t = threads.first(where: { $0.paneId == pane }),
              let url = t.webURL(installation: installation, account: account) else { return nil }
        return (url, t)
    }

    /// As for the Claude threads: the one last opened from here is taken to be the one
    /// on screen until another is opened.
    func markOpened(pane: String) {
        lock.lock(); open = pane; lock.unlock()
    }

    func isOpen(pane: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return open == pane
    }
}

extension HerdrSnapshot {
    /// The snapshot with one `agy` agent added per conversation, placed in the workspace
    /// labelled `label` so the deck files them with the other remote threads. A
    /// conversation that a Herdr pane is already running has its own card and is left
    /// out, as is one with nothing in its transcript yet.
    func addingAgyThreads(workspaceLabel label: String?, threads: [AgyThread],
                          opened: (String) -> Bool,
                          home: String = NSHomeDirectory()) -> HerdrSnapshot {
        guard let label, let ws = workspaces.first(where: { $0.label == label }) else {
            return self
        }
        let inPanes = Set(agents.filter { $0.agent == "agy" }
            .compactMap { $0.agentSession?.value?.lowercased() })
        let threadAgents: [HerdrAgent] = threads.compactMap { t in
            guard !inPanes.contains(where: { $0.contains(t.conversationId) }),
                  let path = ContextReader.agyPath(for: t.conversationId, home: home),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = (attrs[.size] as? NSNumber)?.intValue, size > 0 else { return nil }
            return HerdrAgent(
                agent: "agy",
                agentSession: HerdrAgentSession(kind: "id", value: t.conversationId),
                agentStatus: t.working ? "working" : "idle",
                cwd: t.cwd,
                focused: opened(t.paneId),
                paneId: t.paneId,
                tabId: t.paneId,
                workspaceId: ws.workspaceId,
                terminalTitleStripped: t.title.isEmpty ? nil : t.title,
                stateChangeSeq: nil,
                revision: nil
            )
        }
        guard !threadAgents.isEmpty else { return self }
        return HerdrSnapshot(
            version: version,
            agents: agents + threadAgents,
            workspaces: workspaces,
            tabs: tabs,
            focusedPaneId: focusedPaneId,
            focusedWorkspaceId: focusedWorkspaceId
        )
    }
}
