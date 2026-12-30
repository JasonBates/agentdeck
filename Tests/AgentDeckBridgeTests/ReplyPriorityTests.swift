import XCTest
@testable import AgentDeckBridge

/// Each request stays in flight until the test answers it or the scheduler cancels it.
private final class HeldRequest: URLProtocol, @unchecked Sendable {
    private static let condition = NSCondition()
    nonisolated(unsafe) private static var pending: [HeldRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.condition.lock(); defer { Self.condition.unlock() }
        Self.pending.append(self)
        Self.condition.signal()
    }
    override func stopLoading() {}

    static func next() throws -> HeldRequest {
        condition.lock(); defer { condition.unlock() }
        let limit = Date().addingTimeInterval(3)
        while pending.isEmpty && condition.wait(until: limit) {}
        return try XCTUnwrap(pending.isEmpty ? nil : pending.removeFirst())
    }

    func answer(_ text: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["message": ["content": text]])
        let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ReplyPriorityTests: XCTestCase {
    func testNewRepliesInterruptStaleFieldsAndResumeOnlyNeededWork() throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeldRequest.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let monitor = LocalModelMonitor(model: "muse-glimmer-1.5")
        let log = NSLock()
        var calls: [String] = []
        let s = Summariser(model: "muse-glimmer-1.5", modelMonitor: monitor, session: session) { row in
            log.withLock { calls.append(row.kind + (row.reason == "superseded" ? "-" : "+")) }
        }
        var d = TranscriptDigest(opening: "Repair daily widget", requests: "Check the date filter",
            recent: "", lastPrompt: "Check the date filter", lastPromptKey: 1,
            lastReply: "An earlier response", lastReplyKey: 0, replyAfterPrompt: false, stamp: Date())
        let pane = "fixture"
        func poll() { s.considerNames(pane: pane, digest: d) }
        func reply(_ key: Int) {
            d.replyAfterPrompt = true
            d.lastReply = "Updated result \(key)"
            d.lastReplyKey = key
            poll()
        }
        poll()
        _ = try HeldRequest.next() // title, never summarise the prior turn
        reply(1)
        _ = try HeldRequest.next() // first status
        reply(2)
        let second = try HeldRequest.next()
        for _ in 0..<20 { poll() }
        try second.answer("DONE: Fixed date filter\nNEXT: -\nASK: -")
        let title = try HeldRequest.next()
        XCTAssertTrue(s.state(for: pane)?.contains("Fixed date filter") == true)
        try title.answer("Repair daily widget")
        _ = try HeldRequest.next() // subtitle
        reply(3)
        try HeldRequest.next().answer("DONE: Verified repair\nNEXT: -\nASK: Which device?")
        let subtitle = try HeldRequest.next()
        XCTAssertTrue(s.state(for: pane)?.contains("Which device?") == true)
        XCTAssertEqual(s.name(for: pane), "Repair daily widget")
        try subtitle.answer("Check the midnight date filter")
        let deadline = Date().addingTimeInterval(2)
        while s.subtitle(for: pane) == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertEqual(s.subtitle(for: pane), "Check the midnight date filter")
        XCTAssertEqual(log.withLock { calls },
                       ["title-", "outcome-", "outcome+", "title+", "subtitle-", "outcome+", "subtitle+"])
        XCTAssertEqual(monitor.read().calls.map(\.ok), [true, true, true, true])
    }

    func testRepliesJumpAheadOfWaitingTitlesInArrivalOrder() {
        var scheduler = CardScheduler<String>(adaptive: false)
        scheduler.offer("title", for: "a")
        scheduler.offer("reply", for: "b")
        scheduler.offer("reply", for: "c")
        for pane in ["b", "c", "a"] {
            XCTAssertEqual(scheduler.next(prioritizing: { $0 == "reply" })?.0, pane)
            scheduler.finish(pane)
        }
    }

    func testMatureSessionTitleInterval() {
        let s = Summariser(model: "muse-glimmer-1.5")
        XCTAssertEqual([1, 3, 4, 11, 12, 40].map { s.titleInterval(promptsSeen: $0) }, [1, 1, 5, 5, 16, 16])
    }

    func testPendingPromptKeepsPreviousReplyOnlyAsContext() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let rows = [
            #"{"message":{"role":"user","content":"Review the data import."}}"#,
            #"{"message":{"role":"assistant","content":"Checked the import."}}"#,
            #"{"message":{"role":"user","content":"Check the date filter too."}}"#,
            #"{"message":{"role":"assistant","content":"Verified the date filter."}}"#,
            #"{"isMeta":true,"message":{"role":"user","content":"Injected metadata"}}"#
        ]
        for count in [3, 5] {
            try (rows.prefix(count).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            let d = try XCTUnwrap(Transcript.digest(agent: "claude", path: url.path))
            XCTAssertEqual(d.replyAfterPrompt, count == 5)
            XCTAssertEqual(d.lastReply, count == 3 ? "Checked the import." : "Verified the date filter.")
        }
    }
}
