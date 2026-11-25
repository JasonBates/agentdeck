import XCTest
@testable import AgentDeckBridge

final class ContextUsageTests: XCTestCase {
    func testClaudeTranscriptFallsBackToSessionUUIDWhenCWDContainsEmoji() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }

        let uuid = "63033f4e-9143-41fe-b7d3-35b3e5b462e2"
        let storedProject = home
            .appendingPathComponent(".claude/projects", isDirectory: true)
            .appendingPathComponent(
                "-Users-jasonbates-Obsidian-VAULTS-Trinity-080-Projects----Subjectiv-Book",
                isDirectory: true
            )
        try fm.createDirectory(at: storedProject, withIntermediateDirectories: true)
        let transcript = storedProject.appendingPathComponent("\(uuid).jsonl")
        XCTAssertTrue(fm.createFile(atPath: transcript.path, contents: Data()))

        let resolved = ContextReader.path(
            agent: "claude",
            session: HerdrAgentSession(kind: "id", value: uuid),
            cwd: "/Users/jasonbates/Obsidian/VAULTS/Trinity/080 Projects/⭐️ Subjectiv/Book",
            home: home.path
        )

        XCTAssertEqual(resolved, transcript.path)
    }

    /// Herdr keeps the session id a pane started with; Claude may continue the
    /// conversation in a new file and leave only a `continued-in` link in the old one.
    func testClaudeTranscriptFollowsContinuedInLinks() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }

        let cwd = "/Users/someone/repo"
        let project = home.appendingPathComponent(".claude/projects/-Users-someone-repo",
                                                  isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        let (a, b, c) = ("aaaaaaaa-0000-0000-0000-000000000001",
                         "bbbbbbbb-0000-0000-0000-000000000002",
                         "cccccccc-0000-0000-0000-000000000003")
        func link(_ from: String, to: String) -> Data {
            Data("""
            {"type":"user","message":{"role":"user","content":"fix the deck"}}
            {"type":"continued-in","sessionId":"\(from)","continuedInSessionId":"\(to)"}

            """.utf8)
        }
        fm.createFile(atPath: project.appendingPathComponent("\(a).jsonl").path,
                      contents: link(a, to: b))
        fm.createFile(atPath: project.appendingPathComponent("\(b).jsonl").path,
                      contents: link(b, to: c))
        let live = project.appendingPathComponent("\(c).jsonl").path
        fm.createFile(atPath: live, contents: Data("{\"type\":\"user\"}\n".utf8))

        func resolve(_ id: String) -> String? {
            ContextReader.path(agent: "claude", session: HerdrAgentSession(kind: "id", value: id),
                               cwd: cwd, home: home.path)
        }
        XCTAssertEqual(resolve(a), live)
        XCTAssertEqual(resolve(c), live)
    }

    /// A link to a file that doesn't exist keeps the original, rather than losing the card.
    func testClaudeTranscriptIgnoresADanglingContinuation() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }

        let project = home.appendingPathComponent(".claude/projects/-Users-someone-repo",
                                                  isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        let id = "dddddddd-0000-0000-0000-000000000004"
        let path = project.appendingPathComponent("\(id).jsonl").path
        fm.createFile(atPath: path, contents: Data("""
        {"type":"continued-in","sessionId":"\(id)","continuedInSessionId":"missing"}

        """.utf8))

        XCTAssertEqual(ContextReader.path(agent: "claude",
                                          session: HerdrAgentSession(kind: "id", value: id),
                                          cwd: "/Users/someone/repo", home: home.path), path)
    }

    // MARK: - Antigravity

    private func agyHome(conversation id: String, root: String = ".gemini/antigravity-cli",
                         rows: String) throws -> (home: URL, transcript: String) {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = home.appendingPathComponent("\(root)/brain/\(id)/.system_generated/logs",
                                               isDirectory: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        let transcript = logs.appendingPathComponent("transcript.jsonl")
        try rows.write(to: transcript, atomically: true, encoding: .utf8)
        return (home, transcript.path)
    }

    func testAntigravityTranscriptIsFoundFromAnIdOrAPath() throws {
        let id = "0a1b2c3d-1111-4222-8333-444455556666"
        let (home, transcript) = try agyHome(conversation: id, rows: "{}\n")
        defer { try? FileManager.default.removeItem(at: home) }

        func resolve(_ kind: String, _ value: String) -> String? {
            ContextReader.path(agent: "agy", session: HerdrAgentSession(kind: kind, value: value),
                               cwd: "/Users/someone/repo", home: home.path)
        }
        XCTAssertEqual(resolve("id", id), transcript)
        XCTAssertEqual(resolve("path", transcript), transcript)
        // A path to something other than the JSONL still names the conversation.
        XCTAssertEqual(resolve("path", "\(home.path)/.gemini/antigravity-cli/conversations/\(id).db"),
                       transcript)
        XCTAssertNil(resolve("id", "ffffffff-1111-4222-8333-444455556666"))
        XCTAssertNil(resolve("id", "not-a-conversation"))
    }

    func testAntigravityTranscriptIsFoundUnderTheDesktopAppRoot() throws {
        let id = "0a1b2c3d-1111-4222-8333-777788889999"
        let (home, transcript) = try agyHome(conversation: id, root: ".gemini/antigravity",
                                             rows: "{}\n")
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertEqual(ContextReader.agyPath(for: id, home: home.path), transcript)
    }

    func testAntigravityContextComesFromTheNewestModelStep() throws {
        let rows = """
            {"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":24238,"cache_read_tokens":0,"output_tokens":621}
            {"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":24971,"cache_read_tokens":131655,"output_tokens":6121,"content":"done"}
            {"type":"GENERIC","source":"MODEL","content":"tool output"}

            """
        let (home, transcript) = try agyHome(conversation: "0a1b2c3d-1111-4222-8333-000011112222",
                                             rows: rows)
        defer { try? FileManager.default.removeItem(at: home) }

        let use = ContextReader.read(agent: "agy", path: transcript)
        XCTAssertEqual(use?.used, 156_626)
        XCTAssertEqual(use?.limit, 1_000_000)
        XCTAssertEqual(use?.percent, 16)
        XCTAssertEqual(use?.model, "gemini-4-neon-high")
    }
}
