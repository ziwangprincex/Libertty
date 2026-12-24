#!/bin/zsh
# Use only the private daemon supplied by tests/run.sh.
[[ -n $LIBERTTY_DAEMON_SOCKET && -n $LIBERTTY_DATA_DIR ]] || exit 2
set -eu
set -o pipefail
L=$1
T=$(mktemp -d)
unset LIBERTTY_SESSION
export XDG_CONFIG_HOME=$T/config
mkdir -p "$XDG_CONFIG_HOME/libertty"
cleanup() {
  XDG_CONFIG_HOME=$T/cleanup "$L" +server stop --force >/dev/null 2>&1 || true
  rm -rf "$T"
}
trap cleanup EXIT
expected() {
  local want=$1 got=0
  shift
  "$@" > "$T/out" 2> "$T/error" || got=$?
  if [[ $got != $want ]]; then
    echo "FAIL  $*: expected $want, got $got"
    cat "$T/out" "$T/error"
    exit 1
  fi
}
expected 2 "$L" +session bogus
expected 2 "$L" +run --wait --
expected 2 "$L" +run --host "" -- true
expected 2 "$L" +run --host nowhere --cwd relative -- true
"$L" +config check
"$L" +actions --json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)["actions"][0]["name"]'
"$L" +keymap --default --json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)["bindings"][0]["keys"]'
A=$("$L" +session new --label 'build task' -e sleep 90)
[[ $("$L" +target resolve '#1') == $A && $("$L" +target resolve '@build task') == $A ]]
[[ $("$L" +target resolve $(echo "$A" | cut -c1-5)) == $A ]]
"$L" +target complete build --json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)[0]["id"] == sys.argv[1]' "$A"
LIBERTTY_SESSION=$A "$L" +whoami --json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)["session"]["id"] == sys.argv[1]' "$A"
"$L" +session inspect 'build task' --json | python3 -I -c 'import json,sys; assert json.load(sys.stdin)["id"] == sys.argv[1]' "$A"
B=$("$L" +new --label 'build task' -e sleep 90)
expected 3 "$L" +block kill '@build task'
grep -q 'ambiguous session' "$T/error"
"$L" +ls --json | python3 -I -c 'import json,sys; assert len(json.load(sys.stdin)) == 2'
"$L" +session rename "$B" other
"$L" +block inspect '@other' >/dev/null
"$L" +block wait '@other' --until idle=50 --timeout 5
"$L" +client list --json >/dev/null
"$L" +events --once --timeout 15 > "$T/event" &
listener=$!
for i in {1..40}; do
  if "$L" +client inspect "$listener" --json > "$T/client" 2>/dev/null; then break; fi
  sleep 0.1
done
python3 -I -c 'import json,sys; assert json.load(sys.stdin)[0]["pid"] == int(sys.argv[1])' "$listener" < "$T/client"
"$L" +kill other
wait "$listener"
# Do not interpret any argument after --, not even the CLI's own options.
expected 23 "$L" +run --no-focus --env 'TEST=two words' --wait -- sh -c \
  'test "$TEST" = "two words" && test "$1" = "one two" && test "$2" = "--host" && test "$3" = "isn'\''t" && test "$4" = "" && exit 23' \
  sh "one two" --host "isn't" ""
grep -Eq '^[0-9a-f]{8}$' "$T/out"
expected 0 "$L" +block new --wait --json --focus=false -- true
python3 -I -c 'import json,sys; assert len(json.load(sys.stdin)["id"]) == 8' < "$T/out"
"$L" +block types --json | python3 -I -c 'import json,sys; assert {"terminal","browser","git"} <= set(json.load(sys.stdin)["types"])'
expected 2 "$L" +run --ratio 30 -- true
expected 2 "$L" +run --split below -- true
expected 143 "$L" +run --wait --no-focus -- sh -c 'kill -TERM $$'
echo 'remote-control = false' > "$XDG_CONFIG_HOME/libertty/config"
expected 1 "$L" +run --no-focus -- true
expected 1 "$L" +session kill missing
expected 1 "$L" +block send missing hi
expected 1 "$L" +window close missing
expected 1 "$L" +config reload
expected 1 "$L" +skill setup --claude-dir "$T/blocked" --yes
[[ ! -e "$T/blocked" ]]
expected 1 "$L" +open --host nowhere /tmp/example
expected 1 env LIBERTTY_SESSION=$A "$L" +session rename --host nowhere "$A" wrong
expected 0 "$L" +session inspect '@build task'
expected 0 "$L" +list
echo "resources: all passed"
