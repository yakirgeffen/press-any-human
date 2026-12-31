# Contributing

A card that is missing or wrong is the most useful thing you can report: these apps change often. Use the [bug form](https://github.com/yakirgeffen/press-any-human/issues/new/choose).

Before a larger change, open an issue first, so we agree on it before you spend the time.

## The parts

| File | What it does |
|---|---|
| `hook.py` | Runs inside Claude’s hooks and keeps one small file per waiting session. It never prints and never fails. |
| `label.swift` | The label: reads the waiting sessions, draws the cards, opens and hides them. |
| `install.py` | Builds, installs, updates and removes. |

There are no dependencies beyond Apple’s command line tools. Please keep it that way.

## Try a change

```sh
python3 -I tests/test_hook.py
python3 -I tests/test_label.py
```

Both use temporary folders and do not touch your own settings or sessions. The first also builds into `out/`, which git ignores. To see the label without installing it:

```sh
mkdir -p out && cp -R fonts out/
swiftc -parse-as-library label.swift -o out/label
out/label --snapshot out/label.png question approve failed done Codex:question+
```

Write them newest first. Finished ones (`done`) are always drawn below the rest. A `+` is a card you opened and did not answer, so it came back.

## Pull requests

One change at a time, with a test when behaviour changes. The label must stay quiet: no network requests, no session content on screen or on disk, and nothing that moves without a reason.

By sending a pull request you agree that your code and text are under the [MIT License](LICENSE). Please ask before you send new pictures, sounds or fonts.
