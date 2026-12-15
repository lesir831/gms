@testable import GMSDaemonCore
import SharedProtocol
import XCTest

final class DesktopObservationTests: XCTestCase {
    func testSessionAndPermissionGateCaptureBeforeAnyProbe() {
        let shouldSkipPermissionCheck: () -> Bool = {
            XCTFail("Session blocker should return before checking Screen Recording")
            return true
        }
        XCTAssertEqual(DefaultSessionStateProvider.captureBlocker(onConsole: nil, locked: nil, hasPermission: shouldSkipPermissionCheck), .unknown)
        XCTAssertEqual(DefaultSessionStateProvider.captureBlocker(onConsole: false, locked: nil, hasPermission: shouldSkipPermissionCheck), .offConsole)
        XCTAssertEqual(DefaultSessionStateProvider.captureBlocker(onConsole: true, locked: true, hasPermission: shouldSkipPermissionCheck), .screenLocked)
        XCTAssertEqual(DefaultSessionStateProvider.captureBlocker(onConsole: true, locked: nil, hasPermission: shouldSkipPermissionCheck), .unknown)
        XCTAssertEqual(DefaultSessionStateProvider.captureBlocker(onConsole: true, locked: false) { false }, .permissionRequired)
        XCTAssertNil(DefaultSessionStateProvider.captureBlocker(onConsole: true, locked: false) { true })
    }

    func testConcurrentAndRepeatedPollsAreBoundedDuringAStalledProbe() async {
        let capture = StalledCapture()
        let probe = WindowCaptureProbe(timeout: .milliseconds(100)) { await capture.sample() }
        async let firstResult = probe.result()
        async let secondResult = probe.result()
        let (first, second) = await (firstResult, secondResult)
        let third = await probe.result()
        XCTAssertEqual([first, second, third], [.unknown, .unknown, .unknown])
        let attempts = await capture.numberOfCalls
        XCTAssertEqual(attempts, 1)
        await capture.finish()
    }
}

private actor StalledCapture {
    private(set) var numberOfCalls = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var finished = false

    func sample() async -> WindowCaptureState {
        numberOfCalls += 1
        if !finished { await withCheckedContinuation { waiter = $0 } }
        return .available
    }

    func finish() {
        finished = true
        waiter?.resume()
        waiter = nil
    }
}
