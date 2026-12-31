<h1><img src="docs/cover.svg" alt="Press Any Human. An agent’s window asks “Should I put it live?” and an arrow keeps pressing the button on a man in headphones. His eyes are shut." width="100%"></h1>

**Shows which AI agents are waiting for you.** A small label that floats on your Mac, for Claude, Codex and T3 Code. Free and open source.

[Install](#install) · [Use](#use) · [Privacy](#privacy) · [If a card is missing](#if-a-card-is-missing) · [Contribute](CONTRIBUTING.md)

https://github.com/user-attachments/assets/90067286-47d6-4272-91c1-990b9b370b2a

## What it shows

<img src="docs/parts.png" alt="The label and its parts. 1: the heading Needs you, the sessions waiting for you. 2: session name. 3: the app, and why it stopped. 4: how long it has waited. 5: rows below for sessions that finished and you have not seen yet." width="100%">

A session is one conversation with an agent. It gets a card when it asked you something, needs your OK, or was stopped by an error. When it is only finished, it gets a quiet row below. When there is neither, the label is gone.

- **Codex** shows questions and finished work, not approval requests or errors.
- A question written as plain text at the end of a message counts as finished: a row, not a card.
- Codex and T3 Code cards name their app. A card with no app name is Claude.

### Opening is not answering

<img src="docs/returns.png" alt="1: you open the card. 2: you drift off without answering. 3: two minutes later the card is back and says Opened, no answer." width="100%">

Open a card, leave without answering, and two minutes later it is back and says **Opened, no answer**.

## Install

You need a Mac with macOS 13.5 or later and at least one of the desktop apps **Claude** (Code sessions), **Codex** or **T3 Code**. Sessions you run in a terminal are not shown.

There is no ready-made download yet: the installer builds the app from this source, on your Mac. It adds hooks to Claude’s settings and starts the label at every login. It runs with your user’s permissions, like any script, so you may want to read [install.py](install.py) and [hook.py](hook.py) first.

1. Get Apple’s command line tools, version 15 or later, if you do not have them:

   ```sh
   xcode-select --install
   ```

2. Download and install:

   ```sh
   git clone https://github.com/yakirgeffen/press-any-human.git
   cd press-any-human
   python3 install.py
   ```

3. If Claude is open, start a new session, so it picks up the label’s hooks.

**Check that it works:** ask an agent for something short and switch to another app before it finishes. When it is done, a row appears at the bottom left of the screen.

Sessions that were already waiting before you installed are not shown, so check those yourself once.

<details>
<summary>What the installer changes on your Mac</summary>

- Builds the app from the source in this folder, on your Mac.
- Puts it in `~/.claude/press-any-human`, and starts it now and at every login with `~/Library/LaunchAgents/press-any-human.plist`.
- Adds hooks to `~/.claude/settings.json`. Hooks are small commands Claude runs when something happens in a session. These run on every message and tool call, only note that a session is waiting, and never approve or block anything. You can read them in [hook.py](hook.py).
- Keeps your previous settings in `~/.claude` as `settings.json.backup-…`.
- Changes nothing in Codex or T3 Code.

</details>

**Update:** `git pull && python3 install.py` in the same folder. The label never checks for new versions, because it makes no network requests. To hear about them, choose **Watch**, **Custom**, **Releases** at the top of this page.

**Stop until the next login:** `launchctl bootout gui/$(id -u)/press-any-human`

**Start it again:** `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/press-any-human.plist`

**Remove:** `python3 install.py --uninstall` in the same folder; if you deleted it, clone it again. This takes out the app, its hooks, its login item and its notes about sessions. The backups of your settings stay in `~/.claude` until you delete them. If your settings hold keys, so do the backups.

## Use

<img src="docs/controls.png" alt="Click a card to open it, right click to hide it, drag to move the label." width="100%">

- **Click** opens the session. In T3 Code it only brings the app forward.
- **Right click** hides it until something new happens in that session.
- **Drag** moves the label. It starts at the bottom left and sits in the same place on every screen.

The label is in Hebrew when that is your Mac’s first language, and in English otherwise. With Reduce Motion on, nothing moves.

## Privacy

Everything stays on your Mac. The label makes no network requests, and it never shows or saves what was said in a session.

It does show the **names** of your sessions, on every screen, so people see them when you share yours. A Codex session without a name shows its folder name.

| It reads | To know |
|---|---|
| **Claude**: its own hooks, the desktop app’s session list and log. Claude hands each hook your message or the tool’s input and result; the hook keeps only the session’s id and what happened, and drops the rest | Who asked, who finished, which session is open |
| **Codex**: session records in `~/.codex`. These hold the conversation; the label looks only for questions and finished turns | Who asked, who finished |
| **T3 Code**: its local database, read only. The label asks it only for session names, states and times | Who is waiting, who finished |

In `~/.claude/waiting` it keeps session ids, the state and time of each, and which ones you opened or hid. No names and no content. Claude sessions you run in a terminal are noted there too, but not shown.

## If a card is missing

First check that `press-any-human` is running, in Activity Monitor. If it is not, run `python3 install.py` again. If only Claude’s cards are missing, start a new Claude session.

Apart from Claude’s hooks, the label depends on local files these apps keep for themselves. An update to one of them can break its cards until this is updated too. If that happens, [tell me](https://github.com/yakirgeffen/press-any-human/issues/new/choose).

What it cannot do today:

- **Codex** does not say which session is on screen. The two minutes count from your click, and a finished row stays until you click it, hide it or write in that session again.
- **T3 Code** cards stay after a click, until T3 Code marks them as handled or you hide them.
- Anything older than 12 hours is not shown.

## License

The code is under the [MIT License](LICENSE). The typeface, IBM Plex Sans Hebrew, is under the [SIL Open Font License](fonts/OFL.txt). The film and the pictures in `docs` are not under the MIT License: they are [© 2026 Yakir Geffen](docs/LICENSE.txt). The film’s music was written for it. Its sound effects are from Pixabay, under the [Pixabay Content License](https://pixabay.com/service/license-summary/).

Press Any Human is an independent project. It is not affiliated with, endorsed by or sponsored by Anthropic, OpenAI or T3 Tools. Claude, Codex and T3 Code are their names, used here only to say which apps the label works with.

<img src="docs/off.png" alt="The man lies in a deckchair, his plug out of the wall. It’s now safe to turn off your human." width="100%">
