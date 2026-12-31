import Foundation

/// Reads the local transcripts of open sessions for two facts only: which simulators their commands address,
/// and which unnamed scratch folders they mention. No conversation text leaves this type.
public actor TranscriptReader {
    public struct Findings: Sendable, Equatable {
        /// Simulator UDID → how many commands were aimed at it.
        public var simulators: [String: Int] = [:]
        /// Unnamed scratch folder → mentions.
        public var scratch: [String: Int] = [:]
        public init() {}
    }
    private struct Progress { var offset: UInt64; var found: Findings }
    private var progress: [String: Progress] = [:]
    private let limit: UInt64, piece: Int
    /// `limit`: how far back to look the first time. Later calls read only what was added.
    /// `piece`: how much to hold in memory at once. Transcripts run to tens of megabytes, and this app shouldn't.
    public init(limit: UInt64 = 24_000_000, piece: Int = 1_000_000) { self.limit = limit; self.piece = piece }

    public func read(_ sessions: [AgentSession]) -> [String: Findings] {
        var out: [String: Findings] = [:]
        for s in sessions {
            guard let path = s.transcript, let h = FileHandle(forReadingAtPath: path), let end = try? h.seekToEnd() else { continue }
            defer { try? h.close() }
            var p = progress[s.id] ?? Progress(offset: end > limit ? end - limit : 0, found: Findings())
            if end < p.offset { p = Progress(offset: 0, found: Findings()) }
            if end > p.offset { p.offset = advance(h, from: p.offset, to: end, into: &p.found) }
            progress[s.id] = p
            out[s.id] = p.found
        }
        return out
    }

    /// Returns where the last full line ended, so nothing is split between two reads.
    private func advance(_ h: FileHandle, from start: UInt64, to end: UInt64, into f: inout Findings) -> UInt64 {
        guard (try? h.seek(toOffset: start)) != nil else { return start }
        var at = start, done = start, rest = Data()
        while at < end {
            let more = autoreleasepool { () -> Bool in
                guard let part = try? h.read(upToCount: Int(min(UInt64(piece), end - at))), !part.isEmpty else { return false }
                at += UInt64(part.count)
                guard let cut = part.lastIndex(of: 10) else { rest.append(part); return true }
                rest.append(part[part.startIndex...cut])
                Self.scan(rest, into: &f)
                done += UInt64(rest.count)
                rest = Data(part[(cut + 1)...])
                return true
            }
            if !more { break }
        }
        return done
    }

    private static let verbs = ["boot", "bootstatus", "install", "launch", "io", "openurl", "terminate", "spawn", "ui", "status_bar", "privacy", "push", "addmedia", "uninstall", "get_app_container"].map { Array(("simctl " + $0 + " ").utf8) }
    private static let assignments = ["=", "=\\\"", "='", "\"udid\":\"", "\"device\":\""].map { Array($0.utf8) }

    /// Only what the session ran counts. What it read back can list everybody else's simulators and folders.
    static func scan(_ data: Data, into f: inout Findings) {
        let ran = Data("\"type\":\"tool_use\"".utf8), read = Data("\"type\":\"tool_result\"".utf8)
        for line in data.split(separator: 10) where line.range(of: ran) != nil && line.range(of: read) == nil { scan(line: Data(line), into: &f) }
    }

    /// A bare ID proves nothing either. It has to be one that a command was given.
    private static func scan(line data: Data, into f: inout Findings) {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func ends(_ at: Int, _ s: [UInt8]) -> Bool {
                guard at >= s.count else { return false }
                for k in 0..<s.count where b[at - s.count + k] != s[k] { return false }
                return true
            }
            func hex(_ c: UInt8) -> Bool { c >= 48 && c <= 57 || c >= 65 && c <= 70 }
            func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
            var i = 0
            while i < b.count {
                if i + 36 <= b.count, b[i + 8] == 45, b[i + 13] == 45, b[i + 18] == 45, b[i + 23] == 45,
                   (0..<36).allSatisfy({ [8, 13, 18, 23].contains($0) || hex(b[i + $0]) }) {
                    // A quoted ID after a verb: step over the quote, escaped or not.
                    var before = i
                    if before > 0, b[before - 1] == 34 || b[before - 1] == 39 { before -= 1; if before > 0, b[before - 1] == 92 { before -= 1 } }
                    if verbs.contains(where: { ends(before, $0) }) || assignments.contains(where: { ends(i, $0) }) {
                        f.simulators[String(decoding: b[i..<(i + 36)], as: UTF8.self), default: 0] += 1
                    }
                    i += 36
                } else if b[i] == 47, i + 3 < b.count, b[i + 1] == 115, b[i + 2] == 47, digit(b[i + 3]) {
                    var j = i + 3
                    while j < b.count, digit(b[j]) { j += 1 }
                    if j - i > 9 { f.scratch[String(decoding: b[(i + 3)..<j], as: UTF8.self), default: 0] += 1 }
                    i = j
                } else { i += 1 }
            }
        }
    }
}
