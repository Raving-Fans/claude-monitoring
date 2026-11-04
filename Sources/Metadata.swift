import Foundation

/// Liest Titel und Fokus-Zeit einer Desktop-Session aus den Metadaten der Claude-Desktop-App.
/// Pfad: ~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<id>.json
struct DesktopMeta {
    var title: String?
    var lastFocusedMs: Double?
    var isArchived: Bool
    var cliSessionId: String?
    var priorCliSessionIds: [String] = []
    var lastActivityMs: Double?
    var isRoutine: Bool = false     // Lauf einer geplanten Aufgabe
}

final class DesktopMetadata {
    private let root: URL
    private var pathCache: [String: URL] = [:]
    private var metaCache: [String: (Date, DesktopMeta)] = [:]   // nur neu lesen, wenn die Datei sich geaendert hat

    init() {
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    func read(hostId: String) -> DesktopMeta? {
        guard let url = locate(hostId: hostId) else { return nil }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
        if let (t, m) = metaCache[hostId], t == mtime { return m }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let meta = DesktopMeta(
            title: obj["title"] as? String,
            lastFocusedMs: obj["lastFocusedAt"] as? Double,
            isArchived: (obj["isArchived"] as? Bool) ?? false,
            cliSessionId: obj["cliSessionId"] as? String,
            priorCliSessionIds: (obj["priorCliSessionIds"] as? [String]) ?? [],
            lastActivityMs: obj["lastActivityAt"] as? Double,
            isRoutine: (obj["scheduledTaskId"] as? String).map { !$0.isEmpty } ?? false
        )
        metaCache[hostId] = (mtime, meta)
        return meta
    }

    private func locate(hostId: String) -> URL? {
        if let c = pathCache[hostId], FileManager.default.fileExists(atPath: c.path) { return c }
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        for acc in accounts {
            guard let orgs = try? fm.contentsOfDirectory(at: acc, includingPropertiesForKeys: nil) else { continue }
            for org in orgs {
                let candidate = org.appendingPathComponent("\(hostId).json")
                if fm.fileExists(atPath: candidate.path) { pathCache[hostId] = candidate; return candidate }
            }
        }
        return nil
    }
}
