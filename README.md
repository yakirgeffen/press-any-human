# Press Any Human

Shows which AI agents are waiting for you. A small label that floats on your Mac.

![An agent asks “Should I put it live?” and pokes a man in headphones, who does not respond. The label shows him three waiting agents. He opens one, drifts off without answering, and its card comes back. He answers all three, the label disappears, and he lies unplugged in a deckchair.](docs/demo.gif)

[Watch the film with sound](docs/film.mp4)

- **Needs you**, on top: a session (one conversation with an agent) asked you something, waits for your OK, or stopped on an error.
- **Finished**, quiet rows below: a session is done and you have not looked yet.
- **Opening is not answering.** Click a card and the session opens. Leave without answering and the card comes back two minutes later.

It works with the desktop apps **Claude** (Code sessions), **Codex** and **T3 Code**. Sessions you run in a terminal are not shown.

## Install

You need a Mac with macOS 13 or later and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/yakirgeffen/press-any-human.git
cd press-any-human
python3 install.py
```

This builds the app on your Mac, adds hooks (small commands Claude runs when something happens in a session) to `~/.claude/settings.json` (a backup is kept in `~/.claude`) and starts the label at login. Nothing shows until a session needs you or finishes. If Claude is already open, start a new session so it picks up the hooks.

To stop it until the next login:

```sh
launchctl bootout gui/$(id -u)/press-any-human
```

To remove everything it added:

```sh
python3 install.py --uninstall
```

The backups of your settings stay in `~/.claude`. Delete them when you no longer need them.

## Use

| | |
|---|---|
| Click | Opens the session |
| Right click | Hides it until something new happens in that session |
| Drag | Moves the label, on every screen |

The label is in Hebrew when that is your Mac's first language, and in English otherwise. With "Reduce motion" on, nothing moves.

## Privacy

Everything stays on your Mac. The label makes no network requests, and it never shows or saves what was said in a session. It does show the **names** of your sessions (for a Codex session without a name, its folder name), on every screen, so people see them when you share your screen.

It keeps each session's id, state and time in `~/.claude/waiting`.

To know who is waiting it reads:

- **Claude**: the hooks above (a short Python script that runs around each tool call, in terminal sessions too), plus the desktop app's own session list and log.
- **Codex**: its session records in `~/.codex`.
- **T3 Code**: its local database, opened read only.

## Good to know

These apps do not offer an official way to ask "who is waiting?", so the label reads their local files. An update to one of them can break its cards until this is updated too.

- Codex approval requests are not shown, only questions and finished work.
- Codex does not say which session is on screen. So the two minutes count from your click, and a finished row stays until you click or hide it.
- T3 Code has no link to a single session. A click only brings the app forward, and the card stays until T3 Code marks it as handled.
- Anything older than 12 hours is dropped.

## Tests

```sh
python3 -I tests/test_hook.py
python3 -I tests/test_label.py
```

## Licence

The code is under the [MIT licence](LICENSE). The typeface, IBM Plex Sans Hebrew, is under the [SIL Open Font License](fonts/OFL.txt). The film in `docs` (`film.mp4` and `demo.gif`) is not part of the MIT licence; its music was written for it and its sound effects come from [Pixabay](https://pixabay.com/service/license-summary/).

Not affiliated with Anthropic, OpenAI or T3.
