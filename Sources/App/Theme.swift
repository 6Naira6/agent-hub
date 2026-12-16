import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}
extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

enum Theme {
    static let bgHex: UInt32 = 0x0A0C10
    static let bg = Color(hex: bgHex)
    static let panel = Color(hex: 0x0E1116)
    static let raised = Color(hex: 0x141922)
    static let hover = Color(hex: 0x182030)
    static let line = Color(hex: 0x1E2530)
    static let text = Color(hex: 0xD7DEE8)
    static let dim = Color(hex: 0x8089A0)
    static let faint = Color(hex: 0x4C5566)
    static let green = Color(hex: 0x4ADE80)
    static let yellow = Color(hex: 0xF5C451)
    static let red = Color(hex: 0xF87171)

    static func accentHex(_ p: Provider) -> UInt32 {
        switch p {
        case .codex: return 0x5EEAD4
        case .claude: return 0xF0936A
        case .antigravity: return 0x7AA7FF
        case .copilot: return 0xC4A1FF
        case .custom: return 0xF5C451
        }
    }
    static func accent(_ p: Provider) -> Color { Color(hex: accentHex(p)) }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func meterColor(_ pct: Double) -> Color {
        pct >= 85 ? red : pct >= 60 ? yellow : green
    }

    // MARK: Terminal

    static let terminalFont: NSFont = NSFont(name: "SF Mono", size: 13)
        ?? NSFont(name: "Menlo", size: 13)
        ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    /// A soft, dark 16-colour ANSI palette tuned to the app background.
    static let ansi: [UInt32] = [
        0x1A1F29, 0xF87171, 0x4ADE80, 0xF5C451, 0x7AA7FF, 0xC4A1FF, 0x5EEAD4, 0xC9D1DD,
        0x4C5566, 0xFCA5A5, 0x86EFAC, 0xFDE68A, 0xA5C4FF, 0xDDD6FE, 0x99F6E4, 0xF4F7FB,
    ]
}

enum Fmt {
    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.1fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.1fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fk", Double(n) / 1e3)
        default: return "\(n)"
        }
    }

    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        if s < 86400 * 30 { return "\(s / 86400)d" }
        return dateShort.string(from: d)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return "\(s / 86400)d \(s % 86400 / 3600)h"
    }

    static let dateShort: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d"; return f }()
    static let dateTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d  HH:mm"; return f }()
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let weekday: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEEEE"; return f }()
    static let resetFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE HH:mm"; return f }()

    static func resets(_ d: Date?, now: Date = Date()) -> String {
        guard let d = d else { return "" }
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "reset" }
        if s < 86400 { return "resets in " + duration(s) }
        return "resets " + resetFmt.string(from: d)
    }
}
