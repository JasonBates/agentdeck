import Foundation

// MARK: - How full is each agent's context window
//
// Every agent writes a transcript to disk, each in its own shape. None of this
// touches an API or a credential — it's all local files.
//
//   claude  ~/.claude/projects/<cwd-as-dashes>/<session-uuid>.jsonl
//           last assistant `message.usage`; context = input + cache_read + cache_creation
//   pi      path handed to us directly by Herdr (agent_session.kind == "path")
//           last `type:"message"` with `message.usage`; context = input + cacheRead
//   codex   ~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl
//           last event_msg/token_count; context = info.last_token_usage.total_tokens
//           and — uniquely — the real limit in info.model_context_window
//   agy     ~/.gemini/antigravity-cli/brain/<conversation-uuid>/.system_generated/logs/transcript.jsonl
//           (Antigravity CLI) last PLANNER_RESPONSE; context = input_tokens + cache_read_tokens
//
// Transcripts get large (a live codex rollout here is 66MB), so every reader seeks to
// the tail and caches against file size + mtime.

struct ContextUse: Encodable {
    var used: Int
    var limit: Int
    var percent: Int
    var model: String?
}

enum ContextReader {
    private static let lock = NSLock()
    private static var cache: [String: (stamp: Date, size: Int, value: ContextUse?)] = [:]
    private static var claudePaths: [String: String] = [:]
    private static var codexPaths: [String: String] = [:]
    /// Where each moved Claude transcript continues, keyed by the old file's path and
    /// valid while its size and mtime hold. Pruned to the live destinations.
    private static var continuations: [String: (stamp: Date, size: Int, next: String?)] = [:]
    /// Lookups that found nothing, with when they were tried. A pane whose transcript
    /// does not exist yet — every new session, for its first few seconds, and any pane
    /// Herdr reports a session for that never writes one — used to walk the whole
    /// sessions tree on every tick. A miss is now remembered for `missTTL`.
    private static var misses: [String: Date] = [:]
    static let missTTL: TimeInterval = 10

    /// Where an agent's transcript lives. Shared with the titler, which reads the same
    /// files for their content rather than their token counts.
    static func path(agent kind: String, session: HerdrAgentSession?, cwd: String,
                     home: String = NSHomeDirectory()) -> String? {
        guard let value = session?.value, !value.isEmpty else { return nil }
        let fm = FileManager.default
        switch kind {
        case "claude":
            // Spaces are slugified too: "…/000 Daily Notes" becomes
            // "…-000-Daily-Notes". Try the common spelling first because it avoids a
            // directory scan on ordinary paths.
            let slug = cwd
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: " ", with: "-")
            let root = "\(home)/.claude/projects"
            let p = "\(root)/\(slug)/\(value).jsonl"
            if fm.fileExists(atPath: p) { return followContinuation(p) }

            // Claude replaces characters such as emoji with hyphens when naming its
            // project directories. Reproducing that private slugging rule is brittle:
            // a cwd containing "⭐️ Subjectiv" is stored under "----Subjectiv", so the
            // common spelling above cannot find it. The session UUID is authoritative;
            // fall back to checking each project directory for that exact filename.
            return claudePath(for: value, under: root).map(followContinuation)
        case "pi":
            // Herdr hands us the exact path, so there is nothing to resolve.
            guard session?.kind == "path", fm.fileExists(atPath: value) else { return nil }
            return value
        case "codex":
            return codexPath(for: value, under: "\(home)/.codex/sessions")
        case "agy":
            return agyPath(for: value, home: home)
        default:
            return nil
        }
    }

    /// Antigravity keeps one directory per conversation, named by the conversation id,
    /// with the readable transcript at a fixed place inside it. The CLI and the desktop
    /// app use the same layout under different roots.
    static let agyRoots = [".gemini/antigravity-cli", ".gemini/antigravity"]
    static let agyTranscript = ".system_generated/logs/transcript.jsonl"
    private static let agyConversationId = try! NSRegularExpression(
        pattern: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

    /// Herdr's Antigravity hook reports the conversation id and, when Antigravity gives
    /// one, a transcript path. Which of the two reaches the snapshot is Herdr's choice,
    /// so both are accepted: a JSONL path that exists is used as it stands, and anything
    /// else is searched for a conversation id, which locates the transcript on its own.
    /// The last id in the value is the one taken, since a path may hold others before it.
    static func agyPath(for value: String, home: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        if value.hasSuffix(".jsonl"), fm.fileExists(atPath: value) { return value }
        // Foundation cannot search a regular expression backwards, so every id is
        // matched and the last one kept.
        let ns = value as NSString
        guard let last = agyConversationId
            .matches(in: value, range: NSRange(location: 0, length: ns.length)).last
        else { return nil }
        let id = ns.substring(with: last.range).lowercased()
        for root in agyRoots {
            let p = "\(home)/\(root)/brain/\(id)/\(agyTranscript)"
            if fm.fileExists(atPath: p) { return p }
        }
        return nil
    }

    static func read(agent kind: String, session: HerdrAgentSession?, cwd: String) -> ContextUse? {
        guard let p = path(agent: kind, session: session, cwd: cwd) else { return nil }
        return read(agent: kind, path: p)
    }

    /// The deck resolves the path once per agent per tick and hands it to both readers;
    /// resolving it here as well doubled every directory scan.
    static func read(agent kind: String, path p: String) -> ContextUse? {
        switch kind {
        case "claude": return cached(p, parse: parseClaude)
        case "pi":     return cached(p, parse: parsePi)
        case "codex":  return cached(p, parse: parseCodex)
        case "agy":    return cached(p, parse: parseAgy)
        default:       return nil
        }
    }

    /// Claude project directories are one level beneath `projects`. Check the exact UUID
    /// in each rather than guessing how Claude slugged arbitrary Unicode in the cwd.
    /// Claude Code can carry a live conversation on in a new session file. It ends the
    /// old transcript with `{"type":"continued-in","continuedInSessionId":…}`, but Herdr
    /// keeps reporting the original session id, so the card went on reading a file
    /// nothing writes to any more: a `/rename` made after the move never reached the
    /// title, and the context gauge and outcome froze where the old file stopped.
    ///
    /// The link is the old file's last entry, so only its final few KB are read, and
    /// once per change to that file. A chain of moves is followed a few hops at most.
    static func followContinuation(_ path: String) -> String {
        var current = path
        for _ in 0..<4 {
            guard let next = continuation(of: current), next != current else { break }
            current = next
        }
        return current
    }

    private static func continuation(of path: String) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }
        lock.lock()
        if let hit = continuations[path], hit.size == size, hit.stamp == mtime {
            lock.unlock()
            return hit.next
        }
        lock.unlock()

        var next: String?
        if let fh = FileHandle(forReadingAtPath: path) {
            defer { try? fh.close() }
            let window = 4_096
            if size > window { try? fh.seek(toOffset: UInt64(size - window)) }
            let text = String(decoding: (try? fh.readToEnd()) ?? Data(), as: UTF8.self)
            for line in text.split(separator: "\n").reversed().prefix(5)
            where line.contains("\"continued-in\"") {
                guard let d = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      obj["type"] as? String == "continued-in",
                      let id = obj["continuedInSessionId"] as? String, !id.isEmpty
                else { continue }
                let candidate = URL(fileURLWithPath: path).deletingLastPathComponent()
                    .appendingPathComponent("\(id).jsonl").path
                if fm.fileExists(atPath: candidate) { next = candidate }
                break
            }
        }
        lock.lock(); continuations[path] = (mtime, size, next); lock.unlock()
        return next
    }

    private static func claudePath(for uuid: String, under root: String) -> String? {
        let key = "\(root)\0\(uuid)"
        lock.lock()
        if let hit = claudePaths[key] {
            lock.unlock()
            return FileManager.default.fileExists(atPath: hit) ? hit : nil
        }
        if missedRecently(key) { lock.unlock(); return nil }
        lock.unlock()

        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(atPath: root) else { return nil }
        for project in projects {
            let candidate = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent(project, isDirectory: true)
                .appendingPathComponent("\(uuid).jsonl")
                .path
            if fm.fileExists(atPath: candidate) {
                lock.lock(); claudePaths[key] = candidate; lock.unlock()
                return candidate
            }
        }
        lock.lock(); misses[key] = Date(); lock.unlock()
        return nil
    }

    /// Caller holds `lock`.
    private static func missedRecently(_ key: String) -> Bool {
        guard let at = misses[key] else { return false }
        if Date().timeIntervalSince(at) < missTTL { return true }
        misses[key] = nil
        return false
    }

    /// Rollout filenames embed the session uuid but also a date directory we don't know.
    /// The scan is bounded and the result is memoised anyway.
    private static func codexPath(for uuid: String, under root: String) -> String? {
        let key = "\(root)\0\(uuid)"
        lock.lock()
        if let hit = codexPaths[key] {
            lock.unlock()
            return FileManager.default.fileExists(atPath: hit) ? hit : nil
        }
        if missedRecently(key) { lock.unlock(); return nil }
        lock.unlock()

        let fm = FileManager.default
        guard let e = fm.enumerator(atPath: root) else { return nil }
        var found: String?
        for case let rel as String in e where rel.hasSuffix("\(uuid).jsonl") {
            found = "\(root)/\(rel)"
            break
        }
        lock.lock()
        if let found { codexPaths[key] = found } else { misses[key] = Date() }
        lock.unlock()
        return found
    }

    /// Drop per-file state for transcripts no live pane reads any more. The path memo
    /// is keyed by session rather than path, so it is pruned to the live paths' values.
    static func retain(paths: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        cache = cache.filter { paths.contains($0.key) }
        claudePaths = claudePaths.filter { paths.contains($0.value) }
        codexPaths = codexPaths.filter { paths.contains($0.value) }
        continuations = continuations.filter { $0.value.next.map(paths.contains) ?? false }
        misses = misses.filter { Date().timeIntervalSince($0.value) < missTTL }
    }

    private static func cached(_ path: String,
                               parse: (String, Int, Date) -> ContextUse?) -> ContextUse? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }

        lock.lock()
        if let hit = cache[path], hit.size == size, hit.stamp == mtime {
            lock.unlock()
            return hit.value
        }
        lock.unlock()

        let value = parse(path, size, mtime)

        lock.lock(); cache[path] = (mtime, size, value); lock.unlock()
        return value
    }

    /// Newest-first JSON objects from the tail, parsed lazily and shared with the
    /// transcript digest so a write costs one read rather than two.
    private static func tailObjects(_ path: String, _ size: Int, _ mtime: Date) -> AnySequence<[String: Any]> {
        JSONL.tailObjects(path, size: size, mtime: mtime)
    }

    // MARK: Per-agent parsers

    private static func parseClaude(_ path: String, _ size: Int, _ mtime: Date) -> ContextUse? {
        for obj in tailObjects(path, size, mtime) {
            guard let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { continue }
            let used = (usage["input_tokens"] as? Int ?? 0)
                + (usage["cache_read_input_tokens"] as? Int ?? 0)
                + (usage["cache_creation_input_tokens"] as? Int ?? 0)
            guard used > 0 else { continue }
            let model = message["model"] as? String
            return make(used: used, limit: inferLimit(model: model, used: used), model: model)
        }
        return nil
    }

    private static func parsePi(_ path: String, _ size: Int, _ mtime: Date) -> ContextUse? {
        for obj in tailObjects(path, size, mtime) {
            guard obj["type"] as? String == "message",
                  let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { continue }
            // `totalTokens` includes output, which isn't resident context — sum the
            // input side only.
            let used = (usage["input"] as? Int ?? 0) + (usage["cacheRead"] as? Int ?? 0)
            guard used > 0 else { continue }
            let model = message["model"] as? String
            return make(used: used, limit: inferLimit(model: model, used: used), model: model)
        }
        return nil
    }

    private static func parseCodex(_ path: String, _ size: Int, _ mtime: Date) -> ContextUse? {
        for obj in tailObjects(path, size, mtime) {
            guard obj["type"] as? String == "event_msg",
                  let p = obj["payload"] as? [String: Any],
                  p["type"] as? String == "token_count",
                  let info = p["info"] as? [String: Any] else { continue }
            // last_token_usage is the live turn's resident context; total_token_usage
            // is a lifetime counter and would read far over 100%.
            guard let last = info["last_token_usage"] as? [String: Any],
                  let used = last["total_tokens"] as? Int, used > 0 else { continue }
            // The only agent that states its own window. Trust it.
            let limit = info["model_context_window"] as? Int ?? inferLimit(model: nil, used: used)
            return make(used: used, limit: limit, model: nil)
        }
        return nil
    }

    /// Antigravity records token counts on each model step. Tool output and injected
    /// system rows carry none, so the newest PLANNER_RESPONSE is the live reading. The
    /// transcript does not state the window, so the limit comes from the model's family.
    private static func parseAgy(_ path: String, _ size: Int, _ mtime: Date) -> ContextUse? {
        for obj in tailObjects(path, size, mtime) {
            guard obj["type"] as? String == "PLANNER_RESPONSE" else { continue }
            let used = (obj["input_tokens"] as? Int ?? 0) + (obj["cache_read_tokens"] as? Int ?? 0)
            guard used > 0 else { continue }
            let model = obj["model"] as? String
            return make(used: used, limit: inferLimit(model: model, used: used), model: model)
        }
        return nil
    }

    private static func make(used: Int, limit: Int, model: String?) -> ContextUse {
        ContextUse(used: used, limit: limit,
                   percent: min(100, Int((Double(used) / Double(limit) * 100).rounded())),
                   model: model)
    }

    /// Only used where the transcript doesn't state a window. Transcripts record
    /// "claude-opus-5" whether or not the session is the 1M variant, so the id alone
    /// can't settle it — escalate through the tiers rather than ever exceeding 100%.
    private static func inferLimit(model: String?, used: Int) -> Int {
        let m = (model ?? "").lowercased()
        if m.contains("[1m]") { return 1_000_000 }

        // Real tiers per family — Claude has no 400k window, so escalating a 255k
        // Opus session to 400k invents a limit that doesn't exist.
        let tiers: [Int]
        if m.contains("gemini") { tiers = [1_000_000] }
        else if m.contains("gpt") { tiers = [400_000] }
        else { tiers = [200_000, 1_000_000] }

        for t in tiers where used <= t - 20_000 { return t }
        return tiers.last ?? 200_000
    }
}
