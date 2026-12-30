import XCTest
@testable import AgentDeckBridge

final class CardSchedulerTests: XCTestCase {
    private func drain(_ scheduler: inout CardScheduler<String>) -> [String] {
        var started: [String] = []
        while let (_, job) = scheduler.next() { started.append(job) }
        return started
    }

    func testOneTwoAndFourSlotsCountOnlyDistinctWork() {
        var scheduler = CardScheduler<String>(adaptive: true)
        for (id, expected) in [("a", ["a"]), ("b", ["b"]), ("c", []),
                               ("d", ["c", "d"]), ("e", [])] {
            scheduler.offer(id, for: id)
            XCTAssertEqual(drain(&scheduler), expected)
            scheduler.offer(id, for: id)
            XCTAssertNil(scheduler.next())
        }
        scheduler.finish("d")
        XCTAssertEqual(drain(&scheduler), ["e"])
        for id in ["a", "b", "c", "e"] {
            scheduler.finish(id)
            XCTAssertNil(scheduler.next())
        }
    }

    func testThirdCardWaitsAndUsesNewestInputWithoutSkippingTheQueue() {
        var scheduler = CardScheduler<String>(adaptive: true)
        for id in ["a", "b", "c"] { scheduler.offer(id, for: id) }
        XCTAssertEqual(drain(&scheduler), ["a", "b"])
        for i in 1...100 {
            scheduler.offer("update-\(i)", for: "c")
            scheduler.offer("duplicate", for: "a")
            XCTAssertNil(scheduler.next())
        }
        scheduler.finish("b")
        XCTAssertEqual(drain(&scheduler), ["update-100"])
        XCTAssertTrue(scheduler.isCurrent("a"))
        XCTAssertTrue(scheduler.isCurrent("c"))
    }

    func testClosedCardsDoNotPublishOrFreeAnOccupiedSlotEarly() {
        var scheduler = CardScheduler<String>(adaptive: true)
        for id in ["a", "b", "c"] { scheduler.offer(id, for: id) }
        XCTAssertEqual(drain(&scheduler), ["a", "b"])
        scheduler.retain(["a"])
        XCTAssertNil(scheduler.pending("c"))
        XCTAssertFalse(scheduler.isCurrent("b"))
        XCTAssertTrue(scheduler.isRunning("b"))
        scheduler.offer("new", for: "d")
        XCTAssertNil(scheduler.next())
        scheduler.finish("b")
        XCTAssertEqual(drain(&scheduler), ["new"])
        scheduler.offer("reborn", for: "b")
        scheduler.finish("a")
        XCTAssertEqual(drain(&scheduler), ["reborn"])
        XCTAssertTrue(scheduler.isCurrent("b"))
    }

    func testCancelledWorkDoesNotInflateDemand() {
        var scheduler = CardScheduler<String>(adaptive: true)
        for id in ["a", "b", "c"] { scheduler.offer(id, for: id) }
        XCTAssertEqual(drain(&scheduler), ["a", "b"])
        scheduler.cancelPending("c")
        scheduler.offer("d", for: "d")
        XCTAssertNil(scheduler.next())
        scheduler.finish("a")
        XCTAssertEqual(drain(&scheduler), ["d"])
    }

    func testSerialFallbackAndFairnessUnderRepeatedChanges() {
        var scheduler = CardScheduler<String>(adaptive: false)
        for id in ["a", "b", "c", "d"] { scheduler.offer(id, for: id) }
        for id in ["a", "b", "c", "d"] {
            XCTAssertEqual(drain(&scheduler), [id])
            scheduler.finish(id)
            scheduler.offer("again", for: id)
        }
    }

    func testMonitorStaysBusyUntilLastRequestFinishes() {
        let monitor = LocalModelMonitor(model: "muse-glimmer-1.5")
        for _ in 1...4 { monitor.beginCall() }
        for i in 1...4 {
            monitor.finishCall(ms: i, ok: i != 1)
            XCTAssertEqual(monitor.read().status == "busy", i != 4)
        }
        XCTAssertEqual(monitor.read().calls.map(\.ok), [false, true, true, true])
    }
}
