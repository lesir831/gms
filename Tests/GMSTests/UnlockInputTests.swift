import CoreGraphics
@testable import GMSDaemonCore
import XCTest

final class UnlockInputTests: XCTestCase {
    func testLoginInputSendsOnlyTextThenReturn() async throws {
        var observed: [String] = []
        try await UnlockEngine.sendPassword(Array("A🌙B".utf16), checkRecipient: {}, postText: {
            observed.append("text \(String(decoding: $0, as: UTF16.self))")
        }, postKey: {
            observed.append("key \($0)")
        })
        XCTAssertEqual(observed, ["text A", "text 🌙", "text B", "key 36"])
    }

    func testRecipientChangeAbortsWithoutSendingMoreInput() async throws {
        var posted: [UniChar] = []
        do {
            try await UnlockEngine.sendPassword([65, 66], checkRecipient: {
                if !posted.isEmpty { throw DaemonError.unlockFailed("recipient changed") }
            }, postText: { posted.append(contentsOf: $0) }, postKey: { _ in XCTFail("Unexpected submit") })
            XCTFail("Expected the input to abort")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code, .unlockFailed)
        }
        XCTAssertEqual(posted, [65])
    }
}
