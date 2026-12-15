import CTerminal
import Darwin
import Foundation

public struct Row {
    let name: String
    let hint: String
    let value: String
    let tone: Tone
    let group: String?

    public init(_ name: String, _ hint: String, _ value: String = "", _ tone: Tone = .muted, group: String? = nil) {
        self.name = name
        self.hint = hint
        self.value = value
        self.tone = tone
        self.group = group
    }
}

public enum ConsoleError: LocalizedError {
    case noTerminal, interrupted

    public var errorDescription: String? {
        switch self {
        case .noTerminal: "需要交互式终端。通过 SSH 连接时请分配终端（ssh -t）。"
        case .interrupted: "操作已取消。"
        }
    }
}

public final class Console {
    public static var isInteractive: Bool {
        isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
    }

    private let ansi: Bool
    private let colors: Bool

    public init() {
        let env = ProcessInfo.processInfo.environment
        ansi = env["TERM"] != "dumb"
        colors = ansi && env["NO_COLOR"] == nil
    }

    public func session<T>(_ body: () throws -> T) throws -> T {
        guard gms_terminal_enter(ansi) else { throw ConsoleError.noTerminal }
        defer { gms_terminal_leave() }
        return try body()
    }

    public var compact: Bool { width < 54 }
    private var width: Int { max(1, min(78, Int(gms_terminal_columns()) - 1)) }
    private var height: Int { max(1, Int(gms_terminal_rows()) - 1) }

    private var layout: Layout { Layout(width: width, colors: colors) }

    static func clean(_ text: String) -> String { Columns.clean(text) }
    static func cells(_ text: String) -> Int { Columns.count(text) }
    static func fit(_ text: String, _ limit: Int) -> String { Columns.fit(clean(text), limit) }

    private func display(_ lines: [String]) {
        let content = lines.prefix(height).joined(separator: ansi ? "\u{1B}[K\r\n" : "\r\n")
        let frame = ansi ? "\u{1B}[H" + content + "\u{1B}[J" : "\r\n" + content + "\r\n"
        FileHandle.standardOutput.write(Data(frame.utf8))
    }

    private func menuLine(_ item: Row, number: Int, selected: Bool, style: Layout) -> String {
        let marker = selected ? "›" : " "
        let index = " \(number) "
        let leading = style.room >= 28 ? 7 : 4
        let prefix: String
        if leading == 7 {
            prefix = style.ink(marker, .accent) + " " + style.ink(index, selected ? .focus : .muted) + "  "
        } else {
            prefix = style.ink(marker + index, selected ? .accent : .muted)
        }
        let available = max(0, style.room - leading)
        let value = Self.fit(item.value, available / 2)
        let name = Self.fit(item.name, available - Columns.count(value) - (value.isEmpty ? 0 : 1))
        let gap = max(0, available - Columns.count(name) - Columns.count(value))
        let text = style.ink(name, selected ? .accent : .strong)
        return style.margin + prefix + text + String(repeating: " ", count: gap) + style.ink(value, item.tone)
    }

    private func menu(_ title: String, _ summary: String, _ items: [Row], index: Int, back: String,
                      badge: Label?, confirmation: Bool) -> [String] {
        let style = layout
        let tall = height >= 17
        let header = style.header(title, badge)
        var lines = tall ? [""] + header : header
        if !summary.isEmpty {
            lines += style.wrapped(Label(summary, confirmation ? .normal : .muted))
        }
        let groups = items.compactMap(\.group).count
        let free = height - lines.count - items.count - 3
        let grouped = groups > 0 && free >= groups
        let breathe = tall && free >= 2 * groups + 1
        let spaced = !grouped && tall && free >= items.count + 2
        if !grouped { lines.append(style.divider) }
        let hint = height >= 8
        let slots = max(1, height - lines.count - (hint ? 3 : 1))
        let top = min(max(0, items.count - slots), max(0, index - slots / 2))
        for i in top..<min(items.count, top + slots) {
            let item = items[i]
            if let section = item.group, grouped {
                if breathe { lines.append("") }
                lines += style.section(Label(section, .accent))
            }
            if spaced { lines.append("") }
            lines.append(menuLine(item, number: i + 1, selected: i == index, style: style))
        }
        if breathe && lines.count + 3 < height { lines.append("") }
        if hint {
            lines.append(style.divider)
            let note = Self.fit(items[index].hint, style.room - 2)
            lines.append(style.margin + style.ink("╰ ", .muted) + style.ink(note, .normal))
        }
        var keys = [("↑↓", "选择"), ("↵", "确认"), ("Esc", back)]
        if style.room >= 58 && !confirmation { keys.insert(("1–\(items.count)", "跳转"), at: 1) }
        lines.append(style.shortcuts(keys, right: confirmation ? "" : "\(index + 1) / \(items.count)"))
        return lines
    }

    public func choose(_ title: String, _ summary: String, _ items: [Row],
                       selected: Int = 0, back: String = "返回", badge: Label? = nil,
                       confirmation: Bool = false) throws -> Int? {
        guard !items.isEmpty else { return nil }
        var index = min(max(0, selected), items.count - 1)
        var oldSize = ""
        var dirty = true
        while true {
            let size = "\(width)x\(height)"
            if size != oldSize || dirty {
                display(menu(title, summary, items, index: index, back: back, badge: badge, confirmation: confirmation))
                oldSize = size
                dirty = false
            }
            let key = gms_terminal_byte(250)
            switch key {
            case -2: continue
            case -1, 3, 4: throw ConsoleError.interrupted
            case 113, 81: return nil
            case 10, 13, 32: return index
            case 49...57 where items.count <= 9 && Int(key - 49) < items.count:
                index = Int(key - 49)
            case 107: index = (index + items.count - 1) % items.count
            case 106, 9: index = (index + 1) % items.count
            case 27:
                let next = gms_terminal_byte(80)
                guard next == 91 || next == 79 else { return nil }
                switch gms_terminal_byte(80) {
                case 65: index = (index + items.count - 1) % items.count
                case 66: index = (index + 1) % items.count
                case 67: return index
                case 68: return nil
                default: continue
                }
            default: continue
            }
            dirty = true
        }
    }

    public func confirm(_ title: String, _ message: String, action: String) throws -> Bool {
        try choose(title, message, [Row("取消", "保留当前设置"), Row(action, "按回车执行此操作", "确认", .warning)],
                   badge: Label("请确认", .warning), confirmation: true) == 1
    }

    @discardableResult
    public func message(_ title: String, _ details: [String], tone: Tone = .normal,
                        next: String = "返回") throws -> Bool {
        var page = Page(title)
        for detail in details {
            for line in detail.components(separatedBy: .newlines) { page.text(line, tone) }
        }
        return try present(page, next: next)
    }

    @discardableResult
    public func present(_ page: Page, next: String = "返回") throws -> Bool {
        var oldSize = ""
        var offset = 0
        while true {
            let size = "\(width)x\(height)"
            if size != oldSize {
                let style = layout
                var lines = height >= 17 ? [""] : [String]()
                lines += style.header(page.title, page.badge)
                lines.append(style.divider)
                let body = style.body(page)
                let count = max(1, height - lines.count - 2)
                offset = min(offset, max(0, body.count - count))
                lines += body.dropFirst(offset).prefix(count)
                lines.append(style.divider)
                let scroll = body.count > count
                let keys = (scroll ? [("↑↓", "滚动")] : []) + [("↵", next)]
                let position = scroll ? "\(offset + 1)–\(offset + count) / \(body.count)" : ""
                lines.append(style.shortcuts(keys, right: next == "返回" ? position : "Esc 返回"))
                display(lines)
                oldSize = size
            }
            switch gms_terminal_byte(250) {
            case -2: continue
            case -1, 3, 4: throw ConsoleError.interrupted
            case 27:
                guard gms_terminal_byte(80) == 91 else { return false }
                let code = gms_terminal_byte(80)
                if code == 65 { offset = max(0, offset - 1) }
                if code == 66 { offset += 1 }
                oldSize = ""
            case 113, 81: return false
            case 10, 13, 32: return true
            default: continue
            }
        }
    }

    public func working(_ title: String) {
        let style = layout
        display(style.header(title, Label("● 处理中", .accent)) + [style.divider])
    }

    func passwordField(filled: Bool, tooLong: Bool = false) {
        let style = layout
        let tall = height >= 13
        var lines = tall ? [""] : [String]()
        lines += style.header("本机登录密码", style.room >= 36 ? Label("隐藏输入", .muted) : nil)
        lines.append(style.divider)
        if tall { lines.append("") }
        if height >= 9 {
            lines += style.wrapped(Label("输入当前 Mac 的登录密码", .strong))
            if tall {
                lines += style.wrapped(Label("验证通过后存入系统钥匙串，供远程解锁。", .muted))
                lines.append("")
            }
        }
        let text = tooLong ? "输入过长，请按 Ctrl+U 清空" : (filled ? "••••••••" : "等待输入")
        let tone: Tone = tooLong ? .warning : .accent
        if style.room >= 16 && height >= 9 {
            let bar = String(repeating: "─", count: style.room - 2)
            let input = Self.fit(text, style.room - 7)
            let padding = String(repeating: " ", count: style.room - 6 - Columns.count(input))
            lines.append(style.margin + style.ink("╭" + bar + "╮", tone))
            lines.append(style.margin + style.ink("│ › ", tone) + style.ink(input, filled ? .strong : .muted) +
                         padding + style.ink(" │", tone))
            lines.append(style.margin + style.ink("╰" + bar + "╯", tone))
        } else {
            lines += style.wrapped(Label(text, tone))
        }
        if tall {
            lines.append("")
            lines += style.wrapped(Label("掩码长度固定，不会修改系统密码。", .muted))
        }
        let keys = style.room >= 42 ? [("↵", "验证并保存"), ("Ctrl+U", "清空"), ("Esc", "取消")] :
            [("↵", "保存"), ("Esc", "取消")]
        lines.append(style.shortcuts(keys))
        display(lines)
    }
}
