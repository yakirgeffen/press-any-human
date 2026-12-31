"""label.swift state logic. Run: python3 -I tests/test_label.py"""
import json, os, shutil, sqlite3, subprocess, tempfile, time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    waiting, sessions, log = t / "waiting", t / "sessions/acct/org", t / "main.log"
    waiting.mkdir()
    sessions.mkdir(parents=True)
    subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "label.swift"), "-o", str(t / "label")], check=True)
    shutil.copytree(ROOT / "fonts", t / "fonts")

    def session(cli, title, archived=False, kind="approve", age=60, looked=None):
        (sessions / f"local_{cli}.json").write_text(json.dumps(
            {"sessionId": f"local_{cli}", "cliSessionId": cli, "title": title, "isArchived": archived,
             "lastFocusedAt": None if looked is None else (time.time() - looked) * 1000}))
        (waiting / f"{cli}.json").write_text(json.dumps({"kind": kind, "cwd": "/x", "t": time.time() - age}))

    def env(at_claude="0"):
        return {**os.environ, "AT_CLAUDE": at_claude, "WAITING_DIR": str(waiting), "SESSIONS_DIR": str(t / "sessions"),
                "CLAUDE_LOG": str(log), "CODEX_DIR": str(t / "codex"), "T3_DB": str(t / "t3.sqlite")}

    def listed(what="--list", at_claude="0"):
        r = subprocess.run([str(t / "label"), what], check=True, capture_output=True, text=True, env=env(at_claude))
        return [line.split("\t")[:3] for line in r.stdout.splitlines()]

    log.write_text("")
    session("new", "Shop", kind="question", age=10)
    session("old", "Old one", age=300)
    session("gone", "archived one", archived=True)
    session("stale", "yesterday", age=13 * 3600)
    (waiting / "terminal.json").write_text(json.dumps({"kind": "done", "t": time.time()}))
    (waiting / "broken.json").write_text("{")
    assert listed() == [["question", "Shop", "local_new"], ["approve", "Old one", "local_old"]], listed()
    # a damaged time must not crash the label
    session("odd", "x", age=-1e300)
    assert "local_odd" in [row[2] for row in listed()]
    (waiting / "odd.json").unlink()

    # an answered card in the desktop log clears the wait before the tool finishes
    log.write_text("2026 [info] Emitted tool permission request r-1 for Bash in session local_old\n"
                   "2026 [info] Received permission response for r-1: once (tool: Bash)\n"
                   "2026 [info] Emitted tool permission request r-2 for AskUserQuestion in session local_new\n")
    assert [row[2] for row in listed()] == ["local_new"]
    assert not (waiting / "old.json").exists()
    # two prompts open at once: answering the first leaves the session waiting
    session("twin", "parallel")
    log.write_text(log.read_text() +
                   "2026 [info] Emitted tool permission request r-3 for Bash in session local_twin\n"
                   "2026 [info] Emitted tool permission request r-4 for Bash in session local_twin\n"
                   "2026 [info] Received permission response for r-3: once (tool: Bash)\n")
    assert "local_twin" in [row[2] for row in listed()]
    log.write_text(log.read_text() + "2026 [info] Permission request r-4 aborted\n")
    log.write_text(log.read_text() + "2026 [info] Permission request r-2 aborted\n")
    listed()
    # a card that never got an answer line must not pin the session for ever
    session("orphan", "left open")
    log.write_text("2026-12-30 01:00:00 [info] Emitted tool permission request r-8 for Bash in session local_orphan\n"
                   "2026-12-30 03:00:00 [info] Emitted tool permission request r-9 for Bash in session local_orphan\n"
                   "2026-12-30 03:00:05 [info] Received permission response for r-9: once (tool: Bash)\n")
    assert [row[2] for row in listed()] == []
    assert listed() == []
    # two groups: what is stuck without you, and what is only new
    session("unread", "finished", kind="done", age=60, looked=90)
    session("read", "finished", kind="done", age=60, looked=30)
    session("seen-ask", "a look is not an answer", kind="question", age=50, looked=10)
    session("broke", "api error", kind="failed", age=70, looked=10)
    assert listed("--board") == [["needs", "local_seen-ask"], ["needs", "local_broke"], ["news", "local_unread"],
                                 ["more", "0", "0"]], listed("--board")
    assert not (waiting / "read.json").exists() and (waiting / "unread.json").exists()
    # an answered permission does not hide the error that came right after it
    log.write_text("2026 [info] Emitted tool permission request r-10 for Bash in session local_broke\n"
                   "2026 [info] Received permission response for r-10: once (tool: Bash)\n")
    assert ["needs", "local_broke"] in listed("--board")
    # the session open in front of you is not news; away from Claude it is
    session("open", "on screen", kind="done", age=5, looked=90)
    log.write_text("2026 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null\n"
                   "2026 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_open\n")
    assert ["news", "local_open"] in listed("--board")
    assert ["news", "local_open"] not in listed("--board", at_claude="1")
    log.write_text("")
    for n in range(5):
        session(f"ask{n}", "x", age=100 + n)
        session(f"new{n}", "x", kind="done", age=100 + n)
    assert listed("--board") == [["needs", f"local_ask{n}"] for n in (1, 2, 3, 4)] + \
        [["news", "local_unread"]] + [["news", f"local_new{n}"] for n in (0, 1, 2)] + [["more", "3", "2"]], listed("--board")
    # opening is not answering: what you opened goes away, and is back two minutes after you left it
    for f in waiting.glob("*.json"):
        f.unlink()
    opened = waiting / "opened"
    session("ask", "x", kind="question", age=600)
    session("broke", "x", kind="failed", age=700)
    subprocess.run([str(t / "label"), "--put-off", "local_ask"], check=True, env=env())
    assert listed("--board") == [["needs", "local_broke"], ["more", "0", "0"]], "just opened"
    marks = json.loads(opened.read_text())

    def left(ago, since=0):
        opened.write_text(json.dumps({"local_ask": [marks["local_ask"][0] + since, time.time() - ago]}))

    left(110)
    assert ["back", "local_ask"] not in listed("--board")
    left(130)
    assert listed("--board")[0] == ["back", "local_ask"], listed("--board")
    left(130, since=-50)
    assert listed("--board")[0] == ["needs", "local_ask"], "a new question in a session you once opened is new"
    # as long as you are in the session it does not come back, and once back it stays until clicked
    left(117)
    log.write_text("2026 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_ask\n")
    for there in ("1", "0"):
        left(117)
        watch = subprocess.Popen([str(t / "label"), "--watch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                 env=env(there))

        def seen():
            watch.stdin.write("\n")
            watch.stdin.flush()
            return [line.split("\t")[2].strip() for line in iter(watch.stdout.readline, "\n")]

        assert "local_ask" not in seen()
        time.sleep(4)
        assert ("local_ask" in seen()) == (there == "0"), there
        watch.stdin.close()
        watch.wait()
    # one you never saw is named before those you already opened
    for n in range(4):
        session(f"back{n}", "x", age=900 + n)
        subprocess.run([str(t / "label"), "--put-off", f"local_back{n}"], check=True, env=env())
    opened.write_text(json.dumps({k: [v[0], time.time() - 500] for k, v in json.loads(opened.read_text()).items()}))
    session("fresh", "x", age=5)
    rows = listed("--board")
    assert rows[0] == ["needs", "local_fresh"] and ["needs", "local_broke"] in rows and len(rows) == 5, rows
    for f in waiting.glob("*.json"):
        if f.stem not in ("ask", "broke"):
            f.unlink()
    # an answer closes it for good
    (waiting / "ask.json").unlink()
    left(130)
    assert "local_ask" not in [row[1] for row in listed("--board")]
    opened.write_text("{")
    assert ["needs", "local_broke"] in listed("--board"), "a broken file hides nothing"
    opened.unlink()
    log.write_text("")
    # Codex: read straight from its own session records
    for f in waiting.glob("*.json"):
        f.unlink()
    codex = t / "codex/sessions/2026/12/30"
    codex.mkdir(parents=True)
    (waiting / "codex-since").write_text("0")

    def stamp(age):
        return datetime.fromtimestamp(time.time() - age, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")

    def rollout(tid, rows, originator="Codex Desktop", source="vscode"):
        meta = {"type": "session_meta", "payload": {"id": tid, "originator": originator, "source": source,
                                                    "cwd": "/x/shop", "base_instructions": "x" * 100_000}}
        (codex / f"rollout-{tid}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in [meta, *rows]))

    def event(kind, age):
        return {"timestamp": stamp(age), "type": "event_msg", "payload": {"type": kind}}

    ask = {"timestamp": stamp(50), "type": "response_item",
           "payload": {"type": "function_call", "name": "request_user_input_async"}}
    reply = {"timestamp": stamp(40), "type": "response_item", "payload": {"type": "message", "role": "user"}}
    rollout("done", [event("task_started", 90), event("task_complete", 30)])
    rollout("asks", [event("task_started", 90), ask])
    rollout("answered", [event("task_started", 90), ask, reply])
    rollout("working", [event("task_complete", 90), event("task_started", 20)])
    rollout("asked-then-done", [event("task_started", 90), {**ask, "timestamp": stamp(60)}, event("task_complete", 25)])
    rollout("answered-then-done", [event("task_started", 90), ask, reply, event("task_complete", 28)])
    rollout("aborted", [event("task_started", 90), event("turn_aborted", 20)])
    rollout("old", [event("task_complete", 13 * 3600)])
    rollout("helper", [event("task_complete", 30)], source={"subagent": {}})
    rollout("script", [event("task_complete", 30)], originator="codex_exec", source="exec")
    (t / "codex/session_index.jsonl").write_text(
        json.dumps({"id": "done", "thread_name": "old name"}) + "\n" +
        json.dumps({"id": "done", "thread_name": "Shop"}) + "\n")
    assert listed() == [["done", "shop", "answered-then-done"], ["done", "Shop", "done"], ["question", "shop", "asks"],
                        ["question", "shop", "asked-then-done"]], listed()
    subprocess.run([str(t / "label"), "--put-off", "asks"], check=True, env=env())
    assert "asks" not in [row[2] for row in listed()]
    marks = json.loads((waiting / "opened").read_text())
    (waiting / "opened").write_text(json.dumps({"asks": [marks["asks"][0], time.time() - 130]}))
    assert ["back", "asks"] in listed("--board")
    (waiting / "opened").unlink()
    # a question stays open while Codex keeps writing, far past the part we re-read
    noise = {"timestamp": stamp(5), "type": "response_item", "payload": {"type": "function_call_output", "output": "y" * 300_000}}
    rollout("asks", [event("task_started", 90), ask, noise])
    assert "asks" in [row[2] for row in listed()], "first sight of a long record"
    rollout("asks", [event("task_started", 90), ask])
    watch = subprocess.Popen([str(t / "label"), "--watch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                             env=env())

    def look():
        watch.stdin.write("\n")
        watch.stdin.flush()
        return [line.rstrip("\n").split("\t")[2] for line in iter(watch.stdout.readline, "\n")]

    assert "asks" in look()
    with open(codex / "rollout-asks.jsonl", "a") as f:
        f.write((json.dumps(noise) + "\n") * 2)
    assert "asks" in look(), "no new verdict in the tail keeps the old one"
    # an answer with a picture in it is longer than the part we usually re-read
    with open(codex / "rollout-asks.jsonl", "a") as f:
        f.write(json.dumps({**reply, "payload": {**reply["payload"], "content": "z" * 1_300_000}}) + "\n")
        f.write(json.dumps(event("task_complete", 1)) + "\n")
    watch.stdin.write("\n")
    watch.stdin.flush()
    after = [line.rstrip("\n").split("\t") for line in iter(watch.stdout.readline, "\n")]
    assert ["done", "shop", "asks"] in after, after
    watch.stdin.close()
    watch.wait()
    # hiding the question does not hide that the work was finished
    (waiting / "codex-dismissed").write_text(json.dumps({"asked-then-done": time.time() - 60}))
    assert ["done", "shop", "asked-then-done"] in listed(), listed()
    (waiting / "codex-since").write_text(str(time.time()))
    assert listed() == [], "what finished before the first run is not news"
    # a click anywhere on a card must reach our handler, not the drawing under it
    for language in ("en", "he"):
        r = subprocess.run([str(t / "label"), "-AppleLanguages", f"({language})", "--hit"], check=True, capture_output=True, text=True)
        assert set(r.stdout.split()) == {"Hit"}, r.stdout
    # a session folded away measures exactly like one that was never there, so nothing jumps
    r = subprocess.run([str(t / "label"), "--fold"], check=True, capture_output=True, text=True)
    assert set(r.stdout.split()) == {"Fold"}, r.stdout
    # T3 Code: its own database, read only
    for f in codex.glob("*.jsonl"):
        f.unlink()
    (waiting / "t3-since").write_text("0")
    db = sqlite3.connect(t / "t3.sqlite")
    db.executescript("""
        create table orchestration_v2_projection_threads (thread_id, title, archived_at, deleted_at, payload_json);
        create table orchestration_v2_projection_runs (thread_id, ordinal, status, completed_at);
        create table orchestration_v2_projection_runtime_requests (thread_id, kind, status, created_at);
    """)

    def thread(tid, runs=(), asks=(), archived=None, visited=None, parent=None, by="user", **more):
        lineage = {"relationshipToParent": parent, "parentThreadId": "boss", "rootThreadId": "boss"} if parent else {}
        payload = {"lastVisitedAt": visited, "createdBy": by, "lineage": lineage, **more}
        db.execute("insert into orchestration_v2_projection_threads values (?,?,?,?,?)",
                   (tid, tid, archived, None, json.dumps(payload)))
        for n, (status, age) in enumerate(runs):
            db.execute("insert into orchestration_v2_projection_runs values (?,?,?,?)",
                       (tid, n, status, None if status == "running" else stamp(age)))
        for kind, status in asks:
            db.execute("insert into orchestration_v2_projection_runtime_requests values (?,?,?,?)",
                       (tid, kind, status, stamp(20)))
        db.commit()

    thread("finished", runs=[("completed", 100)])
    thread("crashed", runs=[("failed", 100)])
    thread("seen", runs=[("completed", 100)], visited=stamp(10))
    thread("busy", runs=[("completed", 100), ("running", 0)])
    thread("stopped", runs=[("interrupted", 30)])
    thread("asking", runs=[("running", 0)], asks=[("user_input", "pending")])
    thread("wants", runs=[("running", 0)], asks=[("command", "pending")])
    thread("answered", runs=[("running", 0)], asks=[("command", "resolved")])
    thread("shelved", runs=[("completed", 30)], archived=stamp(5))
    thread("child", runs=[("completed", 30)], parent="subagent")
    thread("boss", runs=[("running", 0)])
    thread("helper-asks", runs=[("running", 0)], asks=[("command", "pending")], parent="subagent")
    thread("put-away", runs=[("completed", 30)], settledOverride="settled")
    thread("later", runs=[("completed", 30)], snoozedUntil=stamp(-3600))
    thread("robot", runs=[("completed", 30)], by="agent")
    thread("robot-seen-then-ran", runs=[("completed", 30)], by="agent", visited=stamp(100))
    got = sorted([row[0], row[2]] for row in listed())
    assert got == [["approve", "boss"], ["approve", "wants"], ["done", "finished"], ["done", "robot-seen-then-ran"],
                   ["failed", "crashed"], ["question", "asking"]], got
    (t / "t3.sqlite").unlink()
    assert listed() == [], "no T3 on this machine is fine"
print("ok label")
