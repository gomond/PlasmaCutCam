import Foundation

/// Picks out the parts of a G-code program worth seeing at a glance, for colouring it in a text view.
///
/// Only what matters when checking a plasma program gets a kind: comments, rapid moves, the torch
/// (M3/M4/M5), torch height control (M667/M666), machine setup (G200, G53, T and M6), Z words and line
/// numbers. Cutting moves, coordinates and modal codes are left as plain text.
public enum GCodeSyntax {
    public enum Kind: Equatable, Sendable {
        case comment
        /// A whole rapid (G0) line, comment excluded. Other tokens on the line come after it, so they win.
        case rapid
        case torch
        case thc
        case setup
        case z
        case lineNumber
    }

    /// A span of the text, in UTF-16 offsets (as `NSRange` counts them), so it can be applied to an
    /// `NSAttributedString` directly.
    public struct Token: Equatable, Sendable {
        public var location: Int
        public var length: Int
        public var kind: Kind
        public init(_ location: Int, _ length: Int, _ kind: Kind) {
            self.location = location; self.length = length; self.kind = kind
        }
    }

    /// Tokens for the whole text, line by line, in order. On a line, the rapid span comes first.
    public static func tokens(in text: String) -> [Token] {
        let u = Array(text.utf16)
        var out: [Token] = []
        var start = 0
        while start <= u.count {
            var end = start
            while end < u.count && u[end] != 10 && u[end] != 13 { end += 1 }
            if end > start { line(u, start, end, into: &out) }
            if end >= u.count { break }
            start = end + 1
        }
        return out
    }

    private static func line(_ u: [UInt16], _ start: Int, _ end: Int, into out: inout [Token]) {
        var words: [Token] = []
        var comments: [Token] = []
        var codeEnd = start          // end of the last non-space character outside comments
        var rapid = false
        var i = start
        while i < end {
            let c = u[i]
            if c == 40 {             // "(" ... ")"
                var j = i + 1
                while j < end && u[j] != 41 { j += 1 }
                let close = min(j + 1, end)
                comments.append(Token(i, close - i, .comment))
                i = close
            } else if c == 59 {      // ";" to the end of the line
                comments.append(Token(i, end - i, .comment))
                i = end
            } else if let letter = upperLetter(c) {
                var j = i + 1
                while j < end, isNumberChar(u[j]) { j += 1 }
                let value = number(u, i + 1, j)
                if let kind = kind(letter, value) {
                    if kind == .rapid { rapid = true } else { words.append(Token(i, j - i, kind)) }
                }
                codeEnd = j
                i = j
            } else {
                if c != 32 && c != 9 { codeEnd = i + 1 }
                i += 1
            }
        }
        if rapid { out.append(Token(start, codeEnd - start, .rapid)) }
        out += (words + comments).sorted { $0.location < $1.location }
    }

    private static func kind(_ letter: UInt8, _ value: Double?) -> Kind? {
        switch letter {
        case UInt8(ascii: "G"):
            switch value {
            case 0: return .rapid
            case 53, 200: return .setup
            default: return nil
            }
        case UInt8(ascii: "M"):
            switch value {
            case 3, 4, 5: return .torch
            case 666, 667: return .thc
            case 6: return .setup
            default: return nil
            }
        case UInt8(ascii: "T"): return .setup
        case UInt8(ascii: "Z"): return .z
        case UInt8(ascii: "N"): return value == nil ? nil : .lineNumber
        default: return nil
        }
    }

    private static func upperLetter(_ c: UInt16) -> UInt8? {
        if c >= 65 && c <= 90 { return UInt8(c) }
        if c >= 97 && c <= 122 { return UInt8(c - 32) }
        return nil
    }

    private static func isNumberChar(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || c == 46 || c == 45 || c == 43
    }

    private static func number(_ u: [UInt16], _ from: Int, _ to: Int) -> Double? {
        guard to > from else { return nil }
        return Double(String(decoding: u[from..<to], as: UTF16.self))
    }
}
