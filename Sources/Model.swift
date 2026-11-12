import Foundation

enum Phase: String, Codable {
    case idle        // gestartet, wartet auf Prompt
    case working     // Claude arbeitet
    case question    // Claude hat eine Rueckfrage (AskUserQuestion oder wrap_up mit Frage)
    case permission  // wartet auf Freigabe
    case done        // fertig, Ergebnis liegt vor
    case error       // Turn mit Fehler abgebrochen
    case ended       // Prozess weg oder SessionEnd
}

struct PlanProgress: Codable, Equatable {
    var done: Int
    var total: Int
    var current: String?
}

struct Session: Codable {
    var id: String
    var pid: Int
    var cwd: String
    var title: String?          // Titel aus Desktop-App oder session_title
    var customTitle: String?    // vom Nutzer im Deck vergeben
    var firstPrompt: String?
    var lastPrompt: String?
    var phase: Phase = .idle
    var activity: String?       // kurze Taetigkeit, z. B. "Liest hook.sh"
    var detail: String?         // Rueckfrage, Freigabe-Text, Ergebnis-Auszug
    var startedAt: TimeInterval
    var turnStartedAt: TimeInterval?
    var finishedAt: TimeInterval?
    var lastEventAt: TimeInterval
    var toolCount: Int = 0
    var progress: PlanProgress?
    var subagents: Int = 0
    var env: [String: String] = [:]
    var acknowledged: Bool = false
    var processAlive: Bool = true
    var pendingAsk: String?     // ask aus wrap_up, bis Stop kommt
    var lastSeenFocusMs: Double?
    var appUnreadSeen: Bool?    // stand schon mit blauem Punkt in der Claude-App
    var isRoutine: Bool?        // Lauf einer geplanten Aufgabe (laut Claude-App), gehoert nicht ins Widget

    /// Ergebnis liegt vor und wurde noch nicht angesehen.
    var isOpenResult: Bool { isRoutine != true && !acknowledged && (phase == .done || phase == .question || phase == .error) }

    var hostId: String? { env["host"] }
    var isDesktop: Bool { env["entry"] == "claude-desktop" || hostId != nil }
    /// Laeuft die Session fuer einen Menschen vor dem Bildschirm (sonst Routine/Cron)?
    var attended: Bool {
        // Geplante Aufgaben melden sich auch als "jemand sitzt davor", sind aber Hintergrund.
        if isRoutine == true { return false }
        if env["attended"] == "1" { return true }
        if let tty = env["tty"], !tty.isEmpty { return true }
        if isDesktop { return env["attended"] != nil ? env["attended"] == "1" : lastSeenFocusMs != nil }
        return false
    }
    var displayTitle: String {
        if let c = customTitle, !c.isEmpty { return c }
        if let t = title, !t.isEmpty { return t }
        if let p = firstPrompt, !p.isEmpty { return Session.shorten(p, 70) }
        return (cwd as NSString).lastPathComponent
    }
    var project: String { (cwd as NSString).lastPathComponent }

    static func shorten(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if t.count <= n { return t }
        return String(t.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

struct Event {
    let raw: [String: Any]
    var ts: TimeInterval { (raw["ts"] as? Double) ?? Date().timeIntervalSince1970 }
    var pid: Int { (raw["pid"] as? Int) ?? 0 }
    var sid: String? { raw["sid"] as? String }
    var ev: String { (raw["ev"] as? String) ?? "" }
    var cwd: String { (raw["cwd"] as? String) ?? "" }
    var tool: String? { raw["tool"] as? String }
    var input: [String: Any] { (raw["input"] as? [String: Any]) ?? [:] }
    var env: [String: String]? {
        guard let e = raw["env"] as? [String: Any] else { return nil }
        var out: [String: String] = [:]
        for (k, v) in e { out[k] = "\(v)" }
        return out
    }
    func str(_ k: String) -> String? { raw[k] as? String }
}

/// Reduziert Hook-Events auf den Zustand aller Sessions.
final class Store {
    private(set) var sessions: [String: Session] = [:]
    var onChange: (() -> Void)?
    var onFinished: ((Session) -> Void)?   // fuer Benachrichtigungen
    var replaying = false                  // beim Nachlesen alter Events keine Meldungen

    func apply(_ e: Event) {
        guard let sid = e.sid, !sid.isEmpty else { return }
        var s = sessions[sid] ?? Session(id: sid, pid: e.pid, cwd: e.cwd, startedAt: e.ts, lastEventAt: e.ts)
        s.lastEventAt = e.ts
        if e.pid > 0 { s.pid = e.pid }
        if !e.cwd.isEmpty { s.cwd = e.cwd }
        if let env = e.env {
            // Bei Session-Start zaehlt nur die frische Umgebung, sonst ergaenzen.
            if e.ev == "SessionStart" { s.env = env } else { for (k, v) in env { s.env[k] = v } }
        }
        if let t = e.str("session_title"), !t.isEmpty { s.title = t }
        s.processAlive = true

        switch e.ev {
        case "SessionStart":
            // Ein Fortsetzen (z. B. Chat in der App angeklickt) aendert nichts am Ergebnis:
            // Fertig, Rueckfrage und Fehler bleiben stehen, bis du sie angesehen hast.
            if s.phase == .ended || s.phase == .working || s.phase == .permission { s.phase = .idle }
            if s.phase == .idle { s.activity = e.str("source") == "resume" ? "Fortgesetzt" : "Gestartet" }
        case "UserPromptSubmit":
            let p = e.str("prompt") ?? ""
            if s.firstPrompt == nil, !p.isEmpty, !p.hasPrefix("<") { s.firstPrompt = p }
            s.lastPrompt = p
            s.phase = .working
            s.activity = "Denkt nach"
            s.detail = nil
            s.pendingAsk = nil
            s.turnStartedAt = e.ts
            s.finishedAt = nil
            s.toolCount = 0
            s.progress = nil
            s.acknowledged = false
        case "PreToolUse":
            s.toolCount += 1
            let tool = e.tool ?? ""
            if tool == "AskUserQuestion" {
                s.phase = .question
                let qs = (e.input["questions"] as? [[String: Any]]) ?? []
                s.detail = qs.compactMap { $0["question"] as? String }.joined(separator: " · ")
                s.activity = "Rückfrage"
            } else {
                if s.phase != .working { s.phase = .working }
                s.activity = Store.activityLabel(tool: tool, input: e.input, mcp: e.str("mcp"))
                if tool.hasSuffix("update_plan") || tool == "TodoWrite" {
                    if let p = Store.progress(from: e.input) { s.progress = p }
                }
                if tool.hasSuffix("wrap_up") {
                    s.pendingAsk = (e.input["ask"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let r = e.input["recap"] as? String, !r.isEmpty { s.detail = r }
                }
            }
        case "PermissionRequest":
            s.phase = .permission
            s.activity = "Freigabe nötig"
            s.detail = Store.permissionText(tool: e.tool ?? "", input: e.input)
        case "Notification":
            let type = e.str("ntype") ?? ""
            if type == "permission_prompt" || type == "elicitation_dialog" || type == "elicitation_url_dialog" || type == "agent_needs_input" {
                if s.phase == .working || s.phase == .idle {
                    s.phase = .permission
                    s.activity = type == "agent_needs_input" ? "Braucht dich" : "Freigabe nötig"
                    s.detail = e.str("message")
                }
            }
        case "PostToolUse", "PostToolUseFailure":
            if s.phase == .permission || s.phase == .question { s.phase = .working; s.activity = "Arbeitet weiter"; s.detail = nil }
            if e.ev == "PostToolUseFailure", let err = e.str("error") { s.activity = "Fehler bei \(Store.toolName(e.tool ?? "")): \(Session.shorten(err, 60))" }
        case "SubagentStart":
            s.subagents += 1
        case "SubagentStop":
            s.subagents = max(0, s.subagents - 1)
        case "PreCompact":
            s.activity = "Komprimiert den Kontext"
        case "PostCompact":
            s.activity = "Kontext komprimiert"
        case "Stop":
            let last = e.str("last") ?? ""
            let wasWorking = s.phase == .working || s.phase == .question || s.phase == .permission
            s.finishedAt = e.ts
            s.subagents = 0
            if let ask = s.pendingAsk {
                s.phase = .question
                s.activity = "Rückfrage"
                s.detail = ask
            } else if Store.looksLikeQuestion(last) {
                s.phase = .question
                s.activity = "Rückfrage"
                s.detail = Store.lastSentence(last)
            } else {
                s.phase = .done
                s.activity = "Fertig"
                if !last.isEmpty { s.detail = Session.shorten(last, 220) }
            }
            if wasWorking && !replaying { onFinished?(s) }
        case "StopFailure":
            s.phase = .error
            s.finishedAt = e.ts
            s.activity = "Abgebrochen: \(e.str("error") ?? "Fehler")"
            s.detail = e.str("last")
        case "SessionEnd":
            // Prozess ist weg (auch wenn nur die Claude-App beendet wurde). Ein offenes Ergebnis bleibt.
            s.processAlive = false
            if !(s.phase == .done || s.phase == .question || s.phase == .error) {
                s.phase = .ended
                s.activity = "Beendet"
            }
        default:
            break
        }
        sessions[sid] = s
    }

    func setAlive(_ sid: String, _ alive: Bool) {
        guard var s = sessions[sid], s.processAlive != alive else { return }
        s.processAlive = alive
        if !alive, s.phase == .working || s.phase == .idle || s.phase == .permission {
            s.phase = .ended; s.activity = "Beendet"
        }
        sessions[sid] = s
    }

    func acknowledge(_ sid: String) {
        guard var s = sessions[sid] else { return }
        s.acknowledged = true
        sessions[sid] = s
    }

    func rename(_ sid: String, _ title: String) {
        guard var s = sessions[sid] else { return }
        s.customTitle = title.isEmpty ? nil : title
        sessions[sid] = s
    }

    func remove(_ sid: String) { sessions.removeValue(forKey: sid) }

    func setEnv(_ sid: String, _ env: [String: String]) {
        guard var s = sessions[sid] else { return }
        for (k, v) in env where s.env[k] == nil { s.env[k] = v }
        sessions[sid] = s
    }

    func detachHost(_ sid: String) {
        guard var s = sessions[sid] else { return }
        s.env.removeValue(forKey: "host")
        s.env["entry"] = "cli"
        sessions[sid] = s
    }

    /// appUnread: blauer Punkt der Claude-App (nil = unbekannt, z. B. Speicher nicht lesbar).
    func updateMeta(_ sid: String, title: String?, focusMs: Double?, archived: Bool, appUnread: Bool? = nil, routine: Bool? = nil) {
        guard var s = sessions[sid] else { return }
        if archived { sessions.removeValue(forKey: sid); return }
        if let r = routine { s.isRoutine = r }
        if let t = title, !t.isEmpty { s.title = t }
        var seenAfterFinish = false
        if let f = focusMs {
            s.lastSeenFocusMs = f
            if let fin = s.finishedAt, f / 1000.0 > fin + 1.5 { seenAfterFinish = true }
        }
        let hasResult = s.phase == .done || s.phase == .question || s.phase == .error
        // In der App angeschaut, nachdem es fertig war: gilt als gesehen.
        if seenAfterFinish && hasResult { s.acknowledged = true }
        // Gesehen bleibt gesehen bis zum naechsten Prompt. Der blaue Punkt der App kommt bis zu
        // einer Minute verspaetet und darf eine schon abgehakte Kachel nicht zurueckholen.
        if let u = appUnread {
            if u {
                s.appUnreadSeen = true
            } else if s.appUnreadSeen == true {
                // Der blaue Punkt ist weg: in der App gelesen.
                s.appUnreadSeen = false
                if hasResult { s.acknowledged = true }
            }
        }
        sessions[sid] = s
    }

    /// Entfernt Sessions, die niemand mehr braucht. Offene Ergebnisse bleiben bis zu 7 Tage,
    /// auch wenn der Prozess weg ist (Claude-App beendet, Rechner neu gestartet).
    func prune(now: TimeInterval) {
        for (sid, s) in sessions {
            let age = now - s.lastEventAt
            // Routinen: nur waehrend sie laufen interessant, danach nach 10 Minuten weg.
            if s.isRoutine == true {
                if !(s.phase == .working && s.processAlive) && age > 600 { sessions.removeValue(forKey: sid) }
                continue
            }
            if s.isOpenResult { if age > 60 * 60 * 24 * 7 { sessions.removeValue(forKey: sid) }; continue }
            if s.phase == .ended && age > 120 { sessions.removeValue(forKey: sid); continue }
            if s.acknowledged && !s.processAlive { sessions.removeValue(forKey: sid); continue }
            if s.phase == .idle && !s.processAlive { sessions.removeValue(forKey: sid); continue }
            if age > 60 * 60 * 24 { sessions.removeValue(forKey: sid) }
        }
    }

    // MARK: Persistenz
    struct Snapshot: Codable { var offset: UInt64; var sessions: [Session] }
    func snapshot(offset: UInt64) -> Data? {
        try? JSONEncoder().encode(Snapshot(offset: offset, sessions: Array(sessions.values)))
    }
    /// Gibt den gemerkten Datei-Offset zurueck.
    func restore(from data: Data) -> UInt64 {
        guard let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return 0 }
        sessions = Dictionary(uniqueKeysWithValues: snap.sessions.map { ($0.id, $0) })
        return snap.offset
    }

    // MARK: Hilfen
    static func toolName(_ t: String) -> String {
        if t.hasPrefix("mcp__") {
            let parts = t.split(separator: "__").map(String.init)
            return parts.count >= 3 ? parts[2] : t
        }
        return t
    }
    static func mcpServer(_ t: String, _ mcp: String?) -> String {
        if let m = mcp, !m.isEmpty { return m }
        let parts = t.split(separator: "__").map(String.init)
        return parts.count >= 2 ? parts[1] : ""
    }
    static func base(_ path: Any?) -> String {
        guard let p = path as? String, !p.isEmpty else { return "" }
        return (p as NSString).lastPathComponent
    }
    static func activityLabel(tool: String, input: [String: Any], mcp: String?) -> String {
        switch tool {
        case "Read": return join("Liest", base(input["file_path"]))
        case "Glob", "Grep", "LS": return join("Sucht", (input["pattern"] as? String).map { Session.shorten($0, 30) })
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return join("Schreibt", base(input["file_path"]))
        case "Bash": return join("Führt aus", (input["description"] as? String ?? input["command"] as? String).map { Session.shorten($0, 48) })
        case "WebSearch": return join("Recherchiert", (input["query"] as? String).map { Session.shorten($0, 40) })
        case "WebFetch": return join("Liest Webseite", (input["url"] as? String).map { Session.shorten($0.replacingOccurrences(of: "https://", with: ""), 40) })
        case "Agent", "Task": return join("Delegiert", (input["description"] as? String).map { Session.shorten($0, 40) })
        case "Skill": return join("Lädt Skill", input["skill"] as? String)
        case "ToolSearch": return "Sucht Werkzeuge"
        case "TodoWrite": return "Plant"
        case "Workflow": return "Startet Workflow"
        case "Artifact": return "Baut Artefakt"
        default:
            if tool.hasPrefix("mcp__") {
                let server = mcpServer(tool, mcp)
                let name = toolName(tool)
                if server.hasPrefix("ccd_") {
                    if name == "update_plan" { return "Plant" }
                    if name == "wrap_up" { return "Schließt ab" }
                    return "Desktop: \(name.replacingOccurrences(of: "_", with: " "))"
                }
                return "Nutzt \(prettyServer(server)): \(name.replacingOccurrences(of: "_", with: " "))"
            }
            return "Nutzt \(tool)"
        }
    }
    static func prettyServer(_ s: String) -> String {
        if s.range(of: "^[0-9a-f]{8}-", options: .regularExpression) != nil { return "Connector" }
        return s
    }
    static func join(_ a: String, _ b: String?) -> String {
        guard let b = b, !b.isEmpty else { return a }
        return "\(a) · \(b)"
    }
    static func progress(from input: [String: Any]) -> PlanProgress? {
        let items = (input["items"] as? [[String: Any]]) ?? (input["todos"] as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return nil }
        let done = items.filter { ($0["status"] as? String) == "completed" }.count
        let current = items.first { ($0["status"] as? String) == "in_progress" }?["content"] as? String
        return PlanProgress(done: done, total: items.count, current: current)
    }
    static func permissionText(tool: String, input: [String: Any]) -> String {
        switch tool {
        case "Bash": return "Bash: " + Session.shorten((input["command"] as? String) ?? (input["description"] as? String) ?? "", 90)
        case "Edit", "Write", "MultiEdit": return "\(tool): \(base(input["file_path"]))"
        default: return "Freigabe für \(toolName(tool))"
        }
    }
    static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        // Letzter Absatz endet mit Fragezeichen, dann ist es eine Rueckfrage.
        let lastPara = t.components(separatedBy: "\n\n").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? t
        return lastPara.hasSuffix("?")
    }
    static func lastSentence(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastPara = t.components(separatedBy: "\n\n").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? t
        return Session.shorten(lastPara, 220)
    }
}
