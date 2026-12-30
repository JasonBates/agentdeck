import XCTest
@testable import AgentDeckBridge

final class HTTPServerTests: XCTestCase {
    private func head(_ lines: String...) -> String {
        (["POST /api/focus HTTP/1.1"] + lines).joined(separator: "\r\n")
    }

    func testAppThreadFocusFollowsPageAndPanesStayLocal() {
        for id in ["rc:cse_example", "rc:codex:example", "rc:agy:example"] {
            XCTAssertEqual(HTTPServer.focusTarget(pane: id, on: nil), .localThread)
            XCTAssertEqual(HTTPServer.focusTarget(pane: id, on: "studio"), .localThread)
            XCTAssertEqual(HTTPServer.focusTarget(pane: id, on: "laptop"), .laptopThread)
        }
        XCTAssertEqual(HTTPServer.focusTarget(pane: "w1:p2", on: "laptop"), .pane)
        XCTAssertEqual(HTTPServer.focusTarget(pane: "w1:p2", on: "studio"), .pane)
    }

    func testMissingContentLengthMeansEmptyBody() {
        XCTAssertEqual(HTTPServer.contentLength(head("Host: x")), 0)
    }

    func testContentLengthParses() {
        XCTAssertEqual(HTTPServer.contentLength(head("Content-Length: 42")), 42)
        XCTAssertEqual(HTTPServer.contentLength(head("content-length:  7 ")), 7)
        XCTAssertEqual(HTTPServer.contentLength(head("Content-Length: 0")), 0)
    }

    /// `Content-Length: -1` used to reach `prefix(-1)` and trap the process.
    func testNegativeOrMalformedContentLengthIsRefused() {
        XCTAssertNil(HTTPServer.contentLength(head("Content-Length: -1")))
        XCTAssertNil(HTTPServer.contentLength(head("Content-Length: -9999999")))
        XCTAssertNil(HTTPServer.contentLength(head("Content-Length: abc")))
        XCTAssertNil(HTTPServer.contentLength(head("Content-Length: 1e3")))
        XCTAssertNil(HTTPServer.contentLength(head("Content-Length: ")))
    }

    func testPlausibleIdsLookLikeHerdrIds() {
        XCTAssertTrue(HTTPServer.plausibleId("w1S:pR"))
        XCTAssertTrue(HTTPServer.plausibleId("w1S"))
        XCTAssertFalse(HTTPServer.plausibleId(""))
        XCTAssertFalse(HTTPServer.plausibleId("--workspace"))
        XCTAssertFalse(HTTPServer.plausibleId("w1 S"))
        XCTAssertFalse(HTTPServer.plausibleId("w1\nS"))
        XCTAssertFalse(HTTPServer.plausibleId(String(repeating: "p", count: 65)))
    }

    /// The kiosk's offline copy is served from beside index.html, like the page it keeps,
    /// and handles page loads only — the event stream must never pass through it.
    func testServiceWorkerIsServedAndLeavesTheStreamAlone() {
        let sw = String(decoding: Public.serviceWorker(), as: UTF8.self)
        XCTAssertTrue(sw.contains("addEventListener('fetch'"))
        XCTAssertTrue(sw.contains("e.request.mode !== 'navigate'"))
        XCTAssertFalse(HTTPServer.isProtected("/sw.js"))
        XCTAssertNil(Public.file("no-such-file.js"))
    }
}
