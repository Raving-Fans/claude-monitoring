"""Prueft scripts/hooks.py gegen eine fremde settings.json in einem Wegwerf-HOME.
Aufruf: python3 -I tests/test_hooks.py"""
import json, os, subprocess, sys, tempfile

HOOKS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "hooks.py")
OURS = 'sh "$HOME/.claude/hooks/session-deck.sh"'


def run(home, mode):
    r = subprocess.run([sys.executable, "-I", HOOKS, mode], env={"HOME": home, "PATH": "/usr/bin:/bin"},
                       capture_output=True, text=True)
    return r.returncode, r.stdout


def load(home):
    with open(os.path.join(home, ".claude", "settings.json")) as f:
        return json.load(f)


def count_ours(s):
    return sum(1 for groups in s.get("hooks", {}).values() for g in groups for h in g["hooks"] if h["command"] == OURS)


with tempfile.TemporaryDirectory() as home:
    os.makedirs(os.path.join(home, ".claude"))
    original = {"model": "opus", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say fertig"}]}]}}
    with open(os.path.join(home, ".claude", "settings.json"), "w") as f:
        json.dump(original, f)

    assert run(home, "add")[0] == 0
    s = load(home)
    assert count_ours(s) == 14, count_ours(s)
    assert s["model"] == "opus"
    assert s["hooks"]["Stop"][0]["hooks"][0]["command"] == "say fertig", "fremder Hook muss bleiben"
    assert any(n.startswith("settings.json.bak-claude-monitoring-") for n in os.listdir(os.path.join(home, ".claude")))

    assert "0 Hook-Einträge" in run(home, "add")[1], "zweites add darf nichts doppeln"
    assert count_ours(load(home)) == 14

    assert run(home, "remove")[0] == 0
    assert load(home) == original, "remove muss den Ausgangszustand herstellen"

with tempfile.TemporaryDirectory() as home:
    assert run(home, "add")[0] == 0, "ohne settings.json muss add eine anlegen"
    assert count_ours(load(home)) == 14
    assert run(home, "remove")[0] == 0
    assert load(home) == {}

with tempfile.TemporaryDirectory() as home:
    os.makedirs(os.path.join(home, ".claude"))
    p = os.path.join(home, ".claude", "settings.json")
    with open(p, "w") as f:
        f.write("{ kaputt")
    assert run(home, "add")[0] == 1, "kaputtes JSON muss abbrechen"
    with open(p) as f:
        assert f.read() == "{ kaputt", "kaputtes JSON darf nicht ueberschrieben werden"

print("hooks.py: alle Tests gruen")
