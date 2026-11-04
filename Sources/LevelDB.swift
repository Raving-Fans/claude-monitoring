import Foundation

/// Minimaler Nur-Lese-Zugriff auf eine LevelDB (Local Storage der Claude-Desktop-App).
/// Liest Log-Dateien (.log) und Tabellen (.ldb, Snappy) und liefert den neuesten Wert eines Schluessels.
/// Schreibt nie und haelt keine Sperre, die App kann parallel weiterarbeiten.
enum LevelDB {
    struct Hit { let seq: UInt64; let deleted: Bool; let value: [UInt8] }

    /// Neuester Wert fuer `key` im Ordner `dir`. nil = nicht gefunden oder geloescht.
    static func latest(dir: URL, key: [UInt8], tableCache: inout [String: Hit?]) throws -> [UInt8]? {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        var best: Hit?
        func consider(_ h: Hit?) { if let h = h, h.seq >= (best?.seq ?? 0) { best = h } }

        // Logs enthalten immer neuere Eintraege als Tabellen.
        for name in names where name.hasSuffix(".log") {
            guard let data = fm.contents(atPath: dir.appendingPathComponent(name).path) else { continue }
            consider(scanLog([UInt8](data), key: key))
        }
        if best == nil {
            var live = Set<String>()
            for name in names where name.hasSuffix(".ldb") || name.hasSuffix(".sst") {
                let url = dir.appendingPathComponent(name)
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                let cacheKey = "\(name):\(size)"
                live.insert(cacheKey)
                if let cached = tableCache[cacheKey] { consider(cached); continue }
                guard let data = fm.contents(atPath: url.path) else { continue }
                let hit = scanTable([UInt8](data), key: key)
                tableCache[cacheKey] = hit
                consider(hit)
            }
            // Cache klein halten: nur Dateien, die es noch gibt.
            for k in tableCache.keys where !live.contains(k) { tableCache.removeValue(forKey: k) }
        }
        guard let b = best, !b.deleted else { return nil }
        return b.value
    }

    // MARK: Log-Datei: 32-KB-Bloecke mit Records, darin WriteBatches
    static func scanLog(_ d: [UInt8], key: [UInt8]) -> Hit? {
        var best: Hit?
        var pending = [UInt8]()
        var pos = 0
        let block = 32768
        while pos + 7 <= d.count {
            let leftInBlock = block - (pos % block)
            if leftInBlock < 7 { pos += leftInBlock; continue }
            let len = Int(d[pos + 4]) | Int(d[pos + 5]) << 8
            let type = d[pos + 6]
            let start = pos + 7
            guard start + len <= d.count else { break }   // unvollstaendiger Record am Ende: ignorieren
            let frag = d[start..<start + len]
            pos = start + len
            switch type {
            case 1: if let h = scanBatch(Array(frag), key: key), h.seq >= (best?.seq ?? 0) { best = h }; pending.removeAll()
            case 2: pending = Array(frag)
            case 3: pending.append(contentsOf: frag)
            case 4:
                pending.append(contentsOf: frag)
                if let h = scanBatch(pending, key: key), h.seq >= (best?.seq ?? 0) { best = h }
                pending.removeAll()
            default: pending.removeAll()
            }
        }
        return best
    }

    static func scanBatch(_ b: [UInt8], key: [UInt8]) -> Hit? {
        guard b.count >= 12 else { return nil }
        var seq: UInt64 = 0
        for i in 0..<8 { seq |= UInt64(b[i]) << (8 * UInt64(i)) }
        let count = Int(b[8]) | Int(b[9]) << 8 | Int(b[10]) << 16 | Int(b[11]) << 24
        var p = 12
        var best: Hit?
        for i in 0..<count {
            guard p < b.count else { break }
            let tag = b[p]; p += 1
            guard let kl = varint(b, &p), p + kl <= b.count else { return best }
            let k = b[p..<p + kl]; p += kl
            if tag == 1 {
                guard let vl = varint(b, &p), p + vl <= b.count else { return best }
                if k.elementsEqual(key) { best = Hit(seq: seq + UInt64(i), deleted: false, value: Array(b[p..<p + vl])) }
                p += vl
            } else if tag == 0 {
                if k.elementsEqual(key) { best = Hit(seq: seq + UInt64(i), deleted: true, value: []) }
            } else { return best }
        }
        return best
    }

    // MARK: Tabelle: Footer -> Index-Block -> Daten-Bloecke
    static func scanTable(_ d: [UInt8], key: [UInt8]) -> Hit? {
        guard d.count >= 48 else { return nil }
        var p = d.count - 48
        guard varint64(d, &p) != nil, varint64(d, &p) != nil,
              let idxOff = varint64(d, &p), let idxSize = varint64(d, &p),
              let index = readBlock(d, offset: Int(idxOff), size: Int(idxSize)) else { return nil }
        var best: Hit?
        for (_, handle) in entries(index) {
            var hp = 0
            guard let off = varint64(handle, &hp), let size = varint64(handle, &hp),
                  let block = readBlock(d, offset: Int(off), size: Int(size)) else { continue }
            for (ikey, value) in entries(block) where ikey.count >= 8 {
                let uk = ikey[0..<(ikey.count - 8)]
                guard uk.elementsEqual(key) else { continue }
                var trailer: UInt64 = 0
                for i in 0..<8 { trailer |= UInt64(ikey[ikey.count - 8 + i]) << (8 * UInt64(i)) }
                let h = Hit(seq: trailer >> 8, deleted: (trailer & 0xff) == 0, value: value)
                if h.seq >= (best?.seq ?? 0) { best = h }
            }
        }
        return best
    }

    static func readBlock(_ d: [UInt8], offset: Int, size: Int) -> [UInt8]? {
        guard offset >= 0, size >= 0, offset + size + 5 <= d.count else { return nil }
        let raw = Array(d[offset..<offset + size])
        switch d[offset + size] {
        case 0: return raw
        case 1: return snappy(raw)
        default: return nil
        }
    }

    static func entries(_ b: [UInt8]) -> [([UInt8], [UInt8])] {
        guard b.count >= 4 else { return [] }
        let n = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24
        let end = b.count - 4 * (n + 1)
        guard end >= 0 else { return [] }
        var out: [([UInt8], [UInt8])] = []
        var p = 0
        var last = [UInt8]()
        while p < end {
            guard let shared = varint(b, &p), let nonShared = varint(b, &p), let vlen = varint(b, &p),
                  shared <= last.count, p + nonShared + vlen <= end else { break }
            let k = Array(last[0..<shared]) + Array(b[p..<p + nonShared]); p += nonShared
            let v = Array(b[p..<p + vlen]); p += vlen
            out.append((k, v)); last = k
        }
        return out
    }

    // MARK: Snappy-Entpacker (Rohformat, wie in LevelDB)
    static func snappy(_ s: [UInt8]) -> [UInt8]? {
        var i = 0
        guard let n = varint(s, &i), n < 64 << 20 else { return nil }
        var out = [UInt8](); out.reserveCapacity(n)
        while i < s.count {
            let tag = s[i]; i += 1
            var len = 0, off = 0
            switch tag & 3 {
            case 0:
                len = Int(tag >> 2)
                if len >= 60 {
                    let extra = len - 59
                    guard i + extra <= s.count else { return nil }
                    len = 0
                    for k in 0..<extra { len |= Int(s[i + k]) << (8 * k) }
                    i += extra
                }
                len += 1
                guard i + len <= s.count else { return nil }
                out.append(contentsOf: s[i..<i + len]); i += len
                continue
            case 1:
                guard i < s.count else { return nil }
                len = Int((tag >> 2) & 7) + 4; off = Int(tag >> 5) << 8 | Int(s[i]); i += 1
            case 2:
                guard i + 2 <= s.count else { return nil }
                len = Int(tag >> 2) + 1; off = Int(s[i]) | Int(s[i + 1]) << 8; i += 2
            default:
                guard i + 4 <= s.count else { return nil }
                len = Int(tag >> 2) + 1
                off = Int(s[i]) | Int(s[i + 1]) << 8 | Int(s[i + 2]) << 16 | Int(s[i + 3]) << 24; i += 4
            }
            guard off > 0, off <= out.count else { return nil }
            for _ in 0..<len { out.append(out[out.count - off]) }
        }
        return out.count == n ? out : nil
    }

    static func varint(_ b: [UInt8], _ p: inout Int) -> Int? {
        var r = 0, shift = 0
        while p < b.count, shift <= 28 {
            let c = b[p]; p += 1
            r |= Int(c & 0x7f) << shift
            if c & 0x80 == 0 { return r }
            shift += 7
        }
        return nil
    }

    static func varint64(_ b: [UInt8], _ p: inout Int) -> UInt64? {
        var r: UInt64 = 0, shift: UInt64 = 0
        while p < b.count, shift <= 63 {
            let c = b[p]; p += 1
            r |= UInt64(c & 0x7f) << shift
            if c & 0x80 == 0 { return r }
            shift += 7
        }
        return nil
    }

    /// Local-Storage-Werte von Chromium: erstes Byte 1 = Latin-1, 0 = UTF-16LE.
    static func decodeLocalStorage(_ v: [UInt8]) -> String? {
        guard let first = v.first else { return nil }
        let rest = Data(v.dropFirst())
        switch first {
        case 1: return String(data: rest, encoding: .isoLatin1)
        case 0: return String(data: rest, encoding: .utf16LittleEndian)
        default: return String(data: Data(v), encoding: .utf8)
        }
    }
}

/// Liest die als ungelesen markierten Desktop-Sessions (blauer Punkt in der Seitenleiste).
final class UnreadMarks {
    enum Status: Equatable { case ok, unreadable(String) }
    private let dir: URL
    private let key: [UInt8] = Array("_https://claude.ai".utf8) + [0, 1] + Array("epitaxy-unread-v1".utf8)
    private var tableCache: [String: LevelDB.Hit?] = [:]
    private var lastSignature = ""
    private(set) var explicit: [String] = []
    private(set) var auto: Set<String> = []      // blauer Punkt, von der App gesetzt (enthaelt auch Routinen)
    private(set) var loaded = false              // mindestens einmal erfolgreich gelesen
    private(set) var status: Status = .ok

    init() {
        dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/Local Storage/leveldb")
    }

    /// true, wenn sich etwas geaendert hat.
    @discardableResult
    func refresh() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return set([], .ok) }   // keine Desktop-App installiert
        // Nur neu lesen, wenn sich Dateien geaendert haben.
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".log") || $0.hasSuffix(".ldb") }.sorted()
        let sig = names.map { n -> String in
            let a = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(n).path)
            return "\(n):\((a?[.size] as? Int) ?? 0):\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|")
        if sig == lastSignature { return false }
        do {
            guard let raw = try LevelDB.latest(dir: dir, key: key, tableCache: &tableCache) else {
                lastSignature = sig
                return set([], .unreadable("Ungelesen-Speicher der Desktop-App nicht gefunden"))
            }
            guard let text = LevelDB.decodeLocalStorage(raw), let data = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let state = obj["state"] as? [String: Any] else {
                lastSignature = sig
                return set(explicit, .unreadable("Ungelesen-Speicher hat ein neues Format"))
            }
            lastSignature = sig
            guard let ids = state["explicitUnreadIds"] as? [String] else {
                return set(explicit, .unreadable("Feld für markierte Chats fehlt"))
            }
            let autoIds = Set((state["unreadIds"] as? [String]) ?? [])
            let autoChanged = autoIds != auto
            auto = autoIds
            loaded = true
            return set(ids, .ok) || autoChanged
        } catch {
            // Datei gerade in Bearbeitung (Kompaktierung): beim naechsten Durchlauf erneut.
            return false
        }
    }

    private func set(_ ids: [String], _ st: Status) -> Bool {
        let changed = ids != explicit || st != status
        explicit = ids; status = st
        return changed
    }
}
