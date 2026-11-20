#!/bin/bash
# Session Deck Hook. Haengt ein kompaktes Event an ~/.claude-deck/events.jsonl.
# Regeln: nie blockieren, nie fehlschlagen, nie etwas an Claude zurueckgeben.
# Laufzeit ca. 20 bis 40 ms (jq + ps). Grosse Felder (Dateiinhalte, Tool-Antworten)
# werden hier schon weggeschnitten, damit die Datei klein bleibt.

DIR="${CLAUDE_DECK_DIR:-$HOME/.claude-deck}"
FILE="$DIR/events.jsonl"
[ -d "$DIR" ] || { mkdir -p "$DIR" 2>/dev/null && chmod 700 "$DIR" 2>/dev/null; }

IN=$(cat 2>/dev/null)
[ -n "$IN" ] || exit 0
# jq: zuerst die vom Installer mitgebrachte Kopie, dann Homebrew (fehlt oft im PATH der Hooks)
PATH="$DIR/bin:$PATH:/opt/homebrew/bin:/usr/local/bin"
command -v jq >/dev/null 2>&1 || exit 0

TS=$(date +%s)
PID="$PPID"

# Ohne laufende App rotiert niemand die Datei: bei Session-Start ab 5 MB zur Seite legen.
case "$IN" in *SessionStart*)
  SIZE=$(stat -f%z "$FILE" 2>/dev/null || echo 0)
  [ "$SIZE" -gt 5000000 ] && mv "$FILE" "$DIR/events.previous.jsonl" 2>/dev/null
  ;;
esac

# Umgebung nur bei Session-Start und Prompt mitschicken, die App merkt sie sich.
ENVJ='null'
case "$IN" in
  *SessionStart*|*UserPromptSubmit*)
    TTY=$(ps -o tty= -p "$PID" 2>/dev/null | tr -d ' ')
    [ -n "$TTY" ] && [ "$TTY" != "??" ] && TTY="/dev/$TTY" || TTY=""
    ENVJ=$(jq -cn \
      --arg tty "$TTY" \
      --arg bundle "${__CFBundleIdentifier:-}" \
      --arg term "${TERM_PROGRAM:-}" \
      --arg termsess "${TERM_SESSION_ID:-}" \
      --arg iterm "${ITERM_SESSION_ID:-}" \
      --arg tmux "${TMUX_PANE:-}" \
      --arg entry "${CLAUDE_CODE_ENTRYPOINT:-}" \
      --arg host "${CLAUDE_CODE_HOST_SESSION_ID:-}" \
      --arg attended "${CLAUDE_CODE_SESSION_ATTENDED:-}" \
      --arg child "${CLAUDE_CODE_CHILD_SESSION:-}" \
      '{tty:$tty,bundle:$bundle,term:$term,termsess:$termsess,iterm:$iterm,tmux:$tmux,entry:$entry,host:$host,attended:$attended,child:$child} | with_entries(select(.value != ""))' 2>/dev/null) || ENVJ='null'
    ;;
esac

LINE=$(printf '%s' "$IN" | jq -c --argjson ts "$TS" --argjson pid "$PID" --argjson env "$ENVJ" '
  def cut(n): if type == "string" then .[0:n] else . end;
  def slim_input:
    if type != "object" then null else
    { file_path, pattern, query, url, skill, description, subagent_type,
      command: (.command | cut(120)),
      prompt: (.prompt | cut(120)),
      recap: (.recap | cut(300)),
      ask: (.ask | cut(200)),
      items: (if .items then [.items[] | {content: (.content | cut(80)), status}] else null end),
      todos: (if .todos then [.todos[] | {content: (.content | cut(80)), status}] else null end),
      questions: (if .questions then [.questions[] | {question: (.question | cut(200)), header}] else null end)
    } | with_entries(select(.value != null)) end;
  { ts: $ts, pid: $pid, env: $env,
    sid: .session_id, ev: .hook_event_name, cwd: .cwd,
    mode: .permission_mode,
    session_title: .session_title,
    tool: .tool_name, tool_use_id: .tool_use_id, mcp: .mcp_server.name,
    input: (.tool_input | slim_input),
    prompt: (.prompt | cut(200)),
    message: (.message | cut(300)),
    last: (.last_assistant_message | cut(500)),
    ntype: .notification_type, title: .title,
    source: .source, reason: .reason, trigger: .trigger, stop_active: .stop_hook_active,
    agent_id: .agent_id, agent_type: .agent_type,
    duration_ms: .duration_ms,
    error: (.error | if type == "string" then cut(200) elif type == "object" then (.message // (tostring | cut(200))) else . end)
  } | with_entries(select(.value != null))' 2>/dev/null) || exit 0

[ -n "$LINE" ] && printf '%s\n' "$LINE" >> "$FILE" 2>/dev/null
exit 0
