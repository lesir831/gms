@testable import GMSDaemonCore
import XCTest

final class CurtainAuthenticationTests: XCTestCase {
    private func activate(_ state: PrivacyCurtain.SharedState) {
        state.activate(excludedDisplayID: nil, virtualDisplayRect: nil, initialCapsLockOn: false) { _ in }
    }

    private func startPasswordAttempt(_ state: PrivacyCurtain.SharedState) throws -> UUID {
        _ = state.appendPasswordUnits(Array("fixture".utf16), maxLength: 10)
        if case let .candidate(_, attemptID) = state.beginPasswordVerification() { return attemptID }
        return try XCTUnwrap(nil as UUID?, "Expected a fixture authentication attempt")
    }

    func testOldPasswordCompletionCannotAuthorizeOrInvalidateNewAttempt() throws {
        let state = PrivacyCurtain.SharedState()
        activate(state)
        let staleID = try startPasswordAttempt(state)
        state.resetAndZeroize()
        activate(state)
        let currentID = try startPasswordAttempt(state)
        XCTAssertNil(state.finishPasswordVerificationSuccess(attemptID: staleID))
        XCTAssertFalse(state.finishPasswordVerificationSystemError(attemptID: staleID))
        XCTAssertNil(state.finishPasswordVerificationFailure(attemptID: staleID, maxAttempts: 1))
        XCTAssertNotNil(state.finishPasswordVerificationSuccess(attemptID: currentID))
    }

    func testPrivacyCurtainCopySanitizationAndPersistence() throws {
        let suiteName = "net.lesir.gms.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PrivacyCurtainCopyStore(defaults: defaults)
        XCTAssertEqual(store.load(), .default)
        XCTAssertTrue(store.load().isDefault)

        let raw = PrivacyCurtainCopy(
            primaryTitle: "  自定义标题\n换一行\u{0007}  ",
            primarySubtitle: "",
            secondaryMessage: String(repeating: "A", count: 200)
        )
        XCTAssertEqual(raw.effectivePrimaryTitle, "自定义标题 换一行")
        XCTAssertEqual(raw.effectivePrimarySubtitle, PrivacyCurtainCopy.defaultPrimarySubtitle)
        XCTAssertEqual(raw.effectiveSecondaryMessage.count, PrivacyCurtainCopy.maxSecondaryMessageLength)

        let saved = store.save(raw)
        XCTAssertEqual(store.load(), saved)
        XCTAssertFalse(saved.isDefault)

        let reset = store.reset()
        XCTAssertEqual(reset, .default)
        XCTAssertEqual(store.load(), .default)

        // Verify fixed takeover disclosures, unlock-panel-wake accuracy, discreet preset neutrality,
        // and WCAG AA (>= 4.5:1) contrast on pure black (#000000).
        XCTAssertTrue(PrivacyCurtainCopy.defaultPrimarySubtitle.contains("唤出解锁面板"))
        XCTAssertTrue(PrivacyCurtainCopy.defaultPrimarySubtitle.contains("Mac 登录密码"))
        XCTAssertFalse(PrivacyCurtainCopy.defaultPrimarySubtitle.contains("系统验证"))
        XCTAssertFalse(PrivacyCurtainCopy.fixedTakeoverNotice.isEmpty)
        XCTAssertFalse(PrivacyCurtainCopy.fixedSecondaryTakeoverNotice.isEmpty)
        XCTAssertFalse(PrivacyCurtainCopy.fixedTakeoverNotice.contains("AI"))
        XCTAssertFalse(PrivacyCurtainCopy.fixedSecondaryTakeoverNotice.contains("AI"))
        if let minimal = PrivacyCurtainCopy.presets.first(where: { $0.id == "minimal" }) {
            XCTAssertFalse(minimal.copy.primaryTitle.contains("AI"))
            XCTAssertFalse(minimal.copy.primarySubtitle.contains("AI"))
            XCTAssertFalse(minimal.copy.secondaryMessage.contains("AI"))
            XCTAssertTrue(minimal.copy.primarySubtitle.contains("唤出解锁面板"))
        } else {
            XCTFail("Expected minimal preset")
        }
        func contrastOnBlack(_ rgb: (red: Double, green: Double, blue: Double)) -> Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let lum = 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
            return (lum + 0.05) / 0.05
        }
        XCTAssertGreaterThanOrEqual(contrastOnBlack(PrivacyCurtainPalette.primaryRGB), 7.0)
        XCTAssertGreaterThanOrEqual(contrastOnBlack(PrivacyCurtainPalette.subtitleRGB), 4.5)
        XCTAssertGreaterThanOrEqual(contrastOnBlack(PrivacyCurtainPalette.secondaryRGB), 4.5)
    }
}
