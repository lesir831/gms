import Foundation
@testable import GMSConsole
import XCTest

final class PresentationTests: XCTestCase {
    func testWideAndNarrowPlainReportsRetainAllValues() {
        let id = "lease_550e8400-e29b-41d4-a716-446655440000"
        let agent = "Codex/review-今天👩🏽‍💻"
        var page = Page("Mac 桌面状态", badge: Label("● 已解锁", .good))
        page.fields([Field("Mac 休眠", "已唤醒"), Field("本机会话", "位于控制台")], paired: true)
        page.section("活动任务　1 项", Label("虚拟屏 #4  ·  1920 × 1080 点"))
        page.item("核对浏览器窗口", detail: Label("16:23:00 到期  ·  剩余 1 分 6 秒"), index: 1)
        page.fields([Field("智能体", agent), Field("租约 ID", id)], indent: 4)
        for width in [28, 32, 36, 40, 42, 48, 50, 54, 64, 80, 114] {
            let text = Layout(width: width, colors: false).render(page)
            XCTAssertFalse(text.contains("\u{1b}"))
            let compact = text.filter { !$0.isWhitespace }
            XCTAssertTrue(compact.contains(id))
            XCTAssertTrue(compact.contains(agent))
            for row in text.components(separatedBy: "\n") {
                XCTAssertLessThanOrEqual(Columns.count(row), width, "Overflow at width \(width) in \(row)")
            }
            XCTAssertEqual(text.split(separator: "\n").contains { $0.contains("Mac 休眠") && $0.contains("本机会话") },
                           width >= 58)
        }
    }

    func testColoredPagesSanitizeDataBeforeStyling() throws {
        var page = Page("环境诊断")
        page.item("注入\u{1B}[2J\n下一行", detail: Label("异常", .failure), index: 1)
        page.text("/tmp/\u{009B}2J\u{202e}x")
        let human = Layout(width: 58, colors: true).render(page)
        XCTAssertTrue(human.contains("\u{1B}[1;31m异常\u{1B}[0m"))
        XCTAssertFalse(human.contains("\u{1B}[2J"))
        XCTAssertFalse(human.contains("\u{009B}"))
        XCTAssertFalse(human.contains("\u{202e}"))
        XCTAssertEqual(human.components(separatedBy: "\n").count, 4)
    }

    func testGraphemesAndLongIdentifiers() {
        XCTAssertEqual(Columns.count("中文A👩🏽‍💻e\u{301}"), 8)
        XCTAssertEqual(Columns.count("🇨🇳"), 2)
        XCTAssertEqual(Columns.clean("👩🏽‍💻"), "👩🏽‍💻")
        let value = String(repeating: "abc-123456-", count: 70)
        let pieces = Columns.wrap(value, 31)
        XCTAssertEqual(pieces.joined(), value)
        XCTAssertTrue(pieces.allSatisfy { Columns.count($0) <= 31 })
        XCTAssertTrue((pieces.last?.count ?? 0) >= 8)
    }

    func testColorNeverChangesColumnCount() {
        var page = Page("命令帮助", badge: Label("v0.2", .muted))
        page.fields([Field("--agent <身份>", "读取 $MAC_GUI_AGENT 或识别会话", keyTone: .command)])
        for width in [32, 42, 70, 100] {
            let color = Layout(width: width, colors: true).render(page)
            let plain = Layout(width: width, colors: false).render(page)
            let stripped = color.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            XCTAssertEqual(stripped.components(separatedBy: "\n").map(Columns.count),
                           plain.components(separatedBy: "\n").map(Columns.count))
        }
    }
}
