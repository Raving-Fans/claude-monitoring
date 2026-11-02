"""Traegt die Claude-Monitoring-Hooks in ~/.claude/settings.json ein (add) oder wieder aus (remove).
Schreibt nur bei echten Aenderungen und legt vorher ein Backup daneben."""
import json, os, shutil, sys, time

path = os.path.expanduser("~/.claude/settings.json")
cmd = 'sh "$HOME/.claude/hooks/session-deck.sh"'
events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
          "PermissionRequest", "Notification", "Stop", "StopFailure", "SubagentStart", "SubagentStop",
          "PreCompact", "PostCompact", "SessionEnd"]


def ours(h):
    return h.get("command") == cmd


def add(hooks):
    n = 0
    for ev in events:
        groups = hooks.setdefault(ev, [])
        if any(any(ours(h) for h in g.get("hooks", [])) for g in groups):
            continue
        hook = {"type": "command", "command": cmd, "timeout": 5}
        if ev != "SessionEnd":   # SessionEnd hat nur 1,5 s Budget und laeuft synchron
            hook["async"] = True
        groups.append({"hooks": [hook]})
        n += 1
    return n


def remove(hooks):
    n = 0
    for ev in list(hooks):
        kept = []
        for g in hooks[ev]:
            before = len(g.get("hooks", []))
            g["hooks"] = [h for h in g.get("hooks", []) if not ours(h)]
            n += before - len(g["hooks"])
            if g["hooks"]:
                kept.append(g)
        if kept:
            hooks[ev] = kept
        else:
            del hooks[ev]
    return n


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "add"
    settings = {}
    if os.path.exists(path):
        try:
            with open(path) as f:
                settings = json.load(f)
        except ValueError as e:
            print(f"   {path} ist kein gültiges JSON ({e}). Nichts geändert.")
            sys.exit(1)
    if mode == "remove" and "hooks" not in settings:
        print("   Keine Hooks eingetragen, nichts zu tun")
        return
    hooks = settings.setdefault("hooks", {})
    n = add(hooks) if mode == "add" else remove(hooks)
    if mode == "remove" and not hooks:
        del settings["hooks"]
    if n:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if os.path.exists(path):
            backup = path + ".bak-claude-monitoring-" + time.strftime("%Y%m%d-%H%M%S")
            shutil.copy(path, backup)
            print(f"   Backup: {backup}")
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(settings, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp, path)
    verb = "eingetragen" if mode == "add" else "entfernt"
    print(f"   {n} Hook-Einträge {verb}")


main()
