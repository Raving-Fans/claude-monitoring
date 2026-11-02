#!/bin/sh
# Claude Monitoring: leitet jedes Hook-Event an das Skript im Quellordner weiter.
# Diese Datei bleibt immer gleich, Aenderungen am Hook kommen mit den Updates.
# Ohne installiertes Claude Monitoring passiert nichts.
R=""
[ -f "$HOME/.claude-deck/repo" ] && read -r R < "$HOME/.claude-deck/repo"
H="$R/hook/session-deck-hook.sh"
if [ -z "$R" ] || [ ! -f "$H" ]; then cat >/dev/null 2>&1; exit 0; fi
exec sh "$H"
