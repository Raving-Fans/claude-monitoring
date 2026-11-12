import Foundation

// Tests fuer die Status-Logik (Sources/Model.swift). Aufruf: scripts/test.sh
var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("ok   \(msg)") } else { print("FEHL \(msg)"); failures += 1 }
}
func ev(_ sid: String, _ name: String, _ ts: Double, _ extra: [String: Any] = [:]) -> Event {
    var raw: [String: Any] = ["sid": sid, "ev": name, "ts": ts, "pid": 1, "cwd": "/tmp/x",
                              "env": ["host": "local_\(sid)", "entry": "claude-desktop", "attended": "1"]]
    for (k, v) in extra { raw[k] = v }
    return Event(raw: raw)
}

// 1) Fertig bleibt fertig, wenn die Claude-App beendet und der Chat spaeter angeklickt wird
do {
    let st = Store()
    st.apply(ev("a", "SessionStart", 100, ["source": "startup"]))
    st.apply(ev("a", "UserPromptSubmit", 110, ["prompt": "Mach was"]))
    st.apply(ev("a", "Stop", 200, ["last": "Erledigt."]))
    check(st.sessions["a"]?.phase == .done, "nach Stop: fertig")
    st.apply(ev("a", "SessionEnd", 300, ["reason": "other"]))
    check(st.sessions["a"]?.phase == .done, "App beendet: bleibt fertig")
    check(st.sessions["a"]?.processAlive == false, "App beendet: Prozess als weg markiert")
    st.prune(now: 300 + 3600)
    check(st.sessions["a"] != nil, "eine Stunde spaeter noch da (offenes Ergebnis)")
    st.apply(ev("a", "SessionStart", 5000, ["source": "resume"]))
    check(st.sessions["a"]?.phase == .done, "Chat angeklickt (resume): bleibt fertig, nicht 'wartet auf dich'")
    st.updateMeta("a", title: nil, focusMs: 5001 * 1000, archived: false)
    check(st.sessions["a"]?.acknowledged == true, "nach dem Ansehen: gesehen")
}

// 2) Frisch gestarteter oder angeklickter Chat ohne Ergebnis ist 'idle' (die Oberflaeche blendet ihn aus)
do {
    let st = Store()
    st.apply(ev("b", "SessionStart", 100, ["source": "resume"]))
    check(st.sessions["b"]?.phase == .idle, "resume ohne Vorgeschichte: idle")
    st.setAlive("b", false)
    check(st.sessions["b"]?.phase == .ended, "idle ohne Prozess: beendet")
    st.prune(now: 100 + 300)
    check(st.sessions["b"] == nil, "nach 2 Minuten aufgeraeumt")
}

// 3) Blauer Punkt der Claude-App steuert 'gesehen'
do {
    let st = Store()
    st.apply(ev("c", "UserPromptSubmit", 100, ["prompt": "x"]))
    st.apply(ev("c", "Stop", 200, ["last": "Fertig."]))
    st.updateMeta("c", title: nil, focusMs: 150 * 1000, archived: false, appUnread: false)
    check(st.sessions["c"]?.acknowledged == false, "App noch nicht nachgezogen: bleibt offen")
    st.updateMeta("c", title: nil, focusMs: 150 * 1000, archived: false, appUnread: true)
    check(st.sessions["c"]?.acknowledged == false, "blauer Punkt da: offen")
    st.updateMeta("c", title: nil, focusMs: 150 * 1000, archived: false, appUnread: false)
    check(st.sessions["c"]?.acknowledged == true, "blauer Punkt weg: gesehen")
}

// 4) Gesehen per Fokus, App zieht den Punkt verzoegert nach: nicht wieder aufploppen
do {
    let st = Store()
    st.apply(ev("d", "UserPromptSubmit", 100, ["prompt": "x"]))
    st.apply(ev("d", "Stop", 200, ["last": "Fertig."]))
    st.updateMeta("d", title: nil, focusMs: 210 * 1000, archived: false, appUnread: true)
    check(st.sessions["d"]?.acknowledged == true, "nach Fertig angesehen, Punkt noch da (Verzoegerung): bleibt gesehen")
}

// 4b) Im Deck abgehakt, App hat den blauen Punkt noch (Verzoegerung): bleibt abgehakt
do {
    let st = Store()
    st.apply(ev("g", "UserPromptSubmit", 100, ["prompt": "x"]))
    st.apply(ev("g", "Stop", 200, ["last": "Fertig."]))
    st.acknowledge("g")
    st.updateMeta("g", title: nil, focusMs: 150 * 1000, archived: false, appUnread: true)
    check(st.sessions["g"]?.acknowledged == true, "im Deck abgehakt, Punkt noch da: kommt nicht zurueck")
    st.apply(ev("g", "UserPromptSubmit", 300, ["prompt": "weiter"]))
    check(st.sessions["g"]?.acknowledged == false, "neuer Prompt: wieder offen")
}

// 4c) Routine-Lauf: nie im Widget, nie offenes Ergebnis, nach 10 Minuten weg
do {
    let st = Store()
    st.apply(ev("r", "UserPromptSubmit", 100, ["prompt": "Morgenlauf"]))
    st.updateMeta("r", title: "Sales-Ref Morgenlauf", focusMs: nil, archived: false, routine: true)
    check(st.sessions["r"]?.attended == false, "Routine zaehlt als Hintergrund, obwohl sie sich als beaufsichtigt meldet")
    st.apply(ev("r", "Stop", 200, ["last": "Fertig."]))
    check(st.sessions["r"]?.isOpenResult == false, "fertige Routine ist kein offenes Ergebnis")
    st.prune(now: 200 + 300)
    check(st.sessions["r"] != nil, "5 Minuten nach dem Lauf noch da (grosses Deck)")
    st.prune(now: 200 + 700)
    check(st.sessions["r"] == nil, "nach 10 Minuten aufgeraeumt")
}

// 5) Abgebrochene Arbeit beim Beenden der App: beendet und verschwindet
do {
    let st = Store()
    st.apply(ev("e", "UserPromptSubmit", 100, ["prompt": "x"]))
    st.apply(ev("e", "SessionEnd", 150, ["reason": "other"]))
    check(st.sessions["e"]?.phase == .ended, "mitten in der Arbeit beendet: ended")
    st.prune(now: 150 + 300)
    check(st.sessions["e"] == nil, "ended nach 2 Minuten aufgeraeumt")
}

// 6) Rueckfrage bleibt ueber das Beenden der App hinweg
do {
    let st = Store()
    st.apply(ev("f", "UserPromptSubmit", 100, ["prompt": "x"]))
    st.apply(ev("f", "Stop", 200, ["last": "Soll ich das so machen?"]))
    st.apply(ev("f", "SessionEnd", 300, ["reason": "other"]))
    check(st.sessions["f"]?.phase == .question, "Rueckfrage bleibt nach App-Ende")
}

print(failures == 0 ? "\nAlle Tests gruen." : "\n\(failures) Test(s) rot.")
exit(failures == 0 ? 0 : 1)
