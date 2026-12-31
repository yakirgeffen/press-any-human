"""hook.py and install.py. Run: python3 -I tests/test_hook.py"""
import json, os, plistlib, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HOOK, INSTALL = ROOT / "hook.py", ROOT / "install.py"


def fire(d, event, **extra):
    payload = {"session_id": "abc", "cwd": "/x/shop", "hook_event_name": event, **extra}
    r = subprocess.run([sys.executable, str(HOOK)], input=json.dumps(payload), text=True,
                       capture_output=True, env={**os.environ, "WAITING_DIR": d})
    assert r.returncode == 0 and r.stdout == "", r
    f = Path(d) / "abc.json"
    return json.loads(f.read_text()) if f.exists() else None


with tempfile.TemporaryDirectory() as d:
    assert fire(d, "PermissionRequest", tool_name="Bash", tool_input={"command": "secret"})["kind"] == "approve"
    assert "secret" not in (Path(d) / "abc.json").read_text()
    assert fire(d, "PostToolUse", tool_name="Bash") is None
    assert fire(d, "PreToolUse", tool_name="AskUserQuestion")["kind"] == "question"
    first = fire(d, "PermissionRequest", tool_name="AskUserQuestion")
    assert first["kind"] == "question"
    assert fire(d, "UserPromptSubmit") is None
    assert fire(d, "PreToolUse", tool_name="ExitPlanMode")["kind"] == "approve"
    assert fire(d, "PreToolUse", tool_name="Read") is None, "an ordinary tool means it moved on"
    assert fire(d, "Stop", background_tasks=[])["kind"] == "done"
    for busy in ("subagent", "workflow", "teammate", "cloud session"):
        assert fire(d, "Stop", background_tasks=[{"type": busy}]) is None, "it will carry on by itself"
    assert fire(d, "Stop", background_tasks=[{"type": "shell"}, {"type": "monitor"}])["kind"] == "done", "a dev server is not work"
    fire(d, "UserPromptSubmit")
    assert fire(d, "StopFailure")["kind"] == "failed", "an API error is not a finished turn"
    fire(d, "Stop")
    assert fire(d, "SessionEnd") is None
    # a subagent finishing a tool must not clear the parent's open prompt
    fire(d, "PermissionRequest", tool_name="Bash")
    assert fire(d, "PostToolUse", tool_name="Read", agent_id="sub1")["kind"] == "approve"
    # junk and hostile ids do nothing
    for bad in ("not json", json.dumps({"session_id": "../../etc", "hook_event_name": "Stop"})):
        r = subprocess.run([sys.executable, str(HOOK)], input=bad, text=True, capture_output=True,
                           env={**os.environ, "WAITING_DIR": d})
        assert r.returncode == 0 and r.stdout == ""
    assert [p.name for p in Path(d).iterdir()] == ["abc.json"]

with tempfile.TemporaryDirectory() as home:
    settings = Path(home) / ".claude/settings.json"
    settings.parent.mkdir()
    before = {"env": {"A": "1"}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "keep-me"}]}]}}
    settings.write_text(json.dumps(before))
    settings.chmod(0o600)
    run = lambda *a: subprocess.run([sys.executable, str(INSTALL), *a], check=True, capture_output=True,
                                    env={**os.environ, "HOME": home})
    run()
    once = json.loads(settings.read_text())
    run()
    assert json.loads(settings.read_text()) == once, "installing twice adds nothing"
    assert once["env"] == {"A": "1"} and "keep-me" in json.dumps(once["hooks"]["Stop"])
    assert (Path(home) / ".claude/press-any-human/hook.py").exists()
    assert list(settings.parent.glob("settings.json.backup-*")), "backup written"
    mode = lambda p: p.stat().st_mode & 0o777
    assert mode(settings) == 0o600, "installing must not loosen permissions"
    agent = Path(home) / "Library/LaunchAgents/press-any-human.plist"
    label = str(Path(home) / ".claude/press-any-human/press-any-human")
    assert plistlib.loads(agent.read_bytes())["ProgramArguments"] == [label] and Path(label).exists()
    # a hook file Python cannot open must not block Claude (it reads exit code 2 as "block")
    installed = Path(home) / ".claude/press-any-human/hook.py"
    ours = once["hooks"]["Stop"][-1]["hooks"][0]["command"]
    installed.chmod(0)
    r = subprocess.run(["sh", "-c", ours], input="{}", text=True, capture_output=True)
    assert (r.returncode, r.stdout, r.stderr) == (0, "", ""), r
    installed.chmod(0o644)
    # an update replaces the command an older version wrote
    older = json.loads(json.dumps(once).replace(json.dumps(ours)[1:-1], json.dumps(f'python3 "{installed}"')[1:-1]))
    assert older != once
    settings.write_text(json.dumps(older))
    run()
    assert json.loads(settings.read_text()) == once, "no old hook left behind"
    mine = json.loads(settings.read_text())  # a hook you put beside ours survives an update
    ours = next(g for g in mine["hooks"]["Stop"] if "press-any-human" in json.dumps(g))
    ours["hooks"].append({"type": "command", "command": "ding"})
    settings.write_text(json.dumps(mine))
    run()
    assert "ding" in settings.read_text() and settings.read_text().count("press-any-human/hook.py") == 2 * 8
    settings.write_text(json.dumps(once))
    run("--uninstall")
    assert mode(settings) == 0o600
    assert all(mode(b) == 0o600 for b in settings.parent.glob("settings.json.backup-*"))
    assert json.loads(settings.read_text()) == before
    assert not agent.exists() and not Path(label).exists()

with tempfile.TemporaryDirectory() as home:  # someone who never touched Claude's settings
    run = lambda *a: subprocess.run([sys.executable, str(INSTALL), *a], check=True, capture_output=True,
                                    env={**os.environ, "HOME": home})
    run()
    settings = Path(home) / ".claude/settings.json"
    assert "Stop" in json.loads(settings.read_text())["hooks"]
    run("--uninstall")
    assert json.loads(settings.read_text()) == {} and not (Path(home) / ".claude/press-any-human").exists()

for broken in ('{"a": 1,}', '[]', '{"hooks": {"Stop": 3}}'):  # said plainly, and nothing touched
    with tempfile.TemporaryDirectory() as home:
        settings = Path(home) / ".claude/settings.json"
        settings.parent.mkdir()
        settings.write_text(broken)
        r = subprocess.run([sys.executable, str(INSTALL)], capture_output=True, text=True, env={**os.environ, "HOME": home})
        assert r.returncode and "Nothing was changed" in r.stderr and "Traceback" not in r.stderr, r.stderr
        assert settings.read_text() == broken and [p.name for p in settings.parent.iterdir()] == ["settings.json"]
print("ok hook")
