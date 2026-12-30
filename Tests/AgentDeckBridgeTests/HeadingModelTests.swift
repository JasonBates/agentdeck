import XCTest
@testable import AgentDeckBridge

final class HeadingModelTests: XCTestCase {
    private let glimmer = "muse-glimmer-1.5:30b-nvfp4"

    func testGlimmerReservesReasoningForEachHeading() throws {
        let s = Summariser(model: glimmer, numCtx: 32768)
        for limit in [24, 32, 40, 150] {
            let req = try XCTUnwrap(s.chatRequest(prompt: "Example", maxTokens: limit))
            let data = try XCTUnwrap(req.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let options = try XCTUnwrap(body["options"] as? [String: Any])
            XCTAssertEqual(body["model"] as? String, glimmer)
            XCTAssertEqual(body["think"] as? String, "low")
            XCTAssertEqual(body["keep_alive"] as? String, "30m")
            XCTAssertEqual(options["num_ctx"] as? Int, 32768)
            XCTAssertEqual(options["num_predict"] as? Int, 512 + limit)
        }
    }

    func testTitleOverrideUsesItsOwnModelSettings() throws {
        for (main, title, isGlimmer) in [(glimmer, "gemma4:12b", false),
                                         ("gemma4:12b", "library/" + glimmer, true),
                                         (glimmer, "muse-glimmer-1.50:latest", false)] {
            let s = Summariser(model: main, titleModel: title)
            let req = try XCTUnwrap(s.chatRequest(prompt: "Example", maxTokens: 40, model: s.titleModel))
            let data = try XCTUnwrap(req.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let options = try XCTUnwrap(body["options"] as? [String: Any])
            XCTAssertEqual(body["model"] as? String, title)
            XCTAssertEqual(options["num_predict"] as? Int, isGlimmer ? 552 : 40)
            if isGlimmer { XCTAssertEqual(body["think"] as? String, "low") }
            else { XCTAssertEqual(body["think"] as? Bool, false) }
        }
    }

    func testTimeoutAllowsParallelGlimmerCallsToFinish() throws {
        for (model, title, expected) in [(glimmer, glimmer, 90.0),
                                          (glimmer, "gemma4:12b", 45.0),
                                          ("gemma4:12b", "gemma4:12b", 25.0)] {
            let summariser = Summariser(model: model, titleModel: title)
            let request = try XCTUnwrap(summariser.chatRequest(prompt: "Example", maxTokens: 32))
            XCTAssertEqual(request.timeoutInterval, expected)
        }
    }

    func testLeadingStepCueOnly() {
        XCTAssertEqual(Summariser.tidy("  Step:\nCheck focus on reconnect."), "Check focus on reconnect")
        XCTAssertEqual(Summariser.tidy("Next step: test the import"), "Next step: test the import")
        XCTAssertNil(Summariser.tidy("STEP: "))
        XCTAssertNil(Summariser.tidy("STEP: Verbose heading", maxChars: 5))
        let outcome = "DONE: Added the check NEXT: Test step: apply changes ASK: -"
        XCTAssertEqual(Summariser.tidy(outcome, multiline: true), outcome)
    }
}
