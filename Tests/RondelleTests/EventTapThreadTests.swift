import XCTest
@testable import Rondelle

/// Keys wait for the answer, so there must always be one soon.
final class EventTapThreadTests: XCTestCase {
    /// Asks from another thread while the main one is busy for this long, and gives the answer and how long it took.
    private func ask(mainBusy: TimeInterval, body: @escaping () -> Bool) -> (answer: Bool, took: TimeInterval) {
        let done = expectation(description: "answered")
        var result = (answer: false, took: 0.0)
        DispatchQueue.global(qos: .userInteractive).async {
            usleep(20_000)
            let start = ProcessInfo.processInfo.systemUptime
            let answer = EventTapThread.ask(start: 0.1, finish: 0.2, late: false, slow: true, body)
            result = (answer, ProcessInfo.processInfo.systemUptime - start)
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: mainBusy)
        wait(for: [done], timeout: 5)
        return result
    }

    func testTheAnswerComesFromTheMainThread() {
        XCTAssertTrue(ask(mainBusy: 0) { Thread.isMainThread }.answer)
    }

    func testABusyMainThreadIsNotWaitedFor() {
        var ran = false
        let result = ask(mainBusy: 0.8) { ran = true; return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(result.answer)
        XCTAssertLessThan(result.took, 0.4)
        XCTAssertFalse(ran, "the key has gone to the app, so it mustn't act here as well")
    }

    func testOnceUnderWayItCounts() {
        let result = ask(mainBusy: 0) { Thread.sleep(forTimeInterval: 0.8); return false }
        XCTAssertTrue(result.answer)
        XCTAssertLessThan(result.took, 0.7)
    }
}
