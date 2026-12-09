import XCTest
@testable import AgentDeckBridge

final class FolderPillsTests: XCTestCase {
    private let home = "/Users/someone"

    func testFolderAndEverythingBelowItCarryItsName() {
        let pills = FolderPills("/Users/someone/Notes", home: home)
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes", home: home), "Notes")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Daily/2026", home: home), "Notes")
        XCTAssertNil(pills.label(for: "/Users/someone", home: home))
        XCTAssertNil(pills.label(for: "/Users/someone/Code/app", home: home))
    }

    /// A prefix of the name is not the folder.
    func testMatchesWholeComponentsOnly() {
        let pills = FolderPills("/Users/someone/Notes", home: home)
        XCTAssertNil(pills.label(for: "/Users/someone/Notes2", home: home))
        XCTAssertNil(pills.label(for: "/Users/someone/Notes-old/x", home: home))
    }

    /// Compared without case, labelled as it was written.
    func testTildeTrailingSlashAndCase() {
        let pills = FolderPills("~/Notes/", home: home)
        XCTAssertEqual(pills.folders, [.init(path: "/users/someone/notes", label: "Notes")])
        XCTAssertEqual(pills.label(for: "/Users/someone/NOTES/Daily", home: home), "Notes")
        XCTAssertEqual(pills.label(for: "~/notes", home: home), "Notes")
    }

    func testSeveralFoldersStrayEntriesAndNesting() {
        let pills = FolderPills(" ~/Notes : :/Volumes/Writing:/:~/Notes/Book", home: home)
        XCTAssertEqual(pills.folders.map(\.label), ["Notes", "Writing", "Book"])
        XCTAssertEqual(pills.label(for: "/Volumes/Writing/essay", home: home), "Writing")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Book/ch7", home: home), "Book")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Daily", home: home), "Notes")
        XCTAssertNil(pills.label(for: "/Volumes/Other", home: home))
    }

    func testUnsetMatchesNothing() {
        XCTAssertTrue(FolderPills(nil, home: home).isEmpty)
        XCTAssertNil(FolderPills("", home: home).label(for: "/Users/someone/Notes", home: home))
        XCTAssertNil(FolderPills("~/Notes", home: home).label(for: "", home: home))
    }

    // MARK: What a session has opened

    private func lines(_ objects: [[String: Any]]) -> Data {
        var out = Data()
        for o in objects {
            out.append(try! JSONSerialization.data(withJSONObject: o))
            out.append(0x0A)
        }
        return out
    }

    private func agent(pane: String, cwd: String) -> DeckAgent {
        DeckAgent(paneId: pane, kind: "claude", status: "idle", focused: false, title: "",
                  titleSource: "herdr", starting: false, focus: nil, outcome: nil,
                  unread: false, repliedAgo: nil, projectId: "", project: "", cwd: cwd,
                  workspaceId: "", workspaceLabel: "", tabLabel: "", phase: nil,
                  background: nil, activity: nil, context: nil)
    }

    private func claudeTool(_ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "assistant",
         "message": ["content": [["type": "tool_use", "name": name, "input": input]]]]
    }

    func testAFileOpenedInTheFolderPlacesTheSession() {
        let pills = FolderPills("/Users/someone/Notes/Book", home: home)
        let claude = lines([claudeTool("Read", ["file_path": "/Users/someone/Notes/Book/ch7/draft.md"])])
        XCTAssertEqual(FolderActivity.newest(in: claude, pills: pills), "Book")
        // Antigravity keeps the path quoted inside the string.
        let agy = lines([["type": "PLANNER_RESPONSE",
                          "tool_calls": [["name": "read_file",
                                          "args": ["Path": "\"/Users/someone/Notes/Book/map.md\""]]]]])
        XCTAssertEqual(FolderActivity.newest(in: agy, pills: pills), "Book")
        // A search rooted at the folder itself.
        let search = lines([claudeTool("Grep", ["pattern": "x", "path": "/Users/someone/notes/book"])])
        XCTAssertEqual(FolderActivity.newest(in: search, pills: pills), "Book")
    }

    func testMentionsOutputAndSiblingsDoNotPlaceIt() {
        let pills = FolderPills("/Users/someone/Notes/Book", home: home)
        let other = lines([
            // Tool output listing a file in the folder.
            ["type": "user", "message": ["content": [[
                "type": "tool_result", "content": "/Users/someone/Notes/Book/ch7/draft.md"]]]],
            // Prose, and a shell command, that mention it.
            ["type": "user", "message": ["content": "look in /Users/someone/Notes/Book/ch7"]],
            claudeTool("Bash", ["command": "ls /Users/someone/Notes/Book/ch7"]),
            // A sibling whose name starts the same way.
            claudeTool("Read", ["file_path": "/Users/someone/Notes/Book2/draft.md"]),
            claudeTool("Read", ["file_path": "/Users/someone/Notes/Daily/today.md"]),
        ])
        XCTAssertNil(FolderActivity.newest(in: other, pills: pills))
    }

    func testTheNewestFolderOpenedDecides() {
        let pills = FolderPills("/Users/someone/Notes/Book:/Volumes/Writing", home: home)
        let moved = lines([
            claudeTool("Read", ["file_path": "/Users/someone/Notes/Book/a.md"]),
            claudeTool("Edit", ["file_path": "/Volumes/Writing/essay.md"]),
            claudeTool("Read", ["file_path": "/Users/someone/elsewhere.md"]),
        ])
        XCTAssertEqual(FolderActivity.newest(in: moved, pills: pills), "Writing")
    }

    /// Read whole once, then only what is new; a match found early is kept.
    func testTranscriptIsReadIncrementallyAndTheCardsOwnFolderComesFirst() throws {
        let pills = FolderPills("/Users/someone/Notes/Book:/Users/someone/Notes/Daily", home: home)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try lines([claudeTool("Read", ["file_path": "/Users/someone/Notes/Book/a.md"])]).write(to: file)
        XCTAssertEqual(FolderActivity.label(transcript: file.path, pills: pills), "Book")
        let fh = try FileHandle(forWritingTo: file)
        fh.seekToEndOfFile()
        fh.write(lines([["type": "user", "message": ["content": "carry on"]]]))
        fh.write(Data("{\"type\":\"assistant\",\"mess".utf8))   // a line still being written
        try fh.close()
        XCTAssertEqual(FolderActivity.label(transcript: file.path, pills: pills), "Book")
        XCTAssertNil(FolderActivity.label(transcript: file.path + ".missing", pills: pills))

        var cards = [agent(pane: "a", cwd: "/Users/someone/Notes"),
                     agent(pane: "b", cwd: "/Users/someone/Notes/Daily"),
                     agent(pane: "c", cwd: "/Users/someone/Notes")]
        pills.mark(&cards) { $0 == "c" ? nil : file.path }
        XCTAssertEqual(cards.map(\.folder), ["Book", "Daily", nil])
    }
}
