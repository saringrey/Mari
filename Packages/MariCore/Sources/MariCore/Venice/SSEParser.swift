import Foundation

/// Incremental Server-Sent Events parser. Feed raw bytes/lines; emits complete events.
/// Handles `data:` payloads (multi-line joined), `event:`, `id:`, comments, and blank-line dispatch.
public struct SSEParser: Sendable {
    public struct Event: Sendable, Equatable {
        public var event: String?
        public var data: String
        public var id: String?
    }

    private var dataLines: [String] = []
    private var eventName: String?
    private var lastID: String?
    // Byte buffer: Swift Characters merge CRLF into one grapheme, so split on raw bytes.
    private var pending: [UInt8] = []

    public init() {}

    /// Feed a chunk of the raw stream. Returns completed events.
    public mutating func feed(_ chunk: String) -> [Event] {
        pending.append(contentsOf: chunk.utf8)
        return drain()
    }

    /// Feed raw bytes (preserves blank lines, unlike line-based sequences).
    public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) -> [Event] where Bytes.Element == UInt8 {
        pending.append(contentsOf: bytes)
        return drain()
    }

    private mutating func drain() -> [Event] {
        var events: [Event] = []
        var start = 0
        var i = 0
        while i < pending.count {
            let byte = pending[i]
            if byte == 0x0A || byte == 0x0D {
                // Hold a trailing CR: the next chunk may complete a CRLF pair.
                if byte == 0x0D && i == pending.count - 1 { break }
                let line = String(decoding: pending[start..<i], as: UTF8.self)
                var next = i + 1
                if byte == 0x0D && next < pending.count && pending[next] == 0x0A { next += 1 }
                if let event = consume(line: line) { events.append(event) }
                start = next
                i = next
            } else {
                i += 1
            }
        }
        if start > 0 { pending.removeFirst(start) }
        return events
    }

    /// Flush any unterminated trailing line (end of stream).
    public mutating func finish() -> [Event] {
        var events: [Event] = []
        if !pending.isEmpty {
            if pending.last == 0x0D { pending.removeLast() }
            let line = String(decoding: pending, as: UTF8.self)
            pending = []
            if let event = consume(line: line) { events.append(event) }
        }
        if let event = dispatch() { events.append(event) }
        return events
    }

    private mutating func consume(line: String) -> Event? {
        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil } // comment / keep-alive
        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[line.startIndex..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "data": dataLines.append(value)
        case "event": eventName = value
        case "id": lastID = value
        default: break
        }
        return nil
    }

    private mutating func dispatch() -> Event? {
        guard !dataLines.isEmpty else {
            eventName = nil
            return nil
        }
        let event = Event(event: eventName, data: dataLines.joined(separator: "\n"), id: lastID)
        dataLines.removeAll(keepingCapacity: true)
        eventName = nil
        return event
    }
}