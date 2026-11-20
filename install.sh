#!/bin/bash
# Claude Monitoring installieren (oder neu installieren).
#   curl -fsSL https://raw.githubusercontent.com/Raving-Fans/claude-monitoring/main/install.sh | bash
#
# Was passiert:
#   1. Quellcode nach ~/.claude-deck/src klonen (oder aktualisieren)
#   2. App lokal bauen (Xcode Command Line Tools) und nach ~/Applications kopieren
#   3. Hooks in ~/.claude/settings.json eintragen, vorher Backup daneben
#   4. Autostart und automatische Updates per LaunchAgent, dann starten
#
# Umgebungsvariablen (nur fuer Tests): CM_REPO_URL (anderes Repo), CM_TEST=1 (kein launchctl, kein Start)
set -euo pipefail

main() {
  local REPO_URL="${CM_REPO_URL:-https://github.com/Raving-Fans/claude-monitoring.git}"
  local DATA="$HOME/.claude-deck"
  local SRC="$DATA/src"
  local APP_DST="$HOME/Applications/Claude Monitoring.app"
  local HOOK_DST="$HOME/.claude/hooks/session-deck.sh"
  local TEST="${CM_TEST:-}"

  echo "Claude Monitoring wird installiert."
  mkdir -p "$DATA"; chmod 700 "$DATA"
  echo "1/5 Voraussetzungen prüfen"
  [ "$(uname -s)" = "Darwin" ] || { echo "   Läuft nur auf macOS."; exit 1; }
  local major; major=$(sw_vers -productVersion | cut -d. -f1)
  if [ "${major:-0}" -lt 13 ]; then echo "   macOS 13 oder neuer nötig."; exit 1; fi
  # Wirklich ausprobieren: nach einem macOS-Update liegen die Programme oft noch da, laufen aber nicht mehr.
  if ! xcode-select -p >/dev/null 2>&1 || ! swiftc --version >/dev/null 2>&1 || ! git --version >/dev/null 2>&1; then
    echo "   Die Xcode Command Line Tools fehlen oder passen nach einem macOS-Update nicht mehr (gratis von Apple, darin stecken Swift und git)."
    echo "   Gleich öffnet sich ein Fenster von macOS. Dort auf Installieren klicken (5 bis 10 Minuten)."
    echo "   Danach diesen Befehl noch einmal ausführen."
    xcode-select --install >/dev/null 2>&1 || true
    exit 1
  fi
  if ! command -v jq >/dev/null 2>&1 && ! command -v /opt/homebrew/bin/jq >/dev/null 2>&1 && [ ! -x "$DATA/bin/jq" ]; then
    echo "   jq fehlt (erst ab macOS 15 eingebaut), wird mitgebracht"
    install_jq "$DATA/bin" || exit 1
  fi
  if [ ! -d "$HOME/.claude" ] && ! command -v claude >/dev/null 2>&1 && [ ! -d "/Applications/Claude.app" ]; then
    echo "   Hinweis: Claude Code wurde nicht gefunden. Das Widget zeigt erst etwas, wenn Claude Code läuft."
  fi
  echo "   macOS $(sw_vers -productVersion), Swift, git und jq bereit"

  echo "2/5 Quellcode holen"
  if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch -q origin main
    git -C "$SRC" reset -q --hard origin/main
  else
    rm -rf "$SRC"
    git clone -q --depth 1 --branch main "$REPO_URL" "$SRC"
  fi
  echo "   Stand $(git -C "$SRC" rev-parse --short HEAD)"

  echo "3/5 App bauen (dauert etwa eine Minute)"
  if ! "$SRC/scripts/build.sh" > "$DATA/build.log" 2>&1; then
    build_failed "$DATA/build.log" "$APP_DST" "$TEST"; exit 1
  fi
  mkdir -p "$HOME/Applications"
  if [ -z "$TEST" ] && pgrep -x SessionDeck >/dev/null; then pkill -x SessionDeck || true; sleep 0.5; fi
  rm -rf "$APP_DST"; cp -R "$SRC/build/Claude Monitoring.app" "$APP_DST"
  rm -rf "$HOME/Applications/Session Deck.app"   # alter Name aus frueheren Versionen
  echo "   App liegt in ~/Applications"

  echo "4/5 Hooks in Claude Code eintragen"
  mkdir -p "$HOME/.claude/hooks"
  cp "$SRC/hook/session-deck.sh" "$HOOK_DST"; chmod +x "$HOOK_DST"
  echo "$SRC" > "$DATA/repo"
  python3 -I "$SRC/scripts/hooks.py" add

  echo "5/5 Autostart, Updates und Start"
  if [ -n "$TEST" ]; then echo "   Testlauf: launchctl und Start übersprungen"; echo "Fertig (Test)."; return 0; fi
  install_agents "$APP_DST" "$SRC"
  sleep 1
  if pgrep -x SessionDeck >/dev/null; then
    echo ""
    echo "Fertig. Claude Monitoring läuft unten rechts auf deinem Bildschirm."
    echo "Laufende Claude-Code-Sessions erscheinen nach ihrem nächsten Prompt, neue sofort."
    echo "Großes Deck: Control + Option + Leertaste. Rechtsklick auf die Kopfzeile öffnet das Menü."
    echo "Deinstallieren: bash ~/.claude-deck/src/uninstall.sh"
  else
    echo "Die App ist nicht gestartet. Details: ~/.claude-deck/app.log"; exit 1
  fi
}

# Zeigt den Fehler direkt im Terminal (der Ordner ~/.claude-deck ist im Finder unsichtbar)
# und lässt eine schon installierte Version weiterlaufen.
build_failed() {
  local log="$1" app="$2" test="$3"
  echo "   Build fehlgeschlagen. Die letzten Zeilen:"
  echo ""
  tail -n 15 "$log" | sed 's/^/     /'
  echo ""
  if grep -qiE "sdk|could not build module|compiled with|xcrun|toolchain" "$log"; then
    echo "   Das sieht nach veralteten Command Line Tools aus, typisch nach einem macOS-Update."
    echo "   Lösung: Systemeinstellungen, Allgemein, Softwareupdate, dort das Update für die"
    echo "   Command Line Tools installieren. Danach diesen Befehl noch einmal ausführen."
  else
    echo "   Bitte diese Zeilen auf github.com/Raving-Fans/claude-monitoring/issues melden, dann schauen wir drauf."
  fi
  echo "   Ganzes Protokoll: ~/.claude-deck/build.log (im Terminal: open -e ~/.claude-deck/build.log)"
  if [ -z "$test" ] && [ -d "$app" ]; then
    open "$app" 2>/dev/null && echo "   Deine bisherige Version von Claude Monitoring läuft weiter."
  fi
}

# Offizielles jq von github.com/jqlang/jq, feste Version, Prüfsumme gegen Manipulation.
install_jq() {
  local dir="$1" arch sum
  case "$(uname -m)" in
    arm64)  arch=arm64; sum=2d75340ba57a4b4b4c8708a21c2dc8e958a48aaa8bba13b27f77f6e4c0eca07e ;;
    x86_64) arch=amd64; sum=e94b266e3c26690550006abe63152b782280f4e14374accdf04cbde844f00bc0 ;;
    *) echo "   Unbekannte Prozessor-Art $(uname -m), jq bitte selbst installieren."; return 1 ;;
  esac
  mkdir -p "$dir"
  if ! curl -fsSL -o "$dir/jq.tmp" "https://github.com/jqlang/jq/releases/download/jq-1.8.2/jq-macos-$arch"; then
    echo "   jq konnte nicht geladen werden. Internetverbindung prüfen und noch einmal versuchen."; rm -f "$dir/jq.tmp"; return 1
  fi
  if [ "$(shasum -a 256 "$dir/jq.tmp" | cut -d' ' -f1)" != "$sum" ]; then
    echo "   jq-Download hat die falsche Prüfsumme, abgebrochen."; rm -f "$dir/jq.tmp"; return 1
  fi
  chmod +x "$dir/jq.tmp" && mv "$dir/jq.tmp" "$dir/jq"
}

install_agents() {
  local app="$1" src="$2" uid; uid=$(id -u)
  local agents="$HOME/Library/LaunchAgents"
  mkdir -p "$agents"
  launchctl bootout "gui/$uid/de.raving-fans.session-deck" >/dev/null 2>&1 || true
  cat > "$agents/de.raving-fans.session-deck.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>de.raving-fans.session-deck</string>
  <key>ProgramArguments</key><array><string>$app/Contents/MacOS/SessionDeck</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$HOME/.claude-deck/app.log</string>
</dict></plist>
PLIST
  launchctl bootstrap "gui/$uid" "$agents/de.raving-fans.session-deck.plist"

  # Updates: alle 6 Stunden und beim Anmelden auf GitHub nachsehen
  launchctl bootout "gui/$uid/de.raving-fans.session-deck.update" >/dev/null 2>&1 || true
  cat > "$agents/de.raving-fans.session-deck.update.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>de.raving-fans.session-deck.update</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$src/scripts/update.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>21600</integer>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
</dict></plist>
PLIST
  launchctl bootstrap "gui/$uid" "$agents/de.raving-fans.session-deck.update.plist"
}

# Alles steckt in Funktionen: bei curl | bash liest bash so erst das ganze Skript, bevor etwas laeuft.
main "$@"
