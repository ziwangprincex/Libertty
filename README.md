<p align="center"><img src="assets/icon/png/libertty-256.png" width="128" alt="Libertty"></p>

# Libertty

English | [简体中文](README.zh-CN.md)

Libertty is a native macOS terminal that keeps your shells running when you quit. Leave a build in one pane and a diff in another. When you reopen the app, the same sessions, splits and scrollback are there.

Sessions run in `liberttyd` on your Mac or an SSH host. The Mac app uses Swift, AppKit and Metal, with Ghostty’s VT engine for terminal emulation. [libghostty-vt](https://github.com/ghostty-org/ghostty)

## Install

On an Apple silicon Mac running macOS 14 or later, install with Homebrew.

```sh
brew install --cask ziwangprincex/libertty/libertty
```

For a manual install, download the DMG and drag Libertty to Applications. If macOS blocks the first launch of the self-signed app, try opening it once, then choose **System Settings → Privacy & Security → Open Anyway**. [Download the latest release](https://github.com/ziwangprincex/Libertty/releases/latest)

Libertty checks for updates. Its shells include the `libertty` command on `PATH`. Homebrew also links the command for other terminals.

Version 0.7.23 adds Agent Inbox, parallel team plans, shareable workspaces and custom blocks. [Release notes](docs/CHANGELOG.md#0723)

## Try it in a project

In a Git checkout with a `README.md`, open the file beside your shell and inspect the layout.

```sh
libertty +open --split README.md
libertty +layout
```

To run a command below the original shell, target its session with `$LIBERTTY_SESSION`. This gives Git 30% of the split.

```sh
libertty +run --block "$LIBERTTY_SESSION" --split below --ratio 30 \
  --wait -- git status --short
```

`+run` prints the new session ID. With `--wait` it also returns Git’s exit code. Arguments after `--` go directly to Git.

### Navigate a workspace

- Press `⌘⇧P` to find an action. Press `⌘,` to open Settings, search for a title or a key such as `font-size`, and hit Return to jump to it.
- Group tabs in a workspace. Use a pane’s header to split, float or zoom it.
- Open Markdown with Mermaid diagrams, source files, images or PDFs beside the terminal. Use `libertty +open --wait FILE` to wait for an edit to finish.

### Work with coding agents

Press `⌘J` to jump to a pane that needs attention. Run `libertty +diff --turn` to review the agent’s latest changes. The Git pane lets you stage individual hunks.

Choose **File → New Tab in Worktree…** (`⌥⌘T`) to give an agent its own branch and directory. Use `libertty +history` to find previous conversations.

Open **Agent Inbox** in the palette to answer pending prompts and view team reports. Save local project layouts as JSON, run a team plan, or add a panel written in HTML and JavaScript. [Workbench examples](examples/workbench/)

## Work on an SSH host

Choose **File → Connect to Host…** or use an existing SSH destination. Libertty uses your SSH configuration and installs a per-user daemon on the host. Remote programs survive a lost connection. Hosts can run Apple silicon macOS or Linux on x86_64 or aarch64.

```sh
libertty +connect devbox
libertty +open --host devbox /tmp/build.log
libertty +cp devbox:/tmp/build.log ./build.log
```

Replace `devbox` with your host and `/tmp/build.log` with an existing file. `+open --host` opens a read-only snapshot on this Mac. `+cp` copies in either direction over SFTP. To open a service running on the host, click its localhost URL in a remote pane or choose **Forward Port…** from the palette.

For browser access to the Mac’s panes, enable Web Access and pair a device. Set `web-access-input = false` for viewing only.

## Automate Libertty

Start with `libertty +help`. The CLI, Lua and JavaScript plugins share 27 methods. Look up a method’s parameters before calling it.

```sh
libertty +api list
libertty +api describe capture
libertty +api call list --json
```

Check which agent guides and hooks are installed, then preview what setup would change.

```sh
libertty +skill status --json
libertty +skill setup --dry-run
```

`libertty +events --for waiting --once` waits until a program needs input. Set `remote-control = false` to restrict the automation API to read-only methods. Programs can also draw native cards in terminal output. [Terminal surface protocol](docs/surface-protocol.md)

## Configure

Edit `~/.config/libertty/config` or use **⌘,**. Changes apply on save. The file uses Ghostty’s config syntax. Shell integration supports zsh, bash and fish.

```sh
libertty +show-config --changes
libertty +validate-config
libertty +import-ghostty --dry-run
```

## Sessions and automation

- After quitting the Mac app, use `+tab rename`, `+tab select`, `+tab move` and `+zoom` on a saved local terminal. Reopen the app to see the change in the original session.
- With 0.7.22 on both Macs and the SSH host, the same workspace shares terminal tab order, titles, new and closed tabs, split positions, sizes, focus and zoom. Reconnecting picks up the host’s latest layout. Window position, sidebar and font size stay local. Mixed document splits and parked panes pause structural updates.
- In a JavaScript plugin, `libertty.call("list").sessions` returns the local sessions. The local daemon routes window requests to the app.

### Run Lua in the daemon

Save this in `~/.config/libertty/init.lua` on the machine running `liberttyd`. If `XDG_CONFIG_HOME` is set, use `$XDG_CONFIG_HOME/libertty/init.lua`.

```lua
local count = 0
libertty.on("session-started", function(event) count = count + 1 end)
libertty.command("starts", function() return count end)
```

Run `libertty +script reload`, open a terminal tab, then run `libertty +script run starts`. The counter lives until the next successful reload or daemon restart. Use `+script list` to see commands. All three commands accept `--host HOST`.

### Settings and Inspector

In Settings, longer explanations wrap below the setting name. The Inspector groups the working directory, Git changes, ports and processes with space between the visible groups.

[Roadmap](docs/roadmap.md) · [Changelog](docs/CHANGELOG.md)

## Build and test

Building the Mac app requires Swift 6 and Zig 0.17.x. The bundled web pages are prebuilt. Run these commands from the repository root.

```sh
git submodule update --init vendor/ghostty
scripts/build-libghostty-vt.sh
scripts/bundle.sh
swift test
zsh tests/run.sh
```

The app bundle is `build/Libertty.app`. Before launching a development copy alongside the installed app, give it a private daemon and data directory as described in the development guide. [Development and release guide](docs/DEVELOPMENT.md) · [Benchmarks](bench/RESULTS.md) · [Third-party notices](Resources/THIRD-PARTY-NOTICES.txt)
