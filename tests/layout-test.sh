#!/bin/zsh
# libertty +tabs and +layout: the windows liberttyd keeps for its sessions,
# read back from it — and kept through a takeover, a crash (from the file
# beside its socket) and not past a stop. No app here: the layouts are
# handed over as the app does (fixtures/store-layout.py). Against a private
# liberttyd (tests/run.sh sets LIBERTTY_DAEMON_SOCKET); prints
# "layout: all passed" or what failed.
#   tests/layout-test.sh LIBERTTY_BINARY

# Never the user's own liberttyd: run alone, a different build would take
# their sessions over. tests/run.sh sets a private one.
[[ -n ${LIBERTTY_DAEMON_SOCKET:-} && -n ${LIBERTTY_DATA_DIR:-} ]] \
  || { echo "set a private LIBERTTY_DAEMON_SOCKET and LIBERTTY_DATA_DIR (tests/run.sh does)"; exit 2; }
set -u
L=$1
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fails=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; (( fails++ )); }
# This "Mac", and no running Libertty to ask (a pane's would be the user's).
export LIBERTTY_CLIENT_ID=layout-test-mac
unset LIBERTTY_SESSION
SOCK=$LIBERTTY_DAEMON_SOCKET
FIXTURES=${0:A:h}/fixtures
store() { python3 -I $FIXTURES/store-layout.py $SOCK $1 $2 $3; }
pid() { $L +daemon status --json 2> /dev/null | python3 -I -c "import json,sys; print(json.load(sys.stdin)['pid'])" 2> /dev/null; }
replaced() { local i; for i in {1..100}; do local p=$(pid); [[ -n $p && $p != $1 ]] && return 0; sleep 0.1; done; return 1; }

$L +tabs > $T/none
grep -q "no windows" $T/none && ok "no liberttyd: no windows" || bad "no liberttyd: $(cat $T/none)"

A=$($L +new-session --cwd /tmp --label alpha)
B=$($L +new-session --cwd /usr --label beta)
cat > $T/mine.json <<EOF
{"version":1,"savedAt":$(date +%s),"windows":[{"frame":"","sidebar":true,"inspector":false,"selected":0,"tabs":[
 {"panes":{"axis":"h","ratio":0.6,"children":[{"session":"$A"},{"session":"$B"}]},"focused":1},
 {"title":"Docs","document":"/tmp/README.md","workspace":"Work"}]}]}
EOF
$L +tabs | grep -q "no windows of this Mac's" && ok "sessions but no layout: no windows" || bad "before a layout: $($L +tabs)"
store layout-test-mac local $T/mine.json | grep -q '"ok":true' && ok "a layout taken" || bad "storeLayout refused"

$L +tabs > $T/tabs
grep -qE "^1 +1\* +Default +2 +beta$" $T/tabs && ok "+tabs: the selected tab, its panes, the focused pane's name" || bad "+tabs: $(cat $T/tabs)"
grep -qE "^1 +2 +Work +doc +Docs$" $T/tabs && ok "+tabs: a document's tab in its workspace" || bad "+tabs (doc): $(cat $T/tabs)"
$L +tabs --json | python3 -I -c "
import json, sys
rows = json.load(sys.stdin)
assert rows[0]['sessions'] == ['$A', '$B'] and rows[0]['focused'] == '$B', rows[0]
assert rows[1]['document'] == '/tmp/README.md' and rows[1]['workspace'] == 'Work', rows[1]
" && ok "+tabs --json: sessions, focus, document" || bad "+tabs --json: $($L +tabs --json)"

$L +layout > $T/tree
grep -qF "side by side 60/40" $T/tree && grep -qE "├─ pane 1  $A  alpha" $T/tree && grep -qE "└─ pane 2  $B  beta .*\(focused\)" $T/tree \
  && ok "+layout: the split, each pane's session" || bad "+layout: $(cat $T/tree)"
$L +layout --json | python3 -I -c "
import json, sys
entries = json.load(sys.stdin)
assert len(entries) == 1 and entries[0]['mine'] and entries[0]['local'], entries
assert entries[0]['windows'][0]['tabs'][0]['panes']['children'][1]['session'] == '$B'
" && ok "+layout --json: the layout as the app saved it" || bad "+layout --json: $($L +layout --json)"

python3 -I $FIXTURES/store-layout.py $SOCK layout-test-mac local $T/mine.json --check-edits \
  && ok "concurrent revisions, reconnect and legacy stores" || bad "layout edit protocol"
python3 -I $FIXTURES/store-layout.py $SOCK layout-test-mac local $T/mine.json --check-views > $T/view.json \
  && ok "workspace peers agree after stale writes and reconnects" || bad "workspace view protocol"
viewRecovered() { python3 -I $FIXTURES/store-layout.py $SOCK layout-test-mac local $T/mine.json --check-recovered-view $T/view.json; }
$L +tab rename $A Detached && $L +zoom $B --on && $L +tabs --json | python3 -I -c "
import json, sys
row = json.load(sys.stdin)[0]
assert row['title'] == 'Detached' and row['zoomed'] and row['focused'] == '$B', row
" && ok "rename and zoom without a window" || bad "detached CLI edit"
revision() { $L +layout --json | python3 -I -c "import json,sys; print(json.load(sys.stdin)[0]['revision'])"; }
$L +api call tabSelect "{\"id\":\"$A\"}" | grep -q '"ok"' && ok "API can select a detached tab" || bad "detached API"
mkdir -p $T/blocked/libertty
print 'remote-control = false' > $T/blocked/libertty/config
XDG_CONFIG_HOME=$T/blocked $L +tab rename $A Forbidden > /dev/null 2>&1
[[ $? == 1 ]] && ok "remote-control off rejects a detached edit" || bad "remote-control allowed a detached edit"
edited=$(revision)

# Another Mac's: shown with --all only; one this version can't read says so.
print -n 'not a layout' > $T/bad
store other-mac host $T/bad > /dev/null
$L +tabs | grep -q other-mac && bad "another Mac's windows without --all" || ok "this Mac's own only, by default"
$L +tabs --all > $T/all
grep -q "^Mac other-ma: windows showing these sessions" $T/all && grep -q "can't read" $T/all && grep -q "^this Mac: its own windows" $T/all \
  && ok "+tabs --all: every Mac's, labelled" || bad "+tabs --all: $(cat $T/all)"

[[ $(stat -f %Lp $SOCK.layouts) == 600 ]] && ok "kept in a private file beside the socket" || bad "the file: $(ls -l $SOCK.layouts 2>&1)"

old=$(pid)
$L +daemon restart > /dev/null
replaced $old && [[ $(revision) == $edited ]] && $L +tabs | grep -q "Detached" && ok "a takeover keeps them" || bad "after +daemon restart: $($L +tabs)"
viewRecovered && ok "workspace focus and revision after takeover" || bad "workspace view handoff"
old=$(pid)
kill -SEGV $old
replaced $old && [[ $(revision) == $edited ]] && $L +tabs | grep -q "Detached" && $L +tabs --all | grep -q other-ma \
  && ok "after a crash, back from the file" || bad "after a crash: $($L +tabs --all)"
viewRecovered && ok "workspace focus and revision after a crash" || bad "workspace view recovery"

store layout-test-mac local /dev/null | grep -q '"ok":true'
$L +tabs | grep -q "no windows" && ok "an empty layout: none any more" || bad "after an empty store: $($L +tabs)"

$L +tabs --nope > /dev/null 2>&1; [[ $? == 2 ]] && ok "an unknown flag: 2" || bad "+tabs --nope: $?"

$L +daemon stop --force > /dev/null
[[ ! -e $SOCK.layouts ]] && ok "gone with liberttyd" || bad "the file outlived +daemon stop"
print -n '{"version":1,"layouts":[]}' > $SOCK.layouts
chmod 600 $SOCK.layouts
C=$($L +new-session --cwd /tmp)
[[ ! -e $SOCK.layouts ]] && ok "a liberttyd started afresh drops an earlier one's" || bad "a stale file survived a fresh start"
$L +kill-session $C
(( fails == 0 )) && echo "layout: all passed" || echo "layout: $fails failed"
