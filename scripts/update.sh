#!/bin/bash
# Claude Monitoring aktualisieren: neue Version von GitHub holen, bauen, austauschen, neu starten.
# Laeuft automatisch alle 6 Stunden und beim Anmelden (LaunchAgent de.raving-fans.session-deck.update).
# Von Hand: bash ~/.claude-deck/src/scripts/update.sh   (mit --force baut es auch ohne neue Version neu)
# CM_TEST=1 baut nur und laesst App, Hooks und launchctl in Ruhe.
set -uo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:${PATH:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$HOME/.claude-deck/update.log"
mkdir -p "$HOME/.claude-deck"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
# Log klein halten
[ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 400 ] && tail -200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"

cd "$ROOT" || exit 0
[ -d .git ] || { log "Kein Git-Repo in $ROOT, Update uebersprungen"; exit 0; }
FORCE="${1:-}"

if ! git fetch -q origin main 2>>"$LOG"; then log "GitHub nicht erreichbar, naechster Versuch spaeter"; exit 0; fi
OLD=$(git rev-parse HEAD); NEW=$(git rev-parse origin/main)
if [ "$OLD" = "$NEW" ] && [ "$FORCE" != "--force" ]; then exit 0; fi
if ! git diff --quiet || ! git diff --cached --quiet; then log "Eigene Aenderungen in $ROOT, Update uebersprungen"; exit 0; fi
if ! git merge-base --is-ancestor HEAD origin/main; then log "Eigene Commits in $ROOT, Update uebersprungen"; exit 0; fi
git merge -q --ff-only origin/main 2>>"$LOG" || { log "Zusammenfuehren fehlgeschlagen"; exit 0; }

if ! ./scripts/build.sh >>"$LOG" 2>&1; then
  log "Build fehlgeschlagen, alte Version bleibt aktiv"
  git reset -q --hard "$OLD"
  exit 0
fi
if [ -n "${CM_TEST:-}" ]; then log "Testlauf: gebaut $(git rev-parse --short HEAD), Installation uebersprungen"; exit 0; fi

APP_DST="$HOME/Applications/Claude Monitoring.app"
rm -rf "$APP_DST.new" && cp -R "$ROOT/build/Claude Monitoring.app" "$APP_DST.new" && rm -rf "$APP_DST" && mv "$APP_DST.new" "$APP_DST"
mkdir -p "$HOME/.claude/hooks"
cmp -s "$ROOT/hook/session-deck.sh" "$HOME/.claude/hooks/session-deck.sh" || cp "$ROOT/hook/session-deck.sh" "$HOME/.claude/hooks/session-deck.sh"
echo "$ROOT" > "$HOME/.claude-deck/repo"
python3 -I "$ROOT/scripts/hooks.py" add >> "$LOG" 2>&1
launchctl kickstart -k "gui/$(id -u)/de.raving-fans.session-deck" >/dev/null 2>&1 || open "$APP_DST"
log "Aktualisiert: $(git rev-parse --short "$OLD") auf $(git rev-parse --short HEAD)"
