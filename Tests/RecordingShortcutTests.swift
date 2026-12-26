import AppIntents
import XCTest
@testable import DayPage

@MainActor
final class RecordingShortcutTests: XCTestCase {
    func testShortcutRequiresAnUnlockedForegroundApp() {
        XCTAssertEqual(StartRecordingIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        if #available(iOS 26.0, *) {
            XCTAssertEqual(StartRecordingIntent.supportedModes, .foreground(.immediate))
        } else {
            XCTAssertTrue(StartRecordingIntent.openAppWhenRun)
        }
        XCTAssertEqual(DayPageShortcuts.appShortcuts.count, 1)
    }

    func testRepeatedRequestsProduceOnlyOneRecording() {
        let requests = RecordingRequests()
        XCTAssertFalse(requests.consume())
        for _ in 0..<100 { requests.enqueue() }
        XCTAssertTrue(requests.pending)
        XCTAssertTrue(requests.consume())
        XCTAssertFalse(requests.pending)
        XCTAssertFalse(requests.consume())
    }

    func testDiscardDoesNotBlockTheNextAttempt() {
        let requests = RecordingRequests()
        requests.enqueue()
        requests.discard()
        XCTAssertFalse(requests.pending)
        XCTAssertFalse(requests.consume())
        requests.enqueue()
        XCTAssertTrue(requests.consume())
    }

    func testExpiredRequestIsRejectedEvenBeforeTheTimerRuns() {
        let requests = RecordingRequests(lifetime: .zero)
        requests.enqueue()
        XCTAssertFalse(requests.consume())
        XCTAssertFalse(requests.pending)
    }

    func testPendingClearsAutomatically() async throws {
        let requests = RecordingRequests(lifetime: .milliseconds(20))
        requests.enqueue()
        let timeout = ContinuousClock.now.advanced(by: .seconds(2))
        while requests.pending, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(requests.pending)
        XCTAssertFalse(requests.consume())
    }
}
