import Foundation

/// Liest die Cloud-Sessions, die die Claude-Desktop-App in ihrem Zwischenspeicher fuehrt.
/// Quelle: IndexedDB-Blob der App (React-Query-Cache, Abfrage "sessions_api_list_sessions"),
/// Blink-Umschlag + Snappy + V8-Serialisierung. Nur lesend. Die App schreibt den Cache etwa
/// alle 5 Minuten, deshalb hinkt die Anzeige so weit hinterher.
/// shortcut: inoffizielles Format der App, bei einem Formatwechsel faellt nur die Cloud-Anzeige aus (gelber Hinweis).
struct CloudSession: Equatable {
    var id: String
    var title: String
    var sessionStatus: String       // z. B. idle, running
    var workerStatus: String
    var statusBucket: String        // z. B. blocked
    var statusCategory: String      // aus post_turn_summary, z. B. need_input
    var unread: Bool
    var updatedAt: TimeInterval
    var origin: String
    var repo: String

    enum Kind { case working, question, error, done }
    var kind: Kind {
        let active = [sessionStatus, workerStatus, statusBucket].map { $0.lowercased() }
        if active.contains(where: { ["running", "working", "busy", "active", "in_progress", "processing"].contains($0) }) { return .working }
        let c = statusCategory.lowercased(), b = statusBucket.lowercased()
        if c.contains("input") || c.contains("permission") || c.contains("question") || b == "blocked" { return .question }
        if c.contains("error") || c.contains("fail") || b.contains("error") || b.contains("fail") { return .error }
        return .done
    }
    /// Routinen und Automatik-Laeufe gehoeren nicht ins Widget.
    var isRoutine: Bool { let o = origin.lowercased(); return o.contains("schedul") || o.contains("routine") || o.contains("cron") }
    var url: URL? { URL(string: "https://claude.ai/code/\(id)") }
}

final class CloudSessions {
    enum Status: Equatable { case ok, unreadable(String) }
    private let dir: URL
    private var lastSignature = ""
    private(set) var sessions: [CloudSession] = []
    private(set) var dataUpdatedAt: TimeInterval = 0
    private(set) var status: Status = .ok

    init(dir: URL? = nil) {
        self.dir = dir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.blob")
    }

    /// true, wenn sich etwas geaendert hat. Liest nur neu, wenn sich Blob-Dateien geaendert haben.
    @discardableResult
    func refresh() -> Bool {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return set([], 0, .ok) }
        var files: [(URL, Date, Int)] = []
        for case let u as URL in en {
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            files.append((u, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0))
        }
        files.sort { $0.1 > $1.1 }
        let sig = files.map { "\($0.0.lastPathComponent):\($0.2):\($0.1.timeIntervalSince1970)" }.joined(separator: "|")
        if sig == lastSignature { return false }
        lastSignature = sig
        // Neueste Datei zuerst, die erste mit der Sessionliste gewinnt.
        var sawList = false
        for (url, _, size) in files where size < 64 << 20 {
            guard let raw = fm.contents(atPath: url.path), let plain = CloudSessions.unwrap([UInt8](raw)) else { continue }
            guard CloudSessions.contains(plain, "sessions_api_list_sessions") else { continue }
            sawList = true
            do {
                let root = try V8Reader(plain).read()
                let (list, updated) = CloudSessions.extract(root)
                return set(list, updated, .ok)
            } catch {
                continue
            }
        }
        if sawList { return set(sessions, dataUpdatedAt, .unreadable("Cloud-Sessions der Claude-App nicht lesbar")) }
        return set([], 0, .ok)   // keine Cloud-Sessions im Cache: nichts zu zeigen
    }

    private func set(_ s: [CloudSession], _ at: TimeInterval, _ st: Status) -> Bool {
        let changed = s != sessions || at != dataUpdatedAt || st != status
        sessions = s; dataUpdatedAt = at; status = st
        return changed
    }

    // MARK: Umschlag: Blink-Kopf (0xFF Version), optional Snappy, dann V8-Daten ab 0xFF <Version>
    static func unwrap(_ d: [UInt8]) -> [UInt8]? {
        // Erst entpacken: komprimierte Daten beginnen mit einem Literal, in dem der V8-Kopf schon
        // im Klartext steht. Ein direkter Treffer dort waere falsch.
        for off in 0..<8 where off < d.count {
            if let out = LevelDB.snappy(Array(d[off...])), let start = v8Start(out) { return Array(out[start...]) }
        }
        if let start = v8Start(d) { return Array(d[start...]) }
        return nil
    }
    /// Sucht den V8-Kopf (0xFF, Version 13 bis 20, danach ein Objekt-Tag) in den ersten Bytes.
    static func v8Start(_ d: [UInt8]) -> Int? {
        var i = 0
        while i + 2 < min(d.count, 64) {
            if d[i] == 0xFF, (13...20).contains(d[i + 1]), d[i + 2] == UInt8(ascii: "o") { return i }
            i += 1
        }
        return nil
    }
    static func contains(_ hay: [UInt8], _ needle: String) -> Bool {
        let n = Array(needle.utf8)
        guard n.count <= hay.count, let first = n.first else { return false }
        var i = 0
        let last = hay.count - n.count
        while i <= last {
            if hay[i] == first && Array(hay[i..<i + n.count]) == n { return true }
            i += 1
        }
        return false
    }

    // MARK: Auswerten des React-Query-Caches
    static func extract(_ root: JSValue) -> ([CloudSession], TimeInterval) {
        var byId: [String: CloudSession] = [:]
        var newest: TimeInterval = 0
        let queries = root["clientState"]?["queries"]?.array ?? []
        for q in queries {
            guard q["queryKey"]?.array?.first?.string == "sessions_api_list_sessions" else { continue }
            let state = q["state"]
            newest = max(newest, (state?["dataUpdatedAt"]?.number ?? 0) / 1000)
            for page in state?["data"]?["pages"]?.array ?? [] {
                for s in page["data"]?.array ?? [] {
                    guard let id = s["id"]?.string, id.hasPrefix("session_") else { continue }
                    if let life = s["lifecycle_status"]?.string, life != "active" { continue }
                    let repo = s["session_context"]?["sources"]?.array?.first?["url"]?.string ?? ""
                    let cs = CloudSession(
                        id: id,
                        title: s["title"]?.string ?? "Cloud-Session",
                        sessionStatus: s["session_status"]?.string ?? "",
                        workerStatus: s["worker_status"]?.string ?? "",
                        statusBucket: s["status_bucket"]?.string ?? "",
                        statusCategory: s["post_turn_summary"]?["status_category"]?.string ?? "",
                        unread: s["unread"]?.bool ?? false,
                        updatedAt: parseDate(s["updated_at"]?.string),
                        origin: s["origin"]?.string ?? "",
                        repo: repo)
                    if let old = byId[id], old.updatedAt >= cs.updatedAt { continue }
                    byId[id] = cs
                }
            }
        }
        return (byId.values.sorted { $0.updatedAt > $1.updatedAt }, newest)
    }

    static func parseDate(_ s: String?) -> TimeInterval {
        guard let s = s else { return 0 }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 }
        // Mikrosekunden kennt ISO8601DateFormatter nicht: auf Millisekunden kuerzen
        if let dot = s.firstIndex(of: "."), let z = s.firstIndex(where: { $0 == "Z" || $0 == "+" }), dot < z {
            let frac = s[s.index(after: dot)..<z].prefix(3)
            if let d = f.date(from: String(s[..<dot]) + "." + frac + String(s[z...])) { return d.timeIntervalSince1970 }
        }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)?.timeIntervalSince1970 ?? 0
    }
}

// MARK: - JavaScript-Werte und V8-Deserialisierung (Teilmenge, die React-Query-Caches brauchen)

indirect enum JSValue {
    case null, undefined, bool(Bool), number(Double), string(String), array([JSValue]), object([String: JSValue])
    subscript(_ key: String) -> JSValue? { if case .object(let o) = self { return o[key] }; return nil }
    var array: [JSValue]? { if case .array(let a) = self { return a }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var number: Double? { if case .number(let n) = self { return n }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
}

struct V8Error: Error { let message: String }

/// Liest das V8-Serialisierungsformat (wie v8.serialize in Node oder IndexedDB in Chromium).
final class V8Reader {
    private let d: [UInt8]
    private var p = 0
    private var objects: [JSValue] = []     // fuer Rueckverweise ('^')
    init(_ data: [UInt8]) { d = data }

    func read() throws -> JSValue {
        guard p < d.count, d[p] == 0xFF else { throw V8Error(message: "kein V8-Kopf") }
        p += 1
        _ = try varint()
        return try value()
    }

    private func byte() throws -> UInt8 {
        guard p < d.count else { throw V8Error(message: "Ende der Daten") }
        defer { p += 1 }
        return d[p]
    }
    private func varint() throws -> UInt64 {
        var r: UInt64 = 0, shift: UInt64 = 0
        while true {
            let b = try byte()
            if shift < 64 { r |= UInt64(b & 0x7F) << shift }
            if b & 0x80 == 0 { return r }
            shift += 7
        }
    }
    private func bytes(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n >= 0, p + n <= d.count else { throw V8Error(message: "Laenge ausserhalb der Daten") }
        defer { p += n }
        return d[p..<p + n]
    }
    private func double() throws -> Double {
        let s = try bytes(8)
        var bits: UInt64 = 0
        for (i, b) in s.enumerated() { bits |= UInt64(b) << (8 * UInt64(i)) }
        return Double(bitPattern: bits)
    }
    private func register(_ v: JSValue) -> Int { objects.append(v); return objects.count - 1 }

    func value() throws -> JSValue {
        let tag = try byte()
        switch tag {
        case 0x00: return try value()                                   // Fuellbyte
        case UInt8(ascii: "_"), UInt8(ascii: "-"): return .undefined     // undefined, Loch
        case UInt8(ascii: "0"): return .null
        case UInt8(ascii: "T"): return .bool(true)
        case UInt8(ascii: "F"): return .bool(false)
        case UInt8(ascii: "I"):
            let z = try varint(); return .number(Double(Int64(bitPattern: (z >> 1) ^ (0 &- (z & 1)))))
        case UInt8(ascii: "U"): return .number(Double(try varint()))
        case UInt8(ascii: "N"): return .number(try double())
        case UInt8(ascii: "D"): let v = JSValue.number(try double()); _ = register(v); return v
        case UInt8(ascii: "\""):
            // One-Byte-Strings sind Latin-1 (Umlaute), nicht UTF-8.
            let n = Int(try varint()); return .string(String(try bytes(n).map { Character(Unicode.Scalar($0)) }))
        case UInt8(ascii: "S"):
            let n = Int(try varint()); return .string(String(decoding: try bytes(n), as: UTF8.self))
        case UInt8(ascii: "c"):
            let n = Int(try varint()); let s = try bytes(n)
            var units: [UInt16] = []
            var i = s.startIndex
            while i + 1 < s.endIndex { units.append(UInt16(s[i]) | UInt16(s[i + 1]) << 8); i += 2 }
            return .string(String(decoding: units, as: UTF16.self))
        case UInt8(ascii: "Z"), UInt8(ascii: "z"):
            let bitfield = try varint(); _ = try bytes(Int(bitfield >> 1))
            let v = JSValue.number(0); if tag == UInt8(ascii: "z") { _ = register(v) }; return v
        case UInt8(ascii: "y"), UInt8(ascii: "x"):
            let v = JSValue.bool(tag == UInt8(ascii: "y")); _ = register(v); return v
        case UInt8(ascii: "n"): let v = JSValue.number(try double()); _ = register(v); return v
        case UInt8(ascii: "s"): let idx = register(.undefined); let v = try value(); objects[idx] = v; return v
        case UInt8(ascii: "^"):
            let id = Int(try varint()); guard id < objects.count else { throw V8Error(message: "Verweis ins Leere") }
            return objects[id]
        case UInt8(ascii: "o"):
            let idx = register(.object([:]))
            var o: [String: JSValue] = [:]
            while p < d.count, d[p] != UInt8(ascii: "{") { let k = try key(); o[k] = try value() }
            _ = try byte(); _ = try varint()
            objects[idx] = .object(o); return .object(o)
        case UInt8(ascii: "A"):
            let idx = register(.array([]))
            let n = Int(try varint())
            var a: [JSValue] = []; a.reserveCapacity(min(n, 1 << 16))
            for _ in 0..<n { a.append(try value()) }
            // optionale Zusatz-Eigenschaften bis '$'
            while p < d.count, d[p] != UInt8(ascii: "$") { _ = try key(); _ = try value() }
            _ = try byte(); _ = try varint(); _ = try varint()
            objects[idx] = .array(a); return .array(a)
        case UInt8(ascii: "a"):
            let idx = register(.array([]))
            let n = Int(try varint())
            var dict: [Int: JSValue] = [:]
            while p < d.count, d[p] != UInt8(ascii: "@") {
                let k = try key(); let v = try value()
                if let i = Int(k), i >= 0, i < n { dict[i] = v }
            }
            _ = try byte(); _ = try varint(); _ = try varint()
            let a = (0..<n).map { dict[$0] ?? .undefined }
            objects[idx] = .array(a); return .array(a)
        case UInt8(ascii: ";"):
            let idx = register(.array([]))
            var a: [JSValue] = []
            while p < d.count, d[p] != UInt8(ascii: ":") { a.append(try value()) }
            _ = try byte(); _ = try varint()
            objects[idx] = .array(a); return .array(a)
        case UInt8(ascii: "'"):
            let idx = register(.array([]))
            var a: [JSValue] = []
            while p < d.count, d[p] != UInt8(ascii: ",") { a.append(try value()) }
            _ = try byte(); _ = try varint()
            objects[idx] = .array(a); return .array(a)
        case UInt8(ascii: "R"):
            let src = try value(); _ = try varint(); _ = register(src); return src
        default:
            throw V8Error(message: "unbekanntes Tag 0x\(String(tag, radix: 16)) an Stelle \(p - 1)")
        }
    }

    /// Objekt-Schluessel: String oder Zahl.
    private func key() throws -> String {
        switch try value() {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        default: throw V8Error(message: "ungueltiger Schluessel")
        }
    }

}
