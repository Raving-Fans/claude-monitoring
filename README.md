# Claude Monitoring

Du hast fünf Claude-Code-Sessions offen und klickst ständig hin und her, um zu sehen, wo Claude fertig ist und wo es auf dich wartet? Claude Monitoring ist ein kleines Widget für den Mac, das alle Sessions an einem Ort zeigt. Eine Kachel pro Session: was Claude gerade tut, ob es fertig ist, eine Rückfrage hat oder eine Freigabe braucht. Ein Klick bringt dich direkt in die Session.

<p align="center">
  <img src="docs/claude-monitoring-light.png" alt="Claude Monitoring, helles Design" width="400">
  <img src="docs/claude-monitoring-dark.png" alt="Claude Monitoring, dunkles Design" width="400">
</p>

## Installieren

Terminal öffnen, diese Zeile einfügen, Enter:

```bash
curl -fsSL https://raw.githubusercontent.com/Raving-Fans/claude-monitoring/main/install.sh | bash
```

Beim ersten Mal dauert das etwa eine Minute. Das Skript lädt den Quellcode, baut die App auf deinem Mac, trägt sich in Claude Code ein und startet das Widget unten rechts. Neue Sessions erscheinen sofort, schon laufende nach ihrem nächsten Prompt.

Du willst vorher sehen, was da passiert? Gute Idee. [install.sh](install.sh) ist kurz und kommentiert.

### Voraussetzungen

- Mac mit macOS 13 oder neuer (Apple Silicon oder Intel)
- Claude Code, egal ob im Terminal, in VS Code oder Cursor oder in der Claude-Desktop-App
- Xcode Command Line Tools, gratis von Apple. Fehlen sie, öffnet das Skript den Installer von macOS. Danach die Zeile oben einfach noch einmal ausführen.
- jq. Ab macOS 15 schon an Bord, auf macOS 13 und 14 mit `brew install jq` nachrüsten.

Beim ersten Start fragt macOS nach Mitteilungen, beim ersten Sprung in ein Terminal nach der Automation-Freigabe. Beides erlauben.

## Bedienung

| Aktion | So geht es |
|---|---|
| In die Session springen | Klick auf die Kachel |
| Rückfrage oder Ergebnis lesen | Maus auf die Kachel |
| Widget verschieben | Kopfzeile ziehen, die Position bleibt gemerkt |
| Auf eine Zeile zuklappen | Klick auf die Kopfzeile |
| Menü (ausblenden, Position zurücksetzen, beenden) | Rechtsklick auf die Kopfzeile |
| Großes Deck mit Gruppen und Tastatursteuerung | `⌃⌥Space` (Control, Option, Leertaste) |

Im großen Deck: `↑` `↓` wählen, `↩` reinspringen, `⌫` abhaken, `R` umbenennen, `esc` schließen.

### Was die Farben bedeuten

| Farbe | Bedeutung |
|---|---|
| Blau | Claude arbeitet (liest, schreibt, führt aus, recherchiert), mit Fortschritt aus der Aufgabenliste |
| Gelb | Rückfrage oder Freigabe nötig. Du bist dran. |
| Grün | Fertig. Maus drauf zeigt den Anfang der Antwort. |
| Dunkelblau | In der Claude-Desktop-App von dir als ungelesen markiert |
| Grau | Beendet |

### Was als offen gilt

- Fertig, Rückfrage und Fehler bleiben stehen, bis du den Chat angesehen hast. Auch wenn du die Claude-App zwischendurch beendest oder den Mac neu startest (bis zu 7 Tage).
- Einen alten Chat in der App anzuklicken ändert nichts an seinem Status.
- Laufende Chats ohne neues Ergebnis blendet das Widget aus, damit nur bleibt, was dich braucht.
- Was "gelesen" heißt, entscheidet der blaue Punkt der Claude-Desktop-App. Ungelesene Chats erscheinen als "Fertig", auch wenn sie vor der Installation entstanden sind. Geplante Aufgaben bleiben draußen, ebenso Chats, die älter als `unreadMaxDays` sind (Standard 7 Tage).
- Geplante Aufgaben (Routinen) zählen als Hintergrund: nie im Widget und nie als offenes Ergebnis. Im großen Deck siehst du sie nur, während sie laufen, und 10 Minuten danach.

### Einstellungen

In `~/.claude-deck/config.json`, zum Beispiel `"hotkey": "cmd+shift+k"`, `"theme": "dark"` (auto, light, dark), `"miniWidth": 320`, `"notify": false` oder `"menuBarIcon": true`. Danach Rechtsklick auf die Kopfzeile und "Konfiguration neu laden".

### Ein kleiner Hinweis von uns

Ab und zu, höchstens alle paar Tage für eine halbe Stunde, erscheint unten im Widget eine Kachel von Raving Fans mit einem Link zu unserer Website. Das ist der Deal für ein Werkzeug, das nichts kostet. Ein Klick aufs ✕ blendet sie für eine Woche aus. Ganz abschalten: `"promo": false` in `config.json`.

### Cloud-Sessions

Auch Sessions, die in der Cloud laufen (gestartet in der Claude-Desktop-App oder auf claude.ai/code), zeigt das Widget an, mit dem Zusatz "Cloud" in der Kachel.

- Rückfrage, Fertig oder Fehler stehen da, solange die Claude-App die Session als ungelesen führt.
- "Arbeitet" zeigt das Widget nur, wenn der Stand höchstens 15 Minuten alt ist.
- Die Liste kommt aus dem Zwischenspeicher der Desktop-App. Die App aktualisiert ihn nur ab und zu, rechne mit einigen Minuten bis zu einer Viertelstunde Verzögerung. Ohne laufende Desktop-App gibt es keine Cloud-Kacheln.
- Ein Klick öffnet die Session im Browser.
- Geplante Aufgaben bleiben auch hier draußen.

## Wie es funktioniert

1. Claude Code ruft bei jedem Schritt einer Session sogenannte Hooks auf. Claude Monitoring hängt dort ein kleines Skript ein, das eine kurze Zeile nach `~/.claude-deck/events.jsonl` schreibt. Es läuft im Hintergrund, bremst die Session nicht und gibt Claude nichts zurück.
2. Die App liest diese Datei laufend mit und zeigt pro Session den aktuellen Stand.
3. Titel von Desktop-Sessions, deine Ungelesen-Markierungen und die Liste der Cloud-Sessions liest sie aus den Daten der Claude-Desktop-App.

## Datenschutz

Alles bleibt auf deinem Mac. Die App selbst geht nicht ins Internet. Der einzige Netzwerkzugriff ist der Update-Check: Alle sechs Stunden schaut ein Hintergrundjob hier auf GitHub nach einer neuen Version. In `events.jsonl` landen nur gekürzte Ausschnitte (Anfang deines Prompts, Dateinamen, die ersten 500 Zeichen der letzten Antwort), keine Dateiinhalte. Die Datei wird ab 5 MB weggerollt.

## Ehrliche Grenzen

- **Kein Apple-Zertifikat.** Die App ist nicht von Apple notarisiert. Deshalb kommt sie nicht als fertige Datei, sondern wird auf deinem Mac aus dem Quellcode gebaut. Der Vorteil: Du kannst jede Zeile lesen, und macOS zeigt keine Warnung.
- **Inoffizielle Schnittstellen der Claude-App.** Sitzungstitel, Ungelesen-Markierungen und der Sprung in Desktop-Sessions nutzen interne Daten und Links der Claude-Desktop-App. Die sind nicht dokumentiert und können sich mit jedem App-Update ändern. Fällt das Lesen der Markierungen aus, zeigt das Widget einen gelben Hinweis, der Rest läuft weiter. Sobald es einen Fix gibt, kommt er über die automatischen Updates.
- **Cloud-Sessions mit Verzögerung.** Sie erscheinen nur, solange die Claude-Desktop-App läuft, und mit einigen Minuten bis zu einer Viertelstunde Verzögerung. Normale Chats im Browser auf claude.ai tauchen gar nicht auf.
- **Sprung ins Terminal** klappt punktgenau mit Terminal.app und iTerm2. Bei VS Code, Cursor und Windsurf öffnet sich das Projektfenster, bei anderen Programmen kommt nur die App nach vorne.
- **Markierungen mit Verzögerung.** Die Desktop-App speichert Ungelesen-Markierungen mit bis zu einer Minute Verzögerung.
- **Nur macOS.** Kein Windows, kein Linux.
- **Kein Produkt mit Support.** Ein Werkzeug, das wir selbst täglich nutzen und hier teilen. Inoffiziell, nicht von Anthropic.

## Updates

Kommen automatisch, alle sechs Stunden und beim Anmelden. Schlägt ein Build fehl, bleibt die alte Version aktiv. Sofort aktualisieren:

```bash
bash ~/.claude-deck/src/scripts/update.sh
```

Protokoll: `~/.claude-deck/update.log`

## Wenn etwas hakt

- **Widget nicht sichtbar:** `open ~/Applications/"Claude Monitoring.app"`, sonst in `~/.claude-deck/app.log` schauen.
- **Keine Sessions, obwohl Claude läuft:** `tail -3 ~/.claude-deck/events.jsonl`. Ist die Datei leer, die Installationszeile noch einmal ausführen und in der Session einen neuen Prompt schicken.
- **Sprung ins Terminal geht nicht:** Systemeinstellungen, Datenschutz und Sicherheit, Automation. Dort "Claude Monitoring" für Terminal bzw. iTerm erlauben.
- **Hotkey reagiert nicht:** In `config.json` einen anderen setzen, zum Beispiel `"hotkey": "cmd+shift+k"`.

## Deinstallieren

```bash
bash ~/.claude-deck/src/uninstall.sh
```

Entfernt App, Autostart, Update-Job, die Hook-Einträge in `~/.claude/settings.json` (vorher Backup daneben) und den Ordner `~/.claude-deck`. Andere Hooks in deiner `settings.json` bleiben unberührt.

## Von wem

Gebaut von [Raving Fans](https://raving-fans.de). Wir bauen für Coaches, Berater und Akademien die Kundenbetreuung, die aus Kunden Fans macht. Zufriedene Kunden sind für Anfänger. Begeisterte Kunden sind deine besten Vertriebler.

Claude Monitoring ist nebenbei entstanden, weil wir im Team den ganzen Tag mit mehreren Claude-Sessions parallel arbeiten. Wenn du wissen willst, wie wir KI in der Kundenbetreuung einsetzen: [raving-fans.de](https://raving-fans.de).

## Lizenz

Code unter [MIT-Lizenz](LICENSE). Name und Logo von Raving Fans sind davon ausgenommen. Die Schriften Ubuntu und Josefin Sans stehen unter ihren eigenen Lizenzen, siehe `ui/fonts/`.
