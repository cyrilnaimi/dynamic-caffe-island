<p align="center">
  <img src="docs/manual/img/icon.png" width="128" alt="Caffe Island icon">
</p>

<h1 align="center">Caffe Island</h1>

<p align="center">
  Keep your Mac awake — from a Dynamic Island.<br>
  Even if your Mac has no notch. Free, open source (MIT), Intel + Apple silicon.
</p>

<p align="center">
  <img src="docs/manual/img/en-expanded.png" width="533" alt="Expanded island during a keep-awake session">
</p>

## Features

- **A notch on every Mac.** A black island hangs from the top of the screen: it
  wraps the real notch on notched MacBooks and simulates one everywhere else.
- **Keep awake in one hover.** 15 min, 30 min, 1 h, 2 h, ∞ or **until a
  specific time** (a time already passed today means tomorrow). `+15m` / `+1h`
  while running, one-click **Stop**.
- **While an app or command runs**: `caffe -- make test`, `caffe --app Xcode`,
  or pick an app in the menu. Ends by itself when it exits.
- **Live countdown** in the island and a fixed-width menu bar item — and, when
  idle, how long until the screensaver / display sleep.
- **Settings** (<kbd>⌘,</kbd>): notch or floating pill, hide when idle, which
  display, hide over full-screen apps, hide the menu bar item, open at login,
  battery guard.
- **Glances (optional, off by default)** next to the keep-awake countdown:
  - **Claude usage** as activity rings: session, week (all models) and the
    model-specific week when your plan has one, with reset times and a
    one-time warning at 80 % and 100 %. Read from your installed Claude Code's
    own `/usage` report (no tokens spent, no Claude settings changed).
  - **GitHub notifications**: the GitHub mark and your unread count, a report
    by type (pull requests, issues, checks, discussions, releases) with a
    "need you" count, and a short toast when new ones arrive. Uses your
    [GitHub CLI](https://cli.github.com) sign-in; read-only.
  - Choose what the island shows (keep-awake, Claude usage, GitHub) in
    Settings ▸ Glances; each glance checks its requirements there.
- **Spotlight, Siri & Shortcuts** actions: *Keep Mac Awake*, *…for Minutes*,
  *…Until*, *…While App Runs*, *Let Mac Sleep*, *Get Claude Usage*,
  *Get Unread GitHub Notifications*, *Show or Hide a Glance*, *Refresh a Glance*.
- **Automation**: global hotkey <kbd>⌃⌥C</kbd>, `caffe://` URLs, and a tiny
  `caffe` CLI.
- **Tiny footprint**: under 1 % CPU, ~15 MB RAM, no special permissions. Uses
  the same power-assertion mechanism as `caffeinate`. **No network unless you
  opt in**: the GitHub glance reads `api.github.com` every 15 minutes; the
  Claude glance makes no request itself (Claude Code fetches its own usage).
- English and French ([add your language](docs/LOCALIZATION.md)).

📖 **[User manual](docs/manual/index.html)** (English / Français)

## Install

Download the latest `.dmg` from **Releases**, drag the app to Applications and
launch it. Requires macOS 13 Ventura or later; one universal binary for Intel
and Apple silicon.

Or build it yourself:

```bash
brew install xcodegen
scripts/build-release.sh --install     # universal Release build → /Applications
```

## Use it from anywhere

```bash
caffe 45                                # 45 minutes   (scripts/caffe)
caffe -- swift test                     # while the command runs
open -g "caffe://until?time=19:45"      # until 19:45
open -g "caffe://stop"
```

| URL | Action |
|---|---|
| `caffe://start?minutes=N` · `caffe://N` | Keep awake N minutes (1–1440) |
| `caffe://until?time=HH:MM` · `caffe://until/HHMM` | Until a time of day |
| `caffe://indefinite` | Until stopped |
| `caffe://while?pid=PID` · `caffe://while?app=NAME` | While a process / app runs |
| `caffe://stop` · `caffe://toggle` | Stop · toggle the default duration |
| `caffe://peek` · `caffe://pick` · `caffe://settings` | Open the island · the Until window · Settings |
| `caffe://usage` · `caffe://github` | Open the island on a glance |
| `caffe://usage/refresh` · `caffe://github/refresh` | Refresh a glance now |
| `caffe://usage/on` · `…/off` · `caffe://github/on` · `…/off` | Show / hide a glance |
| `caffe://usage/open` · `caffe://github/open` | Open the Claude usage page · GitHub notifications |
| `caffe://settings/usage` · `caffe://settings/github` | Glance settings |

## Develop

```bash
xcodegen generate                       # DynamicCaffeIsland.xcodeproj (git-ignored)
swift test --package-path Packages      # unit + contract tests
scripts/e2e.sh                          # end-to-end test of the installed app
python3 scripts/i18n-check.py           # localization lint
```

CI builds and tests natively on Intel and Apple silicon for every push. Pushing
a `v*` tag builds one universal binary, smoke-tests it on both architectures
and publishes a DMG + ZIP release. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](./LICENSE). Bundled third-party material (Octicons, MIT) and trademark
notes: [App/ACKNOWLEDGEMENTS.md](App/ACKNOWLEDGEMENTS.md).
