import CoreGraphics
@testable import GMSDaemonCore
import XCTest

final class VirtualDisplayLayoutTests: XCTestCase {
    func testVirtualScreenUsesFreeOuterEdgeOfMultipleMonitors() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let right = CGRect(x: 1920, y: -300, width: 1440, height: 900)
        let left = CGRect(x: -1280, y: 100, width: 1280, height: 720)
        let displays = [main, right, left]
        let width: CGFloat = 1920
        for onLeft in [false, true] {
            let origin = VirtualDisplayHost.adjacentOrigin(to: displays, width: width, onLeft: onLeft)
            let virtual = CGRect(origin: origin, size: CGSize(width: width, height: 1080))
            XCTAssertEqual(origin, onLeft ? CGPoint(x: -3200, y: 100) : CGPoint(x: 3360, y: -300))
            XCTAssertTrue(displays.allSatisfy { $0.intersection(virtual).isEmpty })
        }
    }
}
