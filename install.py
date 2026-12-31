"""Builds and installs Press Any Human:  python3 install.py
Removes it again:                     python3 install.py --uninstall

It adds hooks to ~/.claude/settings.json (a backup is kept) and starts the label at login.
"""
import json, os, plistlib, pwd, shutil, subprocess, sys, tempfile, time
from pathlib import Path

home = Path.home()
here = Path(__file__).resolve().parent
remove = "--uninstall" in sys.argv
settings = (home / ".claude/settings.json").resolve()  # it may be a link into a dotfiles folder
script = home / ".claude/press-any-human/hook.py"  # a copy: moving this folder must not break hooks
# "|| true": if Python cannot even open the file it exits with 2, which Claude reads as "block"
command = f'[ ! -f "{script}" ] || /usr/bin/python3 -I "{script}" 2>/dev/null || true'
EVENTS = ["PermissionRequest", "PreToolUse", "PostToolUse", "PostToolUseFailure",
          "UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"]

if not remove:
    if sys.platform != "darwin" or subprocess.run(["xcode-select", "-p"], capture_output=True).returncode:
        sys.exit("This needs a Mac with Apple's command line tools. Get them with: xcode-select --install")

text = settings.read_text() if settings.exists() else ""
try:
    data = json.loads(text) if text.strip() else {}
    hooks = data.get("hooks") or {}
    new = json.loads(json.dumps(hooks))
    [g.get("hooks") for groups in new.values() for g in groups]
except (ValueError, AttributeError, TypeError) as error:
    sys.exit(f"Cannot read {settings}: {error}\nNothing was changed. Fix that file and run this again.")
if settings.exists() and not (os.access(settings, os.W_OK) and os.access(settings.parent, os.W_OK)):
    sys.exit(f"Cannot write {settings}. Nothing was changed.")

if not remove:
    (here / "out").mkdir(exist_ok=True)
    print("Building, this takes a moment.", flush=True)
    if subprocess.run(["swiftc", "-O", "-parse-as-library", here / "label.swift", "-o", here / "out/label"]).returncode:
        sys.exit("The build failed, see above. Nothing was changed.")
settings.parent.mkdir(parents=True, exist_ok=True)
for event in EVENTS:
    groups = []
    for group in new.get(event, []):  # take out only our own line; you may have added yours beside it
        kept = [h for h in group.get("hooks", []) if str(script) not in (h.get("command") or "")]
        if kept or not group.get("hooks"):
            groups.append({**group, "hooks": kept} if kept else group)
    if not remove:
        groups.append({"hooks": [{"type": "command", "command": command, "timeout": 5}]})
    if groups:
        new[event] = groups
    else:
        new.pop(event, None)

if not remove:
    script.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(here / "hook.py", script)
    shutil.copytree(here / "fonts", script.with_name("fonts"), dirs_exist_ok=True)
if new != hooks:
    if settings.exists():  # kept in ~/.claude, so a copy never lands in a dotfiles repo
        backup = home / f".claude/settings.json.backup-{time.strftime('%Y%m%d-%H%M%S')}"
        shutil.copy(settings, backup)  # copy keeps the mode
        print(f"Your previous settings are in {backup}")
    data["hooks"] = new
    if not new:
        del data["hooks"]
    handle, tmp = tempfile.mkstemp(dir=settings.parent)  # 0600 from the start: settings can hold secrets
    with os.fdopen(handle, "w") as out:
        out.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    if settings.exists():
        shutil.copymode(settings, tmp)
    os.replace(tmp, settings)
AGENT = "press-any-human"
app = script.with_name(AGENT)  # this is the name Login Items shows
plist = home / f"Library/LaunchAgents/{AGENT}.plist"
# tests point HOME elsewhere; only the real home may talk to launchd
real = str(home) == pwd.getpwuid(os.getuid()).pw_dir
domain = f"gui/{os.getuid()}"

if real:
    subprocess.run(["launchctl", "bootout", f"{domain}/{AGENT}"], capture_output=True)  # not loaded is fine
if remove:
    plist.unlink(missing_ok=True)
    shutil.rmtree(script.parent, ignore_errors=True)
    shutil.rmtree(home / ".claude/waiting", ignore_errors=True)
    if real:
        subprocess.run(["defaults", "delete", AGENT], capture_output=True)  # where you dragged it to
else:
    app.unlink(missing_ok=True)  # a fresh file, so macOS does not reject a rewritten signed binary
    shutil.copy(here / "out/label", app)
    plist.parent.mkdir(parents=True, exist_ok=True)
    plist.write_bytes(plistlib.dumps({"Label": AGENT, "ProgramArguments": [str(app)], "RunAtLoad": True,
                                      "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive"}))
    if real:
        for attempt in range(10):  # bootout finishes in the background; bootstrap fails until it has
            done = subprocess.run(["launchctl", "bootstrap", domain, str(plist)], capture_output=True)
            if done.returncode == 0:
                break
            time.sleep(0.5)
        else:
            sys.exit(f"could not start the label: {done.stderr.decode().strip()}")
print("Press Any Human removed." if remove else "Press Any Human installed. It appears when a session needs you.")
