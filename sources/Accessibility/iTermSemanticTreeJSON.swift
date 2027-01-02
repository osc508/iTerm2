//
//  iTermSemanticTreeJSON.swift
//  iTerm2SharedARC
//
//  A strict JSON reader for the Semantic Tree Protocol (OSC 508).
//
//  JSONSerialization keeps the first of two fields with one name, where the
//  protocol wants the last (§8.6 of https://osc508.github.io/spec/), and has
//  booleans and numbers both as NSNumber.
//

import Foundation

enum SemanticTreeJSON {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SemanticTreeJSON])
    case object([String: SemanticTreeJSON])

    /// Nil if it isn't JSON in UTF-8.
    init?(_ data: Data) {
        guard String(data: data, encoding: .utf8) != nil else { return nil }
        var parser = Parser(bytes: [UInt8](data))
        guard let value = parser.document() else { return nil }
        self = value
    }

    /// Nil unless it's an object with this field.
    subscript(_ key: String) -> SemanticTreeJSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var array: [SemanticTreeJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// Nil for one that's too large for a double.
    var double: Double? {
        if case .number(let value) = self, value.isFinite { return value }
        return nil
    }

    /// A number without a fraction, however it's written: 2.0 is 2. Every
    /// integer that the protocol allows fits a double exactly.
    func int(in range: ClosedRange<Int> = Int.min...Int.max) -> Int? {
        double.flatMap { Int(exactly: $0) }.flatMap { range.contains($0) ? $0 : nil }
    }
}

private struct Parser {
    let bytes: [UInt8]
    var at = 0
    /// Deeper than any message needs, and shallow enough for the stack.
    static let maxDepth = 32

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    private var next: UInt8? { at < bytes.count ? bytes[at] : nil }

    private mutating func skipSpace() {
        while let c = next, c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d { at += 1 }
    }

    private mutating func take(_ c: Character) -> Bool {
        guard next == c.asciiValue else { return false }
        at += 1
        return true
    }

    private mutating func take(word: String) -> Bool {
        guard bytes[at...].starts(with: word.utf8) else { return false }
        at += word.utf8.count
        return true
    }

    mutating func document() -> SemanticTreeJSON? {
        guard let value = value(depth: 0) else { return nil }
        return at == bytes.count ? value : nil
    }

    /// Also takes the space on both sides.
    private mutating func value(depth: Int) -> SemanticTreeJSON? {
        skipSpace()
        defer { skipSpace() }
        guard depth < Self.maxDepth, let c = next else { return nil }
        switch c {
        case UInt8(ascii: "{"): return object(depth: depth)
        case UInt8(ascii: "["): return array(depth: depth)
        case UInt8(ascii: "\""): return string().map { .string($0) }
        case UInt8(ascii: "t"): return take(word: "true") ? .bool(true) : nil
        case UInt8(ascii: "f"): return take(word: "false") ? .bool(false) : nil
        case UInt8(ascii: "n"): return take(word: "null") ? .null : nil
        default: return number()
        }
    }

    private mutating func object(depth: Int) -> SemanticTreeJSON? {
        at += 1
        var fields: [String: SemanticTreeJSON] = [:]
        skipSpace()
        if take("}") { return .object(fields) }
        repeat {
            skipSpace()
            guard next == UInt8(ascii: "\""), let key = string() else { return nil }
            skipSpace()
            guard take(":"), let value = value(depth: depth + 1) else { return nil }
            fields[key] = value
        } while take(",")
        return take("}") ? .object(fields) : nil
    }

    private mutating func array(depth: Int) -> SemanticTreeJSON? {
        at += 1
        var items: [SemanticTreeJSON] = []
        skipSpace()
        if take("]") { return .array(items) }
        repeat {
            guard let value = value(depth: depth + 1) else { return nil }
            items.append(value)
        } while take(",")
        return take("]") ? .array(items) : nil
    }

    private mutating func digits() -> Bool {
        let start = at
        while let c = next, (0x30...0x39).contains(c) { at += 1 }
        return at > start
    }

    private mutating func number() -> SemanticTreeJSON? {
        let start = at
        _ = take("-")
        if !take("0") {
            guard digits() else { return nil }
        }
        if take(".") {
            guard digits() else { return nil }
        }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            guard digits() else { return nil }
        }
        // Double has infinity for one that's too large.
        return Double(String(decoding: bytes[start..<at], as: UTF8.self)).map { .number($0) }
    }

    private mutating func string() -> String? {
        at += 1
        var result: [UInt8] = []
        while let c = next {
            at += 1
            switch c {
            case UInt8(ascii: "\""):
                return String(decoding: result, as: UTF8.self)
            case UInt8(ascii: "\\"):
                guard let scalar = escape() else { return nil }
                result += Array(String(Character(scalar)).utf8)
            case 0..<0x20:
                return nil
            default:
                result.append(c)
            }
        }
        return nil
    }

    private mutating func escape() -> Unicode.Scalar? {
        guard let c = next else { return nil }
        at += 1
        switch c {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return Unicode.Scalar(c)
        case UInt8(ascii: "b"): return "\u{08}"
        case UInt8(ascii: "f"): return "\u{0c}"
        case UInt8(ascii: "n"): return "\n"
        case UInt8(ascii: "r"): return "\r"
        case UInt8(ascii: "t"): return "\t"
        case UInt8(ascii: "u"):
            guard let high = hex() else { return nil }
            guard (0xd800...0xdbff).contains(high) else { return Unicode.Scalar(high) }
            // Half of a surrogate pair isn't valid Unicode.
            guard take(word: "\\u"), let low = hex(), (0xdc00...0xdfff).contains(low) else { return nil }
            return Unicode.Scalar(0x10000 + (high - 0xd800) << 10 + (low - 0xdc00))
        default: return nil
        }
    }

    private mutating func hex() -> UInt32? {
        guard at + 4 <= bytes.count else { return nil }
        var value: UInt32 = 0
        for c in bytes[at..<at + 4] {
            guard let digit = Character(Unicode.Scalar(c)).hexDigitValue, c < 0x80 else { return nil }
            value = value << 4 + UInt32(digit)
        }
        at += 4
        return value
    }
}
