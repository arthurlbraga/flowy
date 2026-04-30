import Foundation
import XCTest
@testable import FlowyCore

final class PomodoroClockTests: XCTestCase {
    func testClockStartsPausedInFocus() {
        let clock = PomodoroClock(configuration: .init(focusDuration: 10, shortBreakDuration: 3))

        XCTAssertEqual(clock.phase, .focus)
        XCTAssertEqual(clock.remaining, 10)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.displayText, "Focus 00:10")
        XCTAssertEqual(clock.progress, 0)
    }

    func testPausePreservesRemainingTime() {
        let clock = PomodoroClock(configuration: .init(focusDuration: 10, shortBreakDuration: 3))
        let start = Date(timeIntervalSinceReferenceDate: 0)

        clock.start(now: start)
        clock.pause(now: start.addingTimeInterval(4))

        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.remaining, 6)
        XCTAssertEqual(clock.progress, 0.4)
    }

    func testFocusCompletionStartsShortBreak() {
        let clock = PomodoroClock(configuration: .init(focusDuration: 10, shortBreakDuration: 3))
        let start = Date(timeIntervalSinceReferenceDate: 0)

        clock.start(now: start)
        let completion = clock.refresh(now: start.addingTimeInterval(11))

        XCTAssertEqual(completion, .focusCompleted)
        XCTAssertEqual(clock.phase, .shortBreak)
        XCTAssertEqual(clock.remaining, 3)
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(clock.progress, 0)
    }

    func testBreakCompletionReturnsToPausedFocus() {
        let clock = PomodoroClock(configuration: .init(focusDuration: 10, shortBreakDuration: 3))
        let start = Date(timeIntervalSinceReferenceDate: 0)

        clock.start(now: start)
        _ = clock.refresh(now: start.addingTimeInterval(10))
        let completion = clock.refresh(now: start.addingTimeInterval(13))

        XCTAssertEqual(completion, .breakCompleted)
        XCTAssertEqual(clock.phase, .focus)
        XCTAssertEqual(clock.remaining, 10)
        XCTAssertFalse(clock.isRunning)
    }

    func testSkipBreakReturnsToPausedFocus() {
        let clock = PomodoroClock(configuration: .init(focusDuration: 10, shortBreakDuration: 3))
        let start = Date(timeIntervalSinceReferenceDate: 0)

        clock.start(now: start)
        _ = clock.refresh(now: start.addingTimeInterval(10))
        clock.skipBreak(now: start.addingTimeInterval(11))

        XCTAssertEqual(clock.phase, .focus)
        XCTAssertEqual(clock.remaining, 10)
        XCTAssertFalse(clock.isRunning)
    }
}
