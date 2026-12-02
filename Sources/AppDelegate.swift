import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, DeckBridgeDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem?
    private var full: DeckWindowController!
    private var mini: DeckWindowController?
    private var hotKey: HotKey?
    private let store = Store()
    private var log: EventLog!
    private let meta = DesktopMetadata()
    private let marks = UnreadMarks()
    private let cloud = CloudSessions()
    private var cloudRead: [String: TimeInterval] = [:]   // im Deck angeklickte Cloud-Kacheln, bis die App nachzieht
    private var locallyRead: [String: TimeInterval] = [:]   // im Deck angeklickte Ungelesen-Kacheln
    private var config: Config!
    private var tick: Timer?
    private var renderWork: DispatchWorkItem?
    private var lastRenderedJSON = ""
    private var notificationsReady = false
    private var signalSources: [DispatchSourceSignal] = []
    private var uiURL: URL!
    private var promoOn = false

    let deckDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-deck")
    var configURL: URL { deckDir.appendingPathComponent("config.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: deckDir, withIntermediateDirectories: true)
        config = Config.load(from: configURL)

        guard let ui = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "ui") else {
            fatalError("ui/index.html fehlt im Bundle")
        }
        uiURL = ui
        full = DeckWindowController(mode: .full, width: CGFloat(config.width), uiURL: ui, anchor: nil)
        full.delegate = self
        full.eval("Deck.config(\(configJSON()))")
        setupMini()

        if config.menuBarIcon { setupStatusItem() }
        setupNotifications()

        store.onChange = { [weak self] in self?.scheduleRender() }
        store.onFinished = { [weak self] s in self?.notifyFinished(s) }
        log = EventLog(dir: deckDir, store: store)
        log.start()

        registerHotKey()
        marks.refresh()
        // Alle 2 Sekunden: Prozesse, Titel, "angesehen" und blauer Punkt der App (alles nur Datei-Stat, sehr billig).
        tick = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in self?.housekeeping() }
        housekeeping()
        scheduleRender(force: true)
        installSignals()
    }

    private func setupMini() {
        guard config.mini else { mini?.hide(); mini = nil; return }
        if mini == nil {
            let anchor = config.miniAnchor.flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
            let m = DeckWindowController(mode: .mini, width: CGFloat(config.miniWidth + 24), uiURL: uiURL, anchor: anchor)
            m.delegate = self
            m.onMoved = { [weak self] p in
                guard let self = self else { return }
                self.config.miniAnchor = [p.x, p.y]
                self.config.save(to: self.configURL)
            }
            m.handle?.onClick = { [weak m] in m?.eval("Deck.toggleCollapse()") }
            m.handle?.onMenu = { [weak self] ev in self?.showContextMenu(ev) }
            mini = m
        }
        mini?.eval("Deck.config(\(configJSON()))")
        mini?.show()
    }

    private func registerHotKey() {
        hotKey = nil
        hotKey = HotKey(spec: config.hotkey) { [weak self] in self?.full.toggle() }
        if hotKey == nil { NSLog("Session Deck: Hotkey '%@' konnte nicht registriert werden", config.hotkey) }
    }

    // MARK: Signale: USR1 oeffnet das grosse Deck, USR2 schreibt Screenshots
    private func installSignals() {
        for sig in [SIGUSR1, SIGUSR2] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                guard let self = self else { return }
                if sig == SIGUSR1 { if !self.full.isVisible { self.full.show() } }
                else {
                    self.full.snapshot(to: self.deckDir.appendingPathComponent("snapshot.png"))
                    self.mini?.snapshot(to: self.deckDir.appendingPathComponent("snapshot-mini.png"))
                }
            }
            src.resume()
            signalSources.append(src)
        }
    }

    // MARK: Menue (Rechtsklick am Widget oder Menueleiste)
    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Großes Deck öffnen (\(HotKey.pretty(config.hotkey)))", action: #selector(openDeck), keyEquivalent: "")
        menu.addItem(withTitle: config.mini ? "Mini-Widget ausblenden" : "Mini-Widget einblenden", action: #selector(toggleMini), keyEquivalent: "")
        menu.addItem(withTitle: "Widget-Position zurücksetzen", action: #selector(resetMiniPosition), keyEquivalent: "")
        menu.addItem(withTitle: config.menuBarIcon ? "Symbol in der Menüleiste ausblenden" : "Symbol in der Menüleiste zeigen", action: #selector(toggleMenuBar), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Ordner ~/.claude-deck öffnen", action: #selector(openFolder), keyEquivalent: "")
        menu.addItem(withTitle: "Konfiguration neu laden", action: #selector(reloadConfig), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Claude Monitoring beenden", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        return menu
    }

    private func showContextMenu(_ event: NSEvent) {
        guard let view = mini?.handle else { return }
        NSMenu.popUpContextMenu(buildMenu(), with: event, for: view)
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = item.button {
            b.image = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "Claude Monitoring")
            b.image?.isTemplate = true
            b.imagePosition = .imageLeading
            b.target = self
            b.action = #selector(statusClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusTitle()
    }

    @objc private func statusClicked(_ sender: Any?) {
        guard let item = statusItem else { return }
        if let ev = NSApp.currentEvent, ev.type == .rightMouseUp {
            item.menu = buildMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            full.toggle()
        }
    }

    @objc private func openDeck() { full.show() }
    @objc private func openFolder() { NSWorkspace.shared.open(deckDir) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func toggleMini() {
        config.mini.toggle(); config.save(to: configURL); setupMini()
    }
    @objc private func resetMiniPosition() {
        config.miniAnchor = nil; config.save(to: configURL)
        mini?.hide(); mini = nil; setupMini(); scheduleRender(force: true)
    }
    @objc private func toggleMenuBar() {
        config.menuBarIcon.toggle(); config.save(to: configURL)
        if config.menuBarIcon { setupStatusItem() } else if let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
    }
    @objc private func reloadConfig() {
        config = Config.load(from: configURL)
        registerHotKey()
        full.eval("Deck.config(\(configJSON()))")
        setupMini()
        scheduleRender(force: true)
    }

    private func updateStatusTitle() {
        guard let item = statusItem else { return }
        let list = Array(store.sessions.values)
        let needsYou = list.filter { !$0.acknowledged && ($0.phase == .question || $0.phase == .permission || $0.phase == .error) }.count
        let done = list.filter { !$0.acknowledged && $0.phase == .done }.count
        let working = list.filter { $0.phase == .working && $0.processAlive && $0.attended }.count
        var parts: [String] = []
        if needsYou > 0 { parts.append("\(needsYou)?") }
        if done > 0 { parts.append("\(done)✓") }
        if working > 0 { parts.append("\(working)…") }
        item.button?.title = parts.isEmpty ? "" : " " + parts.joined(separator: " ")
    }

    // MARK: Rendern
    private func scheduleRender(force: Bool = false) {
        renderWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.render(force: force) }
        renderWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: w)
    }

    private func render(force: Bool) {
        updateStatusTitle()
        let now = Date().timeIntervalSince1970
        let marked = Set(marks.explicit)
        var covered = Set<String>()
        var list = store.sessions.values.map { s -> [String: Any] in
            var d: [String: Any] = [
                "id": s.id, "title": s.displayTitle, "project": s.project, "phase": s.phase.rawValue,
                "activity": s.activity ?? "", "detail": s.detail ?? "", "startedAt": s.startedAt,
                "turnStartedAt": s.turnStartedAt ?? 0, "finishedAt": s.finishedAt ?? 0, "lastEventAt": s.lastEventAt,
                "toolCount": s.toolCount, "subagents": s.subagents, "acknowledged": s.acknowledged,
                "alive": s.processAlive, "attended": s.attended, "desktop": s.isDesktop,
                "source": AppDelegate.sourceName(s),
                "renamed": s.customTitle != nil,
                "marked": s.hostId.map { marked.contains($0) } ?? false,
                // Blauer Punkt zaehlt nur, solange du den Chat weder abgehakt noch in den letzten 90 s angesehen hast
                // (die App loescht den Punkt bis zu einer Minute verspaetet).
                "unread": (s.hostId.map { marks.auto.contains($0) } ?? false) && !s.acknowledged
                    && !((s.lastSeenFocusMs ?? 0) / 1000 > now - 90),
            ]
            if let h = s.hostId, marked.contains(h) { covered.insert(h) }
            if let p = s.progress { d["progress"] = ["done": p.done, "total": p.total, "current": p.current ?? ""] }
            return d
        }
        // Als ungelesen markierte Chats ohne laufende Session: eigene Kachel aus den Desktop-Metadaten.
        // Dazu ungelesene Chats der Claude-App (blauer Punkt), ohne Routinen und nicht aelter als unreadMaxDays.
        var extra: [(String, Bool)] = marks.explicit.filter { !covered.contains($0) }.map { ($0, true) }
        let hostsInStore = Set(store.sessions.values.compactMap { $0.hostId })
        for host in marks.auto where !covered.contains(host) && !hostsInStore.contains(host) && !marked.contains(host) { extra.append((host, false)) }
        for (host, isExplicit) in extra {
            if locallyRead[host] != nil { continue }   // gerade angeklickt, die App zieht den Punkt noch nach
            guard let m = meta.read(hostId: host), !m.isArchived else { continue }
            let at = (m.lastActivityMs ?? 0) / 1000
            if !isExplicit && (m.isRoutine || now - at > Double(config.unreadMaxDays) * 86400) { continue }
            // In der App angesehen, nachdem zuletzt etwas passiert ist: gelesen, auch wenn der Punkt noch nachhaengt.
            if !isExplicit, let f = m.lastFocusedMs, f / 1000 > at + 1 || f / 1000 > now - 90 { continue }
            list.append([
                "id": "mark:\(host)", "title": (m.title?.isEmpty == false ? m.title! : "Chat ohne Titel"), "project": "", "phase": isExplicit ? "marked" : "unread",
                "activity": "", "detail": "", "startedAt": at, "turnStartedAt": 0, "finishedAt": 0, "lastEventAt": at,
                "toolCount": 0, "subagents": 0, "acknowledged": false, "alive": false, "attended": true, "desktop": true,
                "source": "Desktop", "renamed": false, "marked": isExplicit, "unread": !isExplicit,
            ])
        }
        // Cloud-Sessions aus dem Zwischenspeicher der Claude-App. "Arbeitet" nur bei frischem Stand,
        // fertig und Rueckfrage bis gelesen. Routinen bleiben draussen.
        let cloudFresh = now - cloud.dataUpdatedAt < 15 * 60
        for c in cloud.sessions where !c.isRoutine && cloudRead[c.id] == nil {
            let kind = c.kind
            if kind == .working { if !cloudFresh { continue } } else if !c.unread { continue }
            let phase: String
            switch kind { case .working: phase = "working"; case .question: phase = "question"; case .error: phase = "error"; case .done: phase = "done" }
            list.append([
                "id": "cloud:\(c.id)", "title": c.title, "project": c.repo.split(separator: "/").last.map(String.init) ?? "",
                "phase": phase, "activity": kind == .working ? "Arbeitet in der Cloud" : "", "detail": "",
                "startedAt": c.updatedAt, "turnStartedAt": c.updatedAt, "finishedAt": kind == .working ? 0 : c.updatedAt, "lastEventAt": c.updatedAt,
                "toolCount": 0, "subagents": 0, "acknowledged": false, "alive": kind == .working, "attended": true, "desktop": false,
                "source": "Cloud", "renamed": false, "marked": false, "unread": false, "cloud": true,
            ])
        }
        var payload: [String: Any] = ["now": now, "sessions": list]
        if promoOn { payload["promo"] = true }
        if case .unreadable(let why) = marks.status { payload["warning"] = why }
        else if case .unreadable(let why) = cloud.status { payload["warning"] = why }
        guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
        if !force && json == lastRenderedJSON { return }
        lastRenderedJSON = json
        full.render(json)
        mini?.render(json)
    }

    static func sourceName(_ s: Session) -> String {
        if s.isDesktop { return "Desktop" }
        switch s.env["term"] ?? "" {
        case "Apple_Terminal": return "Terminal"
        case "iTerm.app": return "iTerm"
        case "vscode":
            let b = s.env["bundle"] ?? ""
            if b.contains("todesktop") { return "Cursor" }
            if b.contains("windsurf") { return "Windsurf" }
            return "VS Code"
        case "WarpTerminal": return "Warp"
        case "ghostty": return "Ghostty"
        case "tmux": return "tmux"
        case "": return (s.env["tty"] ?? "").isEmpty ? "Hintergrund" : "Terminal"
        default: return s.env["term"]!
        }
    }

    private func configJSON() -> String {
        let d: [String: Any] = ["hotkey": HotKey.pretty(config.hotkey), "theme": config.theme, "showBackground": config.showBackground,
                                "collapsed": config.miniCollapsed, "mini": config.mini]
        let data = try! JSONSerialization.data(withJSONObject: d)
        return String(data: data, encoding: .utf8)!
    }

    // MARK: Pflege: Prozesse pruefen, Desktop-Titel lesen, alte Eintraege entfernen
    private func housekeeping() {
        let now = Date().timeIntervalSince1970
        // Zuerst den blauen Punkt der Claude-App lesen, damit die Sessions unten damit abgeglichen werden.
        var changed = marks.refresh()
        if cloud.refresh() { changed = true }
        // Angeklickte Cloud-Kacheln vergessen, sobald die App sie als gelesen fuehrt (oder nach 10 Minuten).
        for (id, t) in cloudRead where !(cloud.sessions.first { $0.id == id }?.unread ?? false) || now - t > 600 {
            cloudRead.removeValue(forKey: id)
        }
        // Lokal ausgeblendete Kacheln vergessen, sobald die App den Punkt geloescht hat (oder nach 10 Minuten).
        for (host, t) in locallyRead where (!marks.auto.contains(host) && !marks.explicit.contains(host)) || now - t > 600 {
            locallyRead.removeValue(forKey: host)
        }
        let p = promoVisible(now)
        if p != promoOn { promoOn = p; changed = true }
        for s in store.sessions.values {
            if s.pid > 0 && s.processAlive {
                let alive = kill(pid_t(s.pid), 0) == 0 || errno == EPERM
                if !alive { store.setAlive(s.id, false); changed = true }
                // Sessions, die vor der Installation starteten, haben keine Umgebung im Event: vom Prozess nachlesen.
                if alive, s.env["probed"] == nil, s.env["entry"] == nil, s.env["bundle"] == nil {
                    store.setEnv(s.id, ProcessEnv.read(pid: s.pid)); changed = true
                }
            }
            if let host = s.hostId, let m = meta.read(hostId: host) {
                // Geerbte Host-ID (z. B. `claude -p` aus einer Desktop-Session heraus): nicht dieser Session zuordnen.
                if let cli = m.cliSessionId, cli != s.id, !(m.priorCliSessionIds.contains(s.id)) {
                    store.detachHost(s.id); changed = true; continue
                }
                let before = store.sessions[s.id]
                let unread: Bool? = marks.loaded ? (marks.auto.contains(host) || marks.explicit.contains(host)) : nil
                store.updateMeta(s.id, title: m.title, focusMs: m.lastFocusedMs, archived: m.isArchived, appUnread: unread, routine: m.isRoutine)
                if let a = before, let b = store.sessions[s.id] {
                    if a.title != b.title || a.acknowledged != b.acknowledged || a.lastSeenFocusMs != b.lastSeenFocusMs || a.isRoutine != b.isRoutine || a.appUnreadSeen != b.appUnreadSeen { changed = true }
                } else { changed = true }
            }
        }
        let countBefore = store.sessions.count
        store.prune(now: now)
        if store.sessions.count != countBefore { changed = true }
        if changed { log.scheduleSave(); scheduleRender() }
    }

    enum ProcessEnv {
        static let keys: [String: String] = [
            "CLAUDE_CODE_HOST_SESSION_ID": "host", "CLAUDE_CODE_ENTRYPOINT": "entry", "CLAUDE_CODE_SESSION_ATTENDED": "attended",
            "TERM_PROGRAM": "term", "TERM_SESSION_ID": "termsess", "ITERM_SESSION_ID": "iterm", "TMUX_PANE": "tmux", "__CFBundleIdentifier": "bundle",
        ]
        static func read(pid: Int) -> [String: String] {
            var env: [String: String] = ["probed": "1"]
            if let out = run(["/bin/ps", "-E", "-o", "command=", "-p", "\(pid)"]) {
                for part in out.split(separator: " ") {
                    guard let eq = part.firstIndex(of: "=") else { continue }
                    let k = String(part[part.startIndex..<eq]); let v = String(part[part.index(after: eq)...])
                    if let short = keys[k], !v.isEmpty { env[short] = v }
                }
            }
            if let tty = run(["/bin/ps", "-o", "tty=", "-p", "\(pid)"])?.trimmingCharacters(in: .whitespacesAndNewlines), !tty.isEmpty, tty != "??" {
                env["tty"] = "/dev/" + tty
            }
            return env
        }
        private static func run(_ args: [String]) -> String? {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = nil
            do { try p.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(data: data, encoding: .utf8)
        }
    }

    // MARK: Benachrichtigungen
    private func setupNotifications() {
        guard config.notify, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] ok, _ in
            DispatchQueue.main.async { self?.notificationsReady = ok }
        }
    }

    private func notifyFinished(_ s: Session) {
        guard notificationsReady, s.attended else { return }
        let content = UNMutableNotificationContent()
        content.title = s.phase == .question ? "Rückfrage: \(s.displayTitle)" : "Fertig: \(s.displayTitle)"
        content.body = s.detail ?? (s.phase == .question ? "Claude wartet auf deine Antwort." : "Das Ergebnis liegt vor.")
        if config.notifySound { content.sound = .default }
        content.userInfo = ["sid": s.id]
        let req = UNNotificationRequest(identifier: "deck-\(s.id)-\(Int(s.finishedAt ?? 0))", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let sid = response.notification.request.content.userInfo["sid"] as? String, let s = store.sessions[sid] {
            _ = Jump.to(s)
            store.acknowledge(sid)
            scheduleRender()
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    // MARK: Aktionen aus der Oberflaeche
    func bridge(_ action: String, payload: [String: Any], from: DeckWindowController) {
        let sid = payload["id"] as? String ?? ""
        switch action {
        case "jump":
            if sid.hasPrefix("cloud:") {
                // In der Desktop-App, wenn installiert (sie kennt die Route code/<id>), sonst im Browser.
                let id = String(sid.dropFirst(6))
                if from.mode == .full { full.hide() }
                if let app = URL(string: "claude://claude.ai/code/\(id)"), NSWorkspace.shared.urlForApplication(toOpen: app) != nil {
                    NSWorkspace.shared.open(app)
                } else if let url = URL(string: "https://claude.ai/code/\(id)") {
                    NSWorkspace.shared.open(url)
                }
                cloudRead[id] = Date().timeIntervalSince1970
                scheduleRender(force: true)
                return
            }
            if sid.hasPrefix("mark:"), let url = URL(string: "claude://claude.ai/epitaxy/\(sid.dropFirst(5))") {
                if from.mode == .full { full.hide() }
                NSWorkspace.shared.open(url)
                // Sofort ausblenden, nicht warten, bis die App ihren blauen Punkt nach bis zu einer Minute loescht.
                locallyRead[String(sid.dropFirst(5))] = Date().timeIntervalSince1970
                scheduleRender(force: true)
                return
            }
            guard let s = store.sessions[sid] else { return }
            if from.mode == .full { full.hide() }
            if let err = Jump.to(s) {
                from.eval("Deck.toast(\(jsString(err)))")
                if from.mode == .full { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.full.show() } }
            } else {
                store.acknowledge(sid)
                log.scheduleSave()
                scheduleRender(force: true)
            }
        case "ack":
            if sid.hasPrefix("cloud:") { cloudRead[String(sid.dropFirst(6))] = Date().timeIntervalSince1970; scheduleRender(force: true); return }
            store.acknowledge(sid); log.scheduleSave(); scheduleRender(force: true)
        case "remove":
            if sid.hasPrefix("cloud:") { cloudRead[String(sid.dropFirst(6))] = Date().timeIntervalSince1970; scheduleRender(force: true); return }
            store.remove(sid); log.scheduleSave(); scheduleRender(force: true)
        case "rename":
            store.rename(sid, (payload["title"] as? String) ?? ""); log.scheduleSave(); scheduleRender(force: true)
        case "collapsed":
            config.miniCollapsed = (payload["value"] as? Bool) ?? false; config.save(to: configURL)
        case "menu":
            if let ev = NSApp.currentEvent, let view = from.webView as NSView? { NSMenu.popUpContextMenu(buildMenu(), with: ev, for: view) }
        case "open-full":
            full.show()
        case "promo":
            let now = Date().timeIntervalSince1970
            let opened = (payload["act"] as? String) == "open"
            if opened, let url = URL(string: AppDelegate.promoURL) { NSWorkspace.shared.open(url) }
            config.promoShownAt = nil
            config.promoNextAt = now + (opened ? 14 : 7) * 86400
            config.save(to: configURL)
            promoOn = false
            scheduleRender(force: true)
        case "hide":
            if from.mode == .full { full.hide() }
        case "quit":
            NSApp.terminate(nil)
        default:
            break
        }
    }

    // MARK: Hinweis-Kachel von Raving Fans
    // Nur wenn der Build CMPromo setzt (oeffentliche Version) und config.promo nicht aus ist.
    // Erstmals nach einem Tag, dann 30 Minuten sichtbar. Ohne Reaktion wieder nach 3 Tagen,
    // nach Wegklicken nach 7, nach Klick auf den Link nach 14 Tagen.
    static let promoURL = "https://raving-fans.de/?utm_source=claude-monitoring&utm_medium=widget"

    private func promoVisible(_ now: Double) -> Bool {
        guard (Bundle.main.object(forInfoDictionaryKey: "CMPromo") as? Bool) == true, config.promo else { return false }
        guard let next = config.promoNextAt else {
            config.promoNextAt = now + 86400; config.save(to: configURL); return false
        }
        if let shown = config.promoShownAt {
            if now - shown < 1800 { return true }
            config.promoShownAt = nil; config.promoNextAt = now + 3 * 86400; config.save(to: configURL); return false
        }
        if now >= next { config.promoShownAt = now; config.save(to: configURL); return true }
        return false
    }

    private func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let arr = String(data: data, encoding: .utf8)!
        return String(arr.dropFirst().dropLast())
    }
}
