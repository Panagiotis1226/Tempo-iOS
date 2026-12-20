import Foundation

/// A parsed JSON value. Numbers keep the text the panel wrote, because panels send the same
/// field as 7, "7" or 7.0 depending on their version and everything is read as text anyway.
public indirect enum JSON {
    case object([(key: String, value: JSON)])
    case array([JSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    public static func parse(_ data: Data) -> JSON? {
        data.withUnsafeBytes { raw -> JSON? in
            var scanner = JSONScanner(raw.bindMemory(to: UInt8.self))
            scanner.skipByteOrderMark()
            return try? scanner.value(depth: 0)
        }
    }

    public subscript(_ key: String) -> JSON? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.key == key }?.value
    }

    /// The field as text: strings as they are, numbers as written, true/false as 1/0.
    public func str(_ key: String) -> String {
        self[key]?.text ?? ""
    }

    /// The field when it is an object, otherwise nil.
    public func obj(_ key: String) -> JSON? {
        guard let v = self[key], case .object = v else { return nil }
        return v
    }

    public var text: String? {
        switch self {
        case .string(let s): return s
        case .number(let s): return s
        case .bool(let b): return b ? "1" : "0"
        default: return nil
        }
    }

    public var items: [JSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var fields: [(key: String, value: JSON)]? {
        if case .object(let f) = self { return f }
        return nil
    }
}

struct JSONError: Error {}

/// Reads JSON out of a block of bytes that is already in memory.
struct JSONScanner {
    private let bytes: UnsafeBufferPointer<UInt8>
    private var i = 0

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    private static let maxDepth = 64

    mutating func skipByteOrderMark() {
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF { i = 3 }
    }

    mutating func skipSpace() {
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { i += 1 } else { break }
        }
    }

    private mutating func peek() throws -> UInt8 {
        skipSpace()
        guard i < bytes.count else { throw JSONError() }
        return bytes[i]
    }

    mutating func value(depth: Int) throws -> JSON {
        guard depth < Self.maxDepth else { throw JSONError() }
        switch try peek() {
        case UInt8(ascii: "{"):
            i += 1
            var fields: [(key: String, value: JSON)] = []
            if try peek() == UInt8(ascii: "}") {
                i += 1
                return .object(fields)
            }
            while true {
                guard try peek() == UInt8(ascii: "\"") else { throw JSONError() }
                let key = try string()
                guard try peek() == UInt8(ascii: ":") else { throw JSONError() }
                i += 1
                fields.append((key, try value(depth: depth + 1)))
                let next = try peek()
                i += 1
                if next == UInt8(ascii: "}") { return .object(fields) }
                guard next == UInt8(ascii: ",") else { throw JSONError() }
            }
        case UInt8(ascii: "["):
            i += 1
            var items: [JSON] = []
            if try peek() == UInt8(ascii: "]") {
                i += 1
                return .array(items)
            }
            while true {
                items.append(try value(depth: depth + 1))
                let next = try peek()
                i += 1
                if next == UInt8(ascii: "]") { return .array(items) }
                guard next == UInt8(ascii: ",") else { throw JSONError() }
            }
        case UInt8(ascii: "\""):
            return .string(try string())
        case UInt8(ascii: "t"):
            try literal("true")
            return .bool(true)
        case UInt8(ascii: "f"):
            try literal("false")
            return .bool(false)
        case UInt8(ascii: "n"):
            try literal("null")
            return .null
        default:
            return .number(try number())
        }
    }

    private mutating func literal(_ word: StaticString) throws {
        let n = word.utf8CodeUnitCount
        guard i + n <= bytes.count else { throw JSONError() }
        for k in 0..<n where bytes[i + k] != word.utf8Start[k] { throw JSONError() }
        i += n
    }

    private mutating func number() throws -> String {
        let start = i
        while i < bytes.count {
            let b = bytes[i]
            let digit = b >= 0x30 && b <= 0x39
            if digit || b == 0x2D || b == 0x2B || b == 0x2E || b == 0x65 || b == 0x45 { i += 1 } else { break }
        }
        guard i > start else { throw JSONError() }
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
    }

    /// Reads a string; the opening quote is the current byte.
    mutating func string() throws -> String {
        i += 1
        let start = i
        // Most strings have no escapes and are taken in one piece.
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "\"") {
                let s = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
                i += 1
                return s
            }
            if b == UInt8(ascii: "\\") { break }
            i += 1
        }
        var out = [UInt8](bytes[start..<min(i, bytes.count)])
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if b == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
            if b != UInt8(ascii: "\\") {
                out.append(b)
                continue
            }
            guard i < bytes.count else { break }
            let e = bytes[i]
            i += 1
            switch e {
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "u"):
                var unit = try hex4()
                // Characters outside the basic plane come as two \u escapes in a row.
                if unit >= 0xD800 && unit < 0xDC00 && i + 1 < bytes.count
                    && bytes[i] == UInt8(ascii: "\\") && bytes[i + 1] == UInt8(ascii: "u") {
                    let mark = i
                    i += 2
                    let low = try hex4()
                    if low >= 0xDC00 && low < 0xE000 {
                        unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                    } else {
                        i = mark
                    }
                }
                let scalar = Unicode.Scalar(unit) ?? Unicode.Scalar(0xFFFD)!
                out.append(contentsOf: Array(String(Character(scalar)).utf8))
            default: out.append(e)      // \" \\ \/ and anything a panel escaped needlessly
            }
        }
        throw JSONError()
    }

    private mutating func hex4() throws -> UInt32 {
        guard i + 4 <= bytes.count else { throw JSONError() }
        var v: UInt32 = 0
        for _ in 0..<4 {
            let b = bytes[i]
            i += 1
            let d: UInt32
            switch b {
            case 0x30...0x39: d = UInt32(b) - 0x30
            case 0x41...0x46: d = UInt32(b) - 0x41 + 10
            case 0x61...0x66: d = UInt32(b) - 0x61 + 10
            default: throw JSONError()
            }
            v = v << 4 | d
        }
        return v
    }

    /// Steps over one value without building it.
    mutating func skipValue() throws {
        switch try peek() {
        case UInt8(ascii: "\""):
            try skipString()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: "\"") {
                    try skipString()
                    continue
                }
                i += 1
                if b == UInt8(ascii: "{") || b == UInt8(ascii: "[") {
                    depth += 1
                } else if b == UInt8(ascii: "}") || b == UInt8(ascii: "]") {
                    depth -= 1
                    if depth == 0 { return }
                }
            }
            throw JSONError()
        default:
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: ",") || b == UInt8(ascii: "}") || b == UInt8(ascii: "]") { break }
                i += 1
            }
        }
    }

    private mutating func skipString() throws {
        i += 1
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if b == UInt8(ascii: "\\") {
                i += 1
            } else if b == UInt8(ascii: "\"") {
                return
            }
        }
        throw JSONError()
    }

    /// Reads one flat object into `row`: text, numbers and booleans are kept as text, nulls and
    /// nested values are left out. Fields not in `only` are stepped over, which costs far less
    /// than reading them.
    mutating func row(into row: inout [String: String], only: Set<String>?) throws {
        guard try peek() == UInt8(ascii: "{") else { throw JSONError() }
        i += 1
        if try peek() == UInt8(ascii: "}") { return }
        while true {
            guard try peek() == UInt8(ascii: "\"") else { throw JSONError() }
            let key = try string()
            guard try peek() == UInt8(ascii: ":") else { throw JSONError() }
            i += 1
            if let only, !only.contains(key) {
                try skipValue()
            } else {
                switch try peek() {
                case UInt8(ascii: "\""): row[key] = try string()
                case UInt8(ascii: "{"), UInt8(ascii: "["): try skipValue()
                case UInt8(ascii: "t"):
                    try literal("true")
                    row[key] = "1"
                case UInt8(ascii: "f"):
                    try literal("false")
                    row[key] = "0"
                case UInt8(ascii: "n"): try literal("null")
                default: row[key] = try number()
                }
            }
            let next = try peek()
            i += 1
            if next == UInt8(ascii: "}") { return }
            guard next == UInt8(ascii: ",") else { throw JSONError() }
        }
    }
}

/// Reads a list reply as it downloads and hands over one row at a time, so a 100,000-channel
/// list costs no more memory than a 100-channel one. Accepts both shapes panels use: an array
/// of rows, and an object of rows keyed by id.
public final class RowStream {
    public struct Unreadable: Error {}

    private let only: Set<String>?
    private let onRow: ([String: String]) throws -> Void
    private var row: [String: String] = [:]
    private var pending: [UInt8] = []
    private var capturing = false
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var started = false
    private var firstByte: UInt8 = 0
    private var isContainer = false

    /// - Parameter only: the fields to keep, or nil for all of them
    public init(only: Set<String>? = nil, onRow: @escaping ([String: String]) throws -> Void) {
        self.only = only
        self.onRow = onRow
        row.reserveCapacity(24)
    }

    public func feed(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            try feed(raw.bindMemory(to: UInt8.self))
        }
    }

    private func feed(_ chunk: UnsafeBufferPointer<UInt8>) throws {
        var i = 0
        let n = chunk.count
        if !started {
            // Leading white space and a byte-order mark are not part of the reply.
            while i < n, chunk[i] <= 0x20 || chunk[i] >= 0x80 { i += 1 }
            guard i < n else { return }
            started = true
            firstByte = chunk[i]
            isContainer = firstByte == UInt8(ascii: "[") || firstByte == UInt8(ascii: "{")
        }
        guard isContainer else { return }
        var from = capturing ? i : -1       // where the part of the current row in this chunk begins
        while i < n {
            let b = chunk[i]
            i += 1
            if inString {
                if escaped {
                    escaped = false
                } else if b == UInt8(ascii: "\\") {
                    escaped = true
                } else if b == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch b {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if depth == 1 && !capturing && b == UInt8(ascii: "{") {
                    capturing = true
                    from = i - 1
                }
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if capturing && depth == 1 {
                    if pending.isEmpty {
                        try emit(UnsafeBufferPointer(rebasing: chunk[from..<i]))
                    } else {
                        pending.append(contentsOf: chunk[from..<i])
                        try pending.withUnsafeBufferPointer { try emit($0) }
                        pending.removeAll(keepingCapacity: true)
                    }
                    capturing = false
                    from = -1
                }
            default:
                break
            }
        }
        if capturing { pending.append(contentsOf: chunk[from..<n]) }
    }

    private func emit(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        row.removeAll(keepingCapacity: true)
        var scanner = JSONScanner(bytes)
        do {
            try scanner.row(into: &row, only: only)
        } catch is JSONError {
            throw Unreadable()
        }
        try onRow(row)
    }

    /// Call when the download has ended. A reply that stops half-way is an error, so a list
    /// cut short by the provider never replaces a whole one. An empty reply is an empty list.
    public func finish() throws {
        if !started { return }
        if !isContainer {
            // false, null and the like mean "nothing"; a web page means this is not a panel.
            if firstByte == UInt8(ascii: "<") { throw Unreadable() }
            return
        }
        if depth != 0 || inString { throw Unreadable() }
    }
}
