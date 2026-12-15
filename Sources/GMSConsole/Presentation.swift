import CTerminal
import Darwin
import Foundation

/// Semantic text. Escape sequences are introduced only when a line is drawn.
public enum Tone: Sendable {
    case normal, strong, muted, accent, good, warning, failure, command, brand, focus
}

public struct Label: Sendable {
    public let text: String
    public let tone: Tone
    public init(_ text: String, _ tone: Tone = .normal) {
        self.text = Columns.clean(text)
        self.tone = tone
    }
}

public struct Field: Sendable {
    public let key: Label
    public let value: Label
    public init(_ key: String, _ value: String, _ tone: Tone = .normal, keyTone: Tone = .muted) {
        self.key = Label(key, keyTone)
        self.value = Label(value, tone)
    }
}

/// A page is independent of terminal width. The TUI reflows it on every resize.
public struct Page: Sendable {
    enum Block: Sendable {
        case section(Label, Label?)
        case fields([Field], Bool, Int)
        case item(String?, Label, Label)
        case text(Label, Int)
        case gap
    }

    public let title: String
    public let badge: Label?
    var blocks: [Block] = []

    public init(_ title: String, badge: Label? = nil) {
        self.title = title
        self.badge = badge
    }
    public mutating func section(_ text: String, _ right: Label? = nil, tone: Tone = .strong) {
        blocks.append(.section(Label(text, tone), right))
    }
    public mutating func item(_ title: String, detail: Label, index: Int? = nil) {
        blocks.append(.item(index.map { String(format: "%02d", $0) }, Label(title, .strong), detail))
    }
    public mutating func fields(_ fields: [Field], paired: Bool = false, indent: Int = 0) {
        if !fields.isEmpty { blocks.append(.fields(fields, paired, indent)) }
    }
    public mutating func text(_ text: String, _ tone: Tone = .normal, indent: Int = 0) {
        blocks.append(.text(Label(text, tone), indent))
    }
    public mutating func gap() { blocks.append(.gap) }

    public func rendered(to descriptor: Int32 = STDOUT_FILENO) -> String {
        Layout.output(descriptor).render(self)
    }
}

enum Columns {
    static func clean(_ text: String) -> String {
        var safe = ""
        for scalar in text.unicodeScalars {
            // Preserve combining marks, emoji joiners and variation selectors.
            switch scalar.value {
            case 0...31, 127...159, 0x2028...0x202E, 0x2066...0x2069: safe.append(" ")
            default: safe.unicodeScalars.append(scalar)
            }
        }
        return safe
    }

    private static func cells(_ c: Character) -> Int {
        guard let scalar = c.unicodeScalars.first else { return 0 }
        let n = scalar.value
        if n < 128 && c.unicodeScalars.count == 1 { return 1 }
        if scalar.properties.isEmojiPresentation ||
            c.unicodeScalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x20E3 }) { return 2 }
        switch n {
        case 0x1100...0x115F, 0x2329...0x232A, 0x2E80...0xA4CF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0xFE10...0xFE6F, 0xFF01...0xFF60, 0xFFE0...0xFFE6,
             0x20000...0x3FFFD: return 2
        case 0x200B...0x200F, 0xFEFF: return 0
        default: return 1
        }
    }

    static func count(_ text: String) -> Int {
        text.reduce(0) { $0 + cells($1) }
    }

    static func fit(_ text: String, _ limit: Int) -> String {
        guard limit > 0 else { return "" }
        if count(text) <= limit { return text }
        var remaining = limit - 1
        return String(text.prefix { remaining -= cells($0); return remaining >= 0 }) + "…"
    }

    /// Keep short words and flags together. Long paths and identifiers always
    /// survive wrapping, including on phone-sized SSH terminals.
    static func wrap(_ text: String, _ limit: Int) -> [String] {
        guard limit > 0, count(text) > limit else { return [text] }
        var lines = [String]()
        var current = ""
        var width = 0
        var token = ""
        func flush() {
            if !current.isEmpty { lines.append(current) }
            current = ""
            width = 0
        }
        func writeToken() {
            guard !token.isEmpty else { return }
            let size = count(token)
            if width + size > limit { flush() }
            // Avoid leaving a few characters of an ID on a line by themselves.
            if size > limit && limit >= 12 {
                var rest = token[...]
                var remaining = size
                while remaining > limit {
                    let end = min(limit, remaining - 8)
                    let prefix = rest.prefix(end)
                    let cut = prefix.lastIndex(where: { "/-_.".contains($0) })
                        .map { rest.distance(from: rest.startIndex, to: $0) + 1 } ?? 0
                    let n = cut >= end / 2 ? cut : end
                    lines.append(String(rest.prefix(n)))
                    rest = rest.dropFirst(n)
                    remaining -= n
                }
                token = String(rest)
            }
            for c in token {
                let size = cells(c)
                if width + size > limit { flush() }
                current.append(c)
                width += size
            }
            token = ""
        }
        for c in text {
            if c.isASCII && !c.isWhitespace {
                token.append(c)
            } else {
                writeToken()
                if c.isWhitespace && width == limit { flush(); continue }
                token.append(c)
                writeToken()
            }
        }
        writeToken()
        flush()
        return lines
    }
}

/// One set of margins, heading weights and status colors for the scrolling
/// console, one-shot CLI commands, and human-readable redirected output.
public struct Layout {
    public let width: Int
    public let colors: Bool
    let margin: String
    let room: Int

    public init(width: Int, colors: Bool) {
        self.width = max(1, width)
        self.colors = colors
        margin = width >= 47 ? "  " : (width >= 16 ? " " : "")
        room = max(1, self.width - 2 * margin.count)
    }

    public static func output(_ descriptor: Int32 = STDOUT_FILENO) -> Layout {
        let tty = isatty(descriptor) != 0
        let env = ProcessInfo.processInfo.environment
        let columns = tty ? Int(gms_columns_for_fd(descriptor)) : 88
        return Layout(width: min(88, columns - 1),
                      colors: tty && env["TERM"] != "dumb" && env["NO_COLOR"] == nil)
    }

    func ink(_ text: String, _ tone: Tone) -> String {
        guard colors, !text.isEmpty, tone != .normal else { return text }
        // Use the terminal's own palette so the contrast follows light/dark themes.
        let codes: String = switch tone {
        case .normal: "0"
        case .muted: "2"
        case .strong: "1"
        case .accent: "1;36"
        case .command: "36"
        case .good: "32"
        case .warning: "1;33"
        case .failure: "1;31"
        case .brand: "1;7;36"
        case .focus: "1;7;36"
        }
        return "\u{1B}[" + codes + "m" + text + "\u{1B}[0m"
    }

    func paint(_ label: Label) -> String { ink(label.text, label.tone) }

    func rule(_ length: Int) -> String {
        ink(String(repeating: "─", count: max(0, length)), .muted)
    }
    var divider: String { margin + rule(room) }

    func header(_ title: String, _ badge: Label? = nil) -> [String] {
        let safe = Columns.clean(title)
        let name = colors ? " GMS " : "[GMS]"
        let mark = room >= 18 ? ink(name, .brand) + "  " : ""
        let available = room - (mark.isEmpty ? 0 : 7)
        let parts = Columns.wrap(safe, available)
        var rows = [margin + mark + ink(parts[0], .strong)]
        rows += parts.dropFirst().map { margin + ink($0, .strong) }
        if let badge {
            let gap = available - Columns.count(safe) - Columns.count(badge.text)
            if gap >= 2 {
                rows[0] += String(repeating: " ", count: gap) + paint(badge)
            } else {
                rows += wrapped(badge)
            }
        }
        return rows
    }

    func shortcuts(_ keys: [(String, String)], right: String = "") -> String {
        let separator = room >= 50 ? "    " : "  "
        let tokens = keys.map { $0.0 + " " + $0.1 }
        let plain = tokens.joined(separator: separator)
        let used = Columns.count(plain)
        if used > room { return margin + ink(Columns.fit(plain, room), .muted) }
        let styled = keys.map { ink($0.0, .accent) + " " + ink($0.1, .muted) }.joined(separator: separator)
        let gap = room - used - Columns.count(right)
        return margin + styled + (gap >= 2 && !right.isEmpty ? String(repeating: " ", count: gap) + ink(right, .muted) : "")
    }

    func section(_ title: Label, _ detail: Label? = nil) -> [String] {
        let extra = detail.map { Columns.count($0.text) + 2 } ?? 0
        let gap = room - Columns.count(title.text) - extra - 2
        if gap < 2 {
            return wrapped(title) + (detail.map { wrapped($0) } ?? [])
        }
        return [margin + paint(title) + "  " + rule(gap) + (detail.map { "  " + paint($0) } ?? "")]
    }

    func wrapped(_ label: Label, indent: Int = 0) -> [String] {
        let indent = min(max(0, indent), room / 3)
        let prefix = margin + String(repeating: " ", count: indent)
        return Columns.wrap(label.text, room - indent).map { prefix + ink($0, label.tone) }
    }

    private func fields(_ entries: [Field], paired: Bool) -> [String] {
        let keyWidth = max(8, entries.map { Columns.count($0.key.text) }.max() ?? 0)
        let padding = 2
        let valueStart = keyWidth + padding
        let half = (room - 4) / 2
        let options = entries.allSatisfy { $0.key.tone == .command }
        let stack = options && room - valueStart < 20
        let twoColumns = paired && room >= 54 && entries.allSatisfy {
            valueStart + Columns.count($0.value.text) <= half
        }
        var result = [String]()
        var left: String?
        for field in entries {
            let key = paint(field.key)
            let label = key + String(repeating: " ", count: valueStart - Columns.count(field.key.text))
            let size = valueStart + Columns.count(field.value.text)
            if twoColumns {
                let cell = label + paint(field.value)
                if let first = left {
                    result.append(margin + first + cell)
                    left = nil
                } else {
                    left = cell + String(repeating: " ", count: half - size + 4)
                }
            } else if stack || valueStart + 9 > room ||
                        (size > room && !options && (!field.value.text.contains(" ") || field.value.text.hasPrefix("~/") ||
                                         field.value.text.hasPrefix("/"))) {
                result += wrapped(field.key)
                result += wrapped(field.value, indent: 2)
            } else {
                let parts = Columns.wrap(field.value.text, room - valueStart)
                for (i, part) in parts.enumerated() {
                    let prefix = i == 0 ? label : String(repeating: " ", count: valueStart)
                    result.append(margin + prefix + ink(part, field.value.tone))
                }
            }
        }
        if let left { result.append(margin + left.trimmingCharacters(in: .whitespaces)) }
        return result
    }

    func body(_ page: Page) -> [String] {
        var rows = [String]()
        for block in page.blocks {
            switch block {
            case let .section(title, detail):
                if !rows.isEmpty && rows.last != "" { rows.append("") }
                rows += section(title, detail)
            case let .item(index, title, detail):
                let prefix = index.map { ink($0, .accent) + "  " } ?? ""
                let indent = index == nil ? 0 : 4
                let space = room - indent - Columns.count(title.text) - Columns.count(detail.text)
                if space >= 2 {
                    rows.append(margin + prefix + paint(title) + String(repeating: " ", count: space) + paint(detail))
                } else {
                    let parts = Columns.wrap(title.text, max(1, room - indent))
                    for (i, part) in parts.enumerated() {
                        rows.append(margin + (i == 0 ? prefix : String(repeating: " ", count: indent)) + ink(part, title.tone))
                    }
                    rows += wrapped(detail, indent: indent)
                }
            case let .fields(items, paired, indent):
                let inset = max(0, min(indent, room / 3))
                let nested = Layout(width: width - inset, colors: colors)
                rows += nested.fields(items, paired: paired).map { String(repeating: " ", count: inset) + $0 }
            case let .text(label, indent): rows += wrapped(label, indent: indent)
            case .gap: rows.append("")
            }
        }
        return rows
    }

    public func render(_ page: Page) -> String {
        let body = body(page)
        var lines = header(page.title, page.badge)
        if !body.isEmpty { lines += [divider] + body }
        return lines.joined(separator: "\n")
    }
}
