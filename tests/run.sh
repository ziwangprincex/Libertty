#!/bin/zsh
# Headless checks: nothing opens a window or takes focus.
#   tests/run.sh            # debug build
#   tests/run.sh release
# Writes snapshots to build/test-output/ (look at them after renderer changes)
# and fails on any check that doesn't hold.
set -u
ROOT=${0:A:h:h}
cd $ROOT
CONFIG=${1:-debug}
# The probes are in debug builds; a release run builds them in (apart from
# the release that ships: a scratch path of its own).
BUILD=(-c $CONFIG)
[[ $CONFIG == release ]] && BUILD+=(-Xswiftc -DLIBERTTY_PROBES --scratch-path $ROOT/.build-probes)
# liberttyd embeds its Info.plist at link time, a file SwiftPM doesn't watch.
[[ ! $ROOT/Sources/liberttyd/Info.plist -nt $(swift build $BUILD --show-bin-path)/liberttyd ]] || touch $ROOT/Sources/liberttyd/main.swift
# A failed build must stop here: an old binary wouldn't know the probe flags.
mkdir -p $ROOT/build
swift build $BUILD > $ROOT/build/test-build.log 2>&1 || { grep -E "error:" $ROOT/build/test-build.log; exit 1; }
BIN=$(swift build $BUILD --show-bin-path)
LIBERTTY=$BIN/Libertty
OUT=$ROOT/build/test-output
mkdir -p $OUT
# A private liberttyd, so tests never touch the user's sessions.
PRIVATE=$(mktemp -d)
export LIBERTTY_DAEMON_SOCKET=$PRIVATE/liberttyd.sock LIBERTTY_DAEMON_LOG=$PRIVATE/liberttyd.log
# What blocks make (drawings, profiles, plugin storage) goes here too.
export LIBERTTY_DATA_DIR=$PRIVATE
# Interactive shells must not load a developer's prompt, plugins or login commands.
export ZDOTDIR=$PRIVATE/empty-zdotdir
mkdir -p "$ZDOTDIR"
failures=0

# The first run of a freshly built binary waits for the system to check it
# (seen: over half a minute). Once, here, so no test pays for it.
mkdir -p $PRIVATE/warm
LIBERTTY_DAEMON_SOCKET=$PRIVATE/warm/d.sock LIBERTTY_DAEMON_LOG=$PRIVATE/warm/d.log $BIN/liberttyd > /dev/null 2>&1 &
warm=$!
for i in {1..600}; do [[ -S $PRIVATE/warm/d.sock ]] && break; sleep 0.1; done
kill $warm 2> /dev/null
wait $warm 2> /dev/null

# Nothing may hang the suite: every command gets two minutes.
limit() { perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' 120 "$@"; }

# Checks run side by side, JOBS at a time (LIBERTTY_TEST_JOBS; 1 runs them
# one after another): each with a liberttyd and a data folder of its own,
# and its own copy of the empty config (a probe may write its config). A
# stretch that shares the suite's liberttyd between commands runs with
# SERIAL=1. Results print as each check ends, a summary in order at the end.
JOBS=${LIBERTTY_TEST_JOBS:-4}
SERIAL=0
typeset -a ORDER
mkdir -p $PRIVATE/jobs

# LIBERTTY_TEST_RETRIES (CI: 1): a check that fails runs again, from the
# start, that many times; one that passes so says it, and its first run's
# log stays as NAME.first.log. Locally 0: a failure is a failure.
RETRIES=${LIBERTTY_TEST_RETRIES:-0}

judge() {  # judge NAME PATTERN COMMAND...
  local name=$1 tries=0
  while true; do
    attempt "$@"
    [[ $(cat $PRIVATE/jobs/$name/result) == ok* ]] && break
    (( tries >= RETRIES )) && break
    (( tries++ ))
    cp $OUT/$name.log $OUT/$name.first.log
    rm -rf $PRIVATE/jobs/$name/config $PRIVATE/jobs/$name/d.sock*(N)
  done
  (( tries > 0 )) && [[ $(cat $PRIVATE/jobs/$name/result) == ok* ]] && echo "ok    $name (passed on retry $tries)" > $PRIVATE/jobs/$name/result
  cat $PRIVATE/jobs/$name/result
}

attempt() {  # attempt NAME PATTERN COMMAND... : PATTERN empty = the exit status decides
  local name=$1 pattern=$2; shift 2
  local dir=$PRIVATE/jobs/$name ok=0 a
  mkdir -p $dir
  local -a args=()
  for a in "$@"; do
    if [[ $a == XDG_CONFIG_HOME=$PRIVATE/empty-config ]]; then mkdir -p $dir/config; a=XDG_CONFIG_HOME=$dir/config; fi
    args+=("$a")
  done
  if (( SERIAL )); then
    limit "${args[@]}" > $OUT/$name.log 2>&1
  else
    limit env LIBERTTY_DAEMON_SOCKET=$dir/d.sock LIBERTTY_DAEMON_LOG=$dir/d.log LIBERTTY_DATA_DIR=$dir \
      "${args[@]}" > $OUT/$name.log 2>&1
  fi
  local code=$?
  if [[ -z $pattern ]]; then (( code == 0 )) && ok=1; else grep -qE -- "$pattern" $OUT/$name.log && ok=1; fi
  if (( ok )); then
    echo "ok    $name" > $dir/result
  elif [[ -z $pattern ]]; then
    echo "FAIL  $name (see $OUT/$name.log)" > $dir/result
  else
    echo "FAIL  $name: no /$pattern/ (see $OUT/$name.log)" > $dir/result
  fi
}

# UI probes are timed by the wall clock (a step waits so long, then looks):
# at most UI_JOBS of them at once, the rest of the slots for everything else.
UI_JOBS=${LIBERTTY_TEST_UI_JOBS:-4}
typeset -a UI_PIDS CHECK_PIDS

# Until every check started so far is done (not `wait`: servers the suite
# runs in the background never end).
settle() { local p; for p in $CHECK_PIDS; do wait $p 2> /dev/null; done; CHECK_PIDS=(); }

run() {  # run NAME PATTERN COMMAND...
  ORDER+=($1)
  if (( SERIAL || JOBS <= 1 )); then judge "$@"; return; fi
  local ui=0
  [[ " $* " == *" --ui-probe "* ]] && ui=1
  while true; do
    UI_PIDS=(${UI_PIDS:#}) ; local alive=() p=
    for p in $UI_PIDS; do kill -0 $p 2> /dev/null && alive+=($p); done
    UI_PIDS=($alive)
    (( ${#${(f)"$(jobs -r)"}} < JOBS )) && (( ! ui || ${#UI_PIDS} < UI_JOBS )) && break
    sleep 0.05
  done
  judge "$@" &
  CHECK_PIDS+=($!)
  (( ui )) && UI_PIDS+=($!)
}

# Until check NAME has its result: two that can't share the machine (WebKit's
# store is the app's, whichever process opens it).
after() { while [[ ! -e $PRIVATE/jobs/$1/result ]]; do sleep 0.1; done; }

check() { local name=$1; shift; run $name "" "$@"; }  # check NAME COMMAND... : passes if COMMAND succeeds
expect() { run "$@"; }  # expect NAME PATTERN COMMAND... : passes if the output matches PATTERN

# Rendering (look at the PNGs)
check snapshot-showcase $LIBERTTY --snapshot $OUT/showcase.png --cols 90 --rows 15 -- sh $ROOT/tests/fixtures/showcase.sh
check snapshot-boxes $LIBERTTY --snapshot $OUT/boxes.png --cols 80 --rows 30 -- sh $ROOT/tests/fixtures/boxes.sh
check snapshot-kitty $LIBERTTY --snapshot $OUT/kitty.png --cols 60 --rows 14 -- python3 $ROOT/tests/fixtures/kitty-image.py
check snapshot-kitty-placeholder $LIBERTTY --snapshot $OUT/kitty-placeholder.png --cols 50 --rows 8 -- python3 $ROOT/tests/fixtures/kitty-placeholder.py
# The block cursor on a wide (CJK) character covers both its cells, the character legible in it.
check snapshot-cursor-wide $LIBERTTY --snapshot $OUT/cursor-wide.png --cols 20 --rows 3 -- 'printf "\033[2 q中文测试\033[1;4H"; sleep 1'
# Underline styles (curly, dotted, dashed, double) in their own colors (SGR 58): Neovim's diagnostics.
check snapshot-underlines $LIBERTTY --snapshot $OUT/underlines.png --cols 40 --rows 4 -- 'printf "\033[4:3m\033[58:2::255:0:0mcurly red\033[0m  \033[4:4m\033[58;5;3mdotted\033[0m\n\033[4:5mdashed\033[0m  \033[4mplain\033[0m  \033[4:2m\033[58:2::0:160:255mdouble\033[0m\n"; sleep 1'
check snapshot-sprites $LIBERTTY --snapshot $OUT/sprites.png --cols 64 --rows 6 -- sh $ROOT/tests/fixtures/sprites.sh
check snapshot-ligatures $LIBERTTY --snapshot $OUT/ligatures.png --cols 64 --rows 4 -- 'printf "a -> b => c != d === e !== f <= g |> h <!-- -->\nplain words (just text)\n"'
expect padding-color 'padding-color: all passed' zsh $ROOT/tests/padding-color-test.sh $LIBERTTY $OUT
expect text-render 'text-render: all passed' zsh $ROOT/tests/text-render-test.sh $LIBERTTY $OUT
# force-theme-palette, font-synthetic-style (Monaco's faux bold and italic), window-colorspace.
expect color-font 'color-font: all passed' zsh $ROOT/tests/color-font-test.sh $LIBERTTY $OUT
# cursor-style-force, selection-round-corners, copy-shine and every cursor-trail-style, by pixel.
expect cursor-effects 'cursor-effects: all passed' zsh $ROOT/tests/cursor-effects-test.sh $LIBERTTY $OUT
# Smooth scrolling half a row into the history: the row below the viewport peeks in.
check snapshot-smooth-scroll $LIBERTTY --snapshot $OUT/smooth-scroll.png --cols 40 --rows 6 --scroll-up 10 --offset 50 -- \
  'i=1; while [ $i -le 40 ]; do printf "\033[3%dmline %02d\033[0m \033[4%dm bg %02d \033[0m\n" $((i % 7 + 1)) $i $((i % 7 + 1)) $i; i=$((i+1)); done'

# Documents and settings
expect markdown '<table>' $LIBERTTY +render-markdown $ROOT/tests/fixtures/markdown.md
# Two files, each once, with their counts.
expect diff-render '^(.*main\.swift.*\+4</span> <span class="del">−3.*notes\.md.*\+1</span> <span class="del">−0)' $LIBERTTY +render-diff $ROOT/tests/fixtures/sample.diff
# A removed `-- comment` (SQL, Lua) is a removed line, not a file; format-patch's `-- ` trailer is no change.
expect diff-render-dashes '^(.*q\.sql.*\+0</span> <span class="del">−1.*z\.txt.*\+1</span> <span class="del">−0)' $LIBERTTY +render-diff $ROOT/tests/fixtures/sql-comment.patch
# A merge's combined diff (`@@@`, a column per parent): every line, read by its first character.
expect diff-render-merge 'f\.txt.*\+4</span> <span class="del">−0.*&gt;&gt;&gt;&gt;&gt;&gt;&gt; other' $LIBERTTY +render-diff $ROOT/tests/fixtures/merge.diff
# A format-patch series: each commit's header before its files, no `-- ` trailer as a change (a binary or renamed file last too).
expect diff-render-series-sql 'q\.sql</span><span class="stat"><span class="add">\+0</span> <span class="del">−1<' $LIBERTTY +render-diff $ROOT/tests/fixtures/series.patch
expect diff-render-series-bin 'zz\.bin</span><span class="stat"><span class="add">\+0</span> <span class="del">−0<' $LIBERTTY +render-diff $ROOT/tests/fixtures/series.patch
expect diff-render-series-rename 'zz-new\.txt</span><span class="stat"><span class="add">\+0</span> <span class="del">−0<' $LIBERTTY +render-diff $ROOT/tests/fixtures/series.patch
expect config-validates 'ok$' $LIBERTTY +validate-config --config-file /dev/null
expect config-get 'false|true' $LIBERTTY +get window-vsync
expect ligature-config 'all 8 right' $LIBERTTY --ligature-config-probe
# Check for Updates: a release's long notes in a box that scrolls (look at the PNGs).
expect update-notes 'notes box: 440x300' $LIBERTTY --update-notes-probe $ROOT/tests/fixtures/appcast.json $OUT/update-notes.png

# Links, selection, shell integration
expect links-url 'text https://example.com/a_\(b\) 0:4-28' $LIBERTTY --link-probe 'printf "see https://example.com/a_(b), ok.\n"'
expect links-osc8 'osc8 https://libertty.dev/docs' $LIBERTTY --link-probe 'printf "\033]8;;https://libertty.dev/docs\033\\\\here\033]8;;\033\\\\\n"'
# Chinese punctuation ends a URL; a URL's own Chinese doesn't.
expect links-cjk-punct 'text https://github.com/foo/bar 0:' $LIBERTTY --link-probe 'printf "详见 https://github.com/foo/bar，然后运行\n"'
expect links-cjk-quote 'text https://github.com/foo/bar 0:' $LIBERTTY --link-probe 'printf "访问“https://github.com/foo/bar”获取\n"'
expect links-kana 'text https://ja.wikipedia.org/wiki/佐々木小次郎 0:' $LIBERTTY --link-probe 'printf "https://ja.wikipedia.org/wiki/佐々木小次郎 です\n"'
expect links-cjk-path 'text https://zh.wikipedia.org/wiki/中文 0:' $LIBERTTY --link-probe 'printf "看 https://zh.wikipedia.org/wiki/中文。\n"'
expect links-path 'CLI.swift line 42 col 7' $LIBERTTY --link-probe 'printf "Sources/LiberttyApp/App/CLI.swift:42:7: error\n"'
# Every link on screen, in order and each once (Quick Look's items): a path's lines are one file; what isn't there isn't one.
expect links-visible 'visible: x \| Package.swift \| docs$' $LIBERTTY --link-probe 'printf "see https://example.com/x and Package.swift:3, Package.swift again\n\033]8;;https://libertty.dev/docs\033\\\\here\033]8;;\033\\\\ nope.txt\n"'
expect selection-autoscroll 'drag up \+ 3 ticks: line2' $LIBERTTY --selection-probe
expect selection-extend 'shift-click extend: line28 \| line29 \| line' $LIBERTTY --selection-probe
expect zsh-command-finished 'finished: printf .* exit=1' $LIBERTTY --command-probe zsh
expect bash-command-finished 'finished: sleep 0.3; echo .a;b. >/dev/null exit=0' $LIBERTTY --command-probe bash

# Last command's output (OSC 133 marks) and the scrollbar model
expect output-zsh '^\[out one' $LIBERTTY --output-probe zsh
expect output-bash '^out three\]' $LIBERTTY --output-probe bash
expect output-silent-zsh '^after a silent command: nothing$' $LIBERTTY --output-probe zsh
expect output-silent-bash '^after a silent command: nothing$' $LIBERTTY --output-probe bash
expect scrollbar 'scrolled to 200: total 401 offset 200 length 10' $LIBERTTY --scrollbar-probe

# Git: without developer tools /usr/bin/git is Apple's stub, which asks to install
# them; Libertty must find another git (Homebrew's, say) or do without. Here: an
# empty DEVELOPER_DIR. Every call then works or says git isn't installed — the
# stub would answer "xcrun: error: invalid DEVELOPER_DIR path".
expect git-found '^root: /' $LIBERTTY --git-probe
mkdir -p $PRIVATE/no-developer-tools
check git-without-tools sh -c 'out=$(env DEVELOPER_DIR=$1 PATH=/usr/bin:/bin "$0" --git-probe) && echo "$out" &&
  echo "$out" | grep -q "^git: " && ! echo "$out" | grep -qx "git: /usr/bin/git" &&
  [ $(echo "$out" | grep -cE "^(status|diff): (ok|git isn.t installed .*)$") = 2 ]' \
  $LIBERTTY $PRIVATE/no-developer-tools

# TERM and the ssh fallback (needs the bundle's compiled terminfo). The
# suite builds its own bundle, never build/Libertty.app: that may be the
# Libertty you're using. One older than this build is rebuilt: an old one
# may not know the probe flags, and would open a window instead.
TESTAPP=$ROOT/build/test.noindex/Libertty.app  # .noindex: Spotlight doesn't list it as another Libertty
APPBIN=$TESTAPP/Contents/MacOS/Libertty
if [[ ! -x $APPBIN || $APPBIN -ot $LIBERTTY ]]; then
  if ! LIBERTTY_PROBES=1 LIBERTTY_APP=$TESTAPP scripts/bundle.sh $CONFIG > $OUT/bundle.log 2>&1; then
    echo "FAIL  bundle (see $OUT/bundle.log)"
    (( failures++ ))
  fi
fi
if [[ -d $TESTAPP/Contents/Resources/terminfo && ! $APPBIN -ot $LIBERTTY ]]; then
  expect term-ghostty 'T=xterm-ghostty C=256' $APPBIN --shell-probe zsh 'echo "T=$TERM C=$(tput colors)"'
  expect ssh-env-zsh 'ssh is a shell function' $APPBIN --shell-probe zsh 'type ssh'
  expect ssh-env-bash 'ssh is a function' $APPBIN --shell-probe bash 'type ssh'
  # The app runs shells itself without session persistence: it carries the texts too.
  expect app-privacy-texts 'A program running in Libertty wants to use the camera' \
    plutil -extract NSCameraUsageDescription raw $TESTAPP/Contents/Info.plist
  # AppleScript, told to itself (Cocoa reads the dictionary from the bundle's Info.plist).
  mkdir -p $PRIVATE/applescript-dir
  expect applescript 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
    $APPBIN --ui-probe "$(sed "s|@DIR@|$PRIVATE/applescript-dir|g" $ROOT/tests/fixtures/applescript.txt)" $OUT
fi

# A remote host: tests/fixtures/fake-ssh stands in for ssh and runs the
# "remote" side here, with its own home, liberttyd and terminfo under $PRIVATE.
expect remote-host 'remote-probe: all passed' env LIBERTTY_SSH=$ROOT/tests/fixtures/fake-ssh \
  FAKE_SSH_HOME=$PRIVATE/remote-home FAKE_SSH_SOCKET=$PRIVATE/remote/liberttyd.sock FAKE_SSH_LOG=$PRIVATE/remote.log \
  FAKE_SSH_TERMINFO=$PRIVATE/remote-home/terminfo FAKE_SSH_DOWN=$PRIVATE/remote-down $LIBERTTY --remote-probe liberttytest

# A port forwarded to and from that host: a local web server stands in for
# its dev server, and fake-ssh really carries the port (its own "remote"
# home and liberttyd, so it runs beside the check above).
expect forward-ports 'forward-probe: all passed' env LIBERTTY_SSH=$ROOT/tests/fixtures/fake-ssh \
  FAKE_SSH_HOME=$PRIVATE/forward-home FAKE_SSH_SOCKET=$PRIVATE/forward/liberttyd.sock \
  FAKE_SSH_LOG=$PRIVATE/forward.log FAKE_SSH_TERMINFO=$PRIVATE/forward-home/terminfo \
  $LIBERTTY --forward-probe liberttytest

# Web Access: the page, its secret, a pane's screen and typing, over a
# real WebSocket on a private port (this Mac only).
expect web-access 'web-probe: all passed' env LIBERTTY_WEB_PORT=$(( 17000 + RANDOM % 900 )) \
  LIBERTTY_TAILSCALE=$ROOT/tests/fixtures/fake-tailscale FAKE_TAILSCALE_LOG=$PRIVATE/tailscale.log $LIBERTTY --web-probe

# Sessions (liberttyd): commands one after another on the suite's liberttyd.
SERIAL=1
ID=$($LIBERTTY +new-session -e 'printf "persisted\n"; sleep 30')
sleep 0.5
expect session-list "$ID" $LIBERTTY +list-sessions
expect session-capture 'persisted' $LIBERTTY +capture $ID
# A session's program asks for the camera, microphone, … in liberttyd's name
# (which carries the texts), not in the name of whoever started liberttyd —
# here, the terminal running these tests.
SHELLPID=$($LIBERTTY +list-sessions --json | python3 -I -c "import json, sys; print(next(s['pid'] for s in json.load(sys.stdin) if s['id'] == '$ID'))")
expect privacy-responsible '^responsible: .*/liberttyd$' $LIBERTTY --responsible-probe ${SHELLPID:-0}
expect privacy-texts 'A program running in Libertty wants to use the microphone' \
  launchctl plist __TEXT,__info_plist $BIN/liberttyd
$LIBERTTY +kill-session $ID > /dev/null
WAITID=$($LIBERTTY +new-session -e 'sleep 0.3; exit 4')
$LIBERTTY +wait $WAITID > /dev/null 2>&1
if [[ $? == 4 ]]; then echo "ok    session-wait-status"; else echo "FAIL  session-wait-status"; (( failures++ )); fi
SERIAL=0

# ⌘K clears liberttyd's copy too (or the history would come back on reattach)
expect clear-reaches-liberttyd 'before ⌘K: 50, after: [0-2], window: [0-2]$' $LIBERTTY --clear-probe
expect clear-mid-sequence 'mid-sequence: liberttyd intact, window intact' $LIBERTTY --clear-probe
# reset_input_modes: what a killed program left on (mouse reporting, focus,
# bracketed paste, kitty's flags, a hidden cursor) goes off, the screen
# stays; liberttyd's copy of the terminal is cleared too (--persist).
expect reset-input-modes 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/reset-input-modes.txt)" $OUT
expect reset-input-modes-liberttyd 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/reset-input-modes.txt)" $OUT --persist
expect kitty-reattach 'images kept' $LIBERTTY --kitty-reattach-probe $ROOT/tests/fixtures/kitty-image.py
expect kitty-reattach-placeholder 'images kept' $LIBERTTY --kitty-reattach-probe $ROOT/tests/fixtures/kitty-placeholder.py
# A playing kitty animation moves on past its frame's gap (its image
# generation with it), instead of showing its first frame for good.
expect kitty-animation 'plays' $LIBERTTY --kitty-animation-probe $ROOT/tests/fixtures/kitty-animation.py
# Shift+2 must reach the program as "@", not "2", in legacy and kitty
# disambiguate modes (tclaude turned CSI u into the bare digit).
expect kitty-key 'kitty-key: all passed' $LIBERTTY --kitty-key-probe
# Keys AppKit keeps from a pane unless it claims them reach its program:
# ⌃Return (Claude Code's "send now"), ⌃/, a ⌘ key AppKit makes a command of.
expect appkit-keys 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/appkit-keys.txt)" $OUT
# XTWINOPS size queries (CSI 14/16/18/19 t) are answered, and mode 2048
# reports the geometry once enabled and again when the window resizes.
expect size-reports 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/size-reports.txt)" $OUT
# After a resize of an alternate-screen session, liberttyd re-sends its
# screen (GoRex's race: a window's copy and the daemon's drift apart).
expect resize-resync 'resize-resync: all passed' $LIBERTTY --resize-resync-probe
# A window that stops reading holds up nobody: not the program, not the
# other windows, not typing; it skips ahead with a snapshot (or is hung up).
# The UI itself: real AppKit key events at a real window, off screen and
# never focused (the only check that goes through TerminalView's keyboard).
expect ui-probe 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/ui-probe.txt)" $OUT
# The Git panel's buttons, in a scratch repository.
REPO=$PRIVATE/repo
mkdir -p $REPO/Sources
( cd $REPO && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && printf 'a\n' > Sources/a.swift && git add -A && git commit -qm init \
  && printf 'b\n' >> Sources/a.swift && printf 'n\n' > Sources/new.swift )
expect git-panel 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@REPO@|$REPO|g" $ROOT/tests/fixtures/git-panel.txt)" $OUT
# GoRex's GUI ideas: tab labels, restart in place, zoom shown, Go to Pane,
# the palette's "No matches", rename in place.
mkdir -p $PRIVATE/gui/deep/a/b/c/proj $PRIVATE/gui/elsewhere/here
expect gorex-gui 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/gui|g" $ROOT/tests/fixtures/gorex-gui.txt)" $OUT
# Program states (OSC 7501): the tab, notifications, the Dock badge and sounds,
# with the default settings and with each one set apart.
mkdir -p $PRIVATE/empty-config
expect program-status 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/program-status.txt)" $OUT
mkdir -p $PRIVATE/status-config/libertty
print 'program-status-indicator = blocked,error\nprogram-status-notify = error\nprogram-status-dock-badge = blocked,done\nprogram-status-sound = blocked:Ping,done\nprogram-status-sound-volume = 40%' \
  > $PRIVATE/status-config/libertty/config
expect program-status-settings 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/status-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/program-status-settings.txt)" $OUT
print 'program-status-notify = blocked,bogus\nprogram-status-sound = done:NoSuchSound' > $PRIVATE/status-bad.conf
expect program-status-config 'unknown state “bogus”' $LIBERTTY +validate-config --config-file $PRIVATE/status-bad.conf
expect program-status-sound-config 'no sound named “NoSuchSound”' $LIBERTTY +validate-config --config-file $PRIVATE/status-bad.conf
# Mute Tab: a muted tab's bell, notifications and program states show but
# make no sound, post no banner, bounce nothing and aren't on the Dock's
# badge; the same from a tab not muted do (a bell that sounds and bounces,
# waiting that plays Ping).
mkdir -p $PRIVATE/mute-config/libertty
print 'bell-features = system,attention,title\nprogram-status-sound = blocked:Ping' > $PRIVATE/mute-config/libertty/config
expect tab-mute 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/mute-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/tab-mute.txt)" $OUT
# A program's kitty desktop notification (OSC 99): title and body, chunks
# joined by their id, a query answered to the program and not shown, and a
# muted tab keeping it quiet.
expect kitty-notifications 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/kitty-notifications.txt)" $OUT
# Mark Tab as Unread (toggle_tab_unread): a dot till you come back to it.
expect tab-unread 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/tab-unread.txt)" $OUT
# Coding agents: Claude Code's hook as it runs it, +status, and a session's
# name on its tab (in liberttyd: --persist).
expect agent 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/agent.txt)" $OUT --persist
# Codex's turn: Return in its pane says working, until its notify hook or quiet.
mkdir -p $PRIVATE/codex-bin
expect codex-turn 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/codex-bin|g" $ROOT/tests/fixtures/codex-turn.txt)" $OUT
# +agent-setup in a Claude Code folder of the test's own: its hooks and skill
# go in once, others' hooks stay, --remove takes only Libertty's away.
AGENT=$PRIVATE/claude
mkdir -p $AGENT
print '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"model":"opus"}' > $AGENT/settings.json
check agent-setup sh -c '"$0" +agent-setup --claude-dir "$1" --yes && "$0" +agent-setup --claude-dir "$1" --yes | grep -q "nothing to do" &&
  [ "$(grep -c "agent-hook claude" "$1/settings.json")" = 6 ] && grep -q "say done" "$1/settings.json" && [ -f "$1/skills/libertty/SKILL.md" ] &&
  "$0" +agent-setup --claude-dir "$1" --remove --yes && ! grep -q agent-hook "$1/settings.json" &&
  grep -q "say done" "$1/settings.json" && grep -q opus "$1/settings.json" && [ ! -d "$1/skills/libertty" ]' $LIBERTTY $AGENT
# +agent-setup for Codex: notify goes in before config.toml's first table,
# once; a notify of someone else's is left alone; --remove leaves the file as it was.
CODEX=$PRIVATE/codex
mkdir -p $CODEX
print 'model = "gpt-5-codex"\n\n[tui]\nnotifications = true' > $CODEX/config.toml
cp $CODEX/config.toml $PRIVATE/codex-original.toml
check agent-setup-codex sh -c '"$0" +agent-setup --agent codex --codex-dir "$1" --yes &&
  "$0" +agent-setup --agent codex --codex-dir "$1" --yes | grep -q "nothing to do" &&
  [ "$(grep -c "agent-hook codex notify" "$1/config.toml")" = 1 ] && [ -f "$1/skills/libertty/SKILL.md" ] &&
  awk "/^notify/ { n = NR } /^\[tui\]/ { t = NR } END { exit !(n && t && n < t) }" "$1/config.toml" &&
  "$0" +agent-setup --agent codex --codex-dir "$1" --remove --yes && cmp -s "$1/config.toml" "$2" && [ ! -d "$1/skills/libertty" ] &&
  echo "notify = [\"say\", \"done\"]" > "$1/config.toml" && ! "$0" +agent-setup --agent codex --codex-dir "$1" --yes &&
  grep -q "say" "$1/config.toml" && ! grep -q agent-hook "$1/config.toml"' $LIBERTTY $CODEX $PRIVATE/codex-original.toml
# Moving panes and tabs: to a new tab, another tab, a new window, and a
# window's tab to another window (the windows it opens stay off screen).
expect move 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@N@|1$RANDOM$$|g" $ROOT/tests/fixtures/move.txt)" $OUT
# Merge into Current Tab: another tab's panes (and parked ones) join the tab in front, still running.
expect move-into-tab 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@N@|2$RANDOM$$|g" $ROOT/tests/fixtures/move-into-tab.txt)" $OUT --persist
# +split and +move-pane: panes arranged by session ID from a pane's shell.
expect split-cli 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/split-cli.txt)" $OUT --persist
# Target a tab or zoom a pane by session ID.
expect tab-cli 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/tab-cli.txt)" $OUT --persist
# libertty +swap-pane, +resize-pane, +move-pane --beside.
expect arrange-cli 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/arrange-cli.txt)" $OUT --persist
# A program that fails at once keeps its pane (a key closes it); --keep-open.
expect keep-open 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/keep-open.txt)" $OUT --persist
# A program reading a password shows as waiting for you: through liberttyd and on a pty of the app's own.
expect password 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/password.txt)" $OUT --persist
expect password-local 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/password.txt)" $OUT
# Floating panes: a shell of its own over the split, minimized and back, saved with the layout, ⌘W closing only it.
expect floating-pane 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/floating-pane.txt)" $OUT --persist
# Minimized floating panes as capsules: named, clicked back with the keyboard, moved by the setting and by a drag, closed undoably.
expect floating-capsules 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/floating-capsules.txt)" $OUT --persist
# A tab moved to another window takes its floating panes along: their buttons act there.
expect floating-moved 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/floating-moved.txt)" $OUT --persist
# Undo Close from another workspace brings the pane back there; where it can't come back, its program ends, not runs on unseen.
expect close-undo-elsewhere 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/close-undo-elsewhere.txt)" $OUT --persist
# The window's last pane closing asks once and closes the window; Undo can't bring back one closed for good since.
mkdir -p $PRIVATE/undo-config/libertty
print 'undo-timeout = 30s' > $PRIVATE/undo-config/libertty/config
expect close-once 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/undo-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/close-once.txt)" $OUT
# The palette's sessions no window shows, asked of liberttyd off the main thread.
expect palette-sessions 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@BIN@|$LIBERTTY|g" $ROOT/tests/fixtures/palette-sessions.txt)" $OUT --persist
# A tab opened while liberttyd is being replaced: the window waits a moment at most, and the session is the new liberttyd's.
expect liberttyd-replacing 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/liberttyd-replacing.txt)" $OUT --persist
# libertty +pick and +input: a script's question over its pane's window, answered, cancelled, timed out, busy, gone with its command.
expect script-prompts 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/script-prompts.txt)" $OUT --persist
# ssh's failures in plain words: Return tries again only where trying might help.
expect ssh-sheets 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/ssh-sheets.txt)" $OUT
# Return on arriving at Forward Port… or Share a Port… closes nothing: the stand-in ssh carries three forwards.
mkdir -p $PRIVATE/page-forward $PRIVATE/page-forward-home
expect forward-page 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  LIBERTTY_SSH=$ROOT/tests/fixtures/fake-ssh FAKE_SSH_HOME=$PRIVATE/page-forward-home \
  FAKE_SSH_SOCKET=$PRIVATE/page-forward/liberttyd.sock FAKE_SSH_LOG=$PRIVATE/page-forward.log \
  FAKE_SSH_TERMINFO=$PRIVATE/page-forward-home/terminfo FAKE_SSH_FORWARDS=$PRIVATE/page-forwards.txt \
  $LIBERTTY --ui-probe "$(sed "s|@FORWARDS@|$PRIVATE/page-forwards.txt|g" $ROOT/tests/fixtures/forward-page-enter.txt)" $OUT --persist
# Attach Files… and Attach from Photos…: what's picked is typed as a drop types it (quoted; none
# into a read-only pane), Photos' items kept as files first, and a host's pane (the stand-in ssh) gets it uploaded.
mkdir -p $PRIVATE/insert-file $PRIVATE/insert-file-home
expect insert-file 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  LIBERTTY_SSH=$ROOT/tests/fixtures/fake-ssh FAKE_SSH_HOME=$PRIVATE/insert-file-home \
  FAKE_SSH_SOCKET=$PRIVATE/insert-file/liberttyd.sock FAKE_SSH_LOG=$PRIVATE/insert-file.log \
  FAKE_SSH_TERMINFO=$PRIVATE/insert-file-home/terminfo \
  $LIBERTTY --ui-probe "$(sed -e "s|@DIR@|$PRIVATE/insert-file-files|g" -e "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/insert-file.txt)" $OUT
# A session in two windows: a pane of another size than its program's says so, and takes it back.
expect sized-elsewhere 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sized-elsewhere.txt)" $OUT --persist
# Surfaces (OSC 7502, docs/surface-protocol.md): a program draws native UI in its output, hears
# a choice, typing and a click, and its card dims when it ends; through liberttyd too; off, nothing.
mkdir -p $PRIVATE/surfaces $PRIVATE/surfaces-off-config/libertty $PRIVATE/lenses
cp $ROOT/tests/fixtures/surface-probe.py $ROOT/tests/fixtures/surface-flood.py $PRIVATE/surfaces/
print 'surfaces = false' > $PRIVATE/surfaces-off-config/libertty/config
SURFACES=(sed "s|@DIR@|$PRIVATE/surfaces|g; s|@TOOLS@|$ROOT/tools/surface|g")
expect surfaces 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$($SURFACES $ROOT/tests/fixtures/surfaces.txt)" $OUT
expect surfaces-persist 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$($SURFACES $ROOT/tests/fixtures/surfaces-persist.txt)" $OUT --persist
expect surfaces-off 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/surfaces-off-config \
  $LIBERTTY --ui-probe "$($SURFACES $ROOT/tests/fixtures/surfaces-off.txt)" $OUT
expect surface-cli 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/surface-cli.txt)" $OUT
# Command lenses: git status, cc's errors, grep -rn's matches as lists on their command lines.
expect lenses 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/lenses|g" $ROOT/tests/fixtures/lenses.txt)" $OUT
# Autocomplete at the prompt: ghost text from history, the keys that take it,
# what's never remembered, the completion list. zsh with an empty ZDOTDIR:
# the integration, none of the user's plugins.
expect autocomplete 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  LIBERTTY_SHELL=/bin/zsh \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/autocomplete.txt)" $OUT
# focus-follows-mouse: on, the pane under the pointer gets the keyboard; off (the default), it doesn't.
mkdir -p $PRIVATE/ffm-config/libertty
print 'focus-follows-mouse = true' > $PRIVATE/ffm-config/libertty/config
expect focus-follows-mouse 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/ffm-config \
  $LIBERTTY --ui-probe "$(sed 's/@FIRST@/1/' $ROOT/tests/fixtures/focus-follows-mouse.txt)" $OUT
expect focus-follows-mouse-off 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed 's/@FIRST@/2/' $ROOT/tests/fixtures/focus-follows-mouse.txt)" $OUT
# bash's integration: a folder changed earlier on the line is the pane's before the program starts.
mkdir -p $PRIVATE/bash-cwd/deep/a/b/c/proj
expect bash-cwd 'ui-probe: all passed' env LIBERTTY_SHELL=/bin/bash XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/bash-cwd|g" $ROOT/tests/fixtures/bash-cwd.txt)" $OUT
# Go to Directory: the palette's Folders, a typed path, where shells have been.
mkdir -p $PRIVATE/folders
expect go-to-directory 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/folders|g" $ROOT/tests/fixtures/go-to-directory.txt)" $OUT
# Config changes reach the panes: written in place or replaced, a theme's
# file, light/dark, Reload Configuration (back to font-size after ⌘+).
mkdir -p $PRIVATE/reload-config/libertty/themes
printf 'font-size = 14\ntheme = probe-theme\n' > $PRIVATE/reload-config/libertty/config
printf 'background = #112233\n' > $PRIVATE/reload-config/libertty/themes/probe-theme
expect config-reload 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/reload-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/reload-config/libertty|g" $ROOT/tests/fixtures/config-reload.txt)" $OUT
# Settings from the palette, tried out live and kept or put back (a config of its own).
mkdir -p $PRIVATE/picker-config/libertty/themes
printf 'font-size = 14\ntheme = probe-theme\n' > $PRIVATE/picker-config/libertty/config
printf 'background = #112233\n' > $PRIVATE/picker-config/libertty/themes/probe-theme
expect settings-picker 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/picker-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/picker-config/libertty|g" $ROOT/tests/fixtures/settings-picker.txt)" $OUT
# The palette's themes start at the one in use (a light/dark pair's half), trying nothing out.
mkdir -p $PRIVATE/palette-themes-config/libertty/themes
printf 'theme = light:probe-theme,dark:Libertty Dark\n' > $PRIVATE/palette-themes-config/libertty/config
printf 'background = #112233\n' > $PRIVATE/palette-themes-config/libertty/themes/probe-theme
expect palette-themes 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/palette-themes-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/palette-themes.txt)" $OUT
# Setting actions on a key (toggle_setting, increase_setting…): the config
# file changed in place, the windows following, and a switch's own command
# in the palette once a search asks for it.
expect setting-actions 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/setting-actions.txt)" $OUT
# Libertty ▸ Theme Editor: colors tried in every window, Cancel, Save and Use (a config of its own).
mkdir -p $PRIVATE/theme-config/libertty/themes
printf 'theme = probe-theme\n' > $PRIVATE/theme-config/libertty/config
printf 'background = #112233\n' > $PRIVATE/theme-config/libertty/themes/probe-theme
expect theme-editor 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/theme-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/theme-config/libertty|g" $ROOT/tests/fixtures/theme-editor.txt)" $OUT
# Libertty ▸ Settings… (⌘,): a control changes one line of the config, in place; a theme, a search.
mkdir -p $PRIVATE/settings-config/libertty
printf '# Settings writes its lines in place: this stays.\nfont-size = 14\ntab-bar = left\n# The end.\n' > $PRIVATE/settings-config/libertty/config
expect settings-window 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/settings-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/settings-config/libertty|g" $ROOT/tests/fixtures/settings-window.txt)" $OUT
# Panes rearranged by a drag's drop, Split Best Fit; split-autobalance evening them out.
expect arrange 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/arrange.txt)" $OUT
# swap_split: the focused pane and the one goto_split would go to trade
# places; the keyboard stays with the pane that moved.
expect swap-split 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/swap-split.txt)" $OUT
mkdir -p $PRIVATE/balance-config/libertty
printf 'split-autobalance = true\nconfirm-close = false\n' > $PRIVATE/balance-config/libertty/config
expect autobalance 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/balance-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/autobalance.txt)" $OUT
# pane-style, accent-color, pane-glass from the config (a folder of its own).
mkdir -p $PRIVATE/looks-config/libertty/themes
: > $PRIVATE/looks-config/libertty/config
printf 'background = #15171c\ncursor-color = #f2b45a\n' > $PRIVATE/looks-config/libertty/themes/probe-theme
expect looks 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/looks-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/looks-config/libertty|g" $ROOT/tests/fixtures/looks.txt)" $OUT
expect column-fit 'column-fit: all passed' $LIBERTTY --column-fit-probe
# The sidebar and inspector come and go around the terminal: it stays put, its grid unchanged.
expect sidebar-toggle 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-toggle.txt)" $OUT
# The sidebar's activity filter.
expect sidebar-activity 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-activity.txt)" $OUT
# The sidebar's selection card covers its row, with scrollers that take room;
# a list that doesn't fit scrolls (the window keeps its size).
expect sidebar-card 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-card.txt)" $OUT -AppleShowScrollBars Always
# A background tab's news ring: on its name's line, where its badge says nothing.
expect sidebar-news 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-news.txt)" $OUT
# A middle click on a sidebar tab's row closes it, as the strip's tabs do:
# through Close Tab, so a program still running is asked about.
expect sidebar-middle-click 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-middle-click.txt)" $OUT
# Jump to the pane that needs you (⌘J).
expect attention 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/attention.txt)" $OUT
# Focus history: back to the pane or tab focus was in before, walking
# further each press, forward again along the walk, or back and forth
# (focus_back, focus_forward, focus_recent).
expect focus-history 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/focus-history.txt)" $OUT
# active-border: a border round the focused pane of a split, following focus.
mkdir -p $PRIVATE/border-config/libertty
print 'active-border = true' > $PRIVATE/border-config/libertty/config
expect active-border 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/border-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/active-border.txt)" $OUT
# Activity By State: panes under Waiting for You, Failed, Working, Done.
expect activity-by-state 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/activity-by-state.txt)" $OUT
# Settings ▸ liberttyd ▸ System Permissions: liberttyd reports its own.
expect permissions 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/permissions.txt)" $OUT --persist
# Help ▸ Get Started with Libertty: the welcome guide's four pages.
expect welcome 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/welcome.txt)" $OUT
# Settings ▸ Terminal: the font's faces for regular, bold and italic text.
mkdir -p $PRIVATE/styles-config/libertty
printf 'font-family = Menlo\nfont-style-bold = false\n' > $PRIVATE/styles-config/libertty/config
expect font-styles 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/styles-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/font-styles.txt)" $OUT
# Trackpad gestures: pinch to zoom a pane, swipe for the sidebar.
expect gestures 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/gestures.txt)" $OUT
# Ctrl+scroll zoom (ctrl-scroll-zoom): the text's size, 1 point per line
# scrolled; plain scrolling still reaches a program tracking the mouse and
# ⌃+scroll doesn't. Off, ⌃+scroll is the program's wheel report again.
expect scroll-zoom 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/scroll-zoom.txt)" $OUT
mkdir -p $PRIVATE/zoom-off-config/libertty
printf 'ctrl-scroll-zoom = false\n' > $PRIVATE/zoom-off-config/libertty/config
expect scroll-zoom-off 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/zoom-off-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/scroll-zoom-off.txt)" $OUT
# window-colorspace = display-p3: the pane's drawable and its dimming in Display P3, and back.
mkdir -p $PRIVATE/p3-config/libertty
printf 'window-colorspace = display-p3\ntheme = Libertty Dark\n' > $PRIVATE/p3-config/libertty/config
expect colorspace 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/p3-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/colorspace.txt)" $OUT
# move_tab:N moves the tab in front along its list, round past either end;
# move_tab_to_workspace sends it to another workspace, the last terminal tab
# of a workspace ending it, its programs running on in the other.
expect move-tab 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/move-tab.txt)" $OUT
expect move-tab-workspace 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/move-tab-workspace.txt)" $OUT
# Close Other Tabs/Panes close every tab or pane but the one in front, asking
# first about programs still running.
expect close-others 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/close-others.txt)" $OUT
# Copy Pane ID and Copy Debug Info, the shells in liberttyd (--persist): the
# settings changed show, a path among them only as set.
mkdir -p $PRIVATE/copy-ids-config/libertty
printf 'font-size = 15\nworking-directory = /tmp\nkeybind = cmd+shift+i=copy_debug_info\n' > $PRIVATE/copy-ids-config/libertty/config
expect copy-ids 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/copy-ids-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/copy-ids.txt)" $OUT --persist
# A program's link to another app (vscode:): app-links = ask, allow, deny
# (written into a config of its own as it goes); web links open regardless.
mkdir -p $PRIVATE/app-links-config/libertty
: > $PRIVATE/app-links-config/libertty/config
expect app-links 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/app-links-config \
  $LIBERTTY --ui-probe "$(sed "s|@CFG@|$PRIVATE/app-links-config/libertty|g" $ROOT/tests/fixtures/app-links.txt)" $OUT
# Closing where an agent works or waits on you says so by its name.
expect close-warning 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/close-warning.txt)" $OUT
# An agent's state from its screen: a stand-in Codex, built here.
mkdir -p $PRIVATE/agent-screen
cc -o $PRIVATE/agent-screen/codex $ROOT/tests/fixtures/fake-codex.c
expect agent-screen 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/agent-screen|g" $ROOT/tests/fixtures/agent-screen.txt)" $OUT --persist
# Prompts for a coding agent: queued ones go one by one as it comes to rest (a
# stand-in "claude", tests/fixtures/fake-agent-queue.c), never while it waits
# for you; the composer sends, queues, keeps drafts, asks before line by line.
mkdir -p $PRIVATE/queue
cc -o $PRIVATE/queue/claude $ROOT/tests/fixtures/fake-agent-queue.c
expect prompt-queue 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/queue|g" $ROOT/tests/fixtures/prompt-queue.txt)" $OUT
expect prompt-queue-closed 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/prompt-queue-closed.txt)" $OUT
expect prompt-queue-draft 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/prompt-queue-draft.txt)" $OUT
expect composer 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/queue|g" $ROOT/tests/fixtures/composer.txt)" $OUT
expect composer-exited 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/composer-exited.txt)" $OUT --persist
expect prompt-queue-cli 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/prompt-queue-cli.txt)" $OUT --persist
# Queues and drafts come back with their panes after a restart, the queue paused.
expect prompt-queue-restart 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/prompt-queue-restart.txt)" $OUT --persist
# Fork Conversation: the panes run cat, so the agents' fork commands are only shown.
mkdir -p $PRIVATE/fork-config/libertty
print 'command = cat' > $PRIVATE/fork-config/libertty/config
expect fork-conversation 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/fork-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/fork-conversation.txt)" $OUT --persist
# Resume Conversation…: one a hook recorded, picked up in a new tab in its
# folder (no claude on this PATH: only the typed command is looked for).
mkdir -p $PRIVATE/resume/data $PRIVATE/resume/proj
print -r -- '[{"agent":"claude","id":"13b9c2e4-probe","session":"gone","directory":"'$PRIVATE/resume/proj'","name":"fix-login","title":"","started":1,"active":2,"ended":false}]' \
  > $PRIVATE/resume/data/conversations.json
expect resume 'ui-probe: all passed' env LIBERTTY_DATA_DIR=$PRIVATE/resume/data PATH=/usr/bin:/bin LIBERTTY_SHELL=/bin/sh \
  XDG_CONFIG_HOME=$PRIVATE/empty-config $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/resume.txt)" $OUT
# Tabs along the top (tab-bar = top), in a config of its own.
mkdir -p $PRIVATE/strip/top-a $PRIVATE/strip/top-b $PRIVATE/strip-config/libertty
print 'tab-bar = top' > $PRIVATE/strip-config/libertty/config
expect tab-strip 'ui-probe: all passed' env LIBERTTY_SHELL=/bin/zsh XDG_CONFIG_HOME=$PRIVATE/strip-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/strip|g" $ROOT/tests/fixtures/tab-strip.txt)" $OUT
# Tabs under the panes (tab-bar = bottom, written into a config of its own on
# each try: the run changes it): grids that fit above them, capsules over
# them, live switching to the top and the side and back.
expect tab-bar-bottom 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config sh -c \
  'mkdir -p "$XDG_CONFIG_HOME/libertty" && echo "tab-bar = bottom" > "$XDG_CONFIG_HOME/libertty/config" && exec "$@"' sh \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/tab-bar-bottom.txt)" $OUT --persist
# The editor block: open, type, save, changes on disk, line ends, unsaved-close, --wait.
ED=$PRIVATE/editor
mkdir -p $ED
printf 'print("hello")\n' > $ED/hello.py
printf 'first\nsecond\nthird\nfourth\n' > $ED/lines.txt
printf 'one\r\ntwo\r\n' > $ED/crlf.txt
printf '# Notes\n\nSome *text*.\n' > $ED/notes.md
printf '\n# Please enter the commit message\n' > $ED/COMMIT_EDITMSG
printf 'caf\351\n' > $ED/latin1.txt
printf '\377\376h\000i\000' > $ED/utf16.txt
printf '\357\273\277hi\n' > $ED/bom.txt
printf 'target\n' > $ED/target.txt
ln -s target.txt $ED/linked.txt
printf 'start\n' > $ED/wq.txt
{ print '[Far](#far-below) [Café](#café)\n'; for i in {1..200}; print "line $i\n"; print '## Far below\n\n## Café\n'; for i in {1..60}; print "more $i\n" } > $ED/toc.md
expect editor 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@DIR@|$ED|g" $ROOT/tests/fixtures/editor.txt)" $OUT
# A file open in the editor or as a page that grows past 5 MB: no longer read at each change, and it says so.
expect document-grows 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/document-grows|g" $ROOT/tests/fixtures/document-grows.txt)" $OUT
# The Git block: stage a hunk, commit, history, a branch, a stash — through its page.
GB=$PRIVATE/gitblock
mkdir -p $GB
( cd $GB && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && git config diff.noprefix true \
  && printf 'struct App {\n    let name = "x"\n}\n' > app.swift && git add -A && git commit -qm First \
  && printf 'struct App {\n    let name = "x"\n    let size = 1\n}\n' > app.swift && git commit -qam Second \
  && printf 'struct App {\n    let name = "x"\n    let size = 1\n    let answer = 42\n}\n' > app.swift && printf 'new\n' > notes.txt )
expect git-block 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@REPO@|$GB|g" $ROOT/tests/fixtures/git-block.txt)" $OUT
# Last Turn: an agent's turn's changes alone, kept or reverted hunk by hunk.
LT=$PRIVATE/last-turn
mkdir -p $LT
( cd $LT && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && printf 'one\n' > app.txt && printf 'two\n' > other.txt && printf 'one\ntwo\nthree\nfour\nfive\nsix\n' > list.txt \
  && git add -A && git commit -qm First \
  && printf 'before the turn\n' >> other.txt )
expect last-turn 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@REPO@|$LT|g" $ROOT/tests/fixtures/last-turn.txt)" $OUT
# language = zh-Hans: the palette and Settings in Chinese, the config in its own words.
mkdir -p $PRIVATE/zh-config/libertty
print 'language = zh-Hans' > $PRIVATE/zh-config/libertty/config
expect chinese 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/zh-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/chinese.txt)" $OUT
# Toggle Dark Mode: the other appearance, one line of the config.
# (A config file there already: a first write would add the template too.)
mkdir -p $PRIVATE/appearance-config/libertty
: > $PRIVATE/appearance-config/libertty/config
expect appearance-toggle 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/appearance-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/appearance-toggle.txt)" $OUT
# ⌘ over an image's path: the picture beside it.
mkdir -p $PRIVATE/peek
sips -s format png -z 60 90 /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns \
  --out $PRIVATE/peek/shot.png > /dev/null 2>&1
print hi > $PRIVATE/peek/notes.txt
expect image-peek 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/peek|g" $ROOT/tests/fixtures/image-peek.txt)" $OUT
# Quick Look (⌘Y, ⇧⌘-click): what the panel would list.
mkdir -p $PRIVATE/quick-look/sub
print hi > $PRIVATE/quick-look/notes.txt
print png > $PRIVATE/quick-look/shot.png
print 'see shot.png, notes.txt:3 and https://example.com/a\nagain shot.png, ./sub and missing.txt' > $PRIVATE/quick-look/list
# (zsh with nothing of its own: a login shell's banner, as bash's on a CI runner, names a page and a file too.)
expect quick-look 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config LIBERTTY_SHELL=/bin/zsh \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/quick-look|g" $ROOT/tests/fixtures/quick-look.txt)" $OUT
# Sidebar rows' second line and the header's branch.
SR=$PRIVATE/sidebar-rows
mkdir -p $SR
( cd $SR && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && printf 'one\n' > a.txt && git add -A && git commit -qm First && printf 'two\n' >> a.txt )
expect sidebar-rows 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@REPO@|$SR|g" $ROOT/tests/fixtures/sidebar-rows.txt)" $OUT
# The sidebar's text size (sidebar-font-size): the names and their rows, one
# line or two, the selection card with them. (Configs of their own: these
# runs change their settings.)
mkdir -p $PRIVATE/sidebar-text-config/libertty
: > $PRIVATE/sidebar-text-config/libertty/config
expect sidebar-text-size 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/sidebar-text-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/sidebar-text-size.txt)" $OUT
# The window's top row (toolbar = always, hover, hidden): its room, the
# traffic lights, shown over the panes from the top edge or reveal_toolbar.
mkdir -p $PRIVATE/toolbar-config/libertty
: > $PRIVATE/toolbar-config/libertty/config
expect toolbar 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/toolbar-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/toolbar.txt)" $OUT
# Notifications as cards in the window (notification-style, -position).
mkdir -p $PRIVATE/cards-config/libertty
print 'notification-style = window' > $PRIVATE/cards-config/libertty/config
expect notification-cards 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/cards-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/notification-cards.txt)" $OUT
# The sidebar's groups (sidebar-group): by project, folding, a group's +, the
# sessions no window shows; by host. A liberttyd of its own: the sessions it
# makes for that end with it.
SG=$PRIVATE/sidebar-groups
mkdir -p $SG/config/libertty $SG/repos/alpha $SG/repos/beta/src
for r in alpha beta; do ( cd $SG/repos/$r && git init -q -b main ); done
print 'sidebar-group = project' > $SG/config/libertty/config
expect sidebar-groups 'ui-probe: all passed' env XDG_CONFIG_HOME=$SG/config LIBERTTY_DAEMON_SOCKET=$SG/d.sock \
  LIBERTTY_DAEMON_LOG=$SG/d.log $LIBERTTY --ui-probe "$(sed -e "s|@DIR@|$SG/repos|g" -e "s|@CONFIG@|$SG/config|g" \
  -e "s|@BIN@|$LIBERTTY|g" $ROOT/tests/fixtures/sidebar-groups.txt)" $OUT --persist
LIBERTTY_DAEMON_SOCKET=$SG/d.sock $LIBERTTY +daemon stop --force > /dev/null 2>&1
# A diff document: files fold, all at once too, side by side once wide.
expect diff-document 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/diff-document.txt)" $OUT
# Mermaid fences in a Markdown document: drawn, or saying why not.
mkdir -p $PRIVATE/mermaid
cp $ROOT/tests/fixtures/diagrams.md $PRIVATE/mermaid/
expect mermaid 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$PRIVATE/mermaid|g" $ROOT/tests/fixtures/mermaid.txt)" $OUT
# A Markdown document's own HTML goes nowhere unclicked: a refresh, a form.
DN=$PRIVATE/document-navigation
mkdir -p $DN
printf '# Refresh document\n\n<meta http-equiv="refresh" content="0;url=elsewhere.html">\n' > $DN/refresh.md
printf '# Form document\n\n<form action="elsewhere.html"><button>Send</button></form>\n\n<a href="tool.command" target="_blank">Run the tool</a>\n' > $DN/form.md
printf '<p>Elsewhere</p>\n' > $DN/elsewhere.html
printf 'true\n' > $DN/tool.command
expect document-navigation 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@DIR@|$DN|g" $ROOT/tests/fixtures/document-navigation.txt)" $OUT
# The file tree's changes to files, undone; files dropped in from "the Finder".
mkdir -p $PRIVATE/file-tree/top/src $PRIVATE/file-tree/finder
print one > $PRIVATE/file-tree/top/a.txt
print png > $PRIVATE/file-tree/finder/pic.png
expect file-tree 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed -e "s|@DIR@|$PRIVATE/file-tree/top|g" -e "s|@FINDER@|$PRIVATE/file-tree/finder|g" $ROOT/tests/fixtures/file-tree.txt)" $OUT
# The Git block's changed files in their folders.
GT=$PRIVATE/git-tree
mkdir -p $GT
( cd $GT && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && mkdir -p src/ui src/core && printf 'a\n' > src/ui/view.swift && printf 'b\n' > src/core/model.swift \
  && printf 'c\n' > README.md && git add -A && git commit -qm First \
  && printf 'a2\n' >> src/ui/view.swift && printf 'b2\n' >> src/core/model.swift && printf 'c2\n' >> README.md )
expect git-tree 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@REPO@|$GT|g" $ROOT/tests/fixtures/git-tree.txt)" $OUT
# Tabs and sessions in a worktree of their own, made and removed.
WT=$PRIVATE/worktree
mkdir -p $WT
( cd $WT && git init -q -b main && git config user.email t@example.com && git config user.name t \
  && printf 'one\n' > a.txt && git add -A && git commit -qm First )
expect worktree 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@REPO@|$WT|g" $ROOT/tests/fixtures/worktree.txt)" $OUT
# The Tasks block: its own sleep found under the terminal, read, and quit.
expect tasks 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/tasks.txt)" $OUT
# The canvas block: a drawing from its file, saved as drawn, following the disk; a new one.
CV=$PRIVATE/canvas
mkdir -p $CV
cp $ROOT/tests/fixtures/sketch.excalidraw $CV/
expect canvas 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed -e "s|@DIR@|$CV|g" -e "s|@DATA@|$PRIVATE/jobs/canvas|g" $ROOT/tests/fixtures/canvas.txt)" $OUT
# The profiler: a busy loop recorded with sample, shown in speedscope, kept.
expect profiler 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/profiler.txt)" $OUT
pkill -f "while True: sum(i \* i for i in range(9999))" 2> /dev/null
# The board: BOARD.md as columns; a card added, moved, checked; followed; as text; *.board.md.
BD=$PRIVATE/board
mkdir -p $BD
expect board 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@DIR@|$BD|g" $ROOT/tests/fixtures/board.txt)" $OUT
# The SQLite block: tables, pages, sorting, structure, queries, read-only, an edited cell.
SQ=$PRIVATE/sqlite
mkdir -p $SQ
python3 -I $ROOT/tests/fixtures/make-sqlite.py $SQ/app.db
expect sqlite 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@DIR@|$SQ|g" $ROOT/tests/fixtures/sqlite.txt)" $OUT
# Plugins: found off, turned on, a palette command, a finished command heard, storage, a broken one, reload on save.
mkdir -p $PRIVATE/plugin-config/libertty
cp -R $ROOT/tests/fixtures/plugins $PRIVATE/plugin-config/libertty/plugins
expect plugins 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/plugin-config $LIBERTTY --ui-probe \
  "$(sed -e "s|@DATA@|$PRIVATE/jobs/plugins|g" -e "s|@CONFIG@|$PRIVATE/plugin-config|g" $ROOT/tests/fixtures/plugins.txt)" $OUT --persist
# The notebook block, in a jupyter of this run's (LIBERTTY_TEST_JUPYTER, the
# one in build/jupyter, or the PATH's); skipped where there's none.
JUPYTER=${LIBERTTY_TEST_JUPYTER:-}
[[ -z $JUPYTER && -x $ROOT/build/jupyter/bin/jupyter ]] && JUPYTER=$ROOT/build/jupyter/bin/jupyter
[[ -z $JUPYTER ]] && JUPYTER=$(command -v jupyter || true)
if [[ -n $JUPYTER ]] && $JUPYTER server --version > /dev/null 2>&1; then
  NB=$PRIVATE/notebook
  mkdir -p $NB $PRIVATE/notebook-config/libertty
  python3 -I $ROOT/tests/fixtures/make-notebook.py $NB/probe.ipynb
  print "jupyter = $JUPYTER" > $PRIVATE/notebook-config/libertty/config
  expect notebook 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/notebook-config $LIBERTTY --ui-probe \
    "$(sed "s|@DIR@|$NB|g" $ROOT/tests/fixtures/notebook.txt)" $OUT
else
  echo "skip  notebook (no jupyter server: pip install jupyter_server ipykernel, or LIBERTTY_TEST_JUPYTER=…)"
fi
# The screen block, on Libertty's own windows only (never a display or another app's).
expect screen 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/screen.txt)" $OUT
# The browser block, against a local server (python's), read and driven as +browser does.
PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
# Not `python3 -m http.server`: binding, it looks up its address's host
# name, which took a fresh CI Mac 30 s (the page waited on it, and failed).
python3 -I -c 'import functools, http.server, socketserver, sys
class Server(http.server.ThreadingHTTPServer):
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[2])
Server(("127.0.0.1", int(sys.argv[1])), handler).serve_forever()' $PORT $ROOT/tests/fixtures/site > /dev/null 2>&1 &
SITE_PID=$!
# Up before a page asks it (a slow start is the server's, not the browser's).
for i in {1..100}; do curl -sf -o /dev/null --max-time 1 http://127.0.0.1:$PORT/index.html && break; sleep 0.1; done
expect browser 'ui-probe: all passed' $LIBERTTY --ui-probe "$(sed "s|@SITE@|http://127.0.0.1:$PORT|g" $ROOT/tests/fixtures/browser.txt)" $OUT
# A page's confirm(), prompt() and alert() as sheets naming its host; its file input gets what's picked.
expect browser-dialogs 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config $LIBERTTY --ui-probe \
  "$(sed -e "s|@SITE@|http://127.0.0.1:$PORT|g" -e "s|@HOST@|127.0.0.1:$PORT|g" -e "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/browser-dialogs.txt)" $OUT
mkdir -p $PRIVATE/browser-config/libertty
print 'browser-automation = true' > $PRIVATE/browser-config/libertty/config
settle
SERIAL=1
expect browser-automation 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/browser-config $LIBERTTY --ui-probe \
  "$(sed -e "s|@SITE@|http://127.0.0.1:$PORT|g" -e "s|@HOST@|127.0.0.1:$PORT|g" -e "s|@OUT@|$OUT|g" $ROOT/tests/fixtures/browser-automation.txt)" $OUT --persist
SERIAL=0
kill $SITE_PID 2>/dev/null
# Park Pane / Unpark Pane.
expect park 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/park.txt)" $OUT
# Workspaces: named sets of tabs in a window.
expect workspaces 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/workspaces.txt)" $OUT
# Panes: zoomed navigation, Redo of a close, two siblings ending at once.
expect splits 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/splits.txt)" $OUT
# A pane ending beside a document with the keyboard: the tab's terminal is the pane left.
expect closed-beside-document 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(sed "s|@ROOT@|$ROOT|g" $ROOT/tests/fixtures/closed-beside-document.txt)" $OUT
# Broadcast Input skips a read-only pane: keys, and text an input method commits.
expect broadcast-readonly 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/broadcast-readonly.txt)" $OUT
# The system is told where the cursor is after it moves (output, a split, the window dragged):
# its input-source indicator stayed where the pane took the keyboard.
expect caret 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/caret.txt)" $OUT
# A pane's header shows Close; the other buttons come in with the pointer.
expect pane-header 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/pane-header.txt)" $OUT
# Float Pane: a live card in the split's corner.
expect float 'ui-probe: all passed' $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/float.txt)" $OUT
# VoiceOver names every control on screen (window, split, palette, inbox,
# inspector, find, composer, Settings), and hears copy mode start.
expect accessibility-labels 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/accessibility-labels.txt)" $OUT
# Key sequences: a prefix key waits for the next key, and goes to the program if that isn't one of its own.
mkdir -p $PRIVATE/sequence-config/libertty
print -r -- 'keybind = ctrl+b>v=new_split:right
keybind = ctrl+b>ctrl+b=text:\x02
keybind = cmd+k>cmd+u=new_split:down' > $PRIVATE/sequence-config/libertty/config
expect key-sequence 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/sequence-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/key-sequence.txt)" $OUT
# Which-key hints: after a sequence's first key, the keys that can follow and what they do.
mkdir -p $PRIVATE/key-hints-config/libertty
print -r -- 'keybind = ctrl+b>v=new_split:right
keybind = ctrl+b>c=new_tab' > $PRIVATE/key-hints-config/libertty/config
expect key-hints 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/key-hints-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/key-hints.txt)" $OUT
# Copy mode: a cursor of its own through the screen and the scrollback, selecting and copying; no key reaches the program.
expect copy-mode 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/copy-mode.txt)" $OUT
# A selection dragged past the pane's edge stops scrolling when another tab comes forward mid-drag.
expect selection-drag-away 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/selection-drag-away.txt)" $OUT
# Hint mode: labels on the links, paths, hashes and addresses on screen; a label opens or copies one.
expect hints 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/hints.txt)" $OUT
# A program killed outright leaves the shell none of the modes it turned on
# to read the mouse and the keyboard: the prompt gets no escape bytes from a
# click. What the shell sets for itself after its own prompt mark stands
# (zsh's bracketed paste), so each shell is asked about its own.
# zsh turns bracketed paste on at each prompt and keeps the kitty keyboard
# protocol off; macOS's bash 3.2 has neither.
expect killed-program 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config LIBERTTY_SHELL=/bin/zsh \
  $LIBERTTY --ui-probe "$(sed 's|@SHELL@|,paste=on,kitty=0|' $ROOT/tests/fixtures/killed-program.txt)" $OUT
expect killed-program-bash 'ui-probe: all passed' env HOME=$PRIVATE/empty-zdotdir XDG_CONFIG_HOME=$PRIVATE/empty-config LIBERTTY_SHELL=/bin/bash \
  $LIBERTTY --ui-probe "$(sed 's|@SHELL@|,paste=off,kitty=0|' $ROOT/tests/fixtures/killed-program.txt)" $OUT
# fish 4 turns on bracketed paste and the kitty keyboard protocol itself, so
# the restore must leave it those (its flags are its own: not asked about).
# Only where fish is installed.
FISH=$(command -v fish || true)
if [[ -n $FISH ]]; then
  expect killed-program-fish 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config LIBERTTY_SHELL=$FISH \
    $LIBERTTY --ui-probe "$(sed 's|@SHELL@|,paste=on|' $ROOT/tests/fixtures/killed-program.txt)" $OUT
else
  echo "skip  killed-program-fish (no fish installed)"
fi
# cursor-click-to-move: a click in the command being typed moves the shell's cursor there (wide characters too).
# (zsh: macOS's bash 3.2 echoes 中文 as octal escapes unless its inputrc says otherwise.)
expect click-to-move 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config LIBERTTY_SHELL=/bin/zsh \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/click-to-move.txt)" $OUT
# The tags over a pane (a link's address, a headerless split's name) read on their ground, light or dark.
mkdir -p $PRIVATE/tags-config/libertty
print -r -- 'pane-headers = never' > $PRIVATE/tags-config/libertty/config
expect pane-tags 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/tags-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/pane-tags.txt)" $OUT
# liberttyd keeps the window layout the app gives it, across a takeover.
expect layout-store 'layout-store: all passed' $LIBERTTY --layout-store-probe
# +wait --until prompt|idle, +capture --ansi|--html, +events (Tern's wait / capture / events).
expect cli-wait 'cli-wait: all passed' zsh $ROOT/tests/cli-wait-test.sh $LIBERTTY
# +ports and the `ports` event: liberttyd finds a dev server's port by itself and names it by its script.
expect ports 'ports: all passed' zsh $ROOT/tests/ports-test.sh $LIBERTTY
# +tabs and +layout: the windows liberttyd keeps, through a takeover and a crash.
expect layout 'layout: all passed' zsh $ROOT/tests/layout-test.sh $LIBERTTY
# +daemon, +clients, completion, exit statuses, remote-control (a config of its own: it reads remote-control).
expect cli-admin 'cli-admin: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config zsh $ROOT/tests/cli-admin-test.sh $LIBERTTY
# liberttyd crashing: its guardian gives the sessions to a new one (not if it
# keeps crashing; a kill still ends them), and a window keeps its screen.
expect daemon-crash 'daemon-crash: all passed' zsh $ROOT/tests/daemon-crash-test.sh $LIBERTTY
# liberttyd with more windows than descriptors: it raises its limit, and waits for one when out.
expect daemon-limits 'daemon-limits: all passed' zsh $ROOT/tests/daemon-limits-test.sh $LIBERTTY
expect crash-window 'crash-probe: all passed' $LIBERTTY --crash-probe
# libertty +hosts: the hosts you keep, and check connecting to one (fake-ssh).
expect hosts 'hosts: all passed' zsh $ROOT/tests/hosts-test.sh $LIBERTTY
# libertty +forward: what it takes and refuses, its statuses and completion.
expect forward 'forward: all passed' zsh $ROOT/tests/forward-test.sh $LIBERTTY
# libertty +terminfo: xterm-ghostty's terminfo on a host you ssh to (a stand-in ssh), and the ssh that keeps it.
expect terminfo 'terminfo: all passed' zsh $ROOT/tests/terminfo-test.sh $LIBERTTY
# libertty +do: Lua scripts, their calls, events and programs.
expect lua 'lua: all passed' zsh $ROOT/tests/lua-test.sh $LIBERTTY
expect daemon-script 'daemon-script: all passed' python3 -I $ROOT/tests/daemon-script.py $LIBERTTY
expect api 'api: all passed' zsh $ROOT/tests/api-test.sh $LIBERTTY
expect api-layout 'ui-probe: all passed' env XDG_CONFIG_HOME=$PRIVATE/empty-config \
  $LIBERTTY --ui-probe "$(cat $ROOT/tests/fixtures/api-layout.txt)" $OUT --persist
expect copy 'copy: all passed' zsh $ROOT/tests/copy-test.sh $LIBERTTY
expect resources 'resources: all passed' zsh $ROOT/tests/resource-test.sh $LIBERTTY
expect skill 'skill: all passed' zsh $ROOT/tests/skill-test.sh $LIBERTTY
expect send-key 'send-key: all passed' zsh $ROOT/tests/send-key-test.sh $LIBERTTY
expect import-ghostty 'import-ghostty: all passed' zsh $ROOT/tests/import-ghostty-test.sh $LIBERTTY

# The benches last, alone (everything else done): they take every core
# they get, starving whatever runs beside them, and their numbers mean
# something only on a quiet machine.
settle
SERIAL=1

# A stuck window holds nobody up: timed against the same flood alone, so
# with the benches, on a quiet machine (beside other checks the two floods
# ran under different loads, and CI's three cores made it flaky).
expect slow-client 'slow-client: all passed' $LIBERTTY --slow-client-probe

# Big paste: every byte arrives, through a full pty (EAGAIN) and through liberttyd
expect paste-local 'read 2000000 ' $LIBERTTY --paste-probe
expect paste-liberttyd 'read 2000000 ' $LIBERTTY --paste-probe --persist

# Throughput, end to end (no window), both paths
expect throughput-local 'local pty: [0-9]+ MB/s' $LIBERTTY --session-bench $ROOT/bench/payloads/dense_cells.bin --mb 100
expect throughput-liberttyd 'via liberttyd: [0-9]+ MB/s' $LIBERTTY --session-bench $ROOT/bench/payloads/dense_cells.bin --mb 100 --persist
settle
grep -hE 'MB/s' $OUT/throughput-*.log | sed 's/^/      /'

# The forward page's stand-in listeners, if it failed before closing them.
for line in ${(f)"$(cat $PRIVATE/page-forwards.txt 2>/dev/null)"}; do kill ${line##* } 2> /dev/null; done

# Every check's result, in the suite's order.
for name in $ORDER; do
  result=$(cat $PRIVATE/jobs/$name/result 2>/dev/null || echo "FAIL  $name: didn't finish")
  [[ $result == ok* ]] || { (( failures++ )); echo "$result"; }
done
retried=$(cat $PRIVATE/jobs/*/result 2>/dev/null | grep -c "passed on retry")
(( retried )) && echo "$retried passed only on a retry:" && grep -h "passed on retry" $PRIVATE/jobs/*/result
echo "${#ORDER} checks"
(( failures == 0 )) && echo "all passed" || echo "$failures failed"
exit $(( failures > 0 ))
