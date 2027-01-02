# Changelog

## 0.7.23

> Answer agents from one inbox, run parallel tasks with review steps, share workspace layouts and install custom panels.

- Open Agent Inbox from the Activity bell or the command palette. See the agent’s terminal, reply to a question or pick a numbered option. After a reply the inbox selects the next waiting agent. Authentication stays in the terminal.
- Choose Run Agent Team… or run `libertty +team run PLAN.json`. Jobs can run in parallel or depend on other jobs. Use `worktree` for an isolated checkout and `reviewOf` to inspect a worker’s changes there. Reports include exit codes and output. See Team runs in Agent Inbox.
- Save the active local workspace as JSON and open it in another checkout. Templates support nested splits, commands, files, web pages and blocks. Use `+workspace check FILE.json` to see the commands before opening a shared template.
- Install an HTML and JavaScript block with `+block install DIRECTORY` or `+block install github:OWNER/REPO`. Each manifest declares its automation methods. Blocks can save state, exchange messages and open beside a terminal with `+block open NAME --split`.
- [Try the workspace, team plan and custom panel examples](https://github.com/ziwangprincex/Libertty/tree/v0.7.23/examples/workbench).

## 0.7.22

> Share terminal layouts across Macs, edit saved tabs after quitting, and run Lua commands in liberttyd.

- Open the same SSH workspace on two Macs to share terminal tab order, titles, new and closed tabs, split positions and sizes, focus and zoom. Reconnecting picks up the host’s latest layout. Update both Macs and the host daemon. Each Mac keeps its own window position, sidebar and font size. Mixed document splits and parked panes pause structural updates.
- After quitting the app, use `+tab rename`, `+tab move`, `+tab select` or `+zoom` on a saved local session. Reopen Libertty to see the changes. Creating or closing tabs still uses a running window for confirmation and Undo.
- JavaScript plugins can now use `libertty.call`. Plugins, Lua and `+api` share 27 methods and their argument checks. The local daemon routes window commands to the app.
- On macOS and Linux, register event handlers and commands in `~/.config/libertty/init.lua`. Use `+script list`, `+script reload` and `+script run NAME [TEXT]` locally or with `--host HOST`. A failed reload keeps the previous script running.
- Long explanations wrap below setting names. The Inspector groups the working directory, Git changes, ports and processes, with spacing between visible groups.

## 0.7.21

> Find settings faster, arrange tabs and panes from the command line, and run a task with its exit status.

- Settings opens on Interface. General groups app preferences. Customize Tabs, Customize Panes and Advanced Font Settings have their own pages. Search by title or config key and press Return to highlight a control. Existing config keys and shortcuts still work.
- Use `+tab` or `+window` to list, inspect, create, rename, select, move or close a tab by session. Closing follows the app’s confirmation and Undo behavior. `+zoom --on` and `--off` control a split explicitly. Layout queries avoid redundant session lookups.
- Select a session by label, creation order or 4–7 leading or trailing ID digits. Ambiguous selectors fail. `+session`, `+block`, `+client` and `+config` group related commands. `+whoami` shows the current session.
- `+run --wait -- PROGRAM ARG...` prints a session ID and returns the program’s exit code. Use `--block TARGET --split below --ratio 30` to give it 30% of the split. Arguments after `--` stay literal.
- `+skill status` checks agent guides and hooks. `+skill show` prints the current guide. Setup and removal use the same confirmations and backups as `+agent-setup`. `+block types` lists built-in block types. `+completion` and `+fwd` are aliases for `+completions` and `+forward`.
- `+cp` transfers files in either direction over SFTP. `+open --host HOST FILE` downloads a read-only preview to this Mac.
- `+api list/describe/call` shares 24 methods with Lua’s `libertty.call`, including tab and pane operations. Both reject unknown arguments and invalid types. Existing scripts that passed extra options should remove them.

## 0.7.20

> Settings page titles now line up with the settings below them and stay readable as you scroll.

- In Settings, scrolling a long page such as Terminal keeps its rows below the title bar. Back and Forward sit beside the page title.

## 0.7.19

> Try nine cursor effects in Settings, including Rainbow, Comet and Frozen. The preview lets you click anywhere in the sample to move the cursor.

- Choose Warp, Sweep, Comet, Blaze, Blaze (Tapered), Blaze (No Trail), Rainbow or Gradient, or try Frozen for an ice-blue trail. Open Settings → Terminal → Cursor to replay the effect and set the blink speed.
- Rainbow and Gradient now draw over text and keep their sRGB colors on Display P3 terminals. Rainbow's colors follow the elapsed animation time and the position in the window.
- Themes read from an installed Rex use their published interface colors for panels, borders, text and selection highlights.

## 0.7.18

> The interface's icons come back in installed copies: the app bundle's icon data was looked for one folder above where it is.

- **The interface icons in an installed copy**: `PackedResource.directory` checked `Contents/Resources/line.json.deflate` for the app bundle, but the file is at `Contents/Resources/kubai-icons/line.json.deflate`. The check only ever passed in a build tree (where the path beside the sources is the repository's `Resources/kubai-icons`), so an installed Libertty found no icon data — every Kubai icon (tabs, buttons, Settings) was blank unless it ran from the checkout it was built in. The bundle candidate now names `kubai-icons`; the catalogue's byte-range index from 0.7.16 is back, and 0.7.17's whole-file decoding (which chased the wrong cause) is reverted.

## 0.7.17

> The interface's icons are back on macOS 27: the icon catalogue now decodes its data file whole, as the upstream package does.

- **The interface icons are back**: on macOS 27 every Kubai lookup through the icon catalogue's byte-range index came back nil, so tabs, buttons and Settings drew no icons. The catalogue now decodes the data file whole, as the upstream package does; the index is gone.

## 0.7.16

> Claude Code's conversations really come back now: its hook reaches the terminal, a window closed a moment ago comes back as it was, Claude Code's tabs wear its logo, and a setting found in Search is scrolled to.

- **Claude Code's resume report reaches the terminal**: Claude Code (2.1.353) starts its hooks in a session of their own, with no terminal, so 0.7.15's report (OSC 7577) never left the hook and nothing was recorded. The hook now writes to the terminal of the nearest parent that has one — the agent's own.
- **A window closed a moment ago comes back as it was**: closing a window hides it for `undo-timeout` (5 seconds) first; the Dock icon (or Open Libertty, New Window) with no other window open now brings that one back, its programs still running, instead of opening an empty window while the closed one ended behind it. A closed window kept to come back resumed (`closed-windows.json`) is no longer forgotten as soon as any other window is saved.
- **Claude Code's tabs wear its logo**: Claude Code's own build runs `~/.local/share/claude/versions/2.1.353`, a process the system names "2.1.353", so its tab showed a "2". A program named for its version now goes by the name it was started by — the tab, the sidebar's groups, `+list-sessions` and the Inspector say Claude Code.
- **Search Settings scrolls to what it found**: a result clicked (or Return) opened its page but left it at the top; the control is now scrolled to the middle of the page and lit, on every page — Remote Hosts' Keys, Proxy and ssh rows are lit too.
- Inside: `AgentCLI.ancestorTerminal`; `ForegroundProgram.processName` public, used wherever a process is named; `ScrollIntoView`; `appkit-keys` checks ⌘. under any input source (Pinyin types 。).

## 0.7.15

> Conversations of Claude Code, Codex, Pi, OMP and OpenCode come back after closing and reopening Libertty, as in Rex: the agent hooks report the resume command (OSC 7577), and a window closed with a conversation in it comes back resumed.

- **The agents' resume commands, reported** (OSC 7577, Program Resume): the agents don't report how to start them again themselves, so — as Rex's hook does for Rex — Libertty's hooks (installed by `+agent-setup`) now write the report when they run, signed with the pane's token (`OSC7577_TOKEN`): Claude Code at SessionStart `claude --resume <id>` (and clears it at SessionEnd), Codex at a turn's end `codex resume <thread-id>`, and Pi, OMP and OpenCode at SessionStart `pi|omp|opencode --session <id>` — each with the flags it was really started with. With `program-resume = true` and the agent named in `program-resume-trust` (`claude`, `codex`, `pi`, `omp`, `opencode`), a pane that comes back without its program (liberttyd lost its sessions: a reboot, a crash) starts the conversation again, flags and all. The trust check takes a resume form only when its prefix (`--resume <id>`, `resume <id>`, `--session <id>`) is added in front of the arguments the process really was started with — nothing else added, dropped or changed.
- **A window closed with a conversation comes back resumed**: closing a window while an agent (Claude Code, Codex, Pi, OMP, OpenCode) runs keeps what was in it — the program's resume record, or its conversation under `resume-agents` — in the data folder's `closed-windows.json` (the newest four). Reopening Libertty, or asking for a window (the Dock icon, Open Libertty, New Window, the hotkey) when none is open, brings that window back and resumes the conversation in its pane, as Rex's restored panes come back to what ran in them. A window saved normally, a normal quit with windows open, and Quit and End Sessions leave nothing to come back to.
- Inside: `ProgramResume.launchVerified` accepts the resume forms for a trusted program (`--resume <id>`, `resume <id>`, `--session <id>`); `ProgramResume.isResumeID`; `ClosedWindows` and its tests; `ProgramResumeTests` cover the resume forms and the hooks' reports round-tripping through `ProgramResume.parse`.

## 0.7.14

> Layout kept by liberttyd (`+tabs`, `+layout`), and the rest of Rex's settings: cursor thickness, rounded corners and smooth movement with a live preview, bright bold text, keeping a session open when its last tab closes, asking before a program reads the clipboard, an ssh proxy, session links, port forwards filtered and closed all at once, Open at Login, and Paste and Match Style.

- **Layout in liberttyd** (roadmap §18, P0–P1): the window layout (SavedState and the rest) moved to LiberttyCore, unchanged on disk. liberttyd answers a new `layouts` request with every Mac's layout as JSON and keeps them in a file beside its socket, so the liberttyd its guardian starts after a crash has the windows back as well as the sessions; `libertty +tabs` and `libertty +layout` (`--all`, `--json`, `--host`) read them, asking a running app to save first so a split just made shows.
- **Cursor** (`cursor-thickness`, `cursor-rounded`, `cursor-smooth`): the cursor's stroke from 0.5 to 3 pixels, rounded corners (a bar and an underline as capsules), and a short glide from cell to cell instead of a jump (off under Reduce Motion). Settings ▸ Terminal ▸ Cursor draws the cursor as these settings make it, and the Typography preview shows it too.
- **Bold text in bright colors** (`bold-bright = off | always | light | dark`): bold text in the theme's eight ANSI colors is drawn in its bright half, always or for light or dark themes only.
- **Closing the last tab** (`closing-last-tab = close | keep`): keep leaves the session open with no tabs when its last tab closes or its program exits — the workspace stays in the sidebar, the pane says so and opens a new tab (⌘T), and documents opened beside the last terminal stay.
- **Undo Close's time in Settings**: `undo-timeout` as a choice (off, 5, 15 or 30 seconds, 1 or 5 minutes).
- **Clipboard reads ask first** (`clipboard-read = allow | ask | deny`): with ask, a program reading the clipboard shows Allow / Always Allow / Don't Allow once, named by the program and host; Always Allow remembers the program (on every host) until Libertty quits.
- **An ssh proxy** (`ssh-proxy = socks5://host:port | http://user:pass@host:port`): Libertty's ssh connections go through a SOCKS5 (with user name and password) or HTTP CONNECT (Basic) proxy with `ProxyCommand`; your own ssh is untouched. Settings ▸ Remote Hosts ▸ Proxy.
- **Port forwards** (Settings ▸ Remote Hosts): a Filter forwards field, Close All Port Forwards (each close still undoable), and No matching port forwards when nothing matches.
- **Session links**: Copy Session Link (⌘⌥C, the palette, Edit ▸ Copy Session Link) copies `libertty://session/<id>`; opening one brings that session's pane forward, attaches the session in the front local window if no window shows it, or says it couldn't. The app bundle registers the `libertty` URL scheme.
- **Show Key Hints, List Next, List Previous**: `show_key_hints` lists the keys that can follow the sequence under way or a key mode's keys at once; `list_next` and `list_previous` move the command palette's highlight as ↓ and ↑ do.
- **Open at Login** (`open-at-login`): Settings ▸ Interface ▸ Launch adds Libertty to macOS's Login Items, with a way to Login Items when macOS asks for approval; development builds say it isn't available.
- **Smaller things**: Paste and Match Style (⌥⇧⌘V, `paste_matching_style`: plain text only); Copy Relative Path and Show Original in Finder (for links) in the sidebar's file menu; Show Other Remote Hosts and About This Connection on the host chip.
- Inside: `RexParityTests`; `+proxy-connect` and `+clipboard-ask` as hidden commands; the Chinese table covers the new settings and prompts.

## 0.7.13

> Rex 1.0's settings, in Libertty: Display P3, text kept to the theme's colors, faux bold and italic, five cursor trails, rounded selections and a shine on copy, a sidebar text size, a toolbar that hides, notifications as cards in the window, a quieter activity sound, launching without a window or a Dock icon, and actions to move tabs, close the others and copy a pane's ID or a bug report's details.

- **Colors and fonts**
  - **Display P3** (`window-colorspace = display-p3`, Ghostty's key): the theme's colors and the ones programs ask for are read as Display P3, so on a wide-gamut screen the same values show more saturated. The pane, its dimming and the window around it, the Quick Terminal, picture in picture and floating panes use the same space. Settings ▸ Terminal ▸ Colors.
  - **Keep text to the theme's colors** (`force-theme-palette`, off by default): text a program colors itself, in 24-bit or 256 colors, is drawn in the nearest of the theme's colors — nearest as the eye sees it, in OKLab — so every program's output stays in the theme. Backgrounds and the theme's own 16 colors are left alone.
  - **Faux bold and italic** (`font-synthetic-style`, as in Ghostty): a font with no bold or italic of its own, such as Monaco, showed such text as regular. Italic is now slanted and bold drawn heavier, bold italic both; `false`, or `no-bold` / `no-italic` / `no-bold-italic`, turns them off.
- **Cursor and selection**
  - **Cursor trails in five looks** (`cursor-trail-style`): with `cursor-trail = true`, a jump of the cursor leaves a fade (the trail as before), a smear, a comet, a ripple or a rainbow. Each plays for a fraction of a second and a pane draws no frames once it's done; Reduce Motion turns them off.
  - **The cursor's blink speed** (`cursor-blink-interval`, 100–2000 ms, default 600).
  - **Keep the cursor's style** (`cursor-style-force`): `cursor-style` is the shape drawn, whatever a program asks for (an editor's bar in insert mode); whether it blinks is still the program's to say.
  - **Rounded selections** (`selection-round-corners`, on by default): the selection's corners are rounded, the inside of a turn where it steps across lines too.
  - **A shine when copying** (`copy-shine`, on by default): ⌘C, copy on select and copy mode's y sweep a light across what was copied. Off under Reduce Motion.
- **The window**
  - **Sidebar text size** (`sidebar-font-size`, 10–20 points, default 13.5): the tabs' names, their second lines, the group headers and the rows grow and shrink together, the selection card too. Changing `sidebar-rows` while Libertty runs now takes effect at once, as it should have.
  - **Hide the toolbar** (`toolbar = always | hover | hidden`): hidden, the window's top row leaves the layout and the panes and sidebar take its room. On hover it comes back over the panes when the pointer reaches the top edge; `reveal_toolbar` (the palette's Show Toolbar) shows it for a moment. Shown again, it doesn't resize the panes.
  - **Notifications as cards in the window** (`notification-style = system | window | both`, `notification-position`): a card over the panes of the window in front, in any of six places, three at most; a click goes to its pane. With no window to show it, a banner goes out after all. The default is macOS's banners, as before.
  - **Activity sound volume** (`program-status-sound-volume`, 0 to 1 or a percentage).
- **The app**
  - **Start without a window** (`initial-window = false`, as in Ghostty): Libertty starts in the background, its sessions running on in liberttyd; the Dock icon, the menu bar, a global hotkey or New Window brings last time's windows back. A folder from Finder, `+new-window` or `+open` still opens at once, and an update's restart brings back the windows that were open.
  - **Out of the Dock** (`macos-hidden = always`, as in Ghostty): no Dock icon and no place in ⌘-Tab, the menu-bar icon shown instead whatever `menu-bar-icon` says; it switches live.
  - **Links to other apps** (`app-links = ask | allow | deny`): what ⌘-clicking a program's `vscode:`, `slack:` or `zoommtg:` link does. It asks by default, as before; a link to a file that would run always asks.
- **Actions**: `move_tab:N` (as in Ghostty: N places along the list, round past either end, within its group in a grouped sidebar); `move_tab_to_workspace:next|previous|N` (the window follows it; a workspace's last terminal tab takes its documents along and the workspace ends); `close_other_tabs` and `close_other_panes` (asking once about running programs and unsaved documents; Undo brings them back); `copy_pane_id` (the pane's `$LIBERTTY_SESSION`); `copy_debug_info` (Help ▸ Copy Debug Info: the version, the Mac and macOS, the windows, liberttyd's state and the settings changed from the defaults — paths, commands, host names and keybind text left out).
- Inside: the cursor effects and the shine are Libertty's own Metal shader, one quad each, drawn only while they play. New checks: `color-font` and `cursor-effects` by pixel; the fixtures `colorspace`, `toolbar`, `sidebar-text-size`, `notification-cards`, `move-tab`, `move-tab-workspace`, `close-others`, `copy-ids`, `app-links`; `CursorEffectsTests`, `WindowChromeSettingsTests`, `DebugInfoTests`. The snapshot probe draws an animation at a moment of its choosing (`--effect-at`, `--shine-at`); the UI probe gains `expect-colorspace:`, clipboard and link steps, and records outside links instead of opening them. Seen only off screen so far: Display P3 on a wide-gamut display, the toolbar's hover at the real top edge, `initial-window` and `macos-hidden` at a real launch, and the quieter sound.

## 0.7.12

> 鼠标移到顶上那排图标上时，图标不再往下跳一个标题栏的高度。

- **悬停的图标停在原位**：在全尺寸内容的窗口里，标题栏也是一块安全区，画动效的视图把它当成了上边距——顶上那排图标悬停时整体下移一个标题栏的高度、压到下面一排图标上，鼠标移开也不回去（切窗口重新布局才恢复）。现在动效不认任何安全区，图标就在它原来的位置播放。
- Inside: 动效的覆盖视图钉在按钮上，每次布局和播放期间都按图片实际所在的位置重新摆放；`LineIconsTests` 在带标题栏的全尺寸窗口里画一次动效，检查墨迹居中——去掉修复这条会失败。

## 0.7.11

> Programs can ask how big the screen and its cells are; GIFs and other kitty animations play; OSC 99 notifications arrive from kitty's clients; ⌘R resets input modes a killed program left on; ⌃-scroll resizes the text; a pane can be swapped with the one beside it; a middle click closes a tab in the sidebar; Lua scripts drive sessions; agents can be handed their own key mode; a browser can be given its own device token instead of the link's secret.

- **Key modes (Rex's)**: a named table of keybinds that apply only while it's on — `keybind = cmd+r=enter_mode:resize`, `keybind = resize/arrow_left=resize_split:left,10`, `keybind = resize/enter=exit_mode`. Modes stack; `exit_all_modes` leaves them all, Escape the innermost (unless it binds Escape), `enter_mode:NAME:once` leaves after one of its keys has acted; a key the mode doesn't bind does what it usually does unless the mode is `exclusive`. Every pane shows which modes are on, and `+list-keybinds` lists them.
- **Web Access: pair a device instead of sharing the link's secret**: `libertty +pair` (or Pair a Device… in the panel) issues a code good once, for two minutes; the device that opens the link with it gets a token of its own, and `+devices revoke ID` (or the panel's Revoke) cuts that one off at once — its open pages disconnect. Tokens are kept as SHA-256 hashes in a 0600 file; codes and tokens are compared in constant time, and a wrong code counts toward the limiter every connection shares.

- **Program Resume (OSC 7577, Rex's protocol)**: a program in a pane can say how to start it again (`claude --resume …`), signed with a token only its session has; after a restart a pane that comes back without its program runs it again — only for programs named in `program-resume-trust`, only when the program, its arguments and its folder still check out. Off by default (`program-resume = true` to turn on).
- **`libertty +do`: Lua 5.4 scripts** drive sessions in one go: `libertty.call("list"|"send"|"capture"|"sendKey"|"wait"…)`, `libertty.on(event, fn)`, `libertty.wait(event, filter, timeout)`, `libertty.exec{argv}`, timers, JSON; `--for` gives up (124). A script can't end the process, use a shell, or load C libraries or bytecode; its memory and output are capped. Refused with `remote-control = false`.
- **Command line, for agents and scripts**: `+split` and `+new-session` take `--label NAME` (the session goes by that name in its tab and `+list-sessions`) and `--env NAME=VALUE` (or a bare `--env NAME` to copy this shell's) — what the pane starts sees it, on a host too. `+capture --no-unwrap` keeps each screen row its own line and `--no-trim` keeps the spaces at its end, for a caller that wants the rows as drawn rather than the text the program wrote. The sessions report `progress` (OSC 9;4) and `program` to `+events`. Host panes are named by the host's liberttyd, not this Mac's.
- **The interface's icons are Kubai Icons' line style** ([icons.kubai.design](https://icons.kubai.design/), MIT): every icon in the app — the window's buttons, the sidebar, the tabs, the panes, the command palette, the menus and the Settings pages — is drawn from Kubai's line set, each with a motion of its own. A button plays its icon's motion while the pointer is on it; menus and lists show the still picture. Libertty's own full-colour feature icons are gone, replaced by these (the app icon itself is unchanged).
- Inside: the icons are vendored in `Sources/KubaiIcons/` (line style only, from kubai-icons-swift 0.21.1; see its README for the two small changes the Command Line Tools need) with the data in `Resources/kubai-icons/`; `Design/LineIcons.swift` maps every icon the app names to one of them, and draws each icon the first time it is needed instead of decoding all 1438 at launch (9 MB rather than 47). `LineIconsTests` fails for an icon the app uses that has no Kubai icon, and for one that draws nothing.
- **Size queries are answered**: a program asking its pixel size, its cell's size or its rows and columns (CSI 14/16/18/19 t — yazi's image preview, neovim) got no answer at all. The pane answers with the window's geometry, and liberttyd answers for a session no window shows. In-band size reports (mode 2048) go out as soon as the size is known and again when the window resizes, as neovim expects.
- **Kitty graphics animations play**: a GIF in `kitten icat`, a yazi preview, a program playing a spin of frames showed its first frame for good — nothing ticked the animation. A frame drawn asks for the next one when it is due; a hidden pane and a stopped animation ask for nothing. A cell size change (a font size, a display moved to another display) now reaches the size queries too.
- **Reset Input Modes** (`reset_input_modes`, ⌘R): when a program is killed or crashes with the mouse, focus reporting, bracketed paste or kitty's keyboard flags on (and the cursor hidden), the shell's prompt behind it is stuck with them. ⌘R turns them off, shows the cursor, and tells liberttyd's copy of the session as well; the screen and the scrollback stay. The command palette's Reset Input Modes and `libertty +action reset_input_modes` do the same.
- **Swap a pane with the one next to it**: `swap_split:left|right|up|down` trades the focused pane with the one `goto_split` goes to, the keyboard staying with the pane that moved (unbound by default: add it as a keybind, in Settings ▸ Keybinds or `keybind = cmd+alt+shift+arrow_left=swap_split:left`).
- **⌃-scroll resizes the text** (1 point per line, `ctrl-scroll-zoom`, on by default): on a trackpad Ctrl and two fingers zoom instead of being a modified wheel report to the program. Settings ▸ Terminal turns it off, and a program that tracks the mouse hears the wheel again.
- **Kitty desktop notifications (OSC 99)** reach the notification center where OSC 9's go: title and body, sent in one sequence or in chunks joined by their id, base64 payloads, and the `p=?` query answered with what Libertty does with a click (shows its pane).
- **A middle click on a sidebar tab's row closes it**, by the same path its × does — a busy program is still asked about first.
- Inside: the fixtures `size-reports`, `kitty-animation`, `kitty-notifications`, `reset-input-modes` (and `-liberttyd`), `swap-split`, `scroll-zoom` (and `-off`), `sidebar-middle-click`; the probe gains `--kitty-animation-probe`; daemon tests for a size query with no window; kitty notifications read partial or huge sequences without growing or holding a piece of one for good; a middle click's press and release must still land on the same row (the sidebar reads them before a cell does).

## 0.7.10

> Sessions survive an update while a program floods its terminal; a bell storm no longer freezes the app; shell integration fixes for bash, zsh and fish; keybinds on every keyboard layout.

- **Sessions and liberttyd**
  - Updating while a program floods its terminal (`yes`, a long build) no longer ends your sessions: liberttyd never heard it was being replaced, so the new one gave up waiting and every session not yet handed over ended.
  - A takeover goes on past a session it can't read instead of losing the ones after it; a program that closes its terminal and keeps running no longer stalls its session.
  - A pane gives back the memory a big screen snapshot took, instead of holding it until it closes.
- **A bell storm no longer freezes the app**: `cat` of a binary file rang the bell thousands of times, each one a beep, a flash and a tab retitled. Bells that come together ring once, and a flood of title changes is one update.
- **Shell integration**
  - bash: a `PROMPT_COMMAND` ending in `;` (`history -a; `) no longer makes every prompt a syntax error; with `HISTCONTROL=ignorespace` (Ubuntu's default), a command typed with a leading space is no longer reported as the one before it.
  - bash, zsh and fish: a folder whose name holds a control character can no longer run an escape sequence of its own when you `cd` into it (one could set the clipboard).
  - fish: no `hostname` program needed (minimal containers complained on every `cd`); a host's fish panes keep its `XDG_DATA_DIRS`.
- **Keys**
  - Keybinds work on Russian, Greek and other layouts whose keys type no key name: ⌃и is `ctrl+b`, as in Ghostty.
  - ⌃/ reaches the program where "/" takes Shift (German ⇧7, French, Spanish).
  - Keypad Enter submits a prompt to an agent as Return does, and ⌃ with it reaches the program.
- **Safety**
  - `remote-control = false` also refuses a window asked for at launch (`open -a Libertty --args --new-window command=…`) and `libertty +update` without `--check`.
  - `libertty +update` shows the update feed's text without any escape sequences in it.
  - A small PNG claiming a huge image no longer takes a gigabyte to decode; endless distinct invisible characters no longer grow the glyph cache for good.
- Inside: a settings change during a catch-up from liberttyd can no longer race the terminal's queue; new tests for releasing a flooding pty, a connection's buffer after a big frame and a send cut short, keybinds on other layouts, and remote-control at launch.

## 0.7.9

> Keys macOS kept from the terminal reach its program: ⌃Return (Claude Code's "send now"), ⌃/, and ⌘ keys no menu has.

- **⌃Return reaches the program**: macOS took it for Show Contextual Menu before the pane had it, so Claude Code's "send now" (`chat:sendNow`, ⌃Return) did nothing in Libertty. With the kitty keyboard protocol on, the program now gets ⌃Return as it should.
- **⌃/ reaches the program** (⌃_, the undo of Emacs, readline and Claude Code): macOS beeped at it and could hand it to another view.
- **A ⌘ key no menu has reaches the program** (as the kitty keyboard protocol reports it): macOS could make a command of it — ⌘. is Cancel — that never reached the pane.
- Inside: the fixture `appkit-keys`; `--ui-probe` gains `key-equivalent:` and `key-command:`, which press a key as AppKit does, offered as a key equivalent first.

## 0.7.8

> The rest of the bug hunt: windows, the palette and the sidebar, Settings, hosts and forwards, the composer and the prompt queue, documents and the browser — and the prompt queue and composer drafts now survive a restart.

- **Prompt queue and composer**
  - Queued prompts and composer drafts come back with their panes after Libertty restarts (a quit, an update): kept privately in Libertty's data folder, the queue paused until you resume it.
  - The queue holds while something you typed waits unsent in the pane (a draft in Claude Code's box, a half-written command), however long; an input method's Return or a new line doesn't count as sending. Where the screen can't tell, it holds while you type, and its tag says why it waits.
  - A popped-out composer stays open while its tab is in the background; its typing no longer lingers on Edit ▸ Undo; a long web page pasted into it converts at once.
- **Windows and tabs**
  - Closing the window's last pane or tab asks once and closes it (it could ask twice and stay open); Undo Close Window can't bring back one that has closed for good meanwhile.
  - A pane closed while a document beside it had the keyboard no longer leaves the tab pointing at it (⌘D did nothing, a parked pane could vanish); a tab moved to another window brings its floating panes' buttons along.
  - The Quick Terminal closes with ⌘W, Close Tab and Close Window.
  - A restart into an update while you work in another app stays behind it.
  - The Dock badge and the menu bar's count follow Undo Close, count the Quick Terminal, and count a session shown in two windows once.
- **Command palette and sidebar**
  - The palette opens at once whatever liberttyd is doing; its Themes chip and Change Theme… start on the theme in use and try nothing out until you move.
  - The sidebar's activity filter shows itself when it's on and goes when its field closes; filtered-out tabs leave no gaps; a click in a grouped sidebar picks the tab clicked.
  - A tab's menu is in the interface's language; VoiceOver reads a sidebar row's state and news.
- **Settings and themes**
  - A shortcut recorded for an action with two default keys (Full Screen, Previous/Next Tab…) is its only key; keys registered from any app pause while a recorder listens; `keybind = clear` leaves the global hotkeys working.
  - Themes ▸ Import keeps every color; deleting a theme resets only the half that used it; the Themes page's extended-palette switch and Import show in Chinese too.
  - The config file keeps its CRLF line endings; an empty or relative `XDG_CONFIG_HOME` is ignored.
- **Hosts and forwards**
  - A host rebuilt or with Libertty's files gone is set up again on Retry instead of reconnecting forever.
  - A forward made with no window on its host stays up until closed; a stalled host holds up only its own forwards; `[::1]:5173` works.
  - A new tab opened while liberttyd is being replaced (an update) waits a moment instead of falling back to a shell that won't outlive the app; liberttyd's lock passes from the old one to the new one and its guardian shares it, so neither an update nor a crash can lose sessions to a liberttyd started at the wrong moment.
  - `libertty` takes `--host` only before `-e` or `--` (`+split -e vite --host 0.0.0.0` runs vite with its own flag); `+new-window` and `+new-tab` with Libertty not running start it as usual.
- **Documents and the browser**
  - A board, drawing or notebook follows its file when the file tree renames or moves it.
  - Browser pages get `alert()`, `confirm()` and `prompt()` as sheets, and file inputs open a panel to choose what to upload.
  - Undoing a file tree change that can't be done says so and where the item is; a file that grows past 5 MB while open stops being read whole at each change.
- Inside: new fixtures `palette-themes`, `palette-sessions`, `closed-beside-document`, `floating-moved`, `close-once`, `prompt-queue-draft`, `prompt-queue-restart`, `selection-drag-away`, `browser-dialogs`, `document-grows`, `liberttyd-replacing`; `--ui-probe` gains `tree-rename`, `open-split`, `other-click`, `pick-files`, `drag-select`, `expect-tabs-packed`, `expect-row-said` and more.

## 0.7.7

> A bug hunt through the whole app: the security holes, crashes and ways to lose work it found are closed — from remote-control and the config file to liberttyd on shared Linux hosts, completions, the prompt queue, documents and undo.

- **Security**
  - On a Linux host, liberttyd's folder in `/tmp` must be yours alone: one another user made first, or a link, isn't used, and a `libertty` command talks only to a liberttyd of its own user. Old uploads are never cleared through a link.
  - `remote-control = false` lets programs in only to read: a request of a kind Libertty doesn't know is refused, where it used to run its action. With it off, `+set`, `+unset` and `+import-ghostty` are refused to programs too (Settings and the config file still change everything).
  - `browser-automation`, `remote-control` and `config-file` stay yours to change: no `+action set_setting:…`, request, script or key bound by a program sets them, and a value with a line break in it can't slip a second line into the config file.
  - A completion never types a name with a control character in it (a package.json script whose name holds a newline would have run its second line), and script, branch and file names are escaped inside quotes as well as outside.
  - Prompts queued for an agent that exits wait, paused, instead of going to the shell.
  - A rendered document (a README) goes nowhere nobody clicked: no redirect, no form sending what you typed elsewhere, no `target=_blank` link opening a script without asking.
  - Conversation IDs that start with `-` aren't typed into `claude --resume`; the update dialog's notes link only to GitHub over https.
- **Crashes**: a huge `notify-on-command-finish-after` (1e20, inf) crashed the command palette; ssh ending mid-upload of the host helper took Libertty down; a flood of OSC 7502 surfaces, an inline surface as a program switched screens, a very long Markdown paragraph, a bad Web Access frame, a remote liberttyd's out-of-range numbers, and `--timeout inf` or `+validate-config --config-file=` could each crash it.
- **Sessions kept**
  - liberttyd raises its descriptor limit and, out of descriptors, waits instead of exiting with every session; a session showing many large images still attaches and survives an update's handover; one started during a handover begins in the new liberttyd; after a crash the guardian keeps liberttyd's lock for the one it starts.
  - A pane's terminal can't leak into another pane's shell, a program that ends at once is always heard, and two mirrored panes closing together end their program.
  - Undo Close brings a pane back from another workspace, or a tab into a minimized window; what truly can't come back ends instead of running on unseen.
  - The Quick Terminal's session no longer comes back as an extra window at launch, ⌘Q asks about its unsaved documents, and Quit and End Sessions ends it.
- **Work kept**
  - Saving a document that changed on disk asks again, even when its "changed on disk" bar went unanswered.
  - A file renamed or moved in the sidebar takes its open document along; a board, drawing or notebook keeps its tags and attributes when saved.
  - `set_setting` on a palette color, a key or a font feature changes that one line, not every line of its kind; a config file kept as a link stays a link; `bell-features = audio` reads as the alert sound.
  - The composer keeps a prompt queued for a pane whose program has ended; a window kept for Undo Close takes no queued prompts.
  - An update that can't put its new copy in place puts the old one back.
- **Fixed**
  - A pane could stop updating after a scroll or a selection made while it was idle.
  - A read-only pane took text from an input method while broadcasting, and clicks on what its program drew.
  - Import from Ghostty in Settings works with `remote-control = false`.
  - Show Changes and the Git panel's diffs stop at 2 MB instead of freezing the window.
  - A notebook's Jupyter log no longer keeps a thread busy after the server exits.
  - The 1Password and other ssh agents' sockets in folders with spaces work.
- Inside: the fixtures `close-undo-elsewhere`, `document-navigation`, `broadcast-readonly`, `composer-exited`, `prompt-queue-closed`; `tests/daemon-limits-test.sh`; unit tests for Markdown, Web Access, the daemon, the updater and more.

## 0.7.6

> After Rex's newest build: Forward, to go back the way Back went, and Mark Tab as Unread, a dot on a tab you mean to come back to.

- **Back and Forward, as a browser has them** (`focus_back:pane` / `:tab`, `focus_forward:pane` / `:tab`): Back goes one further each time you press it, however long you take between presses, and Forward retraces those steps toward where you started. Focus moving anywhere else ends the walk, and with it the way forward; Back starts again from where you are then. The 3-second window is gone. `focus_recent` still goes back and forth between the last two. On no key by default: the command palette's Go Back / Go Forward a Pane or a Tab, and Settings ▸ Shortcuts, to bind.
- **Mark Tab as Unread** (a tab's menu in the sidebar or the strip, the command palette, `toggle_tab_unread`): a filled dot beside the tab's name says you meant to come back to it, the tab in front's too. It stays until you come back to the tab from another one, or choose Mark Tab as Read; the sidebar's Finished or Failed filter lists it. It goes where the tab goes and is remembered with the window. Marking a tab read clears what it did while you weren't looking, too.
- The news ring's tooltip is in the interface's language.
- Inside: `roundtrip:` in `--ui-probe` checks the unread marks; the fixture `tab-unread`.

## 0.7.5

> After Rex's newer builds: back to the pane or tab you were in before, tabs under the panes, Merge into Current Tab, Mute Tab, Attach Files… and Attach from Photos…, and background update downloads that wait out Low Data Mode and hotspots.

- **Back to where you were** (`focus_back:pane`, `focus_back:tab`): the pane, or the tab, you were in before this one, in any tab or window. Pressed again within 3 seconds it goes one further back; later it starts again from where you are. `focus_recent:pane` / `:tab` go back and forth between the last two. On no key by default: in the command palette (Go Back a Pane, Go Back a Tab, Toggle Recent Pane, Toggle Recent Tab) and Settings ▸ Shortcuts, to bind.
- **Tabs under the panes**: `tab-bar = bottom` (Settings ▸ Interface ▸ Tab style ▸ Below). It works as the strip on top does — rename in place, drag to reorder, `tab-fill` — and the panes keep the whole height above it; minimized floating panes stay above it, and a page or an editor in a tab starts under the window's buttons.
- **Merge into Current Tab**, in a tab's menu (the sidebar's or the strip's): another tab's panes join the tab you're in, beside the focused pane and arranged as they were, its parked and floating panes too. Their programs keep running, and that tab goes. (Not two tabs each made in a worktree.)
- **Mute Tab**: a muted tab keeps working and showing what it does — its badge, its ring, the pane's edge lighting up, its entries in Activity — but doesn't interrupt you: no bell or program-state sound, no notification, no Dock bounce, and it isn't counted on the Dock's badge or the menu bar's icon. A struck-through speaker beside its name says so, and VoiceOver says "muted". `toggle_tab_mute`, the palette's Mute Tab / Unmute Tab, or a tab's menu. It's remembered with the window, goes where the tab goes, and a pane moved out of it takes it along.
- **Attach Files… and Attach from Photos…** (Edit menu, the terminal's menu, the command palette; `insert_file` / `insert_photo` to bind a key): pick files and folders, or photos and videos in the system's Photos picker, and their paths are typed as dropping them would — quoted, one word each; on a host's pane they're uploaded there first. What Photos gives is kept as a file in its own format (a HEIC stays HEIC) where pasted images are, for a week; the picker runs apart from Libertty, so it asks no access to your library.
- **Updates wait for a network that costs nothing**: with `auto-update = download`, the background download doesn't start in Low Data Mode or over a hotspot, stops if the network turns into one, and starts again by itself on one that doesn't. Check for Updates goes ahead regardless.
- Fixed: with the sidebar hidden, switching tabs could hide the window's buttons in the panes' top row; a floating pane or the parked card in a top corner could sit under them. A closed pane kept for Undo no longer rings the bell.
- **The command palette is words only**: no picture before each row — the plain glyphs and Libertty's colored icons side by side didn't make one look. A setting's choices keep a ✓ for the one in use, and a script's any-of-these its boxes.
- The menu bar icon's menu, and the palette's setting choices (Change Theme…, Cursor Style…, Line Height… and the rest), are in the interface's language.
- Inside: `--ui-probe` gains `expect-strip-at`, `tab-menu:` / `tab-menu-not:`, `expect-muted`, `insert-files:` / `insert-photos:`, and `expect-status` reports banners, bounces and the bell; the fixtures `focus-history`, `tab-bar-bottom`, `move-into-tab`, `tab-mute`, `insert-file`. `tests/update-test.sh` wants a liberttyd of its own (docs/DEVELOPMENT.md).

## 0.7.4

> The rest of the review: ssh's failures that trying again can't fix no longer put Try Again first, a script's question comes before its answer, the tab overview's waiting cards look like terminals and say what's going on with a badge, and Esc closes every one of Libertty's dialogs in Chinese too.

- **ssh's failures that trying again can't fix** — no key exchange method or cipher in common, a name that doesn't resolve, too many keys offered, something that isn't an SSH server — have OK first: Return closes the explanation, and Try Again waits until you've changed something. Those that may pass by themselves (a host that closed at once, a timeout) still try again on Return.
- **A script's question first**: `libertty +pick` and `+input` show what they ask above the answer field, not under it.
- **The tab overview**: a tab not yet laid out at the window's size shows as a tile in your terminal's colors, not a see-through gray card with the terminal behind it showing through; and what a tab's program is doing shows as the sidebar's badge before its name (needing you, failed, done), not as orange text alone.
- **Esc closes every dialog**: in Chinese, Libertty's 取消 buttons didn't answer Esc (macOS gives Esc to a button called Cancel in English or the system's language); now each Cancel has it, and a dialog without one closes with Esc too.
- Activity's Clear is readable: it faded to 1.9:1 against the popover whenever its window wasn't in front.
- The command palette sets sentences in text type and keeps the monospaced type for keys, ports and paths; a folder row's "recent" / "a pane is here" / "new tab here" are translated.
- Inside: `--ui-probe` gains `expect-sheet-default` and `sheet-key:`, and `type:` commits what no key types (中文) as an input method would, instead of dropping it without a word; the fixture `ssh-sheets` in the suite.

## 0.7.3

> After Rex Beta 2003: ports carried to and from a host (a localhost link in a host's pane opens through a forward), liberttyd finding the ports each session listens on, the SSH agent a host's login asks and ssh's failures in plain words, copy mode's f t D, settings bound to keys, minimized floating panes as capsules, and `libertty +pick` / `+input` for scripts. Fixed: a killed full-screen program's mouse and keyboard reporting left on, and the sidebar's selection card narrower than its row.

- **Ports carried to and from a host** (Rex 2003's port forwarding): a `http://localhost:5173/` link in a host's pane used to open on this Mac — the wrong machine. Now the host's own ssh connection carries the port (`ssh -O forward` over the connection that's already up: no second login) and the page opens here, at the same number when it's free; ⌥⌘-click opens it beside the terminal. The command palette's **Forward Port…** takes a port, a `host:port` the host reaches, or a URL, and **Share a Port with HOST…** carries one of this Mac's the other way. Settings ▸ Remote Hosts lists the forwards by where they open ("5173 → 5173 on this Mac"), with Close — undoable for a moment, with Edit ▸ Undo or the Undo left in its place; `libertty +forward open | share | ls | close`. Return on arriving at either page never closes one: a page's Close rows are picked by hand only. A forward belongs to the connection that took it: one that drops and comes back gets its forwards again, and they close with the host's last window.
- **liberttyd finds the ports each session listens on** (Rex 2003): a dev server's port shows in the Inspector a moment after it binds, for a host's panes too (a click forwards it and opens it here), named by what runs it — `vite`, `next`, `http.server`, not `node` or `python3`. `libertty +ports [ID] [--json]`, and a `ports` event (`+events --filter ports`). It looks every 10 s while ports change, backing off to 5 minutes while they don't, and soon after a command starts or ends; an idle shell costs nothing. On a Linux host too (it found nothing there before).
- **The SSH agent a host's login asks** (`ssh-agent`; Settings ▸ Remote Hosts ▸ Keys): ssh's own choice, 1Password, Secretive, Bitwarden, YubiKey, GnuPG, or a socket of your own; only agents really on this Mac are offered, and a line says whether it answers and how many keys it holds. An `IdentityAgent` in `~/.ssh/config` for a host always wins.
- **ssh's failures in plain words**, with what to change: no key exchange, host key type, cipher or MAC in common (and the sshd_config keyword), a host that closes the connection at once (too many half-open connections, or a blocklist), refused, timed out, no route, a name that doesn't resolve, too many keys offered, something that isn't an SSH server. ssh's own words stay under Details; `+hosts check` says the same.
- Fixed: when keys were refused, Libertty offered to load them into the macOS agent even for a host whose `~/.ssh/config` names another one (1Password, Secretive) — the advice now names the agent that host really uses.
- Fixed: a liberttyd first started by an ssh login into this Mac (as a remote host) ran outside your login at the Mac, and the panes it started later had no login keychain. The app now takes it back into your login (as an update does, every session carried over), and an ssh login no longer replaces the Mac's own.
- **Copy mode**: f F t T and a character jump to it in the line, ; and , again (counts too); D copies to the end of the line and leaves. Leaving copy mode puts the view back where it was when copy mode began, unless you scrolled yourself meanwhile.
- **Any setting on a key**: `keybind = cmd+alt+b=toggle_setting:cursor-blink`, `cycle_setting:KEY[:A,B,C]`, `increase_setting:KEY[:STEP]` / `decrease_setting`, `set_setting:KEY=VALUE`, `reset_setting:KEY` — changed live and kept in the config, as the palette's own editing keeps it. The palette also finds "Turn On/Off" for a switch you search for, by words that begin its own (in Chinese, anywhere in its name) — not letters scattered through it.
- Fixed: a full-screen program killed (`kill -9 htop`, a crash) left mouse and focus reporting, bracketed paste and the kitty keyboard protocol on, and moving the mouse at the prompt typed escape codes into the next command. With shell integration, the end of a command puts back the modes the shell had before it; what the shell sets for itself (fish's kitty keyboard, zsh's bracketed paste) stands.
- **Minimized floating panes wait as capsules** in a corner of their tab, with their program and what it's doing; a click brings one back with the keyboard, its menu closes it (undoable). They keep off each pane's cursor line, and move when it does. `floating-minimized-corner` (Settings ▸ Interface ▸ Panes), or drag them to another corner.
- **`libertty +pick` and `+input`**: a script asks the person at the Mac in the command palette — pick from a list (`--multiple`, `--allow-other`, items as arguments or on stdin) or type an answer (`--secure`) — and the answer is printed. `--multiple` rows show their boxes. Esc exits 1; `--timeout` shows the time left beside who asks, and out of time exits 124 saying so on stderr; another question already up over that window exits 5. The question goes when the command dies, or its pane or window closes.
- Fixed: the sidebar's selection card could be narrower or wider than its row (a width change while it glided, or a scroller shown for a moment with a mouse attached) until the selection moved. And with more tabs than fit, the window grew taller instead of the list scrolling.
- The Chinese interface says more in Chinese: Remote Hosts, Settings' liberttyd status, shortcuts and program states, the palette's footers and pane rows, a script's question, Activity's times (they followed the system's language, not Libertty's).
- Fixed: a host pane's Inspector offered Copy Path, Reveal in Finder and Open in an editor for a folder it doesn't have; the command palette's last scope chip was cut off at 1280 points; a page's lines that only explain said "↵ run" and were cut mid-sentence.
- Inside: liberttyd's protocol gains `listPorts` and a `ports` frame and event, and says which login it runs in; a host's older liberttyd works on without them. `--ui-probe` gains `expect-selection-card`, `glide-resize`, `expect-input-modes`, `expect-at-bottom`, `expect-palette-not`, `expect-palette-selected`, `expect-capsules`, `capsule:`, `expect-prompt`, and for UI reviews `pretend-host:`, `ssh-sheet:`, `fake-forward:`; `--forward-probe`; `tests/ports-test.sh`, `tests/forward-test.sh`, and the fixtures `sidebar-card`, `killed-program`, `setting-actions`, `floating-capsules`, `script-prompts`, `forward-page-enter`. The test scripts that start sessions refuse to run against your own liberttyd.

## 0.7.2

> liberttyd no longer takes every terminal with it: the crash agents in two sessions set off about once an hour is fixed, and should liberttyd still go, a guardian keeps every program running while a new liberttyd carries on, the windows' screens as they were.

- **The crash is fixed.** With coding agents in two sessions or more, liberttyd's watch of their screens could trap on a clock read in the wrong order: one session's time, read just before another's look was noted, came out earlier than it, and the unsigned difference ended the process — about once an hour, every session with it, every window closing. The time is read under the lock now.
- **liberttyd going away no longer ends your programs.** A second liberttyd (`liberttyd --guardian`, in Activity Monitor too) holds each session's pty, so when liberttyd crashes, is killed (`kill -9`) or is let go by the system, the shells and agents never notice. The guardian starts a new liberttyd and hands it every session as an update does; the windows reconnect within a second or so. The screens went with the crash, so each window keeps its own and gives it back: nothing is lost on screen, and `+capture` and other windows have it again. Until then a program's output waits in its pty (5 s at most with no window).
- It stands aside when liberttyd goes on purpose: `+daemon stop`, an update or `+daemon restart`, liberttyd leaving once idle, and `kill` (SIGTERM) end or hand over the sessions as before. Three times in a minute and it gives up: something brings liberttyd down again and again, and the sessions end with it.
- If macOS keeps asking for Screen Recording although Libertty is on in its list: that grant is from before 0.7.0 and names that build's ad-hoc signature, which no later build matches (Libertty is signed with its own certificate since). `tccutil reset ScreenCapture dev.libertty.terminal`, then grant it once more; it carries over to every update from then on.
- Fixed: a session starting while another was handed to a newer liberttyd could inherit that one's pty (the copy handed over wasn't close-on-exec).
- Inside: liberttyd's protocol gains `restore` (a window's screen for a session that lost liberttyd's), `keep`, `update`, `forget` and `standDown` (liberttyd to its guardian), and `recovered` in `attached`; a host's older liberttyd works on without them. `Libertty --crash-probe` (a window across a SIGKILL of liberttyd) and `tests/daemon-crash-test.sh` (a crash, a crash loop, SIGTERM) in the suite; `AgentScreenTests.userRulesFromManyQueues` reproduces the trap.

## 0.7.1

> A look over 0.7.0's new screens: removing a queued prompt and closing a floating pane can be undone, the sidebar's quieter text and the autocomplete suggestion read in light mode, and a background tab's mark shows only what its icon doesn't already say.

- **Removing a queued prompt can be undone**: the composer's × keeps it for Edit ▸ Undo, back where it was in the queue; Redo takes it out again.
- **Closing a floating pane can be undone** (⌘W or its ×), as a split's pane can: its program runs on for `undo-timeout`. The keyboard goes back to the split's pane — also when a floating pane's program ends by itself, where it used to go nowhere. The bar's buttons are bigger targets (22 points, 26 apart): minimize and close were 17 apart.
- **Quieter text that still reads**: a sidebar row's second line and folder, a group's count, the sessions not open here and the composer's key hints are 4.5:1 or more on their ground, light or dark (were as low as 3.3:1 in light mode); a group's + and fold arrow 3:1 or more (were 1.9:1).
- **The autocomplete suggestion reads in light mode** (3.7:1, was 2.7:1; 5.0:1 dark), still well short of what's typed.
- A floating pane's bar and the composer's header name the pane as its header does — the program and the folder's own name, truncated in the middle ("Composer — Claude Code  api") — not the full path cut off at its end.
- VoiceOver names a group's + and fold arrow ("New Tab in api"; it read "plus"), and no longer reads the icon of a session not open here.
- **A background tab's mark**: the dot while its program printed is gone (an agent's tab already spins while it works; a dev server's log kept it lit). The ring for a command of 3 s or more, or a bell, finished out of sight stays, only where the tab's icon shows no state of its own, and in a two-line row it sits on the name's line, not between the lines. The top tabs alike.
- The tab overview's cards show each pane as it is, its suggestion and modes included.
- Inside: `--ui-probe`'s shots render the window's layers in order (a floating pane's bar or the composer was drawn under the terminal's text), and a probe ends pending undos before it closes; it gains `expect-unlabeled-sidebar`, `expect-floating-title`, `expect-composer:title~`, `expect-queue:order=` and `expect-news`; InkContrastTests and `sidebar-news.txt` in the suite.

## 0.7.0

> After Rex Beta 1957, Kero 2.1.35, Otty 1.6.5 and Tern 0.8.3: permissions that survive updates, files and screenshots pasted into a host's pane go to the host, liberttyd watching agents' screens with no window open, autocomplete at the prompt, a composer and a prompt queue for agents, floating panes, copy and hint modes, Quick Look, programs that draw native UI in their output, AppleScript, Remote Hosts, a sidebar grouped by project or host, and a faster launch.

- **Permissions survive updates.** Libertty and liberttyd are signed with Libertty's own certificate instead of ad hoc, so macOS takes each update for the same app: Full Disk Access, Screen Recording and Accessibility granted to them stay granted. This update itself is the last one that asks again (the old grants named the old signatures). It isn't notarization: Gatekeeper asks as before on a first launch.
- **Secure Keyboard Entry by itself while a pane reads a password** (`secure-input-on-password`, on; Settings ▸ Terminal ▸ Security; Otty's Auto Secure Input): sudo, ssh and `read -s` turn it on while they wait for the password, and off after. The menu's Secure Keyboard Entry stays your own choice.
- **Files and screenshots pasted or dropped on a host's pane go to the host** (Rex 1957, Kero 2.1.35): sent through its liberttyd first, and the pane gets their paths there, so Claude Code over ssh opens the screenshot. A folder goes with its files. "Uploading to HOST…" shows while they go; liberttyd keeps them a week, 200 MB a file.
- **liberttyd watches agents' screens itself**: Codex, Gemini and the others are working, waiting or done in `libertty +events --for waiting` with no window open, on this Mac or a host, and a host's panes show their agent's logo and state. **Your own agents' rules**: `~/.config/libertty/agents/NAME.toml` (herdr's format, as Kero reads them) or `.json`, read again as they change; one of the same name replaces Libertty's. `libertty +agents [--check]`.
- **Autocomplete at the prompt** (`autocomplete`, on; Settings ▸ Terminal ▸ Autocomplete): dimmed ghost text from your history, ranked by how often and how lately, this folder's first; → / End / ⌃F take it, ⌥→ a word. ⌃⇧Space lists completions under the cursor: history, the subcommands and flags of git, gh, npm, cargo, docker, kubectl, brew and more, executables, branches, scripts, make targets, ssh hosts and paths. Read off the screen, so a host's panes have it too; never while a password is read. Lines starting with a space and what looks like a secret aren't kept; Clear Autocomplete History forgets.
- **The composer** (⌘⇧E): a prompt of several lines for the focused pane, at its bottom or in a window of its own; ⌘Return sends it as one paste and then Return, so an agent takes it as one prompt. Rich text comes in as Markdown, files as their paths. **The prompt queue** (⌘⇧M, `libertty +queue`): prompts that go one at a time as the pane's agent comes to rest, never while it waits on you or you type ("2 queued" on the pane and its tab). **Fork Conversation**: the pane's Claude Code or Codex conversation carried on in a new pane beside it (Otty's fork).
- **Floating panes** (⌥⇧⌘F; Rex's New Floating Pane): a shell of its own floating over the tab's split, moved by its bar, resized by its edges, minimized with its program running on; Toggle Floating Panes (⌥⌘F) brings them back. The layout keeps them.
- **Copy mode** (⌘⇧C): vi keys through the screen and scrollback, v / V / ⌃V to select, y to copy, / and ? to find, { } between prompts. **Hint mode** (⌘⇧H): every link, path, commit hash and IP address on screen gets a label to open (or, in capitals, copy) it. **A click on the command line moves the cursor there** (`cursor-click-to-move`, as Ghostty). **Which-key hints**: after a key sequence's first key, the keys that can follow and what they do.
- **Quick Look** (⌘Y): the files and web pages on screen in the Quick Look panel, the last printed first; ⇧⌘-click previews one.
- **Programs can draw native UI in their output** (OSC 7502, `docs/surface-protocol.md`; after Tern's Surface Protocol): cards inline in the output or panels over the pane, with text, Markdown, buttons, lists, tables, progress, inputs, images and diffs, their events sent back to the program. Every card says which program drew it; it goes still once the program is done. `libertty +surface` for shell scripts. **Command lenses**: after `git status`, a build's errors or a search, a chip on the command line opens them as a list (`command-lenses`).
- **Mermaid diagrams** in Markdown documents, drawn in a sandboxed page of their own (the document's page still runs no scripts), in the theme's colors. Layouts are dagre's: ELK isn't included.
- **AppleScript**: windows, tabs and sessions (their folder, program, status and screen's text); new window, new tab, split, input, run command, perform action, focus.
- **Remote Hosts** (Settings ▸ Remote Hosts; Rex's remote hosts): your hosts in your order, each saying whether it's connected, out of reach or waiting on you, with Connect, Check Connection and Remove. When ssh can't connect for a reason you can fix, it says so and helps: a changed host key (what that may mean, and Remove the Old Key), keys not loaded in ssh-agent (Add Keys). `libertty +hosts`.
- **xterm-ghostty for the hosts you ssh to yourself** (`libertty +terminfo setup HOST`; Rex's `rex terminfo`): installs Libertty's terminfo there, and the shell integration's ssh keeps `TERM=xterm-ghostty` for that host (undercurl, synchronized output). `ssh-terminfo` (off) installs it on the first login by itself.
- **A pane says when another window sized its program** ("Sized by another window · Fit to This Pane"; Rex's "Sized by another client"), and when that window goes the program takes the size of one still there.
- **The file tree changes files**: New File…, New Folder…, Rename in place, Duplicate, Move to Trash, files dropped in from Finder; each one undoable (⌘Z).
- **The command line**: completion for zsh, bash and fish, loaded by the shell integration; `+daemon status | stop | restart | logs`, `+clients`; exit statuses that say what failed (3 no such session, 4 unreachable, 124 out of time); `+send --enter`. `remote-control = false` (Settings ▸ Integrations) refuses the commands that act on the app (`+send`, `+split`, `+action` and the rest) while reading still works.
- **`+browser` for agents** (after Kero's): any browser by ID, page snapshots whose elements have refs to click and type into, waiting for an element, text or URL, keys, cookies; pages not in front are driven too, and nothing comes forward.
- **A beta channel** (`auto-update-channel = stable | beta`; Settings ▸ Advanced ▸ Updates): betas come first there.
- **Less memory**: panes drawing the same font share one glyph atlas, which starts small (4 MB, not 64 MB each): four panes take 59 MB, not 250 MB. Shaders are compiled once, not for every pane.
- **Launches faster**: the first frame showing the prompt comes ~45 ms sooner (~305 ms before, ~260 ms now, off screen on an M5 Pro, in alternating batches of a dozen launches). The menus' icons load as each menu opens, the Web Access panel when it's first chosen, and fonts are warmed on another thread.
- **Quiet sessions cost nothing**: a session's scrollback compression stops checking once it's done, until output comes (one timer for all of them looks once a minute for a resize or a reattach that changed their history); a liberttyd with 100 idle sessions woke ~92 times every ten seconds, now twice.
- **The sidebar groups its tabs** (Kero's projects, `sidebar-group`; Settings ▸ Interface ▸ Tabs, the command palette, a tab's menu ▸ Group Tabs): `project` puts each tab under the git repository its folder is in — a worktree under its repository, a folder outside any under itself, a host's tab under "host · folder" — and `host` under the machine it runs on: This Mac, the window's host, the host an ssh in the pane went to. A header's chevron (or a click on it) folds its group away, keeping only the tab you're in; folded groups are kept with the window. Its + opens a tab in the project's folder. Tabs keep their order inside their group; Move Up/Down and dragging reorder them there, among their group's tabs (the groups keep their order; a tab can't be dragged into another group: its project or host is what puts it there). The filter and the activity menu still apply, and a group with nothing left showing hides. By host, one machine and nothing elsewhere shows no header at all. `none`, the default, is the list as it was.
- Grouped, the sidebar also lists the sessions this Mac's liberttyd and the liberttyd of every host a window here is on keep that no window shows (`+new-session`, a window closed on another Mac), fainter, in their project's or machine's group: a click shows one in a tab here — or, a host's in a window on that host. Hosts are asked only while their shared ssh link is up (never a login), off the main thread, every few seconds while a grouped sidebar is in front of you (shown, its window visible, Libertty active).
- **VoiceOver names every control**: buttons, images, pop-ups and fields read by what they do, not "button" or their icon's look ("Up-right arrow in a square"); a label set on an AppKit control reaches its cell now, where VoiceOver reads it (the inbox's Recent/By State, the chrome's buttons, the Git panel's, the composer's, Inspector's links). The tab strip is a tab group whose tabs say their state, panes and news, with Close Tab and Rename Tab as actions; the tab overview's cards, the palette's scope chips, Picture in Picture and floating cards are buttons and groups; a split's divider moves by increment and decrement; the scrollback's scroll bar pages; decorative icons stay silent. VoiceOver hears a find bar's match count as Return moves it, another pane's agent needing you, a host's link dropping and coming back, a program sized by another window, and what can follow a key-sequence prefix. Inside: `--ui-probe` gains `expect-unlabeled` (counts what VoiceOver would read by role or stock icon name alone, the sidebar apart) and `expect-announced`; `accessibility-labels.txt` in the suite.
- Inside: liberttyd has new requests and frames (upload, foreground, ptySize, admin), so its build changes and a running one is replaced as for any update; a host's older liberttyd keeps working without the new parts. `Libertty --startup-bench [--sample]` and `bench/startup.sh` time a launch and say where it went. `scripts/codesign-identity.sh` makes and unlocks the signing certificate, in a keychain of its own (`~/.config/libertty-release`); `release.sh` won't stage without it. The Linux liberttyd in `Resources/remote` is rebuilt by CI. `--ui-probe` gains `expect-group`, `expect-group-count`, `expect-elsewhere`, `expect-no-elsewhere` and `click-row`; `roundtrip` checks folded groups; `sidebar-groups.txt` in the suite and `SidebarGroupsTests`.

## 0.6.7

> Key sequences: `keybind = ctrl+b>v=new_split:right` binds keys pressed one after another (a prefix key, as tmux and Ghostty have), so a tmux habit or a Ghostty config comes over as it is.

- **Key sequences** (Ghostty's `>` syntax and its rules): `keybind = ctrl+b>v=new_split:right`, `ctrl+b>c=new_tab`; `ctrl+b>ctrl+b=text:\x02` still sends the prefix itself to the program. Nothing times out: the prefix waits for its next key, and the pane says so at its bottom right ("⌃B …"). A key that isn't part of the sequence sends the keys so far to the program, then itself as usual; leaving the pane drops them. A sequence takes its first key: with `cmd+k>cmd+u` bound, ⌘K alone no longer clears the screen, and binding the first key by itself afterwards ends the sequences that start with it. In terminal panes (a document's, a page's and the editor's keys go through the menus, which can't show two presses); `global:` keys can't be sequences. A key that needs Shift is written out: `shift+backslash`, `shift+5`.
- Sequences show as "⌃B V" in the command palette, Settings, the welcome page and the buttons' tips, and `+list-keybinds` lists them. Settings won't record a key alone that starts a sequence (it says which).
- `libertty +import-ghostty` brings Ghostty's sequences over (they were refused as keys it couldn't read), and the migration prompt (Help ▸ Migrate Keybindings with an Agent…) keeps a tmux prefix as sequences rather than turning each into a single chord.
- Fixed: with a dark `window-theme` on a light system (or light on dark), the tag that says where a ⌘-hovered link goes and a headerless split's name tag were light text on a light ground. Their grounds follow the pane's appearance now, a change while they show included.
- Inside: `--ui-probe` gains `expect-pending-keys`, `expect-link-preview` and `expect-name-tag` (each also checks the tag reads on its ground); `key-sequence.txt` and `pane-tags.txt` in the suite. Sequences were pressed on the real screen too, through the app's own key dispatch, with a Chinese input method on and off.

## 0.6.6

> The Caps Lock and input-source indicator follows the cursor, and a pane's header shows its split, float and zoom buttons only under the pointer.

- Fixed: the system's input-source indicator (Caps Lock, 中/A) and an input method's candidates stayed where the cursor was when the pane took the keyboard — for a new split, where its pane was while sliding in. They follow the cursor now: as output moves it, after a split, after the window is dragged.
- A pane's header keeps only Close in view; Split Right, Split Down, Float and Zoom come in when the pointer is over the header (at once with Reduce Motion), so a split of several panes isn't a row of icons over each. Until they show, a click where they are is the header's: it focuses the pane, drags it, a double-click zooms it. VoiceOver finds them as before.
- The interface's own font (Geist) in the inspector, the Git panel, the inbox, the find bar, Connect to Host, Web Access and the other panels that still used the system's. Settings, the welcome page and the Theme Customizer keep the system font for now.
- The command palette, the tab overview, the quick terminal and floating panes have the pane cards' continuous corners.
- The Theme Customizer no longer says twice what Extended Palette does.
- Inside: `--ui-probe` gains `caret-ask`, `expect-caret-told`, `move`, `header-pointer` and `expect-header-buttons`.

## 0.6.5

> The cursor moves on screen the moment it moves: ← and → through a command no longer lag a keystroke behind (and Backspace deletes where the cursor shows). ⌘⇧P opens faster too.

- Fixed: the cursor showed where it had been. A key that only moves it (← and →, ⌃A and ⌃E, a program putting it elsewhere) drew no frame, so the screen lagged a keystroke behind until the next key or the blink — moving through a pasted command felt sluggish, and Backspace seemed to delete in the wrong place. A cursor that moves, hides, shows or changes shape is drawn at once now.
- Every key no longer redraws the whole pane before its echo arrives: that frame went out a moment before the echo's and pushed it back. One frame per key now, drawn when the echo comes (or at once, when typing clears a selection).
- ⌘⇧P opens about twice as fast (some 35 ms, from 80): the monospaced fonts and the themes are read once, in the background after launch, not on every open; the font picker's faces are made when it's opened.
- Inside: `--latency-trace --arrows` times ← and → instead of typing.

## 0.6.4

> Settings no longer says "Couldn't change" under every setting you change.

- Fixed: in 0.6.3 every setting changed in Settings (but the font) showed "Couldn't change ~/.config/libertty/config" under it, although the config had changed and the setting had taken.

## 0.6.3

> Choose the font's faces for regular, bold and italic text, and see every typography setting in a preview the terminal draws itself.

- Settings ▸ Terminal's typography preview is drawn by the terminal itself now, as wide as the preview: the font and its fallbacks, its size, line height, cell width, ligatures and thickening show there as a pane will draw them. Before, it was ordinary text in the font alone, and changing the rest showed nothing.
- **Font styles** (`font-style`, `font-style-bold`, `font-style-italic`, `font-style-bold-italic`, as in Ghostty; Settings ▸ Terminal ▸ Typography): which of the font's faces ordinary, bold, italic and bold italic text use, by style name — Light or Medium text, SemiBold or ExtraBold for bold, Light Italic — or `false` to draw bold or italic in the regular face. Each lists the chosen font's own faces. `libertty +list-fonts --styles` names them; Ghostty's import brings them over.
- Fixed: choosing a font in Settings said "Couldn't change ~/.config/libertty/config" although the font had changed (since 0.6.0, where `font-family` became repeatable).

## 0.6.2

> Thirty coding agents' own logos on the tabs, sixteen of them new, and an agent's logo from the moment it starts.

- More coding agents known by name, with their own logos on the tabs: CodeBuddy, iFlow, Qoder, Kilo Code, Jules, Junie, Letta Code, Mistral Vibe, Continue (`cn`), Trae Agent, OpenHands and Plandex, and now with logos Aider, Goose, Crush and Auggie. Closing where one runs, and Activity, name them too. Where each logo came from is in `THIRD-PARTY-NOTICES.txt`.
- An agent's logo shows as soon as it starts: one that has only said it's idle (Claude Code at its first prompt, between turns) showed a gray dot in its place until its first answer.

## 0.6.1

> Ghostty's terminal core at its first stable release, libghostty-vt 1.0.0, and liberttyd no longer cuts off another liberttyd's sessions as it exits.

- libghostty-vt 1.0.0 (`vt-1.0.0`, was Ghostty 1.4.0's): the first stable release of Ghostty's terminal core, with a frozen C ABI, semantic versioning and releases of its own. Its terminal changes since 1.4.0: DECIC, DECDC, DECBI and DECFI; triple-click selection keeps going over blank lines; printing honors the right margin after a wrap; when kitty images are over the storage limit, the oldest sent goes first; faster printing of styled and mixed-width text, and of scrolling a region. Libertty is adapted to 1.0's API (setters named `_set`, styles as flags, selected text through the formatter); nothing it shows or sends is meant to change, with one exception: Libertty no longer answers the Glyph Protocol's queries (1.0 leaves it off unless a terminal opts in), as it never drew the glyphs a program registered.
- Fixed: a liberttyd leaving (idle, or told to shut down) removed the socket at its path even when another liberttyd had made a new one there since (its folder cleaned under it), so nothing could reach that one's sessions. It removes only the socket it made now.
- Inside: liberttyd's build changes (new terminal core), so a running one is replaced as for any update. Its sessions' snapshots keep their format, so an older liberttyd's sessions open as before.

## 0.6.0

> After Rex Beta's latest builds: a close that names the agent it would interrupt, pinch and swipe, a border round the active pane, updates that install themselves while you're away, System Permissions, a welcome guide, agents' own logos on the tabs, fallback fonts and thicker text, Activity by state, a cursor trail, and a prompt that has an agent migrate your keybindings.

- **A close says what it would interrupt** (after Rex's "Did you mean to close"): closing a pane, tab or window where a coding agent works or waits on you names it — "Claude Code is still working.", "Codex is waiting for your answer." (two by name, then how many more) — instead of only "a program is running".
- **Trackpad gestures** (`trackpad-gestures`, on; Settings ▸ Interface ▸ Gestures): spread two fingers over a pane of a split to zoom it, pinch to restore it; swipe sideways to show or hide the sidebar (`sidebar-swipe = option | swipe | off`, with Option held by default, so scrolling sideways in a program is left alone).
- **A border round the active pane** (`active-border`, off; Settings ▸ Interface ▸ Active Pane): a line round the focused pane of a split, header and all, in place of the line along its top; `active-border-color` (accent, text, or a color), `active-border-opacity`, and `active-border-animation = move | fade | off` (glides to the newly focused pane, crossfades, or switches). It draws at half strength while the window isn't in front, and switches at once with Reduce Motion.
- **Updates that install while you're away** (`auto-update-restart = ask | idle`; Settings ▸ Advanced ▸ Updates): with `auto-update = download`, `idle` restarts into a downloaded update once Libertty isn't in front, no program runs in a pane, nothing is unsaved and no question is up. Sessions keep running in liberttyd; Libertty comes back in the background.
- **System Permissions** (Settings ▸ liberttyd): what macOS lets the programs in your terminals get at — Full Disk Access, Screen & System Audio Recording, Camera, Microphone, Local Network. They run under liberttyd, so liberttyd reports its own status (a new `permissions` request); each has a button to its list in System Settings, and liberttyd's icon drags into that list. Without session persistence it's Libertty's own.
- **Get Started with Libertty** (Help ▸, and once on a Mac that has never run Libertty): the look (color scheme, interface style, tab style, the active border), the permissions, setting up coding agents, importing Ghostty's settings, and a few keys worth knowing from your keymap.
- **Migrate your keybindings with an agent** (Help ▸ Migrate Keybindings with an Agent…, the welcome guide, `libertty +migrate-prompt [--from ghostty|iterm2|tmux]`): a prompt to paste into Claude Code, Codex or another agent in Libertty; it reads your Ghostty, iTerm2 and tmux bindings, finds Libertty's actions, and appends `keybind` lines to the config in place after keeping a copy, then checks it with `+validate-config`. Themes, fonts and other settings aren't touched.
- **Fallback fonts**: `font-family` is repeatable, as in Ghostty — the first is the terminal's font, the rest are tried in order for characters it lacks, before the bundled Nerd Font. Settings and `+set font-family` change only the first; Ghostty's import keeps your own list.
- **Thicker text** (`font-thicken`, `font-thicken-strength` 0–255, as in Ghostty; Settings ▸ Terminal): a heavier stroke, for thin fonts on a low-resolution screen.
- **Activity by state**: the activity popup's By State lists every pane whose program says how it's doing under Waiting for You, Failed, Working and Done, each with its agent's name and what it last said; a click goes to the pane. Recent is the notifications, as before; the choice is remembered.
- **Agents' own logos on the tabs**: Claude Code, Codex, Gemini, OpenCode, Amp, Cursor, Droid, Qwen Code, Copilot, Kiro, Cline, Kimi, Pi and OMP show their makers' logos, as published, in place of a glyph (Rex's tab icons); a stack of them keeps a gap between each. Other programs keep their glyphs. Where each logo came from is in `THIRD-PARTY-NOTICES.txt`; each is its owner's trademark.
- **Cursor trail** (`cursor-trail`, off; Settings ▸ Terminal ▸ Cursor): a short trail fades behind the cursor as it moves, so a jump is easy to follow. Off with Reduce Motion.
- Inside: liberttyd has a new request, so its build changes; a liberttyd from before reports no permissions (Settings says so) until it's replaced.

## 0.5.1

> A program's title no longer stays on its tab after it quits: the tab is its shell and folder again.

- Fixed: a program's title stayed on its tab after it quit (OMP's "π > tmp" over "~"): a title set while a command runs is that program's, and once the shell's prompt is back the tab is the shell and its folder again ("zsh ~"). A title the shell sets at its prompt still counts.

## 0.5.0

> For coding agents, after Kero: ⌘J to the pane that needs you, agents' states read from their screens, conversations picked up again after a reboot, the Git block's Last Turn, tabs in a worktree of their own, and an interface in Simplified Chinese when macOS speaks it; a redrawn pixel icon.

- **Jump to the pane that needs you** (⌘J, `goto_attention`; this and what follows are borrowed from Kero, github.com/egoist/kero): the panes of every window waiting for you first, then those that failed, then those that finished, then those with something unseen; each press goes on to the next.
- **Agents' states from their screens** (`agent-screen-status`, on): Codex, Gemini, OpenCode, Amp, Cursor, Qwen, Copilot, Kiro, Cline, Kimi, Pi and Droid show working, waiting for you and done on their tabs from what their screens show (their spinner, a permission dialog, their prompt at rest), with herdr's rules as Kero ships them (Apache-2.0, `Resources/agent-rules`). Codex's tab now says working while a turn runs. What an agent or its hooks report still wins. These states reach liberttyd too, as `status` events: `libertty +events --for waiting` hears them (while Libertty is open).
- **Paste a screenshot or files copied in Finder**: an image alone on the clipboard is saved to a file of its own and pasted as its path, which Claude Code and others attach as an image; files copied in Finder paste their quoted paths, as dropping them does. Before, both pasted nothing.
- **Keep the Mac awake** (`keep-awake = never | always | agents`, Settings ▸ Integrations, the palette, the menu bar icon): no idle sleep, always or while an agent in a pane works. The display still sleeps.
- **Resume conversations** (`resume-agents`, on): with `libertty +agent-setup`, Libertty remembers the conversations of Claude Code, Codex, Pi, OMP and OpenCode that ran in its panes (the last 200). A pane that comes back after liberttyd lost it (a reboot) picks its conversation up again, unless its agent had left the pane (you quit it: the shell came back in front); ⌘P lists the recent ones, File ▸ Resume Conversation… (⇧⌘O) all of them; `libertty +history` and `libertty +resume ID` from a shell.
- **Last Turn**: the Git block's Changes shows what changed since the last commit (Uncommitted), since an agent's latest turn here began (Last Turn: a snapshot of the working tree taken as it starts, without touching your index; Claude Code's prompt hook takes it before the agent edits anything), or since the branch left the default one (Branch). In Last Turn each change has Revert (only while no agent here is working, and only to a file still as the diff shows it; a renamed file keeps its new name) and Keep (reviewed: hidden). `libertty +diff --turn | --branch`.
- **Tabs in a worktree of their own**: File ▸ New Tab in Worktree… (⌥⌘T) makes a branch in `.libertty/worktrees/BRANCH` (ignored through `.git/info/exclude`; `worktree-dir`, `worktree-base`) and opens a tab there. Closing its tab, or its window (one question for all of them), asks whether the worktree goes too: Remove by default when nothing is uncommitted, Keep when something is; another pane working in it keeps it unasked, and one you keep is yours: Libertty doesn't ask about it again. Quitting keeps them all, their sessions running. `libertty +new-session --worktree BRANCH [--base REF]` (its tab asks too when it closes), `libertty +kill-session ID --remove-worktree [--force]`.
- **Sidebar rows with a second line** (`sidebar-rows = comfortable`, the default; `compact` is one line as before): what the tab's program reports, else its branch and changes (`main +40 −2`), else its folder when the first line doesn't say it already (a shell at its prompt is `zsh ~` on one line). A split tab's pane count is a button listing its panes, each with its program, branch or folder and state: a click goes to one, ⌥-click zooms it, Close Pane closes one.
- **Pane headers say the branch** and its changes, and a merge or rebase under way; a click opens the Git block. `git-status = false` stops Libertty running git for them.
- **⌘ over an image's path** shows the picture beside it, with its name and size.
- **Diffs**, in `libertty +diff`'s pages (and `.diff` and `.patch` files) and in the Git block, are side by side once there's room (`diff-layout = auto | unified | split`; Settings ▸ Interface, or the Git block's button), fold file by file (a click on the file's name bar), and fold or unfold all at once; a file of over 400 changed lines, or a binary one, starts folded. The pages do it with HTML and CSS alone: a document runs no script.
- The Git block lists changed files in their folders when they're in more than one (a folder holding a single folder reads as one, `src/ui`); a click on a folder folds it.
- View ▸ **Toggle Dark Mode** (⇧⌘L), kept in the config as `window-theme`.
- **Cell width** (`adjust-cell-width`, as in Ghostty; Settings ▸ Terminal): wider or narrower columns, the text's size unchanged.
- **Libertty in the menu bar** (`menu-bar-icon`, off): the icon fills with a count while programs wait for you; its menu jumps to them, opens the Quick Terminal, keeps the Mac awake or opens Settings.
- **简体中文**: menus, the command palette, Settings and the sidebar speak Simplified Chinese when macOS does (`language = auto | en | zh-Hans`, Settings ▸ Interface; after a restart). The palette finds commands by their English names too. The command line, error messages and the config's documentation stay English.
- The command line: `libertty +prompt ID TEXT` asks another agent (types, presses Return, waits until its screen is quiet, prints its last lines); `+events` takes a session, `--for waiting,error` (programs' reported states, a new `status` event) and `--once`; `+agent-setup --agent pi | omp | opencode` installs an extension or plugin of Libertty's own for them and the skill in `~/.agents/skills`. What `+agent-setup` installed is brought up to date as Libertty starts.
- A redrawn app icon, still pixel art in the first one's colors: the black terminal, the prompt's chevron and the cursor in white, and over the cursor a torch's flame in four ambers (its edge, its body, a yellow heart, a white-hot core). Solid pixels with no gaps between them, a chevron two pixels thick, a faint CRT glow and scanlines; the Dock, Finder and Web Access's favicon get it.
- The Settings window's pages and the command palette's tools (Git, Browser, Tasks, Canvas, Profiler, Board, SQLite, Notebook, Plugins, Screen, and open documents) have full-color icons of their own, drawn in the Kubai Icons style (layered pieces, outside outlines, every color from one accent), instead of SF Symbols. Everything else in the palette keeps its symbol.
- Inside: the feature icons' sources are in `assets/icons/` (`src/icons.js`); `node assets/icons/scripts/build.mjs` makes `Resources/icons/*.png` from them. The app icon is a sprite in `assets/icon/build-app-icon.mjs`, which makes its icns, PNGs, SVG and favicon (`--preview FILE` shows it at Dock sizes first).
- Fixed: in a narrow sidebar, Show Activity sat on the sidebar's toggle beside the traffic lights: the sidebar is never narrower than its top row's buttons now.
- Fixed: git could hang for good, and with it the Git block, the sidebar's branches and a diff page, when many git calls ran at once on a Mac with few cores (reading git's errors waited for a thread the waiting calls held), or when the login shell, which gives git its PATH, was slow to start (its 3-second limit didn't hold: an interactive shell ignores SIGTERM).
- Inside, for whoever builds Libertty: a release is looked at on the real screen before it's published (`tests/screen-check.sh`, run by `scripts/release.sh`): the staged app, private, through Rex's layouts, the Settings window and the Theme Customizer, shot into one contact sheet and checked — on the stage (Stage Manager too), inside the screen's visible part, no gap beside the sidebar (it finds 0.3.10's), every pane its header. `--publish` wants it passed.

## 0.4.1

> 0.4.0 as it looks on a real screen: Rex's glass, Classic that turns glass off, Rex's top tabs, and a Theme Customizer above the Dock.

- Seen on a real screen (0.4.0 had been checked off screen only): glass was a gray HUD whatever the theme, and at `background-opacity = 0` its terminals vanished into it. Glass is Rex's now: the canvas over the blur at 70% (light) or 60% (dark), the terminals at 70%; background-opacity is for classic.
- Choosing Classic (Settings, View ▸ Customize View) left glass on in a config that still had `pane-glass = true`: `interface-style`, once set, wins over it, and Settings shows Glass for such a config.
- The tabs along the top are Rex's 242-point capsules (they cut "zsh ~" to "zsh…"), sharing the bar with `tab-fill`; `tab-icons` sets how many programs' icons a tab shows. Both keys did nothing in 0.4.0.
- The Theme Customizer scrolls its colors on a short screen instead of putting Save & Apply under the Dock.

## 0.4.0

> Libertty looks and is set up like Rex: one window surface with Rex's sidebar, pane cards and headers, no toolbar, and no more gap beside the sidebar; a Settings window; Rex's Theme Customizer with an OKLCH color picker; an installed Rex's themes by name.

- The window as Rex's: the sidebar is the window's own surface from its top edge to its bottom (no floating panel), with the sidebar's toggle beside the traffic lights and activity, the command palette and a new tab at its end; the tab rows are Rex's 32-point capsules with a rounded glyph; the foot filters the tabs, makes a workspace or connects to a host. The panes are cards 8 points from the window's edges and from each other, flush against the sidebar (compact: edge to edge, a hairline between). Each pane wears Rex's header: the program and where it runs, and split right, split down, float, zoom and close. With the sidebar hidden or on the right (`tab-bar = right`), the panes' top row shares the traffic lights and buttons. No toolbar.
- Fixed: a gap showed the desktop between the sidebar and the terminals with `background-opacity` below 1: the line between the columns was the frame's color at that opacity, with nothing behind it. One backdrop under every column now: the theme's canvas, or with `interface-style = glass` the desktop blurred through a tint of it.
- Defaults as Rex's: pane headers always shown (`pane-headers = always`), the sidebar's file tree off (`sidebar-files = true` brings it back).
- The Theme Editor is Rex's Theme Customizer: the theme's name, whether it's light or dark, and its colors as tiles with their hex, in three rows (Terminal: background, text, cursor, cursor text, selection, selected text; ANSI Standard; ANSI Bright). A click opens an OKLCH color picker on a tile: a disc of the colors at the color's lightness, hue around and chroma outward, those sRGB can't show faded, with a needle and a ring to drag; Hue, Chroma and Lightness sliders whose tracks show what moving them gives; a hex field. Preview shows every change in every window, and in the customizer itself (in the theme's own colors), until Cancel; Revert… goes back to the colors it opened with; Save & Apply writes the theme and uses it, as before. The Extended Palette section turns `palette-generate` and `palette-harmonious` on for this theme, can keep colors 16–255 as they are while the base colors change (Regenerate Palette makes them again), shows them, and lets you choose any of them yourself. Start From, Import… and Delete Theme… are in its ⋯ menu.
- `cursor-text` and `selection-foreground` (as in Ghostty): the color of the text under a block cursor (default: the background, as before) and of selected text (default: each character's own, as before), in the config and in theme files.
- A theme file may set `palette-generate`, `palette-harmonious` and colors 16–255 (`palette = N=…`), as Ghostty's may; the config's own `palette-generate` and `palette` still win. The Theme Customizer saves them in the theme rather than the config.
- An installed Rex's themes (Merino Dark, Abyssal Trench… 41 of them) work by name, `theme = dark:Merino Dark` included, read from Rex.app where it's installed (`/Applications` or `~/Applications`), never copied; `libertty +list-themes` lists them as Rex's. Themes of your own of the same name win. `theme = dark:NAME` (or `light:NAME`) alone keeps Libertty's own theme for the other appearance.
- Libertty ▸ Settings… (⌘,, the new `open_settings` action) is a window, laid out as Rex's Settings: a search field and the pages down the left (liberttyd, Interface, Themes, Terminal, Shortcuts, Integrations, Notifications, Remote Hosts, Advanced), back and forward and the page's name above, its settings in a grouped form on the right — switches, segmented choices, pop-ups, sliders, pictures for Color scheme and Interface style. Every change is checked as the config file would be and written as one line of it, in place (comments and the other lines as they were); a key that an included file sets shows as set there instead. Themes lists Light Mode and Dark Mode apart, each theme a little terminal in its colors: choosing one writes only that half of `theme = light:…,dark:…`; Libertty's own come first, then yours, then an installed Ghostty's (folded, searchable); New opens the Theme Editor, Import copies Ghostty or iTerm2 themes into yours. Shortcuts lists every action with its key, filtered by name or by key (`cmd+k`); click one to record another (Delete removes it), which writes a `keybind` line; the keys that work from any app and the quick terminal are there too. Notifications has a page for each program state (working, blocked, error, done): the tab's mark, notifications, the Dock badge and a sound. The window takes the theme's colors, as Rex's does. The file itself is Libertty ▸ Open Config File (`open_config`); `cmd+comma` was bound to it, and a config that binds it so keeps it.
- Rex's interface settings as config keys: `interface-style` (classic or glass) and `interface-tint`, `window-theme` (auto, light or dark, as in Ghostty), `tab-bar = left | right | top`, `tab-fill`, `tab-icons`, `inactive-pane-fade` and `animation` (natural, snappy or off). The interface's colors are made from the theme as Rex makes its own (fitted to Rex's 41 themes).
- View ▸ Customize View (as in Rex): Color Scheme, Tab Style, Pane Style and Interface Style, the one in use checked.

## 0.3.10

> A closed split pane no longer stays in memory; Ghostty 1.4.0's terminal, with kitty images in a session's snapshot; every setting from the command palette; Codex shown working.

- A closed split pane no longer lives on (its terminal, its scrollback) until the next split changes: the animation that closed it kept it. Memory checked with `heap` after 20 rounds of tabs, splits and documents opened and closed: what stays is the window's own, about 70 MB; `leaks` finds nothing of Libertty's.
- libghostty-vt from Ghostty 1.4.0 (was a 1.3.2 development commit): its parser fixes (backspace and cursor-left stop at the left margin, column and row moves relative to the origin, cancelled APC commands discarded), and a session's snapshot now carries its kitty images. A window attaching to liberttyd gets them there, including those scrolled into the history, instead of the visible ones sent again after the snapshot; a restored snapshot keeps up to 320 MB of them (libghostty's default kept 10 MB). Sessions kept by 0.3.9 carry over when it updates: checked by handing a session with 300 lines of history from 0.3.9's liberttyd to this one. Building it needs Zig 0.17.
- Every setting from the command palette: besides the pickers, each other key of the config (scrollback, quick terminal, notifications, Web Access…) is listed in the Settings chip and found by its name; Return lets you type its value, saying as you type what line it writes or why the value doesn't fit, with the key's help under it. Empty goes back to the default.
- Codex shows working on its tab while a turn runs: Codex's notify says when a turn ends, not when it starts, so Return in its pane says working until the turn ends, Codex asks for approval, or its output stays quiet for 5 s. Checked with a stand-in named codex, not Codex itself.
- The Theme Editor's name fields no longer move to the right the first time it opens; the bright colors are labeled by color under their heading (Bright Magenta was cut short), VoiceOver still says Bright. A setting's help in the palette reads as a paragraph.

## 0.3.9

> Fixes found by running everything on a clean machine: a captured page with its colors, bash naming the folder at once, Linux hosts' liberttyd up to date.

- `libertty +capture --html` wrote a page whose palette colors (a prompt's red, a program's blues) were CSS variables the page never defined, so they showed in no color; the page defines them now.
- bash: after `cd proj && vim`, the tab and the pane's folder named the old folder until the next prompt; bash's integration now says the folder before each command, as zsh's does.
- The liberttyd that Libertty installs on a Linux host is current again. The one shipped since 0.3.0 could no longer be built from the sources (it needed Foundation pieces Linux's lean build lacks): it was an old build, without keeping windows' layouts on the host. It's built by CI now, from the commit's own sources.
- Fonts in unbundled runs (tests, `swift run`) come from where the checkout keeps them.
- Inside, for whoever builds Libertty: the window controller in nine files by what each does; the probes and benches out of release builds (a release asked for one stops, rather than opening a window that could take over your sessions); the app as a library with unit tests (`swift test`); `tests/run.sh` four checks at a time, each with a liberttyd of its own, in about 4 minutes instead of 10, its UI expectations patient on a loaded machine; CI for the Mac and for Linux liberttyd; `scripts/release.sh` refusing a Linux liberttyd that isn't the commit's and running the tests first; `docs/DEVELOPMENT.md`.

## 0.3.8

> Settings from the command palette, tried out live; a Theme Editor; panes moved by dragging; compact and glass panes, a theme accent and colored tab icons; minimum contrast and line height; Codex in agent setup; Web Access over Tailscale.

- `minimum-contrast` (as in Ghostty): text that reads worse against its background than this WCAG ratio is drawn white or black; dark-gray output on a dark theme, or a program's colors that clash with the theme's, stay readable. Box drawing, blocks and powerline glyphs keep their colors.
- `adjust-cell-height` (as in Ghostty; Rex's line height): taller or shorter rows, in pixels (`2`) or a percentage (`20%`), the text centered in them; box drawing and powerline glyphs follow the cell.
- Settings from the command palette (Rex's Change Terminal Font…, Change Cursor Style…): Change Theme, Terminal Font (each listed in its own face), Font Size, Line Height, Minimum Text Contrast, Cursor Style and Blink, Padding Color, Background Opacity, Unfocused Pane Fade, Option Key Behavior, Tab Style and Pane Headers. Each choice is tried out in every window as it's selected (the window isn't dimmed meanwhile); Return writes it to the config (that one line), Esc puts it back. The palette's Themes chip previews the same way, starting at the theme in use. A Settings chip lists them; a search finds them.
- Libertty ▸ Theme Editor… (Rex's custom themes; also `open_theme_editor` and the palette): start from any theme, change its background, text, cursor, selection and sixteen colors in color wells, each change showing in every window at once, with every color's contrast against the background; Save and Use writes it to `themes/` in Ghostty's format and makes it the theme (only this appearance's side of `light:…,dark:…`), offering to take out config colors that would cover it. Imports Ghostty theme files and iTerm2's `.itermcolors`; deletes themes of your own (to the Trash).
- `palette-generate` and `palette-harmonious` (as in Ghostty): colors 16–255 made from the theme's own, the cube blended in CIELAB between the background, the six base hues and the foreground and the grays running from background to foreground, so programs using the 256 colors match the theme. The Theme Editor shows the result.
- Panes move by dragging: the grip beside a split pane's × (on hover), or its header. Over another pane of the split, the half it would take lights up — beside that pane on the side the pointer is nearest, or in its middle, trading places with it; dropped outside the window, a terminal gets a window of its own; Esc lets go. Programs keep running throughout.
- Split Best Fit (Ghostty's `new_split:auto`, Rex's Split Pane Best Fit): beside a wide pane, below a tall one. File menu and palette.
- `split-autobalance` (Rex's Autobalance splits): after every split, close and move the panes even out, animated — three side by side get a third each. Also in the palette's settings.
- `pane-style = compact` (Rex's Compact Pane Style): the panes meet with a hairline of the frame between them, square, out to the window's edges; `comfortable` (default) keeps the cards.
- `pane-glass` (Rex's glass panes): the desktop shows through the terminals, blurred, while the frame around them (toolbar, sidebar, gaps) stays solid; the frame's holes follow splits, zoom and their animations.
- `accent-color` (Rex's Use theme accent): `system` (default), `theme` (the theme's cursor color when it's a color, else its blue) or any `#rrggbb`, for the focused pane's line, the palette's and sidebar's marks, progress rings and the drag's lit area.
- `tab-icon-color` (Rex's Use color for tab icons): each program's glyph on the tabs in its color (Claude orange, Vim green, SSH cyan…); off by default, as before.
- All four, and Autobalance Splits, are in the palette's settings too, tried out live.
- `libertty +swap-pane [ID] OTHER`, `+resize-pane [ID] --right|--left|--down|--up POINTS | --equalize` and `+move-pane [ID] --beside OTHER [--down…]` (Rex's `swap`, `resize`, `move`): a split rearranged from the command line by session ID, refusing with why (another split, the same pane, a parked one).
- Go to Directory's ⌥↵ (and the sidebar's cd Here): go there in the focused pane, at its prompt — the line there cleared first; with a program running in the pane, a new tab opens there instead of typing into the program. The palette's footer says so in Folders.
- Codex in `libertty +agent-setup` (`--agent codex|claude|all`, `--codex-dir`; Codex by default when `~/.codex` is there): its `config.toml` gets a `notify` running `libertty +agent-hook codex notify`, so the tab says when Codex is done (with its last message) or waits for approval, and the libertty skill goes to `skills/`. A `notify` of someone else's is left alone (Codex runs only one) with a note on how to add Libertty's; `--remove` gives the file back as it was. Codex says nothing as a turn starts, so its tab shows done and waiting, not working. Not tried with a real Codex here (none installed): the hook's checked as the line runs it.
- Web Access over Tailscale (`web-access = tailscale`, the panel's My tailnet; Rex's Serve over Tailscale): Libertty listens on this Mac only and `tailscale serve` hands the port to your tailnet over HTTPS, at the Mac's tailnet name (`https://mac.tail….ts.net:7682/#…`); devices in the tailnet open it with the link's secret, nothing listens on the local network, and turning it off lets go of the port. Tailscale missing or signed out is said in the panel. Checked with a stand-in for Tailscale's command line (none installed here), not a real tailnet.
- Web Access switching between This Mac only and My tailnet keeps its listener; a port still held a moment by the listener just closed is bound again shortly rather than failing.
- `tests/screen.sh` (`Libertty --screen-probe`): an on-screen check of what the window server shows, which `--ui-probe`'s off-screen windows can't see. A real window shows a test pattern in its terminal while ScreenCaptureKit records the display there, this process's windows only, frame by frame through: the window hidden and brought back, the app hidden and shown, another app's window in front and gone (Stage Manager's strip), the sidebar folded, a resize, miniaturizing, and a second window opening on the session. A square drawn by AppKit beside the terminal is the ruler: a frame whose terminal isn't at the ruler's scale fails, and is saved; the whole window drawn smaller (the strip, the genie) isn't judged. It takes the screen for about 40 s, so it's run by hand, away from the Mac, and skips without Screen Recording permission or with another app kept in front. On this Mac it hasn't reproduced the squeeze 0.3.7 fixed, even with that fix taken out: a guard for the cases it records, not proof about that one.
- `tests/linux.sh`: liberttyd on a real Linux — Docker containers (aarch64 and x86_64) as the host, `tests/fixtures/docker-ssh` standing in for ssh — through the remote probe: install, a session, the link dropped and back, reattaching, the login shell's integration. With bash and with fish (whose integration hadn't run anywhere before): both work. Found: the Linux liberttyd the bundle ships (built 2026-10-16) is older than the Mac side and doesn't keep layouts on the host (Connect to Host doesn't bring back windows from there); it needs building again with the swift.org toolchain and static Linux SDK.
- The config is read again when it's emptied by truncation (`: > config`); it used to be missed until the next write.
- ⌘-clicking a program's link to a file that would run (an app, an installer, a `.command`, any executable) asks first, showing its path; documents, source files and folders open as before. A link's text needn't say where it goes.

## 0.3.7

> The terminal's text no longer shows squeezed for a moment when a window comes back (Stage Manager, the Dock, launching).

- Fixed, this time where the window server is concerned too: a window brought back (Stage Manager, the Dock, launching) showed the terminal's last frame squeezed (to about 90% wide and 70% tall) until the next frame. The terminal's drawable was larger than the view (it grew in 256-pixel steps), and there the window server maps the contents onto the view whatever the layer's gravity says. The drawable is the view's size now, pixel for pixel (as Ghostty's), so mapped onto the view it shows as it is. Picture in Picture and the floating card, which show it scaled, keep the pane's true shape as well.

## 0.3.6

> The terminal's text no longer shows squeezed for a moment (after Shift+Tab, the sidebar's button and others): fixed at its cause.

- Fixed, at its cause: the terminal's text still showed squeezed (to about 90% wide and 80% tall) for a moment, after Shift+Tab among others. The terminal's layer is AppKit's, and AppKit sets its contents' gravity from the view's placement at times of its own; the default stretches the contents to the view, and the terminal's drawable is larger than the view (it grows in 256-pixel steps). The view's placement is top-left now, which AppKit turns into the gravity the terminal already used, and each frame checks the gravity before it's drawn. 0.3.5 only took away one of the times it happened (the sidebar's button).

## 0.3.5

> Showing or hiding the sidebar no longer shrinks the terminal's text for a moment, and new windows appear without a zoom.

- Fixed: showing or hiding the sidebar or the inspector with its button showed the terminal's text shrunk to about 90% for up to half a second, then back: the terminal drew two frames at the sizes it passed through while the window took the column's width, and the last of them showed scaled until the next frame (the cursor's next blink). It draws none now; the frame on screen, its own size's, stays.
- A window appears as it is, without AppKit's opening zoom: drawn at about 98% and growing to full size over 0.4 s, it made the terminal's text seem to change size each time a window opened (a screenshot, taken after, showed it as it was).

## 0.3.4

> Bug fixes throughout: background tabs no longer take the keyboard from the find bar, Redo after Undo Close no longer crashes, Korean and Japanese input keeps every character, Chinese folder names and links work, the cursor covers a whole Chinese character, Ctrl keys work on AZERTY, QWERTZ and Dvorak, and focus reporting and colored, curly underlines are supported.

- Fixed: a tab changing in the background (its title, its program's state, output) took the keyboard out of the find bar or the tab filter and gave it to the terminal, closed the tab overview, and scrolled the sidebar's tabs back to the selected one; rows also lost their hover and their spinners restarted. The sidebar now updates only the rows that changed and never selects a tab again by itself.
- Fixed: Redo after Undo Close (⇧⌘Z) crashed Libertty.
- Fixed: Korean, and Japanese typed on after a conversion, lost text: a key that finished one character and began the next sent only the new one.
- Fixed: holding a key (vim's hjkl) offered accents instead of repeating it.
- Fixed: two sibling panes ending at once (a broadcast `exit`) left a blank pane that couldn't be clicked, and kept their tab open.
- Fixed: Shift-dragging a selection in a program that uses the mouse (tmux, vim) gave the rest of the drag to the program when Shift was let go before the button.
- Fixed: while a pane was zoomed, moving to the pane beside it did nothing; Undo put a closed zoomed pane back on the wrong side.
- Fixed: the command palette in the Quick Terminal made it slide away; clicking a section heading in the palette ran the item hovered last; a host's window listed this Mac's sessions, and Go to Directory there showed nothing.
- Fixed: clicking a Picture in Picture window, or a notification, of a Quick Terminal pane did nothing.
- Fixed: in rendered Markdown, a link to a heading (a table of contents) opened the folder in Finder instead of scrolling to it.
- Fixed: vim's `:wq` in the editor asked to save changes it had just saved.
- Fixed: the editor stripped a UTF-8 file's byte-order mark on saving, and wouldn't edit a symlinked file (dotfiles kept elsewhere).
- Fixed: the system's light/dark switching (or a theme change) reloaded every web page and PDF, losing what was typed and where they were.
- Fixed: a document reloading as its file changed jumped to the top when the file was briefly gone or written in pieces.
- Fixed: in a document, the find bar's arrows searched the wrong way.
- Fixed: Enclosing Folder in the file tree went back at the next update; the tree lost its selection and scroll after each command; the tab's context menu could act on another tab if one closed while it was open.
- Fixed: Install and Restart left "Installing…" up for good when the quit was cancelled; Check for Updates did nothing while an update downloaded.
- Fixed: Close All Windows or Quit and End Sessions hung when saving a document needed to ask something (the file changed on disk, or couldn't be written).
- Fixed: in a folder whose name has Chinese (or other non-ASCII) text and a space, or a `#`, `?` or `%`, Libertty lost track of the shell's folder: new tabs and splits opened in the folder before.
- Fixed: ⌘K at a prompt left the last screenful in the scrollback.
- Fixed: ⌘-clicking a link followed by Chinese punctuation (`详见 https://…，然后`) took the punctuation and the text after it into the link.
- Fixed: the block cursor on a Chinese (wide) character covered only half of it and hid the other half; it covers both cells now. VoiceOver's caret on a line with wide characters was in the wrong place.
- Fixed: Ctrl+letter on AZERTY, QWERTZ and Dvorak sent the US key's control code (AZERTY's Ctrl+A sent ^Q, Ctrl+W suspended vim); characters typed with Option (German `@`, `{`) went out as Alt+key to programs using the kitty keyboard protocol (fish, Neovim, Helix); `macos-option-as-alt = right` never worked; modifier keys alone never reached programs that ask for them.
- Focus reporting (mode 1004): programs that ask for it (tmux's `focus-events`, editors reloading files) hear when their pane gains or loses the keyboard.
- Underlines in their own color (SGR 58) and curly, dotted and dashed ones, as Neovim's diagnostics draw them; they were all straight and in the text's color.
- Fixed: a screen of many distinct characters at a large size (Chinese at 72 pt) drew some of them wrong: the glyph cache grows once before it starts over, and a frame that fills it is drawn again.
- Fixed: the find bar's highlights stayed on a pane after focus moved to another pane of the split; its count stopped short after a flood of output.
- Fixed: Copy Output of Last Command after a command that printed nothing (`cd`) copied the output of the one before.
- Fixed: text that may run commands, dropped on a terminal, went nowhere; it asks, as pasting does.
- Fixed: the browser block replaced the page with a file a link said to download (`<a download>`, an export) instead of saving it to Downloads.
- Fixed: a removed `-- comment` line (SQL, Lua, Haskell) in a diff started a phantom file and miscounted the rest; a `.patch` from `git format-patch` showed its signature as a change.
- Fixed: the SQLite block turned text typed into a TEXT column into a number (`02139` became `2139`); a batch that failed part-way left its transaction open, and the next action committed its changes; rows with very large rowids couldn't be edited.
- Fixed: the Git block's Stage, Unstage and Discard Hunk failed with `diff.noprefix` set; Show Changes could hang in a repository whose line-ending warnings filled git's error output.
- Fixed: Reload, or turning a plugin off and on, while it was stuck in a loop started another thread pinned at full speed each time.
- Fixed: in rendered Markdown, a link to a local program or script (`install.command`, an app) ran it in one click; it asks first now, and a folder shows in Finder. Two headings could get the same anchor; a UTF-8 file's byte-order mark was dropped by the board, notebook and canvas; source shown without the editor in a CRLF file colored everything after the first comment.
- Fixed: the Quick Terminal's hotkey brought another Libertty window forward with it and couldn't put the Quick Terminal away; menu commands could act on a window floating on top instead of the one in front; ⌘N stacked new windows exactly on top of each other; a folder opened from Finder (or Services, `--cwd`) was ignored with `working-directory = home`, and so were restored panes' folders; a folder opened as Libertty launched ended up behind the restored windows; the Dock icon opened a new window when every window was minimized; notifications from before a relaunch weren't cleared when their pane was looked at.
- The floating pane card and Picture in Picture stay within half the height of a tall, narrow pane's split or screen; a tab with more than four programs keeps the focused one's glyph; the overlay scroller, pane × buttons, find bar, palette and status rings follow the window's light or dark.

## 0.3.3

> Showing or hiding the sidebar or the inspector leaves the terminal exactly as it was: the window grows or shrinks around it, and nothing in it reflows or redraws.

- Showing or hiding the sidebar or the inspector leaves the terminal exactly as it was: the window grows or shrinks by the column's width on its side, at once, so the terminal keeps its size and its place on the screen, nothing in it reflows and the shell doesn't redraw its prompt. Where the window can't grow — full screen, a window filling its screen, the Quick Terminal — the column slides in over the terminal's width as before. UI tests' windows stay off every screen (they could land on a laptop's built-in display).

## 0.3.2

> Install and Restart in the update dialog installs again (from 0.3.1 or earlier, update this once with `brew upgrade --cask libertty` or `libertty +update`); and a slow first start of the session daemon after an install no longer leaves that run's shells outside it.

- Fixed: when liberttyd's first run took long (macOS checks a newly installed binary; seen at over half a minute, after `brew install`), Libertty gave up after 10 s and ran every shell of that run itself, so none outlived quitting; liberttyd, coming up later with no session, then exited. Libertty now keeps waiting for it in the background and starts it again for a new pane that finds it gone; panes from then on persist. Quitting asks first when panes liberttyd doesn't hold still run programs (before, with persistence on, it ended them without asking).
- Fixed: Check for Updates found the new version, but Install and Restart did nothing — the dialog was shown while the check still counted as under way, and an install won't start while anything else is. The daily check's dialog (`auto-update = check`) had the same fault; `libertty +update` and `auto-update = download` weren't affected. tests/update-test.sh now installs through the dialog too.

## 0.3.1

> The sidebar slides without the terminal jerking; config changes reach the panes again (files saved in place, theme files, light and dark); Reload Configuration also resets the text size; settings kept under Lumen's name move to Libertty's; and Check for Updates lists what's new.

- Settings and window layouts kept under Lumen's name (`~/.config/lumen`, Application Support/Lumen) move to Libertty's the first time Libertty starts; they used to be read where they were for good.
- Fixed: the sidebar and inspector sliding in or out made the terminal jerk: its grid changed at nearly every frame of the slide, redrawing everything each time and having the shell redraw its prompt mid-way. The grid now stays as it is through the slide and takes the new width once, at its end.
- `libertty +list-panes`: every pane of the running Libertty with its session, text size and font, cell size, scale and grid — what to look at when text seems to change size.
- Fixed: a config saved in place (VS Code, nano, `>>`) wasn't reloaded until the file was replaced; changes to a theme's file never reached the panes, not even with Reload Configuration; and with `theme = light:A,dark:B` the panes didn't follow the system's light/dark switch.
- Reload Configuration also takes every pane back to `font-size`: ⌘+/⌘- zoom, which new tabs, splits and windows inherit and windows keep when they come back, ends there (⌘0 resets one pane).
- Check for Updates shows what's new in a box of its own that scrolls — the release's notes as text, with bullets, code, bold and links — and a link to the release's page, instead of the raw notes stretching the dialog. The update feed carries a short summary for older versions' dialogs.
- Homebrew: `brew install --cask ziwangprincex/libertty/libertty` (Apple silicon). The cask clears the quarantine flag, so Libertty opens without "Open Anyway", and `zap` removes everything Libertty keeps; Libertty still updates itself.

## 0.3.0

> Move panes and tabs anywhere, coding agents' state on their tabs, Go to Directory, a sidebar that shows only the tabs that are working or waiting for you, focus that follows the mouse, a program's background out to its pane's edges, Ghostty's settings imported, and `+split`, `+send-key` and `+status` for scripts. Programs now ask for the camera, the microphone and other access in the name of Libertty Sessions.

- `window-padding-color` (Ghostty's): `extend` carries the colors of the cells at the grid's edges out to the pane's edges, so a program's background fills its card (after Rex's "Match program backgrounds"); not above or below a prompt, a row with cells in the default background (reverse video too) or powerline glyphs, except in full-screen programs; scrolled part of a row, the rows cut at the edges are carried. `extend-always` carries every edge; `background`, the default, keeps the padding as it was. Snapshots take `--set KEY=VALUE` and `--pixels X,Y;…`.
- The sidebar filters tabs by activity (after Rex): the button at the end of its filter field, the palette or `show_tabs:working|waiting|attention|all` lists only the tabs whose programs are working, waiting for you, or finished or failed; rows come and go as their states change, the name filter narrows further, and the count says how many show ("1/4").
- Go to Directory (File menu, the palette, `go_to_directory`): the palette's new Folders lists where panes are and where this Mac's shells have been lately; a path typed with / or ~ lists the folders it leads to; Return opens a new tab there (after Rex).
- `focus-follows-mouse` (Ghostty's): the pane under the pointer gets the keyboard, from one terminal pane to another, without a click (after Rex).
- `libertty +import-ghostty [--from FILE] [--dry-run] [--yes]` brings Ghostty's settings over (after Rex's "Migrate from Ghostty"): its config files and what they include, the settings Libertty knows and doesn't set itself (Libertty's own stay), the first font-family. It lists what it adds, what it leaves out and why, asks first and keeps the old config.
- `libertty +send-key ID KEY...` presses keys in a session — `ctrl+c`, `enter`, `escape`, `up`, `shift+tab`, `alt+f` — encoded by liberttyd for the program's modes (cursor keys, the kitty keyboard protocol), as typing them would (after Rex's `send-key`). `+send` still types text as-is.
- A program reading a password (sudo, ssh, `read -s`: its terminal takes a line without echoing it) shows as waiting for you — the tab's mark, a notification while you're elsewhere, the Dock badge — as a program reporting it (OSC 7501) would (after Rex's "Waiting for a password"). liberttyd looks a moment after output or typing; `+events` reports `input-mode`.
- A program that fails at once (non-zero within `abnormal-command-exit-runtime`, 250 ms by default, as in Ghostty) leaves its pane open with what it said and its exit status; a key closes it (after Rex). `wait-after-command = true` (Ghostty's) keeps every pane whose program ends; `libertty +split --keep-open` keeps one.
- `libertty +split [ID] [--right|--left|--down|--up] [--ratio PERCENT] [--cwd DIR] [--no-focus] [-e COMMAND]`: a pane beside the one showing session ID (this pane's by default), as ⌘D makes it; it prints the new session's ID. `libertty +move-pane [ID] --new-tab | --tab N | --new-window` moves one. Both work with `--host`. The libertty skill tells agents about them (a dev server beside the agent).
- Move a pane (after Rex): to a tab of its own, into another tab's split (a pane alone in its tab takes the tab along), or to a window of its own; move a tab to a new window. Drag a tab out of every window for a window of its own, or onto another window's tabs to move it there — a window's only tab too, and its window closes. Programs run on through every move. Window menu, palette, context menus and keybind actions.
- Coding agents (after Rex): `libertty +agent-setup` installs Claude Code hooks and a skill (it shows what it changes and asks first; `--remove` undoes it). In Libertty, Claude Code's tab then says whether it's working, waiting for your approval or done — notifications and the Dock badge follow — and Claude is told which pane it runs in and that you may be looking elsewhere, and names its session after its task (`agent-session-names`).
- `libertty +status STATE [--message TEXT] …`: any script reports what it's doing to its terminal (OSC 7501).
- `libertty +rename-session [ID] NAME`: a session's name, kept by liberttyd (through updates too); its tab goes by it, `+list-sessions` and `+events` (`label`) show it.
- Program states (OSC 7501) get your attention the way you choose, state by state (after Rex): `program-status-indicator` (what a tab and the window's subtitle show), `program-status-notify` (notifications and the pane's lit edge), `program-status-dock-badge` (what the Dock badge counts) and `program-status-sound` (e.g. `blocked:Ping,error:Basso`). The defaults keep things as they were.
- Programs in Libertty that ask for the camera, the microphone, contacts and the like now ask in liberttyd's name ("Libertty Sessions"), with a line saying why. They used to ask in the name of whoever started liberttyd — Libertty, gone once it quits, or another terminal — and with no text. Full Disk Access for your sessions is now granted to liberttyd (README ▸ Install). On a host reached over ssh, liberttyd keeps sshd's permissions as before. Programs that were already running when liberttyd was updated keep the old arrangement until they exit.

## 0.2.0

- Workspace blocks (after Tern), all beside the terminal or in tabs, all Libertty's own code or MIT/OFL parts: the **editor** (CodeMirror 6; encodings kept, a changed file never overwritten unseen, `+open --wait` for git's commit message), the **Git client** (stage by file or hunk, commit, history with its graph, branches, fetch/pull/push, stashes; conflicts shown with "use ours / theirs"), the **browser** (an address bar or a search, downloads and the history of a page; `+browser` for scripts), the **task manager** (every process, marked by the terminal it runs in, Quit — only your own, never liberttyd), the **canvas** (Excalidraw: `.excalidraw` files, saved as drawn, exported as PNG or SVG), the **profiler** (`sample` on a terminal's process, shown in speedscope), the **board** (a kanban kept as Markdown in BOARD.md), the **SQLite browser** (read-only until allowed, paging, sorting, queries, cell edits), **plugins** (JavaScript in the config folder's `plugins/`, off until turned on, each in its own context and thread), **notebooks** (`.ipynb` cells in your own `jupyter server`, outputs saved back, the kernel stopped when its tab closes) and **screen** (a display or a window through ScreenCaptureKit).
- A file a block edits opens in it: `.excalidraw`, `BOARD.md` (and `*.board.md`), `.ipynb`, a SQLite database, a profile; ⌘S and closing ask the page for what it hasn't written, and Edit as Text / Edit as JSON opens the file in the editor instead.
- Park a pane (its program keeps running, off the layout, back with Unpark), Float Pane (a pane as a card in the window's corner, draggable, expanded or put away), and named workspaces per window (⌘⇧1…9, the palette, the sidebar).
- The palette's commands act on the window they were opened over, even with a document in front.
- `jupyter =` and `new_canvas` / `open_profiler` / `open_board` / `open_plugins` / `open_screen` keybinds and menu items.

- The window follows Tern's design: one surface (the toolbar, sidebar and gaps share the frame's color, panes are rounded cards with a 6 pt gap, the focused split has an accent line along its top), Geist for the interface text, a slimmer toolbar, a tab filter at the sidebar's foot, and a command palette with scope chips (All / Panes / Commands / Sessions / Themes — Tab cycles them), sections, icon tiles, keycaps, a footer of hints, and the window dimmed behind it.
- `pane-headers = never | split | always`: a header on each pane with its program (or folder), where it is, its grid size, and — on the focused pane — buttons to float, zoom and close it. A click focuses the pane, a double-click zooms it.
- `tab-bar = sidebar | top`: with `top` the tabs run along the window's top (a folder shows by its last part), the selected one on a faint card; click, double-click to rename in place, drag to reorder, middle-click or × to close, right-click for the menu. The sidebar then keeps the files.
- `libertty +wait ID --until exit|prompt|idle=MS --timeout S` (124 on timeout), `+capture --ansi|--html`, and `+events [--filter KIND,…]` — a stream of session-started, prompt, command-started, command-finished, directory and session-ended events as JSON lines (after Tern).
- Fixed: on a Mac without the Command Line Tools, Libertty asked to install them ("requires Xcode") at launch and at every prompt: the file tree's Git marks ran /usr/bin/git, which is only Apple's stub there. Libertty now runs it only when the developer tools behind it are installed, else another git on the PATH, else none — the Git features then say git isn't installed.
- Fixed: the full test run replaced the build/Libertty.app you were using; it builds its own copy now, and `scripts/bundle.sh` swaps the app in atomically.
- Tabs name themselves by what runs in them and where — "Vim  …/c/proj", "SSH  devbox" (GoRex). A title a shell sets at its prompt ("zsh", "~/src", "me@mac: ~/src") gives way to the folder; a program's own title ("main.rs (~/src) - NVIM") is kept.
- Go to Pane (⌘P): type a program, a folder or a tab's name to jump to any pane of any window — the Quick Terminal's, document tabs and documents beside terminals included (GoRex). The palette says "No matches" instead of shrinking away, and its commands act on the window it was opened over.
- Rename a tab in place: double-click it in the sidebar, or ⇧⌘R. Return keeps the name, Esc goes back, an empty name returns to the automatic one; other tabs keep updating while you type, and a tab opening or the sidebar folding away keeps what you typed (GoRex; Finder's way). The tab's context menu adds Reset Name, Duplicate, Move Up/Down and Close Other Tabs.
- Split panes show a name tag on hover: what runs there, and where. Clicks on it reach the pane.
- Restart Shell in Pane (File menu, palette): a fresh shell in the same place and folder. If it can't start, the old one stays.
- Split dividers show a grip under the pointer.
- liberttyd keeps each Mac's window layout too (GoRex: the server holds the layout), so windows come back even if the layout file is lost. Connect to Host brings back the windows that host's sessions were last shown in — from this Mac or another — and any session there that no window shows, as a tab; a session another window shows isn't opened twice, and a Mac's own windows never go to another (not with `window-save-state = never`). Each pane's text size comes back with it.
- Fixed: ⌘T opened the new tab in your home folder instead of the folder of the pane you were in.
- Fixed: tabs of a host's windows were all named "Libertty": the folder a host's shell reports is that host's, and it was checked against this Mac's disk. Host panes now know their folder — for their names, for new tabs and splits there, and for Restart.
- Fixed: a host session closed while its link was still being made could leave its shell running on the host.
- Rebuilding the app (`scripts/bundle.sh`) swaps the new bundle in whole, in one step: a Libertty running from it never finds its fonts, terminfo or shell integration half there. The test suite builds a bundle of its own and leaves `build/Libertty.app` alone.
- A pane whose link to this Mac's liberttyd dropped says so while it reconnects.
- A window that stops reading — a hung app, a link to a host that stalled — no longer holds anything up. liberttyd used to write each window's output in turn and wait on one that didn't read, for up to 10 s per write, stalling the program, every other window and typing; now each window has its own queue and writer (GoRex's), and one that falls more than 8 MB behind skips ahead: liberttyd sends it the session as it is then instead of the backlog (tmux redraws a client that fell behind the same way). Meanwhile liberttyd answers the program's terminal queries for it, so nothing waits on a window that can't see them (`--slow-client-probe`).
- Fixed: the screen liberttyd repaints after a resize settles (for full-screen programs) was its binary snapshot sent as output, so the window printed it as text; it's VT now, which every window paints.
- Closing a pane — or a pane's program ending — moves the focus only if that pane had it, and then back to the pane you were in before, not to a neighbor (GoRex).
- A tab you're not on shows a small accent dot while its program prints, and a ring when something finished or rang the bell there since you last looked; focusing the pane clears it (GoRex's marks, without their colors). The pane's own activity dot no longer lights for the shell echoing what you type.
- Equalize Splits gives three panes in a row a third each, not 50/25/25; closing a pane behind a zoomed one keeps the zoom.
- The only tab has no × (it would close the window); the ⌘9 hint marks the last tab, which is what ⌘9 selects.
- With Reduce Motion on, the sidebar and inspector appear and go without sliding.
- The Inspector has a Git panel: the branch, staged and unstaged files with stage / unstage / discard, a commit box, the recent commits, and a click on any file for its diff beside the terminal (a new file's against nothing). It works from any folder of the repository, says what git said when it refuses (a commit message stays for another try), and refreshes at each prompt (after ELYTerminal, through the git command line, without taking git's index lock).
- Each tab shows what its panes are running — a glyph per pane, the focused one in front (Rex's stacked tiles). Behind a runtime or a wrapper the program is found by what it started or runs, so Claude Code shows as itself — tclaude, npx and `node …/claude-code/cli.js` alike — not as Node; a pane sitting at its prompt shows nothing.
- A pane whose program is printing shows a dot in its corner, which fades once the program has been quiet for a moment (GoRex's).
- The toolbar carries this Mac's name; clicking it shows the model, chip, memory, system and which liberttyd the window talks to.
- Fixed: the Inspector never listed a pane's processes or the ports they listen on (unless the shell had four children or more): macOS's child-process call counts pids, and they were read as bytes.
- Fixed: the file tree lost its Git colors on a path through a symlink (/tmp, a project folder linked from elsewhere) and in any folder below the repository's root.
- Fixed: resizing a window whose session runs a full-screen program (vim, lazygit, htop) through liberttyd could leave its view misaligned: the program's in-flight output, drawn for the old size, is parsed by the window at the new one and the copies drift, and such programs repaint only what they think changed. Once a resize settles, liberttyd now repaints every window from its own copy (GoRex's fix; shells reflow alike and are left alone).
- The sidebar's file tree colors changed files by Git's marks (modified orange, new green, deleted red) and refreshes at each prompt, so a command that changed files anywhere shows up right away (after ELYTerminal).
- Fixed: keys typed with only Shift (@, #, %, capitals…) reached kitty-protocol programs (Claude Code among them) as CSI u escape codes carrying the unshifted key, so tclaude typed "2" for Shift+2. Per the kitty keyboard protocol, shift+key stays plain text outside report-all mode; that's what Libertty sends now (`--kitty-key-probe`).
- Sessions live in liberttyd: quitting, a crash or an update leaves programs running, and the next launch restores windows, tabs, splits, screens and scrollback. `libertty +list-sessions / +new-session / +send / +capture / +attach / +wait / +focus / +kill-session`.
- ⌘-click links and `file:line:col` paths; Markdown and source files open in a tab or beside the terminal.
- Command palette (⌘⇧P), tab overview (⌘⇧\), Quick Terminal, notifications and an inbox, status badges and halos.
- kitty graphics, OSC 52 clipboard, programming ligatures, VoiceOver, selection autoscroll / extend / rectangle.
- TERM=xterm-ghostty with its terminfo; ssh falls back to xterm-256color.
- Scrollback now keeps what `scrollback-limit` says (10 MB by default, compressed when idle).
- Check for Updates, with signed updates.
- Undo Close (⌘Z within `undo-timeout`), an overlay scrollbar, cursor blink, `bell-features`, broadcast input, rich-text copy, Export Text As…, Copy Output of Last Command.
- Remote hosts: File ▸ Connect to Host… (`libertty +connect`), sessions on another machine through your ssh, surviving dropped links and relaunches; `--host` for the session commands.
- Web Access: this Mac's panes in a browser or on a phone, behind a secret link (`web-access`).
- Smooth trackpad scrolling, Picture in Picture, kitty Unicode placeholders and images kept across relaunch, Powerline/branch/braille drawn from the grid.
- Panes for images, PDFs, web pages and diffs (`libertty +diff`).

## 0.1.0

- First build: libghostty-vt, Metal renderer, splits, tabs in a sidebar, Ghostty-style config and keybinds, Markdown documents.
