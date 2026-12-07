#!/bin/zsh
# libertty +wait --until / +capture --ansi|--html / +events / +prompt, against a private
# liberttyd (tests/run.sh sets LIBERTTY_DAEMON_SOCKET): prints
# "cli-wait: all passed" or what failed.
#   tests/cli-wait-test.sh LIBERTTY_BINARY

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
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
took() { perl -e "printf '%.2f', $(now) - $1"; }

# One session keeps liberttyd up while the listener starts.
KEEP=$($L +new-session --cwd /tmp -e sleep 60)
perl -e 'alarm 60; exec @ARGV' $L +events > $T/events 2>&1 &
EV=$!
sleep 0.5
ID=$($L +new-session --cwd /tmp)

$L +wait $ID --until prompt --timeout 20 && ok "a new shell reaches its prompt" || bad "first prompt"
s=$(now); $L +wait $ID --until prompt --timeout 5
[[ $? == 0 && $(took $s) < 0.5 ]] && ok "at the prompt already: at once" || bad "already at the prompt"

$L +send $ID 'sleep 1; echo one\n'
s=$(now); $L +wait $ID --until prompt --timeout 10; r=$?; d=$(took $s)
(( r == 0 && d >= 0.8 )) && ok "after +send, the next prompt (${d}s)" || bad "next prompt after +send: exit $r in ${d}s"

$L +send $ID 'for i in 1 2 3; do echo tick; sleep 0.3; done\n'
s=$(now); $L +wait $ID --until idle=600 --timeout 10; r=$?; d=$(took $s)
(( r == 0 && d >= 1.2 )) && ok "quiet for 600 ms (${d}s)" || bad "idle: exit $r in ${d}s"
# Quiet isn't at the prompt: a busy machine draws it after (CI saw the
# prompt come late, and the next line's wait took it for the one after).
$L +wait $ID --until prompt --timeout 10

$L +send $ID 'sleep 4\n'
s=$(now); $L +wait $ID --until prompt --timeout 1; r=$?; d=$(took $s)
(( r == 124 && d < 2 )) && ok "out of time: 124" || bad "timeout: exit $r in ${d}s"
$L +wait $ID --until prompt --timeout 10

# An absurd quiet time is clamped, not trusted: the daemon must live (and keep this session).
$L +wait $ID --until idle=9000000000000000 --timeout 1 > /dev/null 2>&1
$L +list-sessions 2>/dev/null | grep -q "$ID" && ok "a huge idle= leaves liberttyd running" || bad "liberttyd died on a huge idle="

$L +send $ID 'printf "\\033[31mRED\\033[0m\\n"\n'
$L +wait $ID --until prompt --timeout 5
$L +capture $ID --ansi | grep -q $'\e\\[' && ok "capture --ansi keeps the colors" || bad "capture --ansi"
$L +capture $ID --html > $T/page.html
# Palette colors are CSS variables the page defines (red: palette 1).
grep -q '<!doctype html>' $T/page.html && grep -q 'var(--vt-palette-1)' $T/page.html && grep -q -- '--vt-palette-1: #' $T/page.html \
  && ok "capture --html is a page with its colors" || bad "capture --html"
$L +capture $ID --html --ansi > /dev/null 2>&1; [[ $? == 2 ]] && ok "--html and --ansi together: refused" || bad "both formats"

# A line wider than the pane wraps onto rows; capture joins them unless
# --no-unwrap, and drops each row's trailing spaces unless --no-trim.
$L +send $ID 'printf "%0300d\n" 7; printf "PAD   \n"\n'
$L +wait $ID --until prompt --timeout 10
$L +capture $ID > $T/joined
$L +capture $ID --no-unwrap > $T/rows
$L +capture $ID --no-trim > $T/untrimmed
# awk, not grep -E: BSD grep caps a repetition at 255. The line is 299
# zeros and a 7.
awk '/^0{200,}7$/ { n++ } END { exit !(n == 1) }' $T/joined \
  && ok "capture: a wrapped line comes out whole" || bad "capture unwrap: $(head -3 $T/joined)"
# Its rows: 300 digits at 100 a row, three of them, none joined (the last
# row ends in the 7 the format put there).
awk '/^0+7?$/ { n++; if (length($0) != 100) bad = 1 } END { exit !(n == 3 && !bad) }' $T/rows \
  && ok "capture --no-unwrap: the screen's rows" || bad "capture --no-unwrap: $(awk '/^0+7?$/ { print length($0) }' $T/rows | tr '\n' ' ')"
grep -q '^PAD   $' $T/untrimmed && ! grep -q '^PAD   $' $T/joined \
  && ok "capture --no-trim: the spaces at its end" || bad "capture --no-trim"
$L +capture $ID --bogus > /dev/null 2>&1; [[ $? == 2 ]] && ok "capture: an unknown option, 2" || bad "capture unknown option"

# A program's report (OSC 7501): +events --for picks the state, --once the first.
( $L +events $ID --for waiting --once --timeout 10 > $T/once; echo $? >> $T/once ) &
sleep 0.5
$L +send $ID "printf '\\033]7501;state=working:app=probe\\a'\\n"
sleep 0.3
$L +send $ID "printf '\\033]7501;state=blocked:app=probe:kind=permission\\a'\\n"
sleep 1.5
grep -q '"state":"blocked"' $T/once && ! grep -q '"state":"working"' $T/once && [[ $(tail -1 $T/once) == 0 ]] \
  && ok "+events --for waiting --once: the first, then out" || bad "events --for/--once: $(cat $T/once)"
$L +events --once --timeout 1 > /dev/null 2>&1; [[ $? == 124 ]] && ok "+events --timeout: 124" || bad "events timeout"
# +prompt: typed, Return, its screen once quiet.
$L +prompt $ID 'echo ANSWER-$((6*7))' --quiet 600 -n 12 | grep -q 'ANSWER-42' && ok "+prompt prints the answer" || bad "+prompt"

# OSC 9;4 progress (a build's percent) is an event of its own: what it said,
# then the empty code once it takes the progress away.
( $L +events $ID --filter progress --timeout 6 > $T/progress ) &
P1=$!
sleep 0.5
$L +send $ID "printf '\\033]9;4;1;45\\a'\\n"
$L +send $ID "printf '\\033]9;4;0;\\a'\\n"
sleep 1
kill -INT $P1 2>/dev/null; wait $P1 2>/dev/null
grep -q '"event":"progress"' $T/progress && grep -q '"code":"4;1;45"' $T/progress \
  && ok "event progress: OSC 9;4" || bad "progress event: $(cat $T/progress)"
$L +events --filter progress --once --timeout 5 > $T/progress-once &
P2=$!
sleep 0.5
$L +send $ID "printf '\\033]9;4;3\\a'\\n"
wait $P2
grep -q '"code":"4;3"' $T/progress-once && ok "event progress: an indeterminate state" || bad "progress 4;3: $(cat $T/progress-once)"

# An agent's screen, with no window: liberttyd itself tells what it shows
# (AgentWatch). A stand-in "codex" (tests/fixtures/fake-codex.c) shows a
# turn's timer, then its prompt at rest: working, then done; and liberttyd
# names the program in front.
cc -o $T/codex ${0:A:h}/fixtures/fake-codex.c
( $L +events --for working --once --timeout 15 > $T/agent-working ) &
W1=$!
( $L +events --for done --once --timeout 20 > $T/agent-done ) &
W2=$!
sleep 0.5
AGENT=$($L +new-session --cwd /tmp)
$L +wait $AGENT --until prompt --timeout 20
$L +send $AGENT "$T/codex\n"
wait $W1 $W2
grep -q '"source":"screen"' $T/agent-working && grep -q '"app":"codex"' $T/agent-working \
  && ok "an agent's screen, no window: working (liberttyd)" || bad "agent working: $(cat $T/agent-working)"
grep -q '"state":"done"' $T/agent-done && grep -q '"record":"screen"' $T/agent-done \
  && ok "…then done" || bad "agent done: $(cat $T/agent-done)"
grep -q '"event":"program"' $T/events && grep -q '"agent":"codex"' $T/events \
  && ok "event program: the agent in front" || bad "no program event"
$L +kill-session $AGENT

( $L +wait $ID --timeout 10; echo $? > $T/exit ) &
sleep 0.3
$L +send $ID 'exit 7\n'
sleep 1
[[ $(cat $T/exit 2>/dev/null) == 7 ]] && ok "+wait: the program's exit status" || bad "exit status: $(cat $T/exit 2>/dev/null)"

$L +kill-session $KEEP
sleep 0.5
kill $EV 2>/dev/null
for kind in session-started prompt command-started command-finished directory session-ended; do
  grep -q "\"event\":\"$kind\"" $T/events && ok "event $kind" || bad "no $kind event"
done
grep -q '"command":"sleep 1; echo one"' $T/events && ok "command-started says what ran" || bad "command line in events"

(( fails == 0 )) && echo "cli-wait: all passed" || echo "cli-wait: $fails failed"
