#!/bin/zsh
# +api discovery works without a daemon. Exercise calls and Lua against a
# private one. tests/run.sh supplies its socket and data directory.
[[ -n $LIBERTTY_DAEMON_SOCKET && -n $LIBERTTY_DATA_DIR ]] \
  || { echo "set a private LIBERTTY_DAEMON_SOCKET and LIBERTTY_DATA_DIR (tests/run.sh does)"; exit 2; }
set -eu
set -o pipefail
L=$1
T=$(mktemp -d)
ID=""
cleanup() {
  if [[ -n $ID ]]; then
    XDG_CONFIG_HOME="$T/cleanup" "$L" +daemon stop --force >/dev/null 2>&1 || true
  fi
  rm -rf "$T"
}
trap cleanup EXIT
export XDG_CONFIG_HOME="$T/config"
mkdir -p "$XDG_CONFIG_HOME/libertty"
expected() {
  local want=$1 got=0
  shift
  "$@" > "$T/answer" 2> "$T/error" || got=$?
  if [[ $got != $want ]]; then
    echo "FAIL  $*: expected $want, got $got"
    cat "$T/answer" "$T/error"
    exit 1
  fi
}

$L +api list --json | python3 -I -c '
import json,sys
methods = {m["name"]: m for m in json.load(sys.stdin)["methods"]}
assert methods["capture"]["read_only"]
assert not methods["sendKey"]["read_only"]
assert methods["targetResolve"]["read_only"]
assert methods["tabNew"]["requires_app"] and methods["tabNew"]["supports_host"]
assert methods["tabInspect"]["requires_app"] and methods["tabInspect"]["read_only"]
assert methods["split"]["supports_host"]
assert "shutdown" not in methods
'
$L +api describe capture | python3 -I -c '
import json,sys
schema = json.load(sys.stdin)["input_schema"]
assert schema["required"] == ["id"]
assert schema["properties"]["format"]["enum"] == ["plain", "ansi", "html"]
'
expected 4 $L +api call list
expected 2 $L +api call send '{"id":"no-text"}'
expected 2 $L +api call list '[]'
expected 2 $L +api call list '{"extra":true}'
expected 2 $L +api call shutdown
expected 2 $L +api call split '{"id":"abc","host":"other"}'
expected 1 $L +do -e 'return libertty.call("movePane",{id="abc",to="tab:0"})'
grep "movePane: to must be" "$T/error"
# A valid prefix at exactly the limit cannot conceal a byte past it.
python3 -I -c 'import sys; sys.stdout.write("{}" + " " * (16 * 1024 * 1024 - 2) + "!")' > "$T/large"
expected 2 $L +api call list "@$T/large"
expected 2 $L +api call list - < "$T/large"

ID=$($L +new-session --cwd /tmp -e /bin/sh)
[[ -n $ID ]]
expected 3 $L +api call capture '{"id":"no-such-session"}'
print -r -- "{\"id\":\"$ID\",\"label\":\"api-test\"}" > "$T/args"
$L +api call rename "@$T/args" | grep 'api-test'
$L +api call list | grep 'api-test'
$L +do -e 'return libertty.call("list").sessions[1].label' | grep 'api-test'
$L +api call targetResolve '{"target":"@api-test"}' | grep "$ID"
$L +do -e 'return libertty.call("targetResolve", {target="#1"}).id' | grep "$ID"
expected 3 $L +api call targetResolve '{"target":"@missing"}'
$L +api call layouts | grep '"layouts"'
$L +do -e 'return libertty.call("layouts").ok' | grep 'true'
# Both Lua and JSON calls check the same types.
expected 1 $L +do -e 'return libertty.call("capture", {id="x", scrollback=1})'
grep 'scrollback must be a boolean' "$T/error"
expected 124 $L +do --for 0.2s -e "return libertty.call('wait', {id='$ID'})"

print -r -- "{\"id\":\"$ID\",\"text\":\"echo api-\$((6*7))\"}" | $L +api call send - | grep '"ok"'
$L +api call sendKey "{\"id\":\"$ID\",\"keys\":[\"enter\"]}" | grep '"ok"'
$L +api call wait "{\"id\":\"$ID\",\"until\":\"idle\",\"idleMs\":200}" | grep '"idle"'

echo "remote-control = false" > "$XDG_CONFIG_HOME/libertty/config"
expected 1 $L +api --json call rename "@$T/args"
grep 'remote-control = false' "$T/error"
expected 1 $L +api call send --host example.invalid "@$T/unreadable"
grep 'remote-control = false' "$T/error"
expected 1 $L +api call kill "{\"id\":\"$ID\"}"
expected 1 $L +api call tabNew "{\"id\":\"$ID\"}"
grep 'remote-control = false' "$T/error"
expected 1 $L +api call tabClose "{\"id\":\"$ID\"}"
grep 'remote-control = false' "$T/error"
$L +api call targetResolve '{"target":"#1"}' | grep "$ID"
$L +api call capture "{\"id\":\"$ID\"}" | grep 'api-42'
$L +api describe kill | grep '"read_only"'
echo "api: all passed"
