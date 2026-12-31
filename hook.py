"""Claude hook: keeps one small file per session that is waiting for the user.

Never prints (so it never decides a permission), never fails, stores only the kind of wait and its time.
"""
import json, os, re, sys, time
from pathlib import Path


def main():
    e = json.load(sys.stdin)
    sid, event, tool = e.get("session_id", ""), e.get("hook_event_name", ""), e.get("tool_name")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", sid):
        return
    folder = Path(os.environ.get("WAITING_DIR") or Path.home() / ".claude/waiting")
    state = folder / f"{sid}.json"

    asks = {"AskUserQuestion": "question", "ExitPlanMode": "approve"}
    if event == "PermissionRequest":
        kind = asks.get(tool, "approve")
    elif event == "PreToolUse" and tool in asks:
        kind = asks[tool]
    elif event in ("Stop", "StopFailure") and not any(
            # these will wake Claude by themselves; a dev server or a log tail will not
            t.get("type") in ("subagent", "workflow", "teammate", "cloud session")
            for t in e.get("background_tasks") or []):
        kind = "done" if event == "Stop" else "failed"
    elif e.get("agent_id"):
        return  # a subagent moving on says nothing about the parent's open prompt
    else:
        state.unlink(missing_ok=True)
        return

    try:
        old = json.loads(state.read_text())
    except (OSError, ValueError):
        old = {}
    since = old["t"] if old.get("kind") == kind else time.time()
    folder.mkdir(parents=True, exist_ok=True)
    tmp = state.with_suffix(".tmp")
    tmp.write_text(json.dumps({"kind": kind, "t": since}))
    tmp.replace(state)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass  # a broken label must never get in Claude's way
