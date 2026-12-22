#!/bin/zsh
# libertty +do: Lua scripts against a private liberttyd (tests/run.sh sets
# LIBERTTY_DAEMON_SOCKET): the command line's forms and statuses, the
# programs a script runs, its calls into liberttyd, and handlers and waits
# on the daemon's events. Prints "lua: all passed" or what failed.
#   tests/lua-test.sh LIBERTTY_BINARY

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
is() { [[ $2 == "$3" ]] && ok "$1" || bad "$1: [$2] (wanted [$3])"; }
has() { [[ $2 == *"$3"* ]] && ok "$1" || bad "$1: [$2] has no [$3]"; }
# Run the Lua script on stdin with SESSION replaced by the session's ID (a
# file, so nothing is lost to quoting); prints what the script printed.
lua() { sed "s/SESSION/$ID/g" > $T/run.lua; $L +do --for 20s $T/run.lua 2>&1 }

# MARK: The command line

# A file, with KEY=VALUE arguments typed as written, and what it returns as JSON.
cat > $T/script.lua <<'EOF'
return { n = libertty.args.n, on = libertty.args.on, name = libertty.args.name, id = libertty.session_id }
EOF
out=$($L +do $T/script.lua n=2 on=true name=x 2>&1); r=$?
(( r == 0 )) && is "a file, its arguments typed as written" "$out" '{"n":2,"name":"x","on":true}' \
  || bad "a file: exit $r $out"

is "-e CODE" "$($L +do -e 'return 6 * 7' 2>&1)" '42'
is "code in the argument itself" "$($L +do 'return "bare code"' 2>&1)" '"bare code"'
is "- (stdin)" "$(print -r -- 'return "stdin"' | $L +do - 2>&1)" '"stdin"'
is "--json indents" "$($L +do -e 'return {a=1,b={2}}' --json 2>&1)" $'{\n  "a": 1,\n  "b": [\n    2\n  ]\n}'
is "--args JSON" "$($L +do -e 'return libertty.args.x .. libertty.args.y' --args '{"x":"a","y":"b"}' 2>&1)" '"ab"'
printf '{"x":"c","y":"d"}' > $T/args.json
is "--args @FILE" "$($L +do -e 'return libertty.args.x .. libertty.args.y' --args @$T/args.json 2>&1)" '"cd"'
is "--args -" "$(printf '{"x":"e","y":"f"}' | $L +do -e 'return libertty.args.x .. libertty.args.y' --args - 2>&1)" '"ef"'
$L +do -e 'return 1' --json=ignored > /dev/null 2>&1
is "--json takes no value" "$?" 2

# Nothing returned prints nothing; a file that isn't there is the script's failure.
out=$($L +do -e 'local x = 1' 2>&1); r=$?
[[ $r == 0 && -z $out ]] && ok "nothing returned, nothing printed" || bad "nothing returned: exit $r [$out]"
out=$($L +do $T/no-such.lua 2>&1); r=$?
(( r == 1 )) && has "a file that isn't there" "$out" "can't read" || bad "missing file: exit $r $out"

# Statuses: 2 usage, 1 a script that fails, what libertty.stop says, 124 out of time.
$L +do > $T/out 2>&1; r=$?
(( r == 2 )) && has "no script: usage" "$(cat $T/out)" "usage: libertty +do" || bad "no script: exit $r"
$L +do -e 'return (' > $T/out 2>&1; r=$?
(( r == 1 )) && has "a syntax error" "$(cat $T/out)" "(command line)" || bad "syntax error: exit $r"
$L +do -e 'error("boom")' > $T/out 2>&1; r=$?
(( r == 1 )) && has "an error in the script" "$(cat $T/out)" "boom" || bad "runtime error: exit $r"
$L +do -e 'libertty.stop(7)' > /dev/null 2>&1
is "libertty.stop(7) exits 7" "$?" 7
$L +do -e 'libertty.stop(0); return "kept"' > $T/out 2>&1; r=$?
(( r == 0 )) && is "what a script that stops returns" "$(cat $T/out)" '"kept"' || bad "stop(0) with a value: exit $r"
$L +do --for 1s -e 'while true do end' > $T/out 2>&1; r=$?
(( r == 124 )) && has "--for runs out" "$(cat $T/out)" "out of time" || bad "--for: exit $r"
$L +do --for 1s -e 'return libertty.exec({"/bin/sleep", "30"})' > /dev/null 2>&1
is "--for cuts a program short" "$?" 124
s=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
$L +do --for 1s -e 'while true do end' > /dev/null 2>&1
d=$(perl -MTime::HiRes=time -e "printf '%.2f', time - $s")
perl -e "exit !($d >= 0.8 && $d <= 2.5)" && ok "--for is the time asked for (${d}s)" || bad "--for 1s took ${d}s"

# A script that can't end the process, go through a shell or load what it didn't write.
out=$($L +do -e 'return type(os.exit) .. "," .. type(os.execute) .. "," .. type(io.popen) .. "," .. type(debug) .. "," .. type(package.loadlib)' 2>&1)
is "os.exit, os.execute, io.popen, debug, package.loadlib are gone" "$out" '"nil,nil,nil,nil,nil"'
has "require looks in package.preload only" "$($L +do -e 'return select(2, pcall(require, "no.such.module"))' 2>&1)" "package.preload"
out=$($L +do -e 'local t = {}; for i = 1, 1e8 do t[i] = string.rep("x", 100) end' 2>&1); r=$?
(( r == 1 )) && has "the memory a script may use is capped" "$out" "not enough memory" || bad "memory cap: exit $r"

# MARK: Programs it runs (no shell of its own)

out=$($L +do -e 'local r = libertty.exec({"/bin/sh", "-c", "echo out; echo err 1>&2; exit 7"}); return {ok=r.ok, code=r.code, out=r.stdout, err=r.stderr}' 2>&1)
is "exec: what it wrote and its status" "$out" '{"code":7,"err":"err\n","ok":false,"out":"out\n"}'
has "exec: cwd" "$($L +do -e 'return libertty.exec({"/bin/pwd"}, {cwd="/tmp"}).stdout' 2>&1)" 'tmp\n"'
is "exec: env" "$($L +do -e 'return libertty.exec({"/bin/sh", "-c", "echo $K"}, {env={K="v"}}).stdout' 2>&1)" '"v\n"'
out=$($L +do -e 'local r = libertty.exec({"/no/such/program"}); return {ok=r.ok, code=r.code, why=r.error}' 2>&1)
has "exec: a program that can't run" "$out" '"ok":false'
has "exec: says why it couldn't run" "$out" 'No such file or directory'
out=$($L +do -e 'local r = libertty.exec({"/bin/sleep", "30"}, {timeout=0.3}); return {ok=r.ok, timedOut=r.timed_out, why=r.error}' 2>&1)
is "exec: timeout" "$out" '{"ok":false,"timedOut":true,"why":"exec: timed out"}'
out=$($L +do -e 'return libertty.exec("ls")' 2>&1); r=$?
(( r == 1 )) && has "exec takes a list, no shell" "$out" "list of arguments" || bad "exec('ls'): exit $r"

# MARK: Calls into liberttyd

# A session of a plain shell: no shell integration, so its events are the
# ones every program has (bell, title) and its exit.
ID=$($L +new-session --cwd /tmp -e sh)
sleep 0.5
is "call('list') has the session" "$(lua <<'EOF'
local list = libertty.call("list")
for _, s in ipairs(list.sessions) do if s.id == "SESSION" then return true end end
return false
EOF
)" true
is "call('send')" "$(lua <<'EOF'
local sent, why = libertty.call("send", { id = "SESSION", text = "echo LUA-SENT\n" })
return sent and sent.ok or why
EOF
)" true
is "call('sendKey')" "$(lua <<'EOF'
local sent, why = libertty.call("sendKey", { id = "SESSION", keys = { "enter" } })
return sent and sent.ok or why
EOF
)" true
sleep 0.5
is "call('capture') sees what was sent" "$(lua <<'EOF'
local cap = libertty.call("capture", { id = "SESSION" })
return cap.text:find("LUA%-SENT") ~= nil
EOF
)" true
is "a call for a session that isn't there says why" "$(lua <<'EOF'
local gone, why = libertty.call("capture", { id = "no-such-session" })
return why
EOF
)" '"no such session"'

# call('wait'): until the program exits, with its status; and for a session that is gone.
# (`until` is a word in Lua: the key is written ["until"].)
lua > $T/wait.out <<'EOF' &
local result, why = libertty.call("wait", { id = "SESSION", ["until"] = "exit" })
return result and result.status or why
EOF
waiter=$!
# The daemon records the session in +clients after registering the waiter.
for attempt in {1..100}; do
  $L +clients | grep -Fq "waits on $ID" && break
  sleep 0.05
done
$L +send $ID --enter 'exit 4'
wait $waiter || bad "call('wait') failed: $(cat $T/wait.out)"
is "call('wait') gives the program's exit status" "$(cat $T/wait.out)" 4
# Exit wakes waiters before the daemon removes the session from its list.
for attempt in {1..100}; do
  $L +list-sessions --json | grep -Fq "$ID" || break
  sleep 0.05
done
is "call('wait') for a session that has ended says why" "$(lua <<'EOF'
local _, why = libertty.call("wait", { id = "SESSION", ["until"] = "exit" })
return why
EOF
)" '"no such session"'

# MARK: Events: handlers and waits

ID=$($L +new-session --cwd /tmp -e sh)
sleep 0.5
out=$(lua <<'EOF'
local bells, titles, started = 0, 0, 0
libertty.on("bell", function(ev) bells = bells + 1; if ev.id ~= "SESSION" then error("wrong session") end end)
libertty.on("title", function(ev) titles = titles + 1 end)
libertty.on("session-started", function() started = started + 1 end)
-- Two pairs of events, each pair written in one go.
libertty.call("send", { id = "SESSION", text = "printf '\\a\\033]0;t1\\007\\a\\033]0;t2\\007'\n" })
local a, aWhy = libertty.wait("bell", nil, 5)
local b, bWhy = libertty.wait("title", { title = "t2" }, 5)
local c, cWhy = libertty.wait("title", { title = "nope" }, 0.3)
libertty.after(0.5, function() libertty.stop(0) end)
return { bells = bells, titles = titles, started = started, a = a and a.event, b = b and b.title, c = c, cWhy = cWhy }
EOF
); r=$?
(( r == 0 )) || bad "on/wait: exit $r $out"
is "wait returns a bell event" "$(print -r -- $out | sed -E 's/.*"a":"([a-z-]+)".*/\1/')" bell
is "wait returns the event its filter names" "$(print -r -- $out | sed -E 's/.*"b":"([^"]*)".*/\1/')" t2
is "a handler hears the event wait was for" "$(print -r -- $out | sed -E 's/.*"bells":([0-9]+).*/\1/')" 2
is "every event of a pair is delivered" "$(print -r -- $out | sed -E 's/.*"titles":([0-9]+).*/\1/')" 2
is "a wait for nothing says it timed out" "$(print -r -- $out | sed -E 's/.*"cWhy":"([^"]*)".*/\1/')" "timed out"
is "a handler for another kind isn't called" "$(print -r -- $out | sed -E 's/.*"started":([0-9]+).*/\1/')" 0

# A handler that fails is reported, and the script goes on; one that stops ends the script.
out=$(lua <<'EOF'
libertty.on("bell", function() error("handler boom") end)
libertty.call("send", { id = "SESSION", text = "printf '\\a'\n" })
libertty.wait("title", nil, 0.5)
libertty.stop(5)
EOF
); r=$?
(( r == 5 )) && has "a handler that fails: reported, the script goes on" "$out" "handler boom" || bad "failing handler: exit $r $out"
lua <<'EOF' > $T/out 2>&1
libertty.on("bell", function() libertty.stop(3) end)
libertty.call("send", { id = "SESSION", text = "printf '\\a'\n" })
libertty.wait("title", nil, 5)
EOF
is "a handler that stops ends the wait with its status" "$?" 3

# A session's whole life, seen by one script that is listening first: started, ended, and its status.
cat > $T/life.lua <<'EOF'
libertty.on("session-started", function(ev) print("started " .. ev.id) end)
libertty.on("session-ended", function(ev) libertty.stop(ev.status) end)
libertty.after(10, function() libertty.stop(99) end)
EOF
$L +do --for 20s $T/life.lua > $T/life.out 2>&1 &
LISTENER=$!
sleep 0.5
NEW=$($L +new-session --cwd /tmp -e 'exit 6')
wait $LISTENER; r=$?
is "session-ended carries the program's exit status" "$r" 6
has "session-started names the session" "$(cat $T/life.out)" "started $NEW"

# What a script knows of the pane it runs in: none, outside one.
is "outside a pane there is no session" "$($L +do -e 'return libertty.session_id == nil' 2>&1)" true

$L +kill-session $ID > /dev/null 2>&1

# MARK: remote-control = false: a script can't drive Libertty

mkdir -p $T/config/libertty
echo "remote-control = false" > $T/config/libertty/config
ID=$($L +new-session --cwd /tmp -e sh)
sleep 0.5
XDG_CONFIG_HOME=$T/config $L +do -e "return libertty.call('send', { id = '$ID', text = 'x' })" > $T/out 2>&1; r=$?
(( r == 1 )) && has "remote-control = false: +do is refused" "$(cat $T/out)" "remote-control = false" || bad "remote-control +do: exit $r $(cat $T/out)"
$L +kill-session $ID > /dev/null 2>&1

$L +daemon stop --force > /dev/null 2>&1
(( fails == 0 )) && echo "lua: all passed" || echo "lua: $fails failed"
