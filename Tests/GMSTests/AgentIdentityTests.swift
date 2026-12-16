// Tests/GMSTests/AgentIdentityTests.swift
import Foundation
import XCTest
@testable import SharedProtocol
@testable import GMSDaemonCore

final class AgentIdentityTests: XCTestCase {
    func testCanonicalDisplayNameNormalizesKnownAliasesAndStripsSessionSuffixes() {
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "claude-code"), "Claude Code")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "Claude Code"), "Claude Code")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "claude/session-1"), "Claude Code")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "codex"), "Codex")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "codex/review"), "Codex")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "Codex/01937f-abc"), "Codex")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "codex_cli_rs"), "Codex")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "agy"), "agy")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "antigravity"), "agy")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "antigravity-cli/conv-42"), "agy")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "gemini"), "Gemini CLI")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "gemini-cli"), "Gemini CLI")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "cursor-agent"), "Cursor")
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "opencode"), "opencode")

        // Unknown custom names are preserved cleanly.
        XCTAssertEqual(AgentIdentity.canonicalDisplayName(for: "MyCustomAgent"), "MyCustomAgent")

        // Empty, placeholder, and legacy PID strings return nil.
        XCTAssertNil(AgentIdentity.canonicalDisplayName(for: nil))
        XCTAssertNil(AgentIdentity.canonicalDisplayName(for: "   "))
        XCTAssertNil(AgentIdentity.canonicalDisplayName(for: "-"))
        XCTAssertNil(AgentIdentity.canonicalDisplayName(for: "lesir（PID 12345）"))
    }

    func testDetectFromEnvironmentRecognizesMajorAgents() {
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["ANTIGRAVITY_AGENT": "1"]), "agy")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["ANTIGRAVITY_CONVERSATION_ID": "abc"]), "agy")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["CLAUDECODE": "1"]), "Claude Code")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["CLAUDE_CODE_SESSION_ID": "s1"]), "Claude Code")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["CODEX_THREAD_ID": "t1"]), "Codex")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["CODEX_SANDBOX": "seatbelt"]), "Codex")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["GEMINI_CLI": "1"]), "Gemini CLI")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["GEMINI_SESSION_ID": "g1"]), "Gemini CLI")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["CURSOR_AGENT": "1"]), "Cursor")
        XCTAssertEqual(AgentIdentity.detectFromEnvironment(["OPENCODE_SESSION_ID": "oc1"]), "opencode")
        XCTAssertNil(AgentIdentity.detectFromEnvironment(["PATH": "/usr/bin"]))
    }

    func testDetectFromAncestorsMatchesNearestAgentProcess() {
        XCTAssertEqual(
            AgentIdentity.detectFromAncestors(["/bin/zsh", "/usr/local/bin/agy"]),
            "agy"
        )
        XCTAssertEqual(
            AgentIdentity.detectFromAncestors([
                "/opt/homebrew/bin/node",
                "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js",
                "/Applications/Cursor.app/Contents/MacOS/Cursor"
            ]),
            "Codex"
        )
        XCTAssertEqual(
            AgentIdentity.detectFromAncestors(["/Users/demo/.local/bin/claude"]),
            "Claude Code"
        )
        XCTAssertNil(AgentIdentity.detectFromAncestors(["/bin/zsh", "/usr/bin/login"]))
    }

    func testResolveAgentPriorityAndNestedAgentDisambiguation() {
        // Explicit --agent wins and normalizes.
        XCTAssertEqual(
            AgentIdentity.resolveAgent(
                explicit: "claude-code",
                environment: ["ANTIGRAVITY_AGENT": "1"],
                parentPID: 1,
                ancestorDescriptions: { _ in [] }
            ),
            "Claude Code"
        )

        // Nested CLI (e.g., Codex running inside Antigravity / Cursor terminal) breaks tie by nearest ancestor.
        XCTAssertEqual(
            AgentIdentity.resolveAgent(
                explicit: nil,
                environment: ["ANTIGRAVITY_AGENT": "1", "CODEX_THREAD_ID": "t-1"],
                parentPID: 99,
                ancestorDescriptions: { _ in ["/bin/zsh", "/opt/homebrew/bin/codex", "/usr/local/bin/agy"] }
            ),
            "Codex"
        )

        // Clean terminal fallback without PID noise.
        XCTAssertEqual(
            AgentIdentity.resolveAgent(
                explicit: nil,
                environment: ["SSH_CONNECTION": "10.0.0.1 1234 10.0.0.2 22"],
                parentPID: 1,
                ancestorDescriptions: { _ in ["/bin/zsh"] }
            ),
            "SSH 终端"
        )
        XCTAssertEqual(
            AgentIdentity.resolveAgent(
                explicit: nil,
                environment: [:],
                parentPID: 1,
                ancestorDescriptions: { _ in ["/bin/zsh"] }
            ),
            "本地终端"
        )
    }

    func testNormalizeTaskDescriptionEnforcesConciseSingleLineText() {
        XCTAssertEqual(AgentIdentity.normalizeTaskDescription("  核对 Safari 登录状态  "), "核对 Safari 登录状态")
        XCTAssertNil(AgentIdentity.normalizeTaskDescription(nil))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription(""))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription("   \t  "))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription("-"))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription("第一行\n第二行"))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription(String(repeating: "a", count: 121)))
        XCTAssertNil(AgentIdentity.normalizeTaskDescription(String(repeating: "汉", count: 86))) // 258 UTF-8 bytes > 256
    }

    func testLeaseStateMachineNormalizesAgentAndRejectsMissingTaskForAgentCall() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: false)
        let state = LeaseStateMachine(
            sessionState: session,
            unlockController: MockUnlockController(sessionState: session),
            virtualDisplayHost: MockVirtualDisplayHost(),
            privacyCurtain: MockPrivacyCurtain(),
            caffeinateManager: MockCaffeinateManager(),
            processWatcher: MockProcessWatcher(),
            systemLocker: MockSystemLocker(sessionState: session)
        )

        // Calling acquire with agentId but without taskName must be rejected.
        let rejected = await state.handle(.acquire(ttlSeconds: 60, watchPid: nil, taskName: nil, agentId: "codex"))
        XCTAssertEqual(rejected.errorCode, .invalidRequest)

        // Valid acquire normalizes `codex/thread-9` -> `Codex` and trims taskName.
        let granted = await state.handle(.acquire(
            ttlSeconds: 60, watchPid: nil, taskName: "  检查 Safari 导出页面 ", agentId: "codex/thread-9"
        ))
        guard case let .acquire(payload) = granted else {
            return XCTFail("Expected acquire response, got \(granted)")
        }
        XCTAssertEqual(payload.taskName, "检查 Safari 导出页面")
        XCTAssertEqual(payload.agentId, "Codex")
    }
}
