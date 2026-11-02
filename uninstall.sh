#!/bin/bash
# Claude Monitoring vollstaendig entfernen: Autostart, Update-Job, App, Hook-Eintraege
# (Backup von settings.json daneben), Hook-Skript und den Ordner ~/.claude-deck.
#   bash ~/.claude-deck/src/uninstall.sh
# CM_TEST=1 laesst launchctl und laufende Prozesse in Ruhe (nur fuer Tests).
set -uo pipefail

main() {
  local uid; uid=$(id -u)
  local src="$HOME/.claude-deck/src"
  if [ -z "${CM_TEST:-}" ]; then
    launchctl bootout "gui/$uid/de.raving-fans.session-deck" >/dev/null 2>&1 || true
    launchctl bootout "gui/$uid/de.raving-fans.session-deck.update" >/dev/null 2>&1 || true
    pkill -x SessionDeck 2>/dev/null || true
  fi
  rm -f "$HOME/Library/LaunchAgents/de.raving-fans.session-deck.plist" \
        "$HOME/Library/LaunchAgents/de.raving-fans.session-deck.update.plist"
  rm -rf "$HOME/Applications/Claude Monitoring.app"

  # Hook-Eintraege austragen. hooks.py liegt im Quellordner, der gleich mit geloescht wird.
  local py="$src/scripts/hooks.py"
  [ -f "$py" ] || py="$(cd "$(dirname "$0")" && pwd)/scripts/hooks.py"
  if [ -f "$py" ]; then python3 -I "$py" remove; else echo "   hooks.py nicht gefunden, Hook-Einträge bitte von Hand aus ~/.claude/settings.json entfernen"; fi
  rm -f "$HOME/.claude/hooks/session-deck.sh"

  rm -rf "$HOME/.claude-deck"
  echo "Claude Monitoring ist entfernt."
}

main "$@"
